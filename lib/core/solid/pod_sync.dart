import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;

import '../contacts/contacts_repository.dart' show normalizePhone;
import '../db/database.dart';
import '../sync/change_set.dart';
import '../sync/sync_engine.dart';
import '../text/normalize.dart' show companyKey;
import 'contact_docs.dart';
import 'pod_client.dart';
import 'rdf.dart';

/// What CardKeep remembers about the pod between syncs: which document holds
/// which person or tag, and the version (ETag) of each it last saw.
class PodState {
  String book;
  final Map<String, String> personDocs; // person uuid -> document URL
  final Map<String, String> groupDocs; // tag uuid -> document URL
  final Map<String, String> etags; // document URL -> ETag last seen or written

  PodState(this.book, {Map<String, String>? personDocs, Map<String, String>? groupDocs, Map<String, String>? etags})
    : personDocs = personDocs ?? {},
      groupDocs = groupDocs ?? {},
      etags = etags ?? {};

  String get folder => book.substring(0, book.lastIndexOf('/') + 1);

  Map<String, Object?> toJson() => {'book': book, 'person_docs': personDocs, 'group_docs': groupDocs, 'etags': etags};

  factory PodState.fromJson(Map<String, Object?> j) => PodState(
    j['book']! as String,
    personDocs: ((j['person_docs'] as Map?) ?? {}).cast<String, String>(),
    groupDocs: ((j['group_docs'] as Map?) ?? {}).cast<String, String>(),
    etags: ((j['etags'] as Map?) ?? {}).cast<String, String>(),
  );
}

/// What one sync did.
class PodSyncResult {
  /// Rows brought in from the pod (new, changed, deleted) and documents written to it.
  final int fromPod, toPod;

  /// Fields changed here and in the pod at about the same time, waiting for a choice.
  final int conflicts;
  final DateTime at;
  const PodSyncResult({this.fromPod = 0, this.toPod = 0, this.conflicts = 0, required this.at});
}

/// Two-way sync between this computer's library and an address book in a Solid
/// pod. The pod is one more peer of the [SyncEngine]: what is in the pod is read
/// into rows and merged by the same rules as a phone (per field, last edit wins,
/// close calls kept as conflicts), then what changed here is written back. Edits
/// other apps made (SolidOS, say) come in as changes too. Card photos stay here.
class PodSync {
  final AppDatabase db;
  final SyncEngine engine;
  final PodClient pod;
  final PodState state;

  /// Called after each sync with the state to keep.
  final Future<void> Function(PodState state) saveState;

  /// Region for phone numbers another app typed without a country code.
  final String region;

  /// The clock, in tests a fake one.
  final DateTime Function() clock;

