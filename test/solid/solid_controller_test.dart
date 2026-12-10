import 'dart:io';

import 'package:card_organizer/app/providers.dart';
import 'package:card_organizer/core/contacts/contact_models.dart';
import 'package:card_organizer/core/db/database.dart';
import 'package:card_organizer/core/images/image_store.dart';
import 'package:card_organizer/core/platform/platform_info.dart';
import 'package:card_organizer/core/solid/address_book.dart';
import 'package:card_organizer/core/solid/contact_docs.dart';
import 'package:card_organizer/core/solid/pod_client.dart';
import 'package:card_organizer/core/solid/rdf.dart';
import 'package:card_organizer/features/solid/solid_pod.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'solid_test_server.dart';

/// The pod connection as the desktop app runs it: Settings' connect, the address
/// book choice, syncing, the files kept between launches, and disconnecting.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final server = SolidTestServer.fromEnvironment();
  if (server == null) {
    test('the pod connection in the app', () {}, skip: SolidTestServer.skipReason);
    return;
  }

  late Directory tmp;
  late AppDatabase db;
  final http0 = http.Client();
  tearDownAll(http0.close);

  ProviderContainer app() => ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      imageStoreProvider.overrideWith((ref) async => ImageStore(Directory(p.join(tmp.path, 'cards')))),
      solidFilesProvider.overrideWith((ref) async => SolidFiles(Directory(p.join(tmp.path, 'solid')))),
      solidHttpProvider.overrideWithValue(http0),
      solidBrowserProvider.overrideWithValue(server.browser),
    ],
  );

  setUp(() async {
    PlatformInfo.override = AppPlatform.linux;
    tmp = await Directory.systemTemp.createTemp('ck_solid_app');
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    PlatformInfo.override = null;
    await db.close();
    await tmp.delete(recursive: true);
  });

  test('connect, make a private address book, sync, carry on after a restart, disconnect', () async {
    var c = app();
    c.listen(solidProvider, (_, _) {});
    final id = await c
        .read(contactsRepoProvider)
        .save(ContactDraft(first: 'Priya', last: 'Shah', emails: ['priya@saguarohealth.org']));

    final ctl = c.read(solidProvider.notifier);
    await ctl.connect(server.issuer);
    expect(c.read(solidProvider).phase, SolidPhase.choosing, reason: '${c.read(solidProvider).problem}');
    expect(c.read(solidProvider).webId, server.webId);

    await ctl.createBook();
    var s = c.read(solidProvider);
    expect(s.problem, isNull);
    expect(s.phase, SolidPhase.ready);
    expect(s.last, isNotNull, reason: 'it synced straight away');
    expect(s.last!.toPod, greaterThanOrEqualTo(1));
    final book = s.book!;

    // Priya is in the pod.
    final files = SolidFiles(Directory(p.join(tmp.path, 'solid')));
    final session = (await files.session())!;
    final pod = PodClient(session, http0);
    final doc = '${book.folder}Person/$id/index.ttl';
    expect((await pod.getRdf(doc))!.graph.text(Iri('$doc#this'), '${vcardNs}fn'), 'Priya Shah');
    if (Platform.isLinux) {
      final mode = (await Process.run('stat', ['-c', '%a', p.join(tmp.path, 'solid', 'session.json')])).stdout;
      expect('$mode'.trim(), '600', reason: 'the login is readable by this user only');
    }

    // Restart: the app picks the pod up again and syncs by itself.
    c.dispose();
    c = app();
    c.listen(solidProvider, (_, _) {});
    await c.read(solidProvider.notifier).start();
    for (var i = 0; i < 100 && c.read(solidProvider).last == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    s = c.read(solidProvider);
    expect(s.phase, SolidPhase.ready);
    expect(s.book!.url, book.url);
    expect(s.problem, isNull);

    // Disconnect: the login is forgotten here; the contacts stay on both sides.
    await c.read(solidProvider.notifier).disconnect();
    expect(c.read(solidProvider).phase, SolidPhase.off);
    expect(await files.session(), isNull);
    expect(await pod.getRdf(doc), isNotNull);
    expect(
      (await db.customSelect('SELECT COUNT(*) AS n FROM people WHERE deleted_at IS NULL').getSingle()).read<int>('n'),
      1,
    );
    c.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('use another address book: a private one by its address, and never a public one', () async {
    final c = app();
    addTearDown(c.dispose);
    c.listen(solidProvider, (_, _) {});
    final ctl = c.read(solidProvider.notifier);
    await ctl.connect(server.issuer);
    expect(c.read(solidProvider).phase, SolidPhase.choosing, reason: '${c.read(solidProvider).problem}');

    final session = (await SolidFiles(Directory(p.join(tmp.path, 'solid'))).session())!;
    final pod = PodClient(session, http0);
    final books = AddressBooks(pod, http0);
    final root = await books.storage();

    // A book in a folder nobody lists, shared with everyone.
    final open = '${root}shared-${DateTime.now().microsecondsSinceEpoch}/';
    addTearDown(() async {
      for (final doc in ['${open}index.ttl', '$open.acl', open]) {
        try {
          await pod.delete(doc);
        } on PodException {
          // Already gone.
        }
      }
    });
    final put = await pod.putTurtle(
      '${open}index.ttl',
      '@prefix vcard: <$vcardNs>.\n<#this> a vcard:AddressBook; <${dcNs}title> "Open book".\n',
    );
    expect(put.status, lessThan(300));
    final acl = await pod.putTurtle('$open.acl', '''
@prefix acl: <http://www.w3.org/ns/auth/acl#>.
<#owner> a acl:Authorization; acl:agent <${server.webId}>; acl:accessTo <./>; acl:default <./>;
  acl:mode acl:Read, acl:Write, acl:Control.
<#everyone> a acl:Authorization; acl:agentClass <http://xmlns.com/foaf/0.1/Agent>; acl:accessTo <./>;
  acl:default <./>; acl:mode acl:Read.
''');
    expect(acl.status, lessThan(300));
    await ctl.openBook(open);
    expect(c.read(solidProvider).phase, SolidPhase.choosing, reason: 'a book anyone can read is refused');
    expect(c.read(solidProvider).problem, contains('can be read by anyone'));

    // A private one, typed as its folder without the slash.
    final private = await books.create(title: 'Elsewhere');
    await ctl.openBook(private.folder.substring(0, private.folder.length - 1));
    final s = c.read(solidProvider);
    expect(s.problem, isNull);
    expect(s.phase, SolidPhase.ready);
    expect(s.book!.url, private.url);
    expect(s.book!.title, 'Elsewhere');
    expect(s.last, isNotNull, reason: 'it synced straight away');

    await ctl.disconnect();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a WebID that is not there says so, and nothing is kept', () async {
    final c = app();
    c.listen(solidProvider, (_, _) {});
    await c.read(solidProvider.notifier).connect('http://localhost:1/nobody');
    expect(c.read(solidProvider).phase, SolidPhase.off);
    expect(c.read(solidProvider).problem, isNotNull);
    expect(await SolidFiles(Directory(p.join(tmp.path, 'solid'))).session(), isNull);
    c.dispose();
  });
}
