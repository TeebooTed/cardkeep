import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../core/platform/platform_info.dart';
import '../../scan/scan_worker.dart';
import 'drop_classifier.dart';

/// The desktop's card photo folder: CardKeep reads every card photo in it, the
/// way the phone reads a capture, and keeps reading new ones as they arrive (a
/// phone camera folder synced by Dropbox, Syncthing and the like). No phone or
/// pairing is needed. Each photo is read once; the Review queue's own duplicate
/// check keeps a card photographed twice from being added twice.
enum CardFolderPhase {
  /// No folder chosen.
  none,

  /// Watching the folder; nothing to read right now.
  ready,

  /// Reading new photos.
  reading,

  /// The folder is gone (renamed, a drive unplugged) or CardKeep may not open it.
  missing,
}

class CardFolderState {
  final String? path;
  final CardFolderPhase phase;

  /// New photos found by the current or last check, and how many are read so far.
  final int found, read;

  /// Of those: cards put in Review, cards that saved themselves to Contacts,
  /// cards already in CardKeep, photos that could not be read.
  final int added, saved, already, failed;

  final DateTime? lastChecked;

  const CardFolderState({
    this.path,
    this.phase = CardFolderPhase.none,
    this.found = 0,
    this.read = 0,
    this.added = 0,
    this.saved = 0,
    this.already = 0,
    this.failed = 0,
    this.lastChecked,
  });

  String? get name => path == null ? null : p.basename(path!);

  CardFolderState copyWith({
    String? path,
    bool clearPath = false,
    CardFolderPhase? phase,
    int? found,
    int? read,
    int? added,
    int? saved,
    int? already,
    int? failed,
    DateTime? lastChecked,
  }) => CardFolderState(
    path: clearPath ? null : path ?? this.path,
    phase: phase ?? this.phase,
    found: found ?? this.found,
    read: read ?? this.read,
    added: added ?? this.added,
    saved: saved ?? this.saved,
    already: already ?? this.already,
    failed: failed ?? this.failed,
    lastChecked: lastChecked ?? this.lastChecked,
  );

  /// One line for the user about the last check, or null when there is nothing to say.
  String? get summary {
    if (phase == CardFolderPhase.reading) {
      return 'Reading card photos from $name: ${found - read} of $found left';
    }
    if (found == 0) return null;
    final parts = [
      if (saved > 0) '$saved saved to Contacts',
      if (added - saved > 0) '${added - saved} waiting in Review',
      if (already > 0) '$already already in CardKeep',
      if (failed > 0) '$failed could not be read',
    ];
    final cards = '$found card photo${found == 1 ? '' : 's'} read';
    return parts.isEmpty ? '$cards, no card found in them' : '$cards: ${parts.join(', ')}';
  }
}

/// Opens the folder again on the next launch. On the Mac the sandbox needs a
/// security-scoped bookmark for that (macos/Runner/FolderAccessChannel.swift);
/// elsewhere the path is enough. Tests replace it.
class CardFolderAccess {
  static const channel = MethodChannel('cardkeep/folder');
  const CardFolderAccess();

  /// What to store for [path], made now while access is granted.
  Future<Map<String, String>> remember(String path) async {
    if (!PlatformInfo.isMacOS) return {'path': path};
    try {
      final bookmark = await channel.invokeMethod<String>('remember', {'path': path});
      return {'path': path, 'bookmark': ?bookmark};
    } on MissingPluginException {
      return {'path': path};
    }
  }

  /// The folder's path, with access opened again; null when it cannot be opened.
  Future<String?> open(Map<String, Object?> saved) async {
    final path = saved['path'] as String?;
    final bookmark = saved['bookmark'] as String?;
    if (!PlatformInfo.isMacOS || bookmark == null) return path;
    try {
      final r = await channel.invokeMapMethod<String, Object?>('open', {'bookmark': bookmark});
      return r?['path'] as String? ?? path;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return path;
    }
  }

  Future<void> forget(String path) async {
    if (!PlatformInfo.isMacOS) return;
    try {
      await channel.invokeMethod<void>('forget', {'path': path});
    } catch (_) {}
  }
}

final cardFolderAccessProvider = Provider<CardFolderAccess>((ref) => const CardFolderAccess());

/// A photo is left alone until it has not changed for this long, so a file
/// still being copied or synced in is not read half-written.
const settleTime = Duration(seconds: 3);

/// The key a photo is remembered by: its name, size and time, cheap to compute
/// for a folder of thousands without reading them.
String photoKey(File f, FileStat s) => '${p.basename(f.path)}|${s.size}|${s.modified.millisecondsSinceEpoch}';

class CardFolderController extends Notifier<CardFolderState> {
  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _again;
  Set<String> _seen = {};
  bool _checking = false, _checkAgain = false;
  int _run = 0;

  /// Tests set this shorter.
  static Duration debounce = const Duration(seconds: 2);

  @override
  CardFolderState build() {
    ref.onDispose(_stop);
    return const CardFolderState();
  }

  void _stop() {
    _watch?.cancel();
    _watch = null;
    _again?.cancel();
    _again = null;
  }

