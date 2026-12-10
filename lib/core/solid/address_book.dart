import 'package:http/http.dart' as http;

import 'contact_docs.dart';
import 'pod_client.dart';
import 'rdf.dart';
import 'solid_auth.dart';

/// Linked Data Platform: container listings.
const ldpNs = 'http://www.w3.org/ns/ldp#';

/// An address book in the pod (its index document's `#this`).
class AddressBookRef {
  final String url;
  final String title;
  const AddressBookRef(this.url, this.title);

  /// The folder the address book lives in.
  String get folder => url.substring(0, url.lastIndexOf('/') + 1);
  String get indexDoc => url.split('#').first;

  @override
  bool operator ==(Object other) => other is AddressBookRef && other.url == url;
  @override
  int get hashCode => url.hashCode;
}

/// Finds and makes address books in the signed-in person's pod.
class AddressBooks {
  final PodClient pod;
  final http.Client client;
  AddressBooks(this.pod, this.client);

  String get webId => pod.session.webId;

  /// The pod's root: pim:storage in the profile, or the nearest folder above the
  /// WebID that says it is a storage (Solid Protocol §4.1).
  Future<String> storage() async {
    final profile = await pod.getRdf(webId);
    final named = profile?.graph.text(Iri(webId), '${pimNs}storage');
    if (named != null) return named.endsWith('/') ? named : '$named/';
    final url = Uri.parse(webId).removeFragment();
    var path = url.path;
    while (path.isNotEmpty && path != '/') {
      path = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
      path = path.substring(0, path.lastIndexOf('/') + 1);
      final candidate = url.replace(path: path).toString();
      final r = await pod.send('HEAD', candidate);
      if (r.links('type').contains('${pimNs}Storage')) return candidate;
    }
    return url.replace(path: '/').toString();
  }

  /// The address books the profile's type indexes list, and the usual place
  /// SolidOS keeps one (`<storage>/contacts/`).
  Future<List<AddressBookRef>> find() async {
    final found = <String, String>{};
    final profile = await pod.getRdf(webId);
    final g = profile?.graph ?? Graph();
    final me = Iri(webId);
    final indexes = <String>[
      ...g.objects(me, '${solidTermsNs}publicTypeIndex').whereType<Iri>().map((i) => i.value),
      ...g.objects(me, '${solidTermsNs}privateTypeIndex').whereType<Iri>().map((i) => i.value),
    ];
    // The private type index is linked from the preferences file.
    for (final prefs in g.objects(me, '${pimNs}preferencesFile').whereType<Iri>()) {
      try {
        final p = await pod.getRdf(prefs.value);
        indexes.addAll(
          p?.graph.objects(me, '${solidTermsNs}privateTypeIndex').whereType<Iri>().map((i) => i.value) ?? [],
        );
      } on PodException {
        // An unreadable preferences file just means fewer places to look.
      }
    }
    for (final ix in indexes.toSet()) {
      try {
        final t = await pod.getRdf(ix);
        if (t == null) continue;
        for (final reg in t.graph.subjects('${solidTermsNs}forClass', const Iri('${vcardNs}AddressBook'))) {
          for (final inst in t.graph.objects(reg, '${solidTermsNs}instance').whereType<Iri>()) {
            found[inst.value] = '';
          }
        }
      } on PodException {
        continue;
      }
    }
    // Pods without a type index: the usual folder, and the free names [create]
    // picks beside it (contacts-2/, contacts-3/ ...), read from the storage listing.
    final root = await storage();
    found.putIfAbsent('${root}contacts/index.ttl#this', () => '');
    try {
      final listing = await pod.getRdf(root);
      for (final child in listing?.graph.objects(Iri(root), '${ldpNs}contains').whereType<Iri>() ?? const <Iri>[]) {
        final name = child.value.substring(root.length);
        if (RegExp(r'^contacts(-\d+)?/$').hasMatch(name)) found.putIfAbsent('${child.value}index.ttl#this', () => '');
      }
    } on PodException {
      // A storage root that can't be listed just means fewer places to look.
    }
    final books = <AddressBookRef>[];
    for (final url in found.keys) {
      try {
        final doc = await pod.getRdf(url);
        if (doc == null || !doc.graph.isA(Iri(url), '${vcardNs}AddressBook')) continue;
        books.add(
          AddressBookRef(
            url,
            doc.graph.text(Iri(url), '${dcNs}title') ?? doc.graph.text(Iri(url), '${dctNs}title') ?? 'Contacts',
          ),
        );
      } on PodException {
        continue;
      }
    }
    return books;
  }

  /// Makes a new, private address book: `<storage>/contacts/` (or a free name
  /// beside it), readable and writable by the signed-in person only, and lists it
  /// in their private type index when they have one.
  Future<AddressBookRef> create({String title = 'Contacts'}) async {
    final root = await storage();
    var folder = '${root}contacts/';
    for (var n = 2; (await pod.send('HEAD', folder)).status != 404; n++) {
      folder = '${root}contacts-$n/';
      if (n > 20) throw const PodException('Could not find a free folder name for the address book.');
    }
    // The folder first, then its access list, then the documents: nothing is
    // ever readable by anyone else, not even for a moment.
    final made = await pod.send('PUT', folder, contentType: 'text/turtle', body: '', headers: {'If-None-Match': '*'});
    if (!made.ok) {
      throw PodException('Your pod would not make the folder $folder (${made.status}).', status: made.status);
    }
    await _makePrivate(folder);
    final book = '${folder}index.ttl#this';
    final index = Graph()
      ..add(Iri(book), rdfType, const Iri('${vcardNs}AddressBook'))
      ..add(Iri(book), '${dcNs}title', Literal(title))
      ..add(Iri(book), '${vcardNs}nameEmailIndex', Iri('${folder}people.ttl'))
      ..add(Iri(book), '${vcardNs}groupIndex', Iri('${folder}groups.ttl'))
      ..add(Iri(book), '${aclNs}owner', Iri(webId));
    await pod.putTurtle(
      '${folder}index.ttl',
      writeTurtle(index, base: '${folder}index.ttl', prefixes: podPrefixes),
      create: true,
    );
    await pod.putTurtle('${folder}people.ttl', '', create: true);
    await pod.putTurtle('${folder}groups.ttl', '', create: true);
    await _register(book);
    return AddressBookRef(book, title);
  }

