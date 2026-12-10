import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../sync/change_set.dart';
import 'rdf.dart';

/// How CardKeep's library looks in a Solid pod, as a SolidOS address book:
///
/// ```text
///   <book>/index.ttl          <#this> a vcard:AddressBook; vcard:nameEmailIndex <people.ttl>; vcard:groupIndex <groups.ttl>
///   <book>/people.ttl         <Person/<id>/index.ttl#this> vcard:inAddressBook <index.ttl#this>; vcard:fn "Name"
///   <book>/groups.ttl         <index.ttl#this> vcard:includesGroup <Group/<id>.ttl#this>. … a vcard:Group; vcard:fn
///   <book>/Person/<id>/index.ttl   one person: the vCard SolidOS shows and edits, plus CardKeep's rows
///   <book>/Group/<id>.ttl     one tag: vcard:Group, its members
///   <book>/cardkeep/*.ttl     companies, events, place categories, "not the same person" pairs
/// ```
///
/// Every CardKeep row travels as a node of its own (`<#ck-TABLE-KEY> a ck:Row`,
/// one `ck:COLUMN` per column, rdf:nil for null), so another CardKeep gets the
/// exact row back. The vCard part is generated from those rows; when another
/// app has edited it, [vcardEdits] turns the edit into row changes.
const vcardNs = 'http://www.w3.org/2006/vcard/ns#';
const ckNs = 'https://teebooted.github.io/cardkeep/ns#';
const dctNs = 'http://purl.org/dc/terms/';
const dcNs = 'http://purl.org/dc/elements/1.1/';
const aclNs = 'http://www.w3.org/ns/auth/acl#';
const solidTermsNs = 'http://www.w3.org/ns/solid/terms#';

const podPrefixes = {'vcard': vcardNs, 'ck': ckNs, 'dct': dctNs, 'dc': dcNs, 'acl': aclNs};

/// Tables kept in each person's document.
const personTables = ['people', 'roles', 'contact_points', 'successions', 'change_suggestions', 'person_tags'];

/// Tables kept in the shared documents under `cardkeep/` in the address book, and their file.
const sharedDocs = {
  'companies': 'cardkeep/companies.ttl',
  'events': 'cardkeep/events.ttl',
  'place_categories': 'cardkeep/place-categories.ttl',
  'not_duplicates': 'cardkeep/not-duplicates.ttl',
};

/// Columns that never go to the pod: card images stay on the device.
const localColumns = {'logo_sha256'};

/// Which column of a person-document table names its person.
const personColumn = {
  'people': 'uuid',
  'roles': 'person_id',
  'contact_points': 'person_id',
  'successions': 'predecessor_person_id',
  'change_suggestions': 'person_id',
  'person_tags': 'person_id',
};

const _uuid = Uuid();

/// A key made from [parts], the same on every computer: rows CardKeep makes from
/// another app's edit get the same key wherever they are made.
String stableKey(List<String> parts) => _uuid.v5(Namespace.url.value, 'cardkeep:${parts.join('|')}');

// ------------------------------------------------------------------ CardKeep rows

String rowNode(String doc, String table, String key) => '$doc#ck-$table-$key';

/// Adds [row] as a ck:Row node.
void addRow(Graph g, String doc, String table, String keyColumn, SyncRow row) {
  final s = Iri(rowNode(doc, table, row[keyColumn]! as String));
  g.add(s, rdfType, const Iri('${ckNs}Row'));
  g.add(s, '${ckNs}table', Literal(table));
  for (final e in row.entries) {
    if (localColumns.contains(e.key)) continue;
    final v = e.value;
    g.add(s, '$ckNs${e.key}', switch (v) {
      null => const Iri(rdfNil),
      final int i => Literal.int(i),
      final bool b => Literal.int(b ? 1 : 0),
      _ => Literal('$v'),
    });
  }
}

/// The ck:Row nodes in [g], by table.
Map<String, List<SyncRow>> rowsOf(Graph g) {
  final out = <String, List<SyncRow>>{};
  for (final s in g.subjects(rdfType, const Iri('${ckNs}Row')).toSet()) {
    final table = g.text(s, '${ckNs}table');
    if (table == null) continue;
    final row = <String, Object?>{};
    for (final t in g.about(s)) {
      if (!t.p.value.startsWith(ckNs)) continue;
      final col = t.p.value.substring(ckNs.length);
      if (col == 'table') continue;
      row[col] = switch (t.o) {
        Iri(value: rdfNil) => null,
        final Literal l when l.datatype == xsdInteger => l.asInt,
        final Literal l => l.lexical,
        final Iri i => i.value,
        BlankNode _ => null,
      };
    }
    (out[table] ??= []).add(row);
  }
  return out;
}

