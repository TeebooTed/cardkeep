import 'dart:convert';
import 'dart:io';

import 'package:card_organizer/core/solid/dpop.dart';
import 'package:card_organizer/core/solid/pod_client.dart';
import 'package:card_organizer/core/solid/rdf.dart';
import 'package:card_organizer/core/solid/solid_auth.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../sync/sync_helpers.dart';

/// A pod in memory that answers like a Solid server: ETags, If-Match and
/// If-None-Match (412, 304), Last-Modified and Date on the test world's clock.
class FakePod {
  final World world;
  final docs = <String, ({String text, String etag, int modified})>{};
  int _version = 0;
  int requests = 0;
  FakePod(this.world);

  static const root = 'https://pod.example/alice/';
  static const folder = '${root}contacts/';
  static const book = '${folder}index.ttl#this';

  /// An empty SolidOS address book.
  void seedBook() {
    put('${folder}index.ttl', '''
@prefix vcard: <http://www.w3.org/2006/vcard/ns#>.
@prefix dc: <http://purl.org/dc/elements/1.1/>.
<#this> a vcard:AddressBook; dc:title "Contacts"; vcard:nameEmailIndex <people.ttl>; vcard:groupIndex <groups.ttl>.
''');
    put('${folder}people.ttl', '');
    put('${folder}groups.ttl', '');
  }

  void put(String url, String text) => docs[url] = (text: text, etag: '"${++_version}"', modified: world.now);

  Graph graph(String url) => parseTurtle(docs[url]!.text, base: url);

  /// Edits a document as another app would (SolidOS): [change] gets the graph.
  void edit(String url, void Function(Graph g) change) {
    final g = graph(url);
    change(g);
    put(url, writeTurtle(g, base: url));
  }

  http.Client get client => MockClient((req) async {
    requests++;
    final url = req.url.toString();
    final have = docs[url];
    final headers = <String, String>{'date': HttpDate.format(DateTime.fromMillisecondsSinceEpoch(world.now * 1000))};
    if (have != null) {
      headers['etag'] = have.etag;
      headers['last-modified'] = HttpDate.format(DateTime.fromMillisecondsSinceEpoch(have.modified * 1000));
    }
    final ifMatch = req.headers['If-Match'] ?? req.headers['if-match'];
    final ifNone = req.headers['If-None-Match'] ?? req.headers['if-none-match'];
    switch (req.method) {
      case 'GET' || 'HEAD':
        if (have == null) return http.Response('', 404, headers: headers);
        if (ifNone != null && ifNone == have.etag) return http.Response('', 304, headers: headers);
        return http.Response.bytes(
          req.method == 'HEAD' ? [] : utf8.encode(have.text),
          200,
          headers: {...headers, 'content-type': 'text/turtle'},
        );
      case 'PUT':
        if (ifMatch != null && ifMatch != have?.etag) return http.Response('', 412, headers: headers);
        if (ifNone == '*' && have != null) return http.Response('', 412, headers: headers);
        put(url, req.body);
        return http.Response('', have == null ? 201 : 205, headers: {...headers, 'etag': docs[url]!.etag});
      case 'DELETE':
        if (have == null) return http.Response('', 404, headers: headers);
        if (ifMatch != null && ifMatch != have.etag) return http.Response('', 412, headers: headers);
        docs.remove(url);
        return http.Response('', 205, headers: headers);
    }
    return http.Response('', 405);
  });

  /// A client for this pod as the signed-in owner (the fake checks no tokens).
  PodClient podClient() => PodClient(
    SolidSession(
      issuer: 'https://pod.example/',
      tokenEndpoint: 'https://pod.example/.oidc/token',
      clientId: 'test',
      webId: '${root}profile/card#me',
      key: _key,
      accessToken: 'token',
      expiresAt: DateTime.now().add(const Duration(days: 1)),
    ),
    client,
  );

  static final _key = DpopKey.generate();
}
