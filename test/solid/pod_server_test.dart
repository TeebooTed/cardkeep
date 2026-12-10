import 'package:card_organizer/core/contacts/contact_models.dart';
import 'package:card_organizer/core/solid/address_book.dart';
import 'package:card_organizer/core/solid/contact_docs.dart';
import 'package:card_organizer/core/solid/pod_client.dart';
import 'package:card_organizer/core/solid/pod_sync.dart';
import 'package:card_organizer/core/solid/rdf.dart';
import 'package:card_organizer/core/solid/solid_auth.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../sync/sync_helpers.dart';
import 'solid_test_server.dart';

/// The whole thing against a real Solid server (Community Solid Server in CI):
/// sign in, make a private address book, two computers syncing through it, and
/// an edit made in the pod by another app.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final server = SolidTestServer.fromEnvironment();
  if (server == null) {
    test('pod sync against a Solid server', () {}, skip: SolidTestServer.skipReason);
    return;
  }

  test('two computers share contacts through a private address book in a real pod', () async {
    final client = http.Client();
    addTearDown(client.close);
    final session = await SolidLogin(client: client, openBrowser: server.browser).login(server.webId);
    final pod = PodClient(session, client);
    final books = AddressBooks(pod, client);

    expect(await books.storage(), server.podRoot);
    final book = await books.create(title: 'CardKeep test ${DateTime.now().microsecondsSinceEpoch}');
    expect(book.url, startsWith(server.podRoot));
    expect(await books.isPublic(book.url), isFalse, reason: 'contacts must never be readable without signing in');
    expect((await books.find()).map((b) => b.url), contains(book.url));

    final world = World();
    final a = Node('A', world), b = Node('B', world);
    await a.init();
    await b.init();
    addTearDown(() async {
      await a.close();
      await b.close();
    });
    PodSync syncer(Node n, PodState s) => PodSync(
      db: n.db,
      engine: n.engine,
      pod: pod,
      state: s,
      saveState: (_) async {},
      clock: () => DateTime.fromMillisecondsSinceEpoch(n.t * 1000),
    );
    final sa = PodState(book.url), sb = PodState(book.url);

    final id = await a.contacts.save(
      ContactDraft(
        first: 'Dana',
        last: 'Reyes',
        title: 'Director of Partnerships',
        company: 'Harbor & Pine Logistics',
        emails: ['dana.reyes@harborpine.com'],
        phones: [const LabeledValue('Mobile', '(602) 555-0142')],
      ),
    );
    await a.tags.setTags(id, {await a.tags.create('Expo 2026')});
    await syncer(a, sa).sync();

    // Every document CardKeep wrote is private too.
    final doc = '${book.folder}Person/$id/index.ttl';
    expect(await books.isPublic(doc), isFalse);

    await syncer(b, sb).sync();
    final row = await b.row('people', id);
    expect(row!['display_name'], 'Dana Reyes');

    // Another app edits the contact in the pod (as SolidOS would).
    final got = (await pod.getRdf(doc))!;
    final me = Iri('$doc#this');
    got.graph.triples.removeWhere((t) => t.s == me && t.p.value == '${vcardNs}role');
    got.graph.add(me, '${vcardNs}role', const Literal('VP Partnerships'));
    await pod.putTurtle(doc, writeTurtle(got.graph, base: doc), ifMatch: got.etag);

    world.advance(120);
    await syncer(a, sa).sync();
    await syncer(b, sb).sync();
    for (final n in [a, b]) {
      final title =
          (await n.db
                  .customSelect("SELECT title FROM roles WHERE person_id = '$id' AND status = 'current'")
                  .getSingle())
              .read<String>('title');
      expect(title, 'VP Partnerships', reason: n.name);
    }
    final groups = (await pod.getRdf('${book.folder}groups.ttl'))!.graph;
    expect(groups.objects(Iri(book.url), '${vcardNs}includesGroup'), hasLength(1));

    // Tidy up the test pod.
    for (final url in [...sa.personDocs.values, ...sa.groupDocs.values]) {
      await pod.delete(url);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