/// [g] without CardKeep's rows and without the vCard parts CardKeep writes, so
/// what other apps wrote can be kept when the document is written again.
Graph foreignPart(Graph g, String doc, {Set<String> managedSubjectPredicates = const {}}) {
  final me = Iri('$doc#this');
  final drop = <Term>{...g.subjects(rdfType, const Iri('${ckNs}Row'))};
  for (final p in _linkPredicates) {
    for (final o in g.objects(me, p)) {
      if (o is! Literal && o != me) drop.add(o);
    }
  }
  drop.remove(me);
  return Graph([
    for (final t in g.triples)
      if (!drop.contains(t.s) &&
          !(t.s == me && (managedSubjectPredicates.contains(t.p.value) || _managed.contains(t.p.value))))
        t,
  ]);
}

const _linkPredicates = ['${vcardNs}hasEmail', '${vcardNs}hasTelephone', '${vcardNs}hasAddress'];
const _managed = {
  '${vcardNs}fn',
  '${vcardNs}given-name',
  '${vcardNs}family-name',
  '${vcardNs}additional-name',
  '${vcardNs}role',
  '${vcardNs}organization-name',
  '${vcardNs}note',
  '${vcardNs}url',
  '${vcardNs}hasEmail',
  '${vcardNs}hasTelephone',
  '${vcardNs}hasAddress',
  '${ckNs}person',
  '${ckNs}view',
  '${ckNs}members',
};

// ------------------------------------------------------------- the vCard view

/// One email, phone or address as the vCard view has it.
class VPoint {
  /// email | mobile | office | fax | address | web
  final String kind;
  final String value;
  final String extension;
  const VPoint(this.kind, this.value, [this.extension = '']);
  @override
  bool operator ==(Object other) =>
      other is VPoint && other.kind == kind && other.value == value && other.extension == extension;
  @override
  int get hashCode => Object.hash(kind, value, extension);
  @override
  String toString() => '$kind:$value${extension.isEmpty ? '' : ' x$extension'}';
}

/// What a person looks like in vCard terms: what SolidOS shows and edits.
class VCardView {
  final bool place;
  final String fn, given, family, additional, role, org, note;

  /// Points by their node's fragment (`cp-<contact point key>` when CardKeep
  /// wrote it; whatever another app chose otherwise). Web addresses by `url:<value>`.
  final Map<String, VPoint> points;

  const VCardView({
    this.place = false,
    this.fn = '',
    this.given = '',
    this.family = '',
    this.additional = '',
    this.role = '',
    this.org = '',
    this.note = '',
    this.points = const {},
  });

  @override
  bool operator ==(Object other) =>
      other is VCardView &&
      other.place == place &&
      other.fn == fn &&
      other.given == given &&
      other.family == family &&
      other.additional == additional &&
      other.role == role &&
      other.org == org &&
      other.note == note &&
      _mapEq(other.points, points);
  @override
  int get hashCode => Object.hash(place, fn, role, org, note, points.length);