  PodSync({
    required this.db,
    required this.engine,
    required this.pod,
    required this.state,
    required this.saveState,
    this.region = 'US',
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  String get peerId => 'solid:${state.book}';
  String get folder => state.folder;
  String get peopleIndex => '${folder}people.ttl';
  String get groupIndex => '${folder}groups.ttl';
  int _now() => clock().millisecondsSinceEpoch ~/ 1000;

  /// Documents read this round, so a write can keep what other apps put in them.
  final _seen = <String, ({Graph graph, String? etag})?>{};

  /// Pulls, merges and pushes; once more if the pod changed while writing.
  Future<PodSyncResult> sync({void Function(String message)? progress}) async {
    if (await engine.peer(peerId) == null) {
      await engine.registerPeer(peerId, name: 'Solid pod', platform: 'solid');
    }
    var fromPod = 0, toPod = 0, conflicts = 0;
    for (var round = 0; round < 3; round++) {
      _seen.clear();
      progress?.call('Reading your pod…');
      final pulled = await _pull();
      fromPod += pulled.changes;
      conflicts += pulled.conflicts.length;
      progress?.call('Writing changes to your pod…');
      final pushed = await _push();
      toPod += pushed.written;
      await saveState(state);
      if (!pushed.stale) break;
    }
    return PodSyncResult(fromPod: fromPod, toPod: toPod, conflicts: conflicts, at: clock());
  }

  // ----------------------------------------------------------------- reading

  Future<({Graph graph, String? etag})?> _read(String url, {bool fresh = false}) async {
    if (!fresh && _seen.containsKey(url)) return _seen[url];
    final r = await pod.getRdf(url);
    final v = r == null ? null : (graph: r.graph, etag: r.etag);
    _seen[url] = v;
    return v;
  }

  /// Reads [url] only if it changed since last time: (changed, gone, graph).
  Future<({bool changed, bool gone, Graph? graph, String? etag, int at})> _readIfChanged(String url) async {
    final known = state.etags[url];
    final r = await pod.send('GET', url, headers: {'If-None-Match': ?known});
    if (r.status == 304) return (changed: false, gone: false, graph: null, etag: known, at: 0);
    if (r.status == 404 || r.status == 410) {
      _seen[url] = null;
      return (changed: known != null, gone: true, graph: null, etag: null, at: _now());
    }
    if (!r.ok) throw PodException('Your pod could not read ${Uri.parse(url).path} (${r.status}).', status: r.status);
    final g = parseTurtle(r.body, base: url);
    _seen[url] = (graph: g, etag: r.etag);
    // When the pod last changed it, on this computer's clock.
    final skew = r.date == null ? 0 : _now() - r.date!.millisecondsSinceEpoch ~/ 1000;
    final at = r.lastModified == null
        ? _now()
        : (r.lastModified!.millisecondsSinceEpoch ~/ 1000 + skew).clamp(0, _now());
    return (changed: r.etag == null || r.etag != known, gone: false, graph: g, etag: r.etag, at: at);
  }

  Future<ApplyResult> _pull() async {
    final rows = <String, Map<String, SyncRow>>{}; // table -> key -> row
    void put(String table, SyncRow r, {String key = 'uuid'}) => (rows[table] ??= {})[r[key]! as String] = r;
    final newEtags = <String, String?>{};

    // Which documents there are.
    final people = await _read(peopleIndex);
    final groups = await _read(groupIndex);
    final book = Iri(state.book);
    final personDocs = <String>{
      for (final s in people?.graph.subjects('${vcardNs}inAddressBook', book) ?? const <Term>[])
        if (s is Iri) s.value.split('#').first,
      ...state.personDocs.values,
    };
    final groupDocs = <String>{
      for (final g in groups?.graph.objects(book, '${vcardNs}includesGroup') ?? const <Term>[])
        if (g is Iri) g.value.split('#').first,
      ...state.groupDocs.values,
    };

    // Companies first: another app's change of company name needs them.
    final companies = <String, String>{}; // name_norm -> key
    for (final r in await db.customSelect('SELECT uuid, name_norm FROM companies WHERE deleted_at IS NULL').get()) {
      companies[r.read<String>('name_norm')] = r.read<String>('uuid');
    }
    for (final e in sharedDocs.entries) {
      final url = '$folder${e.value}';
      final got = await _readIfChanged(url);
      newEtags[url] = got.etag;
      if (!got.changed || got.graph == null) continue;
      final key = e.key == 'place_categories' ? 'id' : 'uuid';
      for (final r in rowsOf(got.graph!)[e.key] ?? const <SyncRow>[]) {
        put(e.key, r, key: key);
        if (e.key == 'companies' && r['deleted_at'] == null) companies['${r['name_norm']}'] = r[key]! as String;
      }
    }
    ({String key, SyncRow? newRow}) companyFor(String name, int at) {
      final norm = companyKey(name);
      final known = companies[norm];
      if (known != null) return (key: known, newRow: null);
      final key = stableKey(['company', norm]);
      companies[norm] = key;
      return (
        key: key,
        newRow: {
          'uuid': key,
          'name': name,
          'name_norm': norm,
          'domain': null,
          'website': null,
          'address': null,
          'created_at': at,
          'updated_at': at,
          'deleted_at': null,
        },
      );
    }

    String phone(String raw) => normalizePhone(raw, region);

    // People.
    final docPerson = <String, String>{for (final e in state.personDocs.entries) e.value: e.key};
    await _each(personDocs.toList(), (url) async {
      final got = await _readIfChanged(url);
      newEtags[url] = got.etag;
      if (!got.changed) return;
      final known = docPerson[url];
      if (got.gone) {
        // Deleted in the pod (here or in another app): the person goes here too.
        if (known != null) {
          put('people', {'uuid': known, 'deleted_at': got.at, 'updated_at': got.at});
          state.personDocs.remove(known);
        }
        return;
      }
      final g = got.graph!;
      final docRows = rowsOf(g);
      final person = docRows['people']?.firstOrNull;
      final written = writtenView(g, url);
      final now = viewOfGraph(g, url);
      Map<String, List<SyncRow>> out;
      if (person == null || written == null) {
        // Another app made this person: read them from the vCard.
        out = rowsFromVcard(
          doc: url,
          view: now,
          at: got.at,
          companyFor: (n) => companyFor(n, got.at),
          normalizePhone: phone,
        );
      } else {
        out = {
          for (final t in personTables) t: [...?docRows[t]],
        };
        if (now != written) {
          final edits = vcardEdits(
            doc: url,
            person: person,
            roles: docRows['roles'] ?? const [],
            points: docRows['contact_points'] ?? const [],
            before: written,
            after: now,
            at: got.at,
            companyFor: (n) => companyFor(n, got.at),
            normalizePhone: phone,
          );
          for (final e in edits.entries) {
            final byKey = {for (final r in out[e.key] ?? const <SyncRow>[]) r['uuid']: r};
            for (final r in e.value) {
              byKey[r['uuid']] = r;
            }
            out[e.key] = byKey.values.toList();
          }
        }
      }
      final id = out['people']!.first['uuid']! as String;
      state.personDocs[id] = url;
      docPerson[url] = id;
      for (final e in out.entries) {
        for (final r in e.value) {
          put(e.key, r);
        }
      }
    });

    // Tags, as groups.
    final docTag = <String, String>{for (final e in state.groupDocs.entries) e.value: e.key};
    await _each(groupDocs.toList(), (url) async {
      final got = await _readIfChanged(url);
      newEtags[url] = got.etag;
      if (!got.changed) return;
      final known = docTag[url];
      if (got.gone) {
        if (known != null) {
          put('tags', {'uuid': known, 'deleted_at': got.at, 'updated_at': got.at});
          state.groupDocs.remove(known);
        }
        return;
      }
      final g = got.graph!;
      final me = Iri('$url#this');
      final tagRow = rowsOf(g)['tags']?.firstOrNull;
      final name = g.text(me, '${vcardNs}fn') ?? '';
      final tag =
          tagRow ??
          {
            'uuid': stableKey([url, 'tag']),
            'name': name.isEmpty ? 'Group' : name,
            'color': '#B08A4A',
            'created_at': got.at,
            'updated_at': got.at,
            'deleted_at': null,
          };
      if (tagRow != null && name.isNotEmpty && name != tagRow['name'] && writtenMembers(g, url) != null) {
        // Renamed in another app.
        tag['name'] = name;
        tag['updated_at'] = got.at;
      }
      put('tags', tag);
      final tagId = tag['uuid']! as String;
      state.groupDocs[tagId] = url;
      docTag[url] = tagId;
      // Members another app added or took out.
      final now = groupMembers(g, url);
      final written = writtenMembers(g, url) ?? const <String>{};
      String personOf(String member) =>
          docPerson[member.split('#').first] ?? stableKey([member.split('#').first, 'person']);
      for (final m in now.difference(written)) {
        final pid = personOf(m);
        put('person_tags', {
          'uuid': stableKey([url, pid]),
          'person_id': pid,
          'tag_id': tagId,
          'created_at': got.at,
          'updated_at': got.at,
          'deleted_at': null,
        });
      }
      for (final m in written.difference(now)) {
        final pid = personOf(m);
        final link = await db
            .customSelect(
              'SELECT * FROM person_tags WHERE person_id = ? AND tag_id = ?',
              variables: [Variable.withString(pid), Variable.withString(tagId)],
            )
            .getSingleOrNull();
        final base =
            link?.data ??
            rows['person_tags']?.values.where((r) => r['person_id'] == pid && r['tag_id'] == tagId).firstOrNull;
        if (base != null) put('person_tags', {...base, 'deleted_at': got.at, 'updated_at': got.at});
      }
    });

    final cs = ChangeSet(
      deviceId: peerId,
      since: 0,
      until: _now(),
      tables: {for (final e in rows.entries) e.key: e.value.values.toList()},
    );
    final result = cs.rowCount == 0 ? const ApplyResult() : await engine.apply(cs, clockOffset: 0);
    for (final e in newEtags.entries) {
      if (e.value == null) {
        state.etags.remove(e.key);
      } else {
        state.etags[e.key] = e.value!;
      }
    }
    return result;
  }

  // ----------------------------------------------------------------- writing

  Future<({int written, bool stale})> _push() async {
    final pages = <ChangeSet>[];
    String? cursor;
    do {
      final cs = await engine.buildChanges(peerId: peerId, cursor: cursor);
      pages.add(cs);
      cursor = cs.next;
    } while (cursor != null);

    final persons = <String>{};
    final tags = <String>{};
    final shared = <String>{};
    for (final cs in pages) {
      for (final e in cs.tables.entries) {
        for (final r in e.value) {
          final pc = personColumn[e.key];
          if (pc != null) persons.add(r[pc]! as String);
          if (e.key == 'person_tags') tags.add(r['tag_id']! as String);
          if (e.key == 'tags') tags.add(r['uuid']! as String);
          if (sharedDocs.containsKey(e.key)) shared.add(e.key);
          if (e.key == 'companies') {
            // Everyone working there shows the company's name in their vCard.
            for (final p
                in await db
                    .customSelect(
                      "SELECT DISTINCT person_id FROM roles WHERE company_id = ? AND status = 'current' AND deleted_at IS NULL",
                      variables: [Variable.withString(r['uuid']! as String)],
                    )
                    .get()) {
              persons.add(p.read<String>('person_id'));
            }
          }
          if (e.key == 'people') {
            // A new name shows in the person's groups too.
            for (final t
                in await db
                    .customSelect(
                      'SELECT tag_id FROM person_tags WHERE person_id = ? AND deleted_at IS NULL',
                      variables: [Variable.withString(r['uuid']! as String)],
                    )
                    .get()) {
              tags.add(t.read<String>('tag_id'));
            }
          }
        }
      }
    }

    var written = 0;
    var stale = false;
    final indexFn = <String, String?>{}; // person subject -> name, or null to take out
    final indexGroups = <String, String?>{};
    final companyNames = {
      for (final r in await db.customSelect('SELECT uuid, name FROM companies').get())
        r.read<String>('uuid'): r.read<String>('name'),
    };

    await _each(persons.toList(), (id) async {
      final url = state.personDocs[id] ?? '${folder}Person/$id/index.ttl';
      final me = '$url#this';
      final people = await _rows('people', 'uuid', id);
      if (people.isEmpty) return;
      final person = people.first;
      if (person['deleted_at'] != null) {
        final status = await pod.delete(url, ifMatch: state.etags[url]);
        if (status == 412) {
          stale = true;
          return;
        }
        state.etags.remove(url);
        state.personDocs.remove(id);
        indexFn[me] = null;
        written++;
        return;
      }
      final rows = {for (final t in personTables) t: t == 'people' ? people : await _rows(t, personColumn[t]!, id)};
      final view = viewOfRows(
        person: person,
        roles: rows['roles']!,
        points: rows['contact_points']!,
        companyNames: companyNames,
      );
      final ok = await _write(url, (previous) => personDoc(doc: url, rows: rows, view: view, previous: previous));
      if (ok == null) {
        stale = true;
        return;
      }
      if (ok) written++;
      state.personDocs[id] = url;
      indexFn[me] = view.fn;
    });

    await _each(tags.toList(), (id) async {
      final url = state.groupDocs[id] ?? '${folder}Group/$id.ttl';
      final tag = (await _rows('tags', 'uuid', id)).firstOrNull;
      if (tag == null) return;
      if (tag['deleted_at'] != null) {
        if ((await pod.delete(url, ifMatch: state.etags[url])) == 412) {
          stale = true;
          return;
        }
        state.etags.remove(url);
        state.groupDocs.remove(id);
        indexGroups['$url#this'] = null;
        written++;
        return;
      }
      final members = <String, String>{};
      for (final r
          in await db
              .customSelect(
                'SELECT p.uuid, p.display_name FROM person_tags pt JOIN people p ON p.uuid = pt.person_id '
                'WHERE pt.tag_id = ? AND pt.deleted_at IS NULL AND p.deleted_at IS NULL',
                variables: [Variable.withString(id)],
              )
              .get()) {
        final pid = r.read<String>('uuid');
        members['${state.personDocs[pid] ?? '${folder}Person/$pid/index.ttl'}#this'] = r.read<String>('display_name');
      }
      // Members CardKeep has no contact for (another app's, a WebID) stay in the group.
      final known = {for (final d in state.personDocs.values) '$d#this'};
      final ok = await _write(url, (previous) {
        if (previous != null) {
          for (final m in groupMembers(previous, url)) {
            if (!known.contains(m) && !members.containsKey(m)) {
              members[m] = previous.text(Iri(m), '${vcardNs}fn') ?? '';
            }
          }
        }
        return groupDoc(doc: url, book: state.book, tag: tag, members: members, previous: previous);
      });
      if (ok == null) {
        stale = true;
        return;
      }
      if (ok) written++;
      state.groupDocs[id] = url;
      indexGroups['$url#this'] = '${tag['name']}';
    });

    for (final table in shared) {
      final url = '$folder${sharedDocs[table]}';
      final key = table == 'place_categories' ? 'id' : 'uuid';
      final all = [for (final r in await db.customSelect('SELECT * FROM $table').get()) _clean(r.data)];
      final ok = await _write(
        url,
        (previous) => sharedDoc(doc: url, table: table, keyColumn: key, rows: all, previous: previous),
      );
      if (ok == null) stale = true;
      if (ok ?? false) written++;
    }

    if (indexFn.isNotEmpty) {
      stale |= !await _updateIndex(peopleIndex, (g) {
        for (final e in indexFn.entries) {
          final s = Iri(e.key);
          g.triples.removeWhere(
            (t) => t.s == s && (t.p.value == '${vcardNs}fn' || t.p.value == '${vcardNs}inAddressBook'),
          );
          if (e.value != null) {
            g.add(s, '${vcardNs}inAddressBook', Iri(state.book));
            g.add(s, '${vcardNs}fn', Literal(e.value!));
          }
        }
      });
    }
    if (indexGroups.isNotEmpty) {
      stale |= !await _updateIndex(groupIndex, (g) {
        final book = Iri(state.book);
        for (final e in indexGroups.entries) {
          final s = Iri(e.key);
          g.triples.removeWhere((t) => t.s == s || (t.s == book && t.o == s));
          if (e.value != null) {
            g.add(book, '${vcardNs}includesGroup', s);
            g.add(s, rdfType, const Iri('${vcardNs}Group'));
            g.add(s, '${vcardNs}fn', Literal(e.value!));
          }
        }
      });
    }

    if (!stale) {
      for (final cs in pages) {
        await engine.acknowledge(peerId, cs);
      }
    }
    return (written: written, stale: stale);
  }

  /// Writes [url] when its content would change. True = written, false = already
  /// so, null = the pod changed it since it was read (try again after a pull).
  Future<bool?> _write(String url, Graph Function(Graph? previous) build) async {
    final current = await _read(url);
    final next = build(current?.graph);
    if (current != null &&
        current.graph.triples.toSet().containsAll(next.triples) &&
        next.triples.toSet().containsAll(current.graph.triples)) {
      if (current.etag != null) state.etags[url] = current.etag!;
      return false;
    }
    final r = await pod.putTurtle(
      url,
      writeTurtle(next, base: url, prefixes: podPrefixes),
      ifMatch: current?.etag,
      create: current == null,
    );
    if (r.status == 412) return null;
    if (r.etag != null) state.etags[url] = r.etag!;
    _seen[url] = (graph: next, etag: r.etag);
    return true;
  }

  /// Changes an index document, retrying when another app wrote to it meanwhile.
  Future<bool> _updateIndex(String url, void Function(Graph g) change) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final current = await _read(url, fresh: attempt > 0);
      final g = Graph(current?.graph.triples);
      change(g);
      final r = await pod.putTurtle(
        url,
        writeTurtle(g, base: url, prefixes: podPrefixes),
        ifMatch: current?.etag,
        create: current == null,
      );
      if (r.status != 412) {
        if (r.etag != null) state.etags[url] = r.etag!;
        _seen[url] = (graph: g, etag: r.etag);
        return true;
      }
    }
    return false;
  }

  Future<List<SyncRow>> _rows(String table, String column, String value) async => [
    for (final r
        in await db
            .customSelect('SELECT * FROM $table WHERE $column = ?', variables: [Variable.withString(value)])
            .get())
      _clean(r.data),
  ];

  static SyncRow _clean(Map<String, Object?> data) => {
    for (final e in data.entries)
      if (!localColumns.contains(e.key)) e.key: e.value,
  };

  /// Runs [work] over [items], a few at a time (pods answer faster in parallel).
  static Future<void> _each<T>(List<T> items, Future<void> Function(T item) work, {int parallel = 6}) async {
    var next = 0;
    Future<void> worker() async {
      while (next < items.length) {
        await work(items[next++]);
      }
    }

    await Future.wait([for (var k = 0; k < parallel && k < items.length; k++) worker()]);
  }
}

/// Reads [json] as a pod state, or null.
PodState? podStateOf(String? json) {
  if (json == null) return null;
  try {
    return PodState.fromJson(jsonDecode(json) as Map<String, Object?>);
  } catch (_) {
    return null;
  }
}
