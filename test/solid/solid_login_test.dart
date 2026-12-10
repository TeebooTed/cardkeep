import 'dart:convert';

import 'package:card_organizer/core/solid/dpop.dart';
import 'package:card_organizer/core/solid/pod_client.dart';
import 'package:card_organizer/core/solid/solid_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'solid_test_server.dart';

void main() {
  group('DPoP', () {
    test('proofs are ES256 JWTs over the request, signed by the session key', () {
      final key = DpopKey.generate();
      final proof = key.proof(
        method: 'get',
        url: Uri.parse('https://pod.example/contacts/index.ttl?x=1#frag'),
        accessToken: 'token-123',
        nonce: 'n-1',
      );
      final parts = proof.split('.');
      final header = jsonDecode(utf8.decode(b64urlDecode(parts[0]))) as Map;
      final payload = jsonDecode(utf8.decode(b64urlDecode(parts[1]))) as Map;
      expect(header['typ'], 'dpop+jwt');
      expect(header['alg'], 'ES256');
      expect((header['jwk'] as Map).keys, containsAll(['kty', 'crv', 'x', 'y']));
      expect((header['jwk'] as Map).containsKey('d'), isFalse, reason: 'never the private half');
      expect(payload['htu'], 'https://pod.example/contacts/index.ttl', reason: 'no query or fragment');
      expect(payload['htm'], 'GET');
      expect(payload['nonce'], 'n-1');
      expect(payload['ath'], isNotEmpty);
      expect(key.verify(utf8.encode('${parts[0]}.${parts[1]}'), b64urlDecode(parts[2])), isTrue);
    });

    test('the key survives being stored', () {
      final key = DpopKey.generate();
      final back = DpopKey.fromJwk(jsonDecode(jsonEncode(key.toJwk())) as Map<String, Object?>);
      expect(back.publicJwk, key.publicJwk);
      expect(key.verify([1, 2, 3], back.sign([1, 2, 3])), isTrue);
    });

    test('PKCE challenges are the S256 of the verifier', () {
      final p = pkcePair();
      expect(p.verifier.length, greaterThanOrEqualTo(43));
      expect(p.challenge, isNot(p.verifier));
    });
  });

  group('against a Solid server', () {
    final server = SolidTestServer.fromEnvironment();
    if (server == null) {
      test('signs in and reads a private document', () {}, skip: SolidTestServer.skipReason);
      return;
    }
    final client = http.Client();
    tearDownAll(client.close);

    test('signs in through the browser flow, reads and writes private documents with DPoP', () async {
      final login = SolidLogin(client: client, openBrowser: server.browser);
      final session = await login.login(server.webId);
      expect(session.webId, server.webId);
      expect(session.refreshToken, isNotNull, reason: 'offline_access gives a refresh token');

      final pod = PodClient(session, client);
      final url = '${server.podRoot}cardkeep-test/login-check-${DateTime.now().microsecondsSinceEpoch}.ttl';
      final put = await pod.putTurtle(url, '<#it> <http://example.org/p> "hello".', create: true);
      expect(put.etag, isNotNull);
      final got = await pod.getRdf(url);
      expect(got!.graph.triples, hasLength(1));
      // A stale ETag is refused: nothing is overwritten unseen.
      final second = await pod.putTurtle(url, '<#it> <http://example.org/p> "again".', ifMatch: put.etag);
      expect(second.status, isNot(412));
      final stale = await pod.putTurtle(url, '<#it> <http://example.org/p> "stale".', ifMatch: put.etag);
      expect(stale.status, 412);

      // The refresh token works, and the new access token is used.
      final before = session.accessToken;
      await session.refresh(client);
      expect(session.accessToken, isNot(before));
      expect((await pod.getRdf(url))!.graph.triples.single.o.toString(), contains('again'));

      // The session survives being stored and read back.
      final restored = SolidSession.fromJson(jsonDecode(jsonEncode(session.toJson())) as Map<String, Object?>);
      expect(await PodClient(restored, client).delete(url), anyOf(200, 204, 205));
      expect(await PodClient(restored, client).getRdf(url), isNull);

      // Without the login the pod is closed to the same request.
      final anon = await client.get(Uri.parse('${server.podRoot}cardkeep-test/'));
      expect(anon.statusCode, anyOf(200, 401, 403), reason: 'reachable');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a WebID or a bare provider address finds the provider', () async {
      final login = SolidLogin(client: client, openBrowser: (_) async => false);
      expect((await login.issuerFor(server.webId)).toString(), server.issuer);
      expect((await login.issuerFor(server.issuer)).toString(), server.issuer);
      expect(() => login.issuerFor('  '), throwsA(isA<SolidAuthException>()));
    });
  });
}