  /// Opens the remembered folder (if any), reads what is new and starts watching.
  /// The desktop app calls this once at launch.
  Future<void> start() async {
    final raw = await ref.read(settingsRepoProvider).cardFolder();
    if (raw == null) return;
    Map<String, Object?> saved;
    try {
      saved = (jsonDecode(raw) as Map).cast<String, Object?>();
    } catch (_) {
      return;
    }
    final path = await ref.read(cardFolderAccessProvider).open(saved);
    if (path == null) {
      state = state.copyWith(path: saved['path'] as String?, phase: CardFolderPhase.missing);
      return;
    }
    await _use(path);
  }

  /// The user chose [path] (they picked it, so access is granted right now).
  Future<void> choose(String path) async {
    final old = state.path;
    if (old != null && old != path) await ref.read(cardFolderAccessProvider).forget(old);
    final saved = await ref.read(cardFolderAccessProvider).remember(path);
    final settings = ref.read(settingsRepoProvider);
    await settings.setCardFolder(jsonEncode(saved));
    if (old != path) await settings.clearCardFolderSeen();
    state = CardFolderState(path: path);
    await _use(path);
  }

  /// Stops reading the folder. The cards already read stay.
  Future<void> forget() async {
    _stop();
    _run++;
    final old = state.path;
    if (old != null) await ref.read(cardFolderAccessProvider).forget(old);
    final settings = ref.read(settingsRepoProvider);
    await settings.setCardFolder(null);
    await settings.clearCardFolderSeen();
    state = const CardFolderState();
  }

  Future<void> _use(String path) async {
    _stop();
    _seen = {};
    final raw = await ref.read(settingsRepoProvider).cardFolderSeen();
    if (raw != null) {
      try {
        _seen = {for (final k in jsonDecode(raw) as List) '$k'};
      } catch (_) {}
    }
    if (!Directory(path).existsSync()) {
      state = state.copyWith(path: path, phase: CardFolderPhase.missing);
      return;
    }
    state = state.copyWith(path: path, phase: CardFolderPhase.ready);
    try {
      _watch = Directory(path).watch().listen((_) => _soon(), onError: (_) {});
    } catch (_) {
      // Some file systems cannot be watched: "Check now" and the next launch still read new photos.
    }
    await check();
  }

  void _soon([Duration? after]) {
    _again?.cancel();
    _again = Timer(after ?? debounce, () => unawaited(check()));
  }

  /// Reads the photos in the folder that have not been read yet.
  Future<void> check() async {
    final path = state.path;
    if (path == null) return;
    if (_checking) {
      _checkAgain = true;
      return;
    }
    _checking = true;
    final run = _run;
    try {
      final dir = Directory(path);
      if (!dir.existsSync()) {
        state = state.copyWith(phase: CardFolderPhase.missing);
        return;
      }
      final now = DateTime.now();
      final fresh = <(File, String)>[];
      var settling = false;
      final entries = dir.listSync(followLinks: false).whereType<File>().toList()
        ..sort((a, b) => p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase()));
      for (final f in entries) {
        if (classifyDrop(f.path) != DropKind.image) continue;
        final s = f.statSync();
        final key = photoKey(f, s);
        if (_seen.contains(key)) continue;
        if (now.difference(s.modified) < settleTime) {
          settling = true;
          continue;
        }
        fresh.add((f, key));
      }
      if (settling) _soon(settleTime + const Duration(milliseconds: 500));
      if (fresh.isEmpty) {
        state = state.copyWith(phase: CardFolderPhase.ready, lastChecked: now);
        return;
      }
      state = state.copyWith(
        phase: CardFolderPhase.reading,
        found: fresh.length,
        read: 0,
        added: 0,
        saved: 0,
        already: 0,
        failed: 0,
        lastChecked: now,
      );
      final worker = ref.read(scanWorkerProvider.notifier);
      final allDone = Completer<void>();
      var outstanding = fresh.length;
      void finished(ScanOutcome o) {
        if (run != _run) return;
        state = state.copyWith(
          read: state.read + 1,
          added: state.added + o.added,
          saved: state.saved + o.saved,
          already: state.already + o.already,
          failed: state.failed + (o.failed ? 1 : 0),
        );
        if (--outstanding == 0 && !allDone.isCompleted) allDone.complete();
      }

      for (final (file, key) in fresh) {
        if (run != _run) return;
        await worker.waitForRoom();
        try {
          final bytes = await file.readAsBytes();
          // pile: a photo of several cards becomes one entry per card.
          await worker.add(ScanJob(Uint8List.fromList(bytes), pile: true, fromFile: true, onDone: finished));
        } on FileSystemException {
          finished(const ScanOutcome(failed: true));
        }
        // Remembered as soon as it is queued: the queue's pending copy survives a crash.
        _seen.add(key);
        await ref.read(settingsRepoProvider).setCardFolderSeen(jsonEncode(_seen.toList()));
      }
      await allDone.future;
      if (run == _run) state = state.copyWith(phase: CardFolderPhase.ready);
    } finally {
      _checking = false;
      if (_checkAgain && run == _run) {
        _checkAgain = false;
        unawaited(check());
      }
    }
  }
}

final cardFolderProvider = NotifierProvider<CardFolderController, CardFolderState>(CardFolderController.new);
