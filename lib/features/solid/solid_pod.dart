import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../core/links/link_launcher.dart';
import '../../core/platform/app_dirs.dart';
import '../../core/platform/platform_info.dart';
import '../../core/solid/address_book.dart';
import '../../core/solid/pod_client.dart';
import '../../core/solid/pod_sync.dart';
import '../../core/solid/solid_auth.dart';
import '../sync/sync_providers.dart';

/// The optional Solid pod connection (desktop apps): sign in, pick or make an
/// address book, and sync with it now and every few minutes while CardKeep is
/// open. Nothing reaches the pod until the person connects one.
enum SolidPhase {
  /// Not connected.
  off,

  /// The browser is open on the pod provider's sign-in page.
  signingIn,

  /// Signed in; choosing which address book to sync with.
  choosing,

  /// Connected and idle.
  ready,

  /// Syncing right now.
  syncing,
}

class SolidState {
  final SolidPhase phase;
  final String? webId;
  final List<AddressBookRef> books;
  final AddressBookRef? book;
  final PodSyncResult? last;

  /// A problem to show (cannot reach the pod, login ended, …).
  final String? problem;

  /// What the sync is doing right now.
  final String? progress;

  /// Minutes between automatic syncs; 0 = only when asked.
  final int autoMinutes;

  const SolidState({
    this.phase = SolidPhase.off,
    this.webId,
    this.books = const [],
    this.book,
    this.last,
    this.problem,
    this.progress,
    this.autoMinutes = 10,
  });

  bool get connected => phase == SolidPhase.ready || phase == SolidPhase.syncing;

  SolidState copyWith({
    SolidPhase? phase,
    String? webId,
    List<AddressBookRef>? books,
    AddressBookRef? book,
    PodSyncResult? last,
    String? problem,
    bool clearProblem = false,
    String? progress,
    bool clearProgress = false,
    int? autoMinutes,
  }) => SolidState(
    phase: phase ?? this.phase,
    webId: webId ?? this.webId,
    books: books ?? this.books,
    book: book ?? this.book,
    last: last ?? this.last,
    problem: clearProblem ? null : problem ?? this.problem,
    progress: clearProgress ? null : progress ?? this.progress,
    autoMinutes: autoMinutes ?? this.autoMinutes,
  );
}

/// Where the session (tokens, the DPoP key) and the sync state are kept:
/// `solid/` in CardKeep's own data folder, readable by this user only.
class SolidFiles {
  final Directory dir;
  const SolidFiles(this.dir);

  static Future<SolidFiles> open() async => SolidFiles(Directory(p.join((await appDataDirectory()).path, 'solid')));

  File get _session => File(p.join(dir.path, 'session.json'));
  File get _state => File(p.join(dir.path, 'state.json'));