  /// An access list on [folder] (and everything in it) for the owner alone.
  Future<void> _makePrivate(String folder) async {
    final head = await pod.send('HEAD', folder);
    final acl = head.links('acl').firstOrNull;
    if (acl == null) return; // Not a WAC server (ACP, for one): pods there start private.
    final url = Uri.parse(folder).resolve(acl).toString();
    final g = Graph()
      ..add(Iri('$url#owner'), rdfType, const Iri('${aclNs}Authorization'))
      ..add(Iri('$url#owner'), '${aclNs}agent', Iri(webId))
      ..add(Iri('$url#owner'), '${aclNs}accessTo', Iri(folder))
      ..add(Iri('$url#owner'), '${aclNs}default', Iri(folder));
    for (final mode in ['Read', 'Write', 'Control']) {
      g.add(Iri('$url#owner'), '${aclNs}mode', Iri('$aclNs$mode'));
    }
    final r = await pod.send(
      'PUT',
      url,
      contentType: 'text/turtle',
      body: writeTurtle(g, base: url, prefixes: podPrefixes),
    );
    if (!r.ok) throw PodException('Your pod would not make the address book private (${r.status}).', status: r.status);
  }

  /// The address book at an address the person typed or pasted: the book's
  /// folder (`.../contacts/`), its `index.ttl`, or the book itself
  /// (`index.ttl#this`), with or without the trailing slash on the folder.
  /// Throws [PodException] with a sentence to show when it is not one.
  Future<AddressBookRef> open(String input) async {
    final typed = input.trim();
    final uri = Uri.tryParse(typed);
    if (uri == null || !(uri.isScheme('https') || uri.isScheme('http')) || uri.host.isEmpty) {
      throw const PodException('Paste the address book\'s web address, starting with https://.');
    }
    final bare = uri.removeFragment().toString();
    final candidates = <String>[
      if (bare.endsWith('/')) '${bare}index.ttl' else ...[bare, '$bare/index.ttl'],
    ];
    for (final doc in candidates) {
      final Graph? graph;
      try {
        graph = (await pod.getRdf(doc))?.graph;
      } on PodException catch (e) {
        if (e.status == 401 || e.status == 403) {
          throw const PodException(
            'The pod says you may not open that address book. Ask its owner to share it with you.',
          );
        }
        if (e.status == null) continue; // A web page or other file, not linked data.
        rethrow;
      }
      if (graph == null) continue;
      final books = graph.subjects(rdfType, const Iri('${vcardNs}AddressBook')).whereType<Iri>().toList();
      if (books.isEmpty) continue;
      // The one the person pointed at, else SolidOS's `#this`, else the first.
      final wanted = uri.hasFragment ? uri.toString() : '$doc#this';
      final book = books.firstWhere((b) => b.value == wanted, orElse: () => books.first);
      final title = graph.text(book, '${dcNs}title') ?? graph.text(book, '${dctNs}title') ?? 'Contacts';
      return AddressBookRef(book.value, title);
    }
    throw PodException('There is no address book at $typed. Check the address, and that you are allowed to open it.');
  }

  /// True when someone not signed in can read [url]: CardKeep refuses to sync
  /// contacts into a public place.
  Future<bool> isPublic(String url) async {
    try {
      final r = await client.get(Uri.parse(url.split('#').first));
      return r.statusCode == 200;
    } on Exception {
      return false;
    }
  }

  /// Lists the address book in the private type index, when there is one.
  Future<void> _register(String book) async {
    try {
      final profile = await pod.getRdf(webId);
      final g = profile?.graph ?? Graph();
      String? index = g.text(Iri(webId), '${solidTermsNs}privateTypeIndex');
      for (final prefs in g.objects(Iri(webId), '${pimNs}preferencesFile').whereType<Iri>()) {
        index ??= (await pod.getRdf(prefs.value))?.graph.text(Iri(webId), '${solidTermsNs}privateTypeIndex');
      }
      if (index == null) return;
      final t = await pod.getRdf(index);
      if (t == null) return;
      final reg = Iri('$index#cardkeep-${book.hashCode.toUnsigned(32)}');
      t.graph
        ..add(reg, rdfType, const Iri('${solidTermsNs}TypeRegistration'))
        ..add(reg, '${solidTermsNs}forClass', const Iri('${vcardNs}AddressBook'))
        ..add(reg, '${solidTermsNs}instance', Iri(book));
      await pod.putTurtle(
        index,
        writeTurtle(t.graph, base: index, prefixes: podPrefixes),
        ifMatch: t.etag,
      );
    } on PodException {
      // Not listed: CardKeep still remembers it, and SolidOS can open it by address.
    }
  }
}