  static bool _mapEq(Map<String, VPoint> a, Map<String, VPoint> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

/// The vCard view CardKeep writes for a person, from its rows.
VCardView viewOfRows({
  required SyncRow person,
  required List<SyncRow> roles,
  required List<SyncRow> points,
  required Map<String, String> companyNames,
}) {
  final role = currentRole(roles);
  final place = person['kind'] == 'place';
  return VCardView(
    place: place,
    fn: '${person['display_name'] ?? ''}',
    given: place ? '' : '${person['first'] ?? ''}',
    family: place ? '' : '${person['last'] ?? ''}',
    additional: place ? '' : '${person['middle'] ?? ''}',
    role: place ? '' : '${role?['title'] ?? ''}',
    org: role == null ? '' : companyNames[role['company_id']] ?? '',
    note: '${person['notes'] ?? ''}',
    points: {
      for (final p in points)
        if (p['deleted_at'] == null && p['status'] == 'active')
          p['kind'] == 'web' ? 'url:${p['value']}' : 'cp-${p['uuid']}': VPoint(
            '${p['kind']}',
            '${p['value']}',
            '${p['extension'] ?? ''}',
          ),
    },
  );
}

SyncRow? currentRole(List<SyncRow> roles) {
  final live = roles.where((r) => r['deleted_at'] == null && r['status'] == 'current').toList()
    ..sort((a, b) => ((b['updated_at'] as int?) ?? 0).compareTo((a['updated_at'] as int?) ?? 0));
  return live.firstOrNull;
}

/// The vCard view as it stands in [g] (whoever wrote it).
VCardView viewOfGraph(Graph g, String doc) {
  final me = Iri('$doc#this');
  String lit(String p) => g.objects(me, '$vcardNs$p').whereType<Literal>().map((l) => l.lexical).firstOrNull ?? '';
  String frag(Term t) => switch (t) {
    final Iri i when i.value.startsWith('$doc#') => i.value.substring(doc.length + 1),
    final Iri i => i.value,
    final BlankNode b => '_:${b.id}',
    final Literal l => l.lexical,
  };
  final points = <String, VPoint>{};
  for (final node in g.objects(me, '${vcardNs}hasEmail')) {
    final v = _strip(
      g.text(node, '${vcardNs}value') ?? (node is Iri && node.value.startsWith('mailto:') ? node.value : ''),
      'mailto:',
    );
    if (v.isNotEmpty) points[frag(node)] = VPoint('email', v.toLowerCase());
  }
  for (final node in g.objects(me, '${vcardNs}hasTelephone')) {
    final raw = g.text(node, '${vcardNs}value') ?? (node is Iri && node.value.startsWith('tel:') ? node.value : '');
    final (value, ext) = _telParts(raw);
    if (value.isEmpty) continue;
    final types = g.objects(node, rdfType).whereType<Iri>().map((i) => i.value).toSet();
    final kind = types.contains('${vcardNs}Fax')
        ? 'fax'
        : types.contains('${vcardNs}Cell')
        ? 'mobile'
        : 'office';
    points[frag(node)] = VPoint(kind, value, ext);
  }
  for (final node in g.objects(me, '${vcardNs}hasAddress')) {
    final parts = [
      for (final p in ['street-address', 'locality', 'region', 'postal-code', 'country-name'])
        if ((g.text(node, '$vcardNs$p') ?? '').trim().isNotEmpty) g.text(node, '$vcardNs$p')!.trim(),
    ];
    if (parts.isNotEmpty) points[frag(node)] = VPoint('address', _joinAddress(parts));
  }
  for (final u in g.objects(me, '${vcardNs}url')) {
    final v = switch (u) {
      final Iri i => g.text(i, '${vcardNs}value') ?? i.value,
      final Literal l => l.lexical,
      final BlankNode b => g.text(b, '${vcardNs}value') ?? '',
    };
    if (v.isNotEmpty) points['url:$v'] = VPoint('web', v);
  }
  return VCardView(
    place: g.isA(me, '${vcardNs}Organization'),
    fn: lit('fn'),
    given: lit('given-name'),
    family: lit('family-name'),
    additional: lit('additional-name'),
    role: lit('role'),
    org: lit('organization-name'),
    note: lit('note'),
    points: points,
  );
}

/// "1201 W Washington St, Phoenix, AZ 85007" from its parts; a single
/// street-address (how CardKeep writes it) stays as it is.
String _joinAddress(List<String> parts) => parts.join(', ');

String _strip(String v, String scheme) => v.startsWith(scheme) ? Uri.decodeComponent(v.substring(scheme.length)) : v;

(String, String) _telParts(String raw) {
  var v = _strip(raw, 'tel:');
  var ext = '';
  final m = RegExp(r';ext=([^;]*)').firstMatch(v);
  if (m != null) ext = m[1]!;
  v = v.split(';').first;
  return (v, ext);
}

String _telIri(String value, String ext) {
  final v = value.replaceAll(RegExp(r'[\s()]'), '');
  return 'tel:${Uri.encodeComponent(v).replaceAll('%2B', '+')}${ext.isEmpty ? '' : ';ext=${Uri.encodeComponent(ext)}'}';
}

/// Adds the vCard triples for [view] about `<doc#this>`.
void addView(Graph g, String doc, VCardView view) {
  final me = Iri('$doc#this');
  g.add(me, rdfType, Iri(view.place ? '${vcardNs}Organization' : '${vcardNs}Individual'));
  void lit(String p, String v) {
    if (v.isNotEmpty) g.add(me, '$vcardNs$p', Literal(v));
  }

  lit('fn', view.fn);
  lit('given-name', view.given);
  lit('family-name', view.family);
  lit('additional-name', view.additional);
  lit('role', view.role);
  lit('organization-name', view.org);
  lit('note', view.note);
  for (final e in view.points.entries) {
    final p = e.value;
    if (p.kind == 'web') {
      final iri = Uri.tryParse(p.value);
      if (iri != null && iri.hasScheme) {
        g.add(me, '${vcardNs}url', Iri(p.value));
      } else {
        g.add(me, '${vcardNs}url', Literal(p.value));
      }
      continue;
    }
    final node = Iri(e.key.contains(':') ? e.key : '$doc#${e.key}');
    switch (p.kind) {
      case 'email':
        g.add(me, '${vcardNs}hasEmail', node);
        g.add(node, rdfType, const Iri('${vcardNs}Work'));
        g.add(node, '${vcardNs}value', Iri('mailto:${p.value}'));
      case 'address':
        g.add(me, '${vcardNs}hasAddress', node);
        g.add(node, rdfType, const Iri('${vcardNs}Work'));
        g.add(node, '${vcardNs}street-address', Literal(p.value));
      default:
        g.add(me, '${vcardNs}hasTelephone', node);
        g.add(
          node,
          rdfType,
          Iri(switch (p.kind) {
            'mobile' => '${vcardNs}Cell',
            'fax' => '${vcardNs}Fax',
            _ => '${vcardNs}Work',
          }),
        );
        g.add(node, '${vcardNs}value', Iri(_telIri(p.value, p.extension)));
    }
  }
}

// --------------------------------------------------------- whole documents

/// A person's document: what other apps wrote ([previous] minus CardKeep's
/// parts), the vCard view and CardKeep's rows.
Graph personDoc({
  required String doc,
  required Map<String, List<SyncRow>> rows,
  required VCardView view,
  Graph? previous,
  DateTime? created,
}) {
  final g = previous == null ? Graph() : foreignPart(previous, doc);
  if (previous == null || !g.triples.any((t) => t.s == Iri(doc) && t.p.value == '${dctNs}created')) {
    g.add(
      Iri(doc),
      '${dctNs}created',
      Literal((created ?? DateTime.now()).toUtc().toIso8601String(), datatype: xsdDateTime),
    );
  }
  addView(g, doc, view);
  final me = Iri('$doc#this');
  // The view exactly as CardKeep wrote it: what another app changed since is the
  // difference between this and the vCard in the document.
  g.add(me, '${ckNs}view', Literal(jsonEncode(viewToJson(view))));
  for (final table in personTables) {
    for (final r in rows[table] ?? const <SyncRow>[]) {
      addRow(g, doc, table, 'uuid', r);
      g.add(me, '${ckNs}person', Iri(rowNode(doc, table, r['uuid']! as String)));
    }
  }
  return g;
}

/// A shared document of one table's rows ([table] keyed by [keyColumn]).
Graph sharedDoc({
  required String doc,
  required String table,
  required String keyColumn,
  required List<SyncRow> rows,
  Graph? previous,
}) {
  final g = previous == null ? Graph() : foreignPart(previous, doc);
  for (final r in rows) {
    addRow(g, doc, table, keyColumn, r);
  }
  return g;
}

/// A tag as a SolidOS group: its name, its members (with their names, as SolidOS
/// keeps them) and CardKeep's tag row.
Graph groupDoc({
  required String doc,
  required String book,
  required SyncRow tag,
  required Map<String, String> members,
  Graph? previous,
}) {
  final me = Iri('$doc#this');
  final g = previous == null
      ? Graph()
      : Graph([
          for (final t in foreignPart(previous, doc).triples)
            if (!(t.s == me && (t.p.value == '${vcardNs}hasMember' || t.p.value == '${vcardNs}fn')) &&
                !(t.p.value == '${vcardNs}fn' && members.containsKey((t.s as Iri?)?.value)) &&
                !(t.p.value == '${vcardNs}fn' && previous.subjects('${vcardNs}hasMember', t.s).isNotEmpty))
              t,
        ]);
  g.add(Iri(book), '${vcardNs}includesGroup', me);
  g.add(me, rdfType, const Iri('${vcardNs}Group'));
  g.add(me, '${vcardNs}fn', Literal('${tag['name'] ?? ''}'));
  for (final e in members.entries) {
    g.add(me, '${vcardNs}hasMember', Iri(e.key));
    if (e.value.isNotEmpty) g.add(Iri(e.key), '${vcardNs}fn', Literal(e.value));
  }
  // The members exactly as CardKeep wrote them, to tell another app's changes.
  g.add(me, '${ckNs}members', Literal(jsonEncode((members.keys.toList()..sort()))));
  addRow(g, doc, 'tags', 'uuid', tag);
  return g;
}

/// The members CardKeep last wrote to a group document (null: another app made it).
Set<String>? writtenMembers(Graph g, String doc) {
  final j = g.text(Iri('$doc#this'), '${ckNs}members');
  if (j == null) return null;
  try {
    return {for (final m in jsonDecode(j) as List) '$m'};
  } catch (_) {
    return null;
  }
}

/// The vCard view CardKeep last wrote to a person document (null: another app made it).
VCardView? writtenView(Graph g, String doc) {
  final j = g.text(Iri('$doc#this'), '${ckNs}view');
  if (j == null) return null;
  try {
    return viewFromJson(jsonDecode(j) as Map<String, Object?>);
  } catch (_) {
    return null;
  }
}

Map<String, Object?> viewToJson(VCardView v) => {
  if (v.place) 'place': true,
  'fn': v.fn,
  'given': v.given,
  'family': v.family,
  'additional': v.additional,
  'role': v.role,
  'org': v.org,
  'note': v.note,
  'points': {
    for (final e in v.points.entries) e.key: [e.value.kind, e.value.value, e.value.extension],
  },
};

VCardView viewFromJson(Map<String, Object?> j) => VCardView(
  place: j['place'] == true,
  fn: '${j['fn'] ?? ''}',
  given: '${j['given'] ?? ''}',
  family: '${j['family'] ?? ''}',
  additional: '${j['additional'] ?? ''}',
  role: '${j['role'] ?? ''}',
  org: '${j['org'] ?? ''}',
  note: '${j['note'] ?? ''}',
  points: {
    for (final e in ((j['points'] as Map?) ?? const {}).entries)
      '${e.key}': VPoint('${(e.value as List)[0]}', '${(e.value as List)[1]}', '${(e.value as List)[2]}'),
  },
);

/// The members of a group document.
Set<String> groupMembers(Graph g, String doc) => {
  for (final m in g.objects(Iri('$doc#this'), '${vcardNs}hasMember'))
    if (m is Iri) m.value,
};

// ------------------------------------------------------- another app's edits

/// Turns what another app changed in a person's vCard into row changes.
///
/// [rows] are the person's CardKeep rows as last written; [before] is the vCard
/// view they made, [after] the view in the pod now. Only what differs between
/// the two becomes a change, stamped [at] (seconds, this computer's clock).
/// [companyFor] gives the company row for a name, making one when needed.
Map<String, List<SyncRow>> vcardEdits({
  required String doc,
  required SyncRow person,
  required List<SyncRow> roles,
  required List<SyncRow> points,
  required VCardView before,
  required VCardView after,
  required int at,
  required ({String key, SyncRow? newRow}) Function(String name) companyFor,
  required String Function(String raw) normalizePhone,
}) {
  final out = <String, List<SyncRow>>{};
  void put(String table, SyncRow r) => (out[table] ??= []).add(r);

  // Name and notes.
  final p = <String, Object?>{};
  if (after.fn != before.fn && after.fn.trim().isNotEmpty) {
    p['display_name'] = after.fn.trim();
    if (person['kind'] != 'place') {
      // Another app edited only the full name: split it the usual way.
      if (after.given == before.given && after.family == before.family) {
        final words = after.fn.trim().split(RegExp(r'\s+'));
        p['first'] = words.length > 1 ? words.sublist(0, words.length - 1).join(' ') : words.first;
        p['last'] = words.length > 1 ? words.last : '';
        p['middle'] = '';
      }
    }
  }
  if (after.given != before.given) p['first'] = after.given;
  if (after.family != before.family) p['last'] = after.family;
  if (after.additional != before.additional) p['middle'] = after.additional;
  if (after.note != before.note) p['notes'] = after.note;
  if (p.isNotEmpty) put('people', {...person, ...p, 'updated_at': at});

  // Job title and company.
  if (after.role != before.role || after.org != before.org) {
    final current = currentRole(roles);
    final role = <String, Object?>{
      ...?current,
      if (current == null) ...{
        'uuid': stableKey([doc, 'role']),
        'person_id': person['uuid'],
        'status': 'current',
        'source': 'import',
        'title': '',
        'company_id': null,
        'start_date': null,
        'end_date': null,
        'source_card_id': null,
        'confirmed_at': null,
        'created_at': at,
        'deleted_at': null,
      },
    };
    if (after.role != before.role) role['title'] = after.role;
    if (after.org != before.org) {
      if (after.org.trim().isEmpty) {
        role['company_id'] = null;
      } else {
        final c = companyFor(after.org.trim());
        role['company_id'] = c.key;
        if (c.newRow != null) put('companies', c.newRow!);
      }
    }
    role['updated_at'] = at;
    put('roles', role);
  }

  // Emails, phones, addresses, web addresses.
  final byFrag = {for (final pt in points) pt['kind'] == 'web' ? 'url:${pt['value']}' : 'cp-${pt['uuid']}': pt};
  for (final e in after.points.entries) {
    final was = before.points[e.key];
    if (was == e.value) continue;
    final known = byFrag[e.key];
    final v = e.value;
    final value = v.kind == 'email' || v.kind == 'web' || v.kind == 'address' ? v.value : normalizePhone(v.value);
    if (known != null) {
      put('contact_points', {
        ...known,
        'kind': v.kind,
        'value': value,
        'extension': v.extension,
        'status': 'active',
        'updated_at': at,
      });
    } else if (!before.points.containsValue(v)) {
      put('contact_points', {
        'uuid': stableKey([doc, e.key, v.kind, value]),
        'person_id': person['uuid'],
        'role_id': null,
        'kind': v.kind,
        'value': value,
        'label': v.kind == 'mobile' ? 'Mobile' : (v.kind == 'office' ? 'Office' : (v.kind == 'fax' ? 'Fax' : '')),
        'extension': v.extension,
        'is_primary': 0,
        'status': 'active',
        'created_at': at,
        'updated_at': at,
        'deleted_at': null,
      });
    }
  }
  // Taken out in the other app: kept as history ("former"), never thrown away.
  for (final e in before.points.entries) {
    if (after.points.containsKey(e.key) || after.points.containsValue(e.value)) continue;
    final known = byFrag[e.key];
    if (known != null && known['status'] == 'active') {
      put('contact_points', {...known, 'status': 'former', 'updated_at': at});
    }
  }
  return out;
}

/// A person another app made (no CardKeep rows): their rows, read from the vCard.
Map<String, List<SyncRow>> rowsFromVcard({
  required String doc,
  required VCardView view,
  required int at,
  required ({String key, SyncRow? newRow}) Function(String name) companyFor,
  required String Function(String raw) normalizePhone,
}) {
  final id = stableKey([doc, 'person']);
  final words = view.fn.trim().split(RegExp(r'\s+'));
  final person = <String, Object?>{
    'uuid': id,
    'kind': view.place ? 'place' : 'person',
    'place_category': null,
    'hours': '',
    'first': view.place
        ? ''
        : (view.given.isNotEmpty
              ? view.given
              : (words.length > 1 ? words.sublist(0, words.length - 1).join(' ') : words.first)),
    'last': view.place ? '' : (view.family.isNotEmpty ? view.family : (words.length > 1 ? words.last : '')),
    'middle': view.place ? '' : view.additional,
    'extras_json': '[]',
    'display_name': view.fn.trim().isEmpty ? (view.org.isEmpty ? 'Unnamed' : view.org) : view.fn.trim(),
    'lead_rating': null,
    'track_career': view.place ? 0 : 1,
    'status': 'active',
    'notes': view.note,
    'met_event_id': null,
    'introduced_by_person_id': null,
    'followup_at': null,
    'followup_done_at': null,
    'created_at': at,
    'updated_at': at,
    'deleted_at': null,
  };
  final empty = VCardView(
    fn: '${person['display_name']}',
    given: '${person['first']}',
    family: '${person['last']}',
    additional: view.additional,
    note: view.note,
    place: view.place,
  );
  final edits = vcardEdits(
    doc: doc,
    person: person,
    roles: const [],
    points: const [],
    before: empty,
    after: view,
    at: at,
    companyFor: companyFor,
    normalizePhone: normalizePhone,
  );
  edits.remove('people');
  return {
    'people': [person],
    ...edits,
  };
}