  Future<Map<String, Object?>?> _read(File f) async {
    try {
      if (!await f.exists()) return null;
      return jsonDecode(await f.readAsString()) as Map<String, Object?>;
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(File f, Map<String, Object?> json) async {
    await dir.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(json), flush: true);
    // The session holds a refresh token and a private key: this user only.
    if (Platform.isLinux || Platform.isMacOS) {
      try {
        await Process.run('chmod', ['600', tmp.path]);
      } catch (_) {}
    }
    await tmp.rename(f.path);
  }

  Future<SolidSession?> session() async {
    final j = await _read(_session);
    if (j == null) return null;
    try {
      return SolidSession.fromJson(j);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(SolidSession s) => _write(_session, s.toJson());

  Future<({PodState? state, int autoMinutes, String title})> state() async {
    final j = await _read(_state);
    final pod = j?['pod'] is Map ? PodState.fromJson((j!['pod']! as Map).cast<String, Object?>()) : null;
    return (state: pod, autoMinutes: (j?['auto_minutes'] as int?) ?? 10, title: '${j?['title'] ?? 'Contacts'}');
  }

  Future<void> saveState(PodState? pod, {required int autoMinutes, String? title}) =>
      _write(_state, {'pod': pod?.toJson(), 'auto_minutes': autoMinutes, 'title': title ?? 'Contacts'});

  Future<void> clear() async {
    for (final f in [_session, _state]) {
      try {
        await f.delete();
      } catch (_) {}
    }
  }
}

/// Tests replace these.
final solidFilesProvider = FutureProvider<SolidFiles>((ref) => SolidFiles.open());
final solidHttpProvider = Provider<http.Client>((ref) {
  final c = http.Client();
  ref.onDispose(c.close);
  return c;
});
final solidBrowserProvider = Provider<Future<bool> Function(Uri)>((ref) => LinkLauncher().open);

class SolidController extends Notifier<SolidState> {
  SolidSession? _session;
  PodState? _podState;
  Timer? _timer;
  Completer<void>? _cancel;
  bool _syncing = false;

  @override
  SolidState build() {
    ref.onDispose(() => _timer?.cancel());
    return const SolidState();
  }

  http.Client get _http => ref.read(solidHttpProvider);

  PodClient _pod() => PodClient(_session!, _http, onRefreshed: () => unawaited(_saveSession()));

  Future<void> _saveSession() async => (await ref.read(solidFilesProvider.future)).saveSession(_session!);

  Future<void> _saveState() async =>
      (await ref.read(solidFilesProvider.future))
          .saveState(_podState, autoMinutes: state.autoMinutes, title: state.book?.title);

  /// At launch: reconnect to the pod used last time, and sync.
  Future<void> start() async {
    if (!PlatformInfo.isDesktop) return;
    final files = await ref.read(solidFilesProvider.future);
    final s = await files.session();
    final saved = await files.state();
    state = state.copyWith(autoMinutes: saved.autoMinutes);
    if (s == null) return;
    _session = s;
    _podState = saved.state;
    if (_podState == null) {
      state = state.copyWith(phase: SolidPhase.choosing, webId: s.webId);
      await _findBooks();
      return;
    }
    state = state.copyWith(phase: SolidPhase.ready, webId: s.webId, book: AddressBookRef(_podState!.book, saved.title));
    _schedule();
    unawaited(sync());
  }

  /// Signs in with what the person typed: a WebID or a pod provider.
  Future<void> connect(String input) async {
    _cancel = Completer<void>();
    state = state.copyWith(phase: SolidPhase.signingIn, clearProblem: true);
    try {
      final login = SolidLogin(client: _http, openBrowser: ref.read(solidBrowserProvider));
      _session = await login.login(input, cancel: _cancel!.future);
      await _saveSession();
      state = state.copyWith(phase: SolidPhase.choosing, webId: _session!.webId);
      await _findBooks();
    } on Exception catch (e) {
      state = state.copyWith(phase: SolidPhase.off, problem: _say(e));
    } finally {
      _cancel = null;
    }
  }

  /// Gives up on a sign-in still waiting for the browser.
  void cancelSignIn() {
    if (_cancel != null && !_cancel!.isCompleted) _cancel!.complete();
  }

  Future<void> _findBooks() async {
    try {
      final books = await AddressBooks(_pod(), _http).find();
      state = state.copyWith(books: books, clearProblem: true);
    } on Exception catch (e) {
      state = state.copyWith(problem: _say(e));
    }
  }

  /// Syncs with [book], an address book already in the pod (imports it).
  Future<void> useBook(AddressBookRef book) async {
    final books = AddressBooks(_pod(), _http);
    if (await books.isPublic(book.url)) {
      state = state.copyWith(
        problem: '"${book.title}" can be read by anyone. Make it private in your pod, or let CardKeep make a new one.',
      );
      return;
    }
    await _begin(book);
  }

  /// Syncs with the address book at an address the person pasted: one CardKeep
  /// didn't find by itself (an unusual folder, no type index, someone else's pod).
  Future<void> openBook(String address) async {
    state = state.copyWith(progress: 'Opening the address book…', clearProblem: true);
    try {
      final book = await AddressBooks(_pod(), _http).open(address);
      state = state.copyWith(clearProgress: true);
      await useBook(book);
    } on Exception catch (e) {
      state = state.copyWith(problem: _say(e), clearProgress: true);
    }
  }

  /// Makes a new private address book in the pod and syncs with it.
  Future<void> createBook() async {
    state = state.copyWith(progress: 'Making a private address book…', clearProblem: true);
    try {
      final book = await AddressBooks(_pod(), _http).create(title: 'CardKeep contacts');
      if (await AddressBooks(_pod(), _http).isPublic(book.url)) {
        throw const PodException('The new address book can be read by anyone, so CardKeep will not use it.');
      }
      await _begin(book);
    } on Exception catch (e) {
      state = state.copyWith(problem: _say(e), clearProgress: true);
    }
  }

  Future<void> _begin(AddressBookRef book) async {
    _podState = PodState(book.url);
    state = state.copyWith(phase: SolidPhase.ready, book: book, clearProblem: true, clearProgress: true);
    await _saveState();
    _schedule();
    await sync();
  }

  /// Syncs now (no-op while a sync is already running).
  Future<void> sync() async {
    if (_syncing || _session == null || _podState == null) return;
    _syncing = true;
    state = state.copyWith(phase: SolidPhase.syncing, clearProblem: true);
    try {
      final engine = await ref.read(syncEngineProvider.future);
      final region = ref.read(regionProvider).value ?? 'US';
      final result = await PodSync(
        db: ref.read(databaseProvider),
        engine: engine,
        pod: _pod(),
        state: _podState!,
        region: region,
        saveState: (_) => _saveState(),
      ).sync(progress: (m) => state = state.copyWith(progress: m));
      state = state.copyWith(phase: SolidPhase.ready, last: result, clearProgress: true);
    } on Exception catch (e) {
      state = state.copyWith(phase: SolidPhase.ready, problem: _say(e), clearProgress: true);
    } finally {
      _syncing = false;
    }
  }

  Future<void> setAutoMinutes(int minutes) async {
    state = state.copyWith(autoMinutes: minutes);
    await _saveState();
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (state.autoMinutes <= 0 || _podState == null) return;
    _timer = Timer.periodic(Duration(minutes: state.autoMinutes), (_) => unawaited(sync()));
  }

  /// Disconnects: forgets the login on this computer. The contacts stay here and
  /// in the pod; connecting again later syncs them up.
  Future<void> disconnect() async {
    cancelSignIn();
    _timer?.cancel();
    final book = _podState?.book;
    if (book != null) {
      final engine = await ref.read(syncEngineProvider.future);
      await engine.unpair('solid:$book');
    }
    await (await ref.read(solidFilesProvider.future)).clear();
    _session = null;
    _podState = null;
    state = SolidState(autoMinutes: state.autoMinutes);
  }

  static String _say(Object e) => switch (e) {
    SolidAuthException(:final message) => message,
    PodException(:final message) => message,
    SocketException _ => 'Could not reach your pod. Check your connection.',
    TimeoutException _ => 'Your pod did not answer. Try again later.',
    _ => 'Something went wrong with the pod: $e',
  };
}

final solidProvider = NotifierProvider<SolidController, SolidState>(SolidController.new);
