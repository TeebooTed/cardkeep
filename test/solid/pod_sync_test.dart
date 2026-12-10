import 'package:card_organizer/core/contacts/contact_models.dart';
import 'package:card_organizer/core/solid/contact_docs.dart';
import 'package:card_organizer/core/solid/pod_sync.dart';
import 'package:card_organizer/core/solid/rdf.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';

import '../sync/sync_helpers.dart';
import 'fake_pod.dart';

/// Two computers sharing one pod, and other apps (SolidOS) editing it.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late World world;
  late FakePod pod;
  late Node a, b;
  late PodState stateA, stateB;

  PodSync syncer(Node n, PodState s) => PodSync(
    db: n.db,
    engine: n.engine,
    pod: pod.podClient(),
    state: s,
    saveState: (_) async {},
    clock: () => DateTime.fromMillisecondsSinceEpoch(n.t * 1000),
  );
  Future<PodSyncResult> syncA() => syncer(a, stateA).sync();
  Future<PodSyncResult> syncB() => syncer(b, stateB).sync();

  Future<List<String>> names(Node n) async => [
    for (final r
        in await n.db.customSelect('SELECT display_name FROM people WHERE deleted_at IS NULL ORDER BY 1').get())
      r.read<String>('display_name'),
  ];
  Future<String> personId(Node n, String name) async =>
      (await n.db
              .customSelect("SELECT uuid FROM people WHERE display_name = '$name' AND deleted_at IS NULL")
              .getSingle())
          .read<String>('uuid');
  Future<List<String>> points(Node n, String id, {String status = 'active'}) async => [
    for (final r
        in await n.db
            .customSelect(
              "SELECT kind, value FROM contact_points WHERE person_id = '$id' AND deleted_at IS NULL AND status = '$status' ORDER BY kind, value",
            )
            .get())
      '${r.read<String>('kind')}:${r.read<String>('value')}',
  ];
  Future<String> title(Node n, String id) async =>
      (await n.db
              .customSelect(
                "SELECT r.title || ' @ ' || COALESCE(c.name, '') AS t FROM roles r LEFT JOIN companies c ON c.uuid = r.company_id "
                "WHERE r.person_id = '$id' AND r.status = 'current' AND r.deleted_at IS NULL",
              )
              .getSingle())
          .read<String>('t');
  Future<List<String>> tagsOf(Node n, String id) async => [
    for (final r
        in await n.db
            .customSelect(
              "SELECT t.name FROM person_tags pt JOIN tags t ON t.uuid = pt.tag_id WHERE pt.person_id = '$id' AND pt.deleted_at IS NULL AND t.deleted_at IS NULL ORDER BY 1",
            )
            .get())
      r.read<String>('name'),
  ];

  setUp(() async {
    world = World();
    pod = FakePod(world)..seedBook();
    a = Node('A', world);
    b = Node('B', world);
    await a.init();
    await b.init();
    stateA = PodState(FakePod.book);
    stateB = PodState(FakePod.book);
  });

  tearDown(() async {
    await a.close();
    await b.close();
  });

  Future<String> dana(Node n) async {
    final id = await n.contacts.save(
      ContactDraft(
        first: 'Dana',
        last: 'Reyes',
        title: 'Director of Partnerships',
        company: 'Harbor & Pine Logistics',
        emails: ['dana.reyes@harborpine.com'],
        phones: [const LabeledValue('Mobile', '(602) 555-0142')],
        website: 'www.harborpine.com',
        address: '1201 W Washington St, Phoenix, AZ 85007',
        notes: 'Met at the logistics expo',
      ),
    );
    await n.tags.setTags(id, {await n.tags.create('Expo 2026')});
    return id;
  }

  test('one computer writes a SolidOS address book; another reads the same contacts back', () async {
    final id = await dana(a);
    await a.contacts.save(
      ContactDraft(first: 'Marcus', last: 'Chen', company: 'Brightline Analytics', emails: ['marcus@brightline.io']),
    );
    world.advance(60);
    final r = await syncA();
    expect(r.toPod, greaterThanOrEqualTo(3), reason: 'two people and a group');

    // What SolidOS reads.
    final doc = '${FakePod.folder}Person/$id/index.ttl';
    final g = pod.graph(doc);
    final me = Iri('$doc#this');
    expect(g.isA(me, '${vcardNs}Individual'), isTrue);
    expect(g.text(me, '${vcardNs}fn'), 'Dana Reyes');
    expect(g.text(me, '${vcardNs}role'), 'Director of Partnerships');
    expect(g.text(me, '${vcardNs}organization-name'), 'Harbor & Pine Logistics');
    expect(g.text(g.object(me, '${vcardNs}hasEmail')!, '${vcardNs}value'), 'mailto:dana.reyes@harborpine.com');
    final tel = g.object(me, '${vcardNs}hasTelephone')!;
    expect(g.isA(tel, '${vcardNs}Cell'), isTrue);
    expect(g.text(tel, '${vcardNs}value'), 'tel:+16025550142');
    expect(g.text(me, '${vcardNs}note'), 'Met at the logistics expo');
    final people = pod.graph('${FakePod.folder}people.ttl');
    expect(people.text(me, '${vcardNs}fn'), 'Dana Reyes');
    expect(people.object(me, '${vcardNs}inAddressBook'), const Iri(FakePod.book));
    final groups = pod.graph('${FakePod.folder}groups.ttl');
    final group = groups.object(const Iri(FakePod.book), '${vcardNs}includesGroup')!;
    expect(groups.text(group, '${vcardNs}fn'), 'Expo 2026');
    expect(pod.graph((group as Iri).value.split('#').first).objects(group, '${vcardNs}hasMember'), [me]);
    expect(pod.docs.keys.where((u) => u.contains('/cardkeep/')), isNotEmpty);

    world.advance(60);
    await syncB();
    expect(await names(b), ['Dana Reyes', 'Marcus Chen']);
    final bid = await personId(b, 'Dana Reyes');
    expect(bid, id, reason: 'the same row, not a copy');
    expect(await points(b, bid), [
      'address:1201 W Washington St, Phoenix, AZ 85007',
      'email:dana.reyes@harborpine.com',
      'mobile:+16025550142',
      'web:www.harborpine.com',
    ]);
    expect(await title(b, bid), 'Director of Partnerships @ Harbor & Pine Logistics');
    expect(await tagsOf(b, bid), ['Expo 2026']);

    // A second sync with nothing new writes nothing.
    world.advance(60);
    final again = await syncB();
    expect(again.toPod, 0);
    expect(again.fromPod, 0);
  });

  test('edits on either computer reach the other; different fields both stay', () async {
    final id = await dana(a);
    await syncA();
    world.advance(60);
    await syncB();

    world.advance(300);
    await a.set('people', id, {'notes': 'Call about the Q3 contract'});
    await b.set('people', id, {'lead_rating': 'hot'});
    await syncA();
    world.advance(60);
    await syncB();
    world.advance(60);
    await syncA();
    for (final n in [a, b]) {
      final row = await n.row('people', id);
      expect(row!['notes'], 'Call about the Q3 contract', reason: n.name);
      expect(row['lead_rating'], 'hot', reason: n.name);
    }
  });

  test('an edit made in SolidOS comes in on both computers, and what SolidOS added is kept', () async {
    final id = await dana(a);
    await syncA();
    world.advance(60);
    await syncB();

    // In SolidOS: fix the name, change the email, add a work phone, change the job title, add a nickname.
    world.advance(600);
    final doc = '${FakePod.folder}Person/$id/index.ttl';
    final me = Iri('$doc#this');
    pod.edit(doc, (g) {
      g.triples.removeWhere((t) => t.s == me && ['${vcardNs}fn', '${vcardNs}role'].contains(t.p.value));
      g.add(me, '${vcardNs}fn', const Literal('Dana M. Reyes'));
      g.add(me, '${vcardNs}role', const Literal('VP Partnerships'));
      final email = g.object(me, '${vcardNs}hasEmail')!;
      g.triples.removeWhere((t) => t.s == email && t.p.value == '${vcardNs}value');
      g.add(email, '${vcardNs}value', const Iri('mailto:dana@harborpine.com'));
      g.add(me, '${vcardNs}hasTelephone', Iri('$doc#id1712'));
      g.add(Iri('$doc#id1712'), rdfType, const Iri('${vcardNs}Work'));
      g.add(Iri('$doc#id1712'), '${vcardNs}value', const Iri('tel:602-555-0199'));
      g.add(me, 'http://xmlns.com/foaf/0.1/nick', const Literal('DR'));
    });

    world.advance(60);
    await syncA();
    world.advance(60);
    await syncB();
    for (final n in [a, b]) {
      expect(await names(n), ['Dana M. Reyes'], reason: n.name);
      final row = await n.row('people', id);
      expect(row!['first'], 'Dana M.', reason: n.name);
      expect(row['last'], 'Reyes', reason: n.name);
      expect(await title(n, id), 'VP Partnerships @ Harbor & Pine Logistics', reason: n.name);
      final ps = await points(n, id);
      expect(
        ps,
        containsAll(['email:dana@harborpine.com', 'office:+16025550199', 'mobile:+16025550142']),
        reason: n.name,
      );
      expect(ps, isNot(contains('email:dana.reyes@harborpine.com')), reason: n.name);
    }
    // CardKeep rewrote the document with its rows again, keeping SolidOS's nickname.
    final g = pod.graph(doc);
    expect(g.text(me, 'http://xmlns.com/foaf/0.1/nick'), 'DR');
    expect(writtenView(g, doc), viewOfGraph(g, doc), reason: 'the document is consistent again');

    // Nothing more to do: no ping-pong between the computers.
    world.advance(60);
    expect((await syncA()).toPod, 0);
    expect((await syncB()).toPod, 0);
  });

  test('an email taken out in SolidOS is kept as history, not deleted', () async {
    final id = await dana(a);
    await syncA();
    world.advance(600);
    final doc = '${FakePod.folder}Person/$id/index.ttl';
    final me = Iri('$doc#this');
    pod.edit(doc, (g) {
      final email = g.object(me, '${vcardNs}hasEmail')!;
      g.triples.removeWhere((t) => t.s == email || (t.s == me && t.o == email));
    });
    world.advance(60);
    await syncA();
    expect(await points(a, id), isNot(contains('email:dana.reyes@harborpine.com')));
    expect(await points(a, id, status: 'former'), ['email:dana.reyes@harborpine.com']);
  });

  test('importing an address book SolidOS made: people, emails, phones, company, groups', () async {
    const doc = '${FakePod.folder}Person/0f1e/index.ttl';
    pod.put(doc, '''
@prefix vcard: <http://www.w3.org/2006/vcard/ns#>.
@prefix dct: <http://purl.org/dc/terms/>.
<#this> a vcard:Individual; vcard:fn "Elena Vasquez"; vcard:role "Attorney at Law";
  vcard:organization-name "Vasquez & Ortega LLP";
  vcard:hasEmail <#e1>; vcard:hasTelephone <#t1>; vcard:hasAddress <#a1>;
  vcard:note "Prefers email".
<#e1> a vcard:Work; vcard:value <mailto:Elena@VasquezOrtega.law>.
<#t1> a vcard:Cell; vcard:value <tel:+15205550123>.
<#a1> a vcard:Work; vcard:street-address "220 E Congress St"; vcard:locality "Tucson"; vcard:region "AZ"; vcard:postal-code "85701".
<> dct:created "2025-03-01T10:00:00Z".
''');
    pod.put(
      '${FakePod.folder}people.ttl',
      '<Person/0f1e/index.ttl#this> <${vcardNs}inAddressBook> <index.ttl#this>; <${vcardNs}fn> "Elena Vasquez".',
    );
    pod.put('${FakePod.folder}Group/Friends.ttl', '''
@prefix vcard: <http://www.w3.org/2006/vcard/ns#>.
<../index.ttl#this> vcard:includesGroup <#this>.
<#this> a vcard:Group; vcard:fn "Friends";
  vcard:hasMember <../Person/0f1e/index.ttl#this>, <https://bob.example/profile/card#me>.
<../Person/0f1e/index.ttl#this> vcard:fn "Elena Vasquez".
<https://bob.example/profile/card#me> vcard:fn "Bob (a WebID, not in this address book)".
''');
    pod.put(
      '${FakePod.folder}groups.ttl',
      '<index.ttl#this> <${vcardNs}includesGroup> <Group/Friends.ttl#this>. <Group/Friends.ttl#this> a <${vcardNs}Group>; <${vcardNs}fn> "Friends".',
    );

    world.advance(60);
    await syncA();
    expect(await names(a), ['Elena Vasquez']);
    final id = await personId(a, 'Elena Vasquez');
    expect(await title(a, id), 'Attorney at Law @ Vasquez & Ortega LLP');
    expect(await points(a, id), [
      'address:220 E Congress St, Tucson, AZ, 85701',
      'email:elena@vasquezortega.law',
      'mobile:+15205550123',
    ]);
    expect((await a.row('people', id))!['notes'], 'Prefers email');
    expect(await tagsOf(a, id), ['Friends']);

    // The other computer imports the same, with the same keys: no duplicates.
    world.advance(60);
    await syncB();
    expect(await names(b), ['Elena Vasquez']);
    expect(await personId(b, 'Elena Vasquez'), id);
    expect(await tagsOf(b, id), ['Friends']);
    expect(await b.count('SELECT COUNT(*) AS n FROM contact_points WHERE deleted_at IS NULL'), 3);
    // The SolidOS document keeps its place and what CardKeep does not manage.
    final g = pod.graph(doc);
    expect(g.text(const Iri(doc), '${dctNs}created'), '2025-03-01T10:00:00Z');
    expect(rowsOf(g)['people']!.single['uuid'], id);
    // A member CardKeep has no contact for stays in the group.
    const group = '${FakePod.folder}Group/Friends.ttl';
    expect(groupMembers(pod.graph(group), group), {'$doc#this', 'https://bob.example/profile/card#me'});
  });

  test('a contact deleted on one computer is deleted on the other and leaves the address book', () async {
    final id = await dana(a);
    await a.contacts.save(ContactDraft(first: 'Marcus', last: 'Chen'));
    await syncA();
    world.advance(60);
    await syncB();
    world.advance(300);
    await a.contacts.delete(id);
    await syncA();
    final doc = '${FakePod.folder}Person/$id/index.ttl';
    expect(pod.docs.containsKey(doc), isFalse);
    expect(pod.graph('${FakePod.folder}people.ttl').about(Iri('$doc#this')), isEmpty);
    world.advance(60);
    await syncB();
    expect(await names(b), ['Marcus Chen']);
  });

  test('the same field changed on both computers at about the same time is kept as a conflict', () async {
    final id = await dana(a);
    await syncA();
    world.advance(60);
    await syncB();
    world.advance(600);
    await a.set('people', id, {'notes': 'from A'});
    world.advance(5);
    await b.set('people', id, {'notes': 'from B'});
    await syncA();
    world.advance(5);
    final r = await syncB();
    expect(r.conflicts, 1);
    expect(
      (await b.row('people', id))!['notes'],
      'from B',
      reason: 'this computer keeps its value until the owner picks',
    );
    final c = (await b.engine.conflicts()).single;
    expect(c.peerId, 'solid:${FakePod.book}');
    expect(c.field, 'notes');
    expect(c.theirs, 'from A');
  });

  test('a write to a document another app changed meanwhile is never lost', () async {
    final id = await dana(a);
    await syncA();
    world.advance(600);
    // A local edit, and at the same time an edit in SolidOS.
    await a.set('people', id, {'notes': 'from CardKeep'});
    final doc = '${FakePod.folder}Person/$id/index.ttl';
    final me = Iri('$doc#this');
    pod.edit(doc, (g) => g.add(me, 'http://xmlns.com/foaf/0.1/nick', const Literal('DR')));
    world.advance(60);
    await syncA();
    final g = pod.graph(doc);
    expect(g.text(me, 'http://xmlns.com/foaf/0.1/nick'), 'DR');
    expect(g.text(me, '${vcardNs}note'), 'from CardKeep');
  });
}
