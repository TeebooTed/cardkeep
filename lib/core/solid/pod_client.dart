import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'rdf.dart';
import 'solid_auth.dart';

class PodException implements Exception {
  final String message;
  final int? status;
  const PodException(this.message, {this.status});
  @override
  String toString() => message;
}

/// What the pod answered.
class PodResponse {
  final int status;
  final String body;
  final Map<String, String> headers;
  const PodResponse(this.status, this.body, this.headers);

  bool get ok => status >= 200 && status < 300;
  String? get etag => headers['etag'];

  /// The server's clock, from its Date header.
  DateTime? get date => headers['date'] == null ? null : _httpDate(headers['date']!);
  DateTime? get lastModified => headers['last-modified'] == null ? null : _httpDate(headers['last-modified']!);

  /// The Link header's targets for [rel].
  List<String> links(String rel) => [
    for (final m in RegExp(r'<([^>]*)>\s*;\s*rel="([^"]*)"').allMatches(headers['link'] ?? ''))
      if (m[2]!.split(' ').contains(rel)) m[1]!,
  ];

  static DateTime? _httpDate(String v) {
    try {
      return HttpDate.parse(v);
    } catch (_) {
      return null;
    }
  }
}

/// Reads and writes the pod as the signed-in person. Every request carries the
/// access token and a fresh DPoP proof; a 401 refreshes the token once and tries
/// again. Writes are conditional on the version last read (If-Match), so an edit
/// made in the pod meanwhile is never overwritten unseen.
class PodClient {
  final SolidSession session;
  final http.Client client;

  /// Told when the session's tokens changed (so they can be stored again).
  final void Function()? onRefreshed;

  PodClient(this.session, this.client, {this.onRefreshed});

  Future<PodResponse> send(
    String method,
    String url, {
    String? body,
    String? contentType,
    String accept = 'text/turtle',
    Map<String, String> headers = const {},
  }) async {
    final uri = Uri.parse(url);
    if (session.expiresSoon) await _refresh();
    for (var attempt = 0; attempt < 3; attempt++) {
      final req = http.Request(method, uri)
        ..headers.addAll({
          'Accept': accept,
          'Authorization': 'DPoP ${session.accessToken}',
          'DPoP': session.key.proof(
            method: method,
            url: uri,
            accessToken: session.accessToken,
            nonce: session.nonces[uri.origin],
          ),
          'Content-Type': ?contentType,
          ...headers,
        });
      if (body != null) req.bodyBytes = utf8.encode(body);
      final http.StreamedResponse streamed;
      try {
        streamed = await client.send(req).timeout(const Duration(seconds: 30));
      } on TimeoutException {
        throw PodException('Your pod did not answer (${uri.host}).');
      } on SocketException {
        throw PodException('Could not reach your pod (${uri.host}). Check your connection.');
      } on http.ClientException {
        throw PodException('Could not reach your pod (${uri.host}). Check your connection.');
      }
      final r = await http.Response.fromStream(streamed);
      final nonce = r.headers['dpop-nonce'];
      if (nonce != null) session.nonces[uri.origin] = nonce;
      if (r.statusCode == 401 && attempt < 2) {
        final auth = r.headers['www-authenticate'] ?? '';
        if (nonce != null && auth.contains('use_dpop_nonce')) continue;
        await _refresh();
        continue;
      }
      return PodResponse(r.statusCode, utf8.decode(r.bodyBytes, allowMalformed: true), r.headers);
    }
    throw const PodException('Your pod refused CardKeep. Connect again in Settings.', status: 401);
  }

  Future<void> _refresh() async {
    await session.refresh(client);
    onRefreshed?.call();
  }

  /// GET an RDF document. Null when it is not there (404, 410).
  Future<({Graph graph, String? etag, DateTime? modified, DateTime? serverDate, String text})?> getRdf(
    String url,
  ) async {
    final r = await send('GET', url);
    if (r.status == 404 || r.status == 410) return null;
    _check(r, 'read', url);
    final doc = url.split('#').first;
    final Graph g;
    try {
      g = parseTurtle(r.body, base: doc);
    } on TurtleException catch (e) {
      throw PodException('A document in your pod could not be read ($doc): ${e.message}');
    }
    return (graph: g, etag: r.etag, modified: r.lastModified, serverDate: r.date, text: r.body);
  }

  /// PUT Turtle. [ifMatch] = the ETag last read (fails with 412 if it changed);
  /// [create] = only if nothing is there yet. Returns the new ETag.
  Future<({int status, String? etag})> putTurtle(
    String url,
    String turtle, {
    String? ifMatch,
    bool create = false,
  }) async {
    final r = await send(
      'PUT',
      url,
      body: turtle,
      contentType: 'text/turtle',
      headers: {'If-Match': ?ifMatch, if (create && ifMatch == null) 'If-None-Match': '*'},
    );
    if (r.status == 412) return (status: 412, etag: null);
    _check(r, 'save', url);
    var etag = r.etag;
    if (etag == null) {
      final h = await send('HEAD', url);
      etag = h.etag;
    }
    return (status: r.status, etag: etag);
  }

  /// DELETE. A document already gone counts as deleted.
  Future<int> delete(String url, {String? ifMatch}) async {
    final r = await send('DELETE', url, headers: {'If-Match': ?ifMatch});
    if (r.status == 404 || r.status == 410 || r.status == 412) return r.status;
    _check(r, 'delete', url);
    return r.status;
  }

  static void _check(PodResponse r, String what, String url) {
    if (r.ok) return;
    final where = Uri.parse(url).path;
    throw switch (r.status) {
      401 => const PodException('Your pod login has ended. Connect again in Settings.', status: 401),
      403 => PodException('Your pod does not let CardKeep $what $where. Check its sharing settings.', status: 403),
      _ => PodException('Your pod could not $what $where (${r.status}).', status: r.status),
    };
  }
}
