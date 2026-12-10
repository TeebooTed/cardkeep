import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'dpop.dart';
import 'rdf.dart';

const solidNs = 'http://www.w3.org/ns/solid/terms#';
const pimNs = 'http://www.w3.org/ns/pim/space#';

class SolidAuthException implements Exception {
  final String message;
  const SolidAuthException(this.message);
  @override
  String toString() => message;
}

/// A signed-in Solid session: DPoP-bound tokens, refreshed as they run out.
/// Everything needed to carry on after a restart is in [toJson].
class SolidSession {
  final String issuer;
  final String tokenEndpoint;
  final String clientId;
  final String? clientSecret;
  final String webId;
  final DpopKey key;
  String accessToken;
  String? refreshToken;
  DateTime expiresAt;

  /// The server's latest DPoP nonce, per origin, sent back on the next proof.
  final nonces = <String, String>{};

  SolidSession({
    required this.issuer,
    required this.tokenEndpoint,
    required this.clientId,
    required this.webId,
    required this.key,
    required this.accessToken,
    required this.expiresAt,
    this.clientSecret,
    this.refreshToken,
  });

  bool get expiresSoon => DateTime.now().isAfter(expiresAt.subtract(const Duration(seconds: 60)));

  Map<String, Object?> toJson() => {
    'issuer': issuer,
    'token_endpoint': tokenEndpoint,
    'client_id': clientId,
    'client_secret': clientSecret,
    'web_id': webId,
    'dpop_jwk': key.toJwk(),
    'access_token': accessToken,
    'refresh_token': refreshToken,
    'expires_at': expiresAt.millisecondsSinceEpoch,
  };

  factory SolidSession.fromJson(Map<String, Object?> j) => SolidSession(
    issuer: j['issuer']! as String,
    tokenEndpoint: j['token_endpoint']! as String,
    clientId: j['client_id']! as String,
    clientSecret: j['client_secret'] as String?,
    webId: j['web_id']! as String,
    key: DpopKey.fromJwk((j['dpop_jwk']! as Map).cast<String, Object?>()),
    accessToken: j['access_token']! as String,
    refreshToken: j['refresh_token'] as String?,
    expiresAt: DateTime.fromMillisecondsSinceEpoch(j['expires_at']! as int),
  );

  /// Gets new tokens with the refresh token. Throws when the login has ended
  /// (revoked, expired), and the person has to sign in again.
  Future<void> refresh(http.Client client) async {
    final rt = refreshToken;
    if (rt == null) throw const SolidAuthException('The pod login has ended. Connect again.');
    final tokens = await _tokenRequest(client, this, Uri.parse(tokenEndpoint), {
      'grant_type': 'refresh_token',
      'refresh_token': rt,
      if (clientSecret == null) 'client_id': clientId,
    });
    accessToken = tokens['access_token']! as String;
    refreshToken = tokens['refresh_token'] as String? ?? rt;
    expiresAt = DateTime.now().add(Duration(seconds: (tokens['expires_in'] as num?)?.toInt() ?? 300));
  }
}

/// Signs in to a Solid identity provider the way a desktop app should (RFC 8252):
/// the system browser opens the provider's own page, and a one-off server on
/// 127.0.0.1 receives the answer. Authorization code with PKCE, dynamic client
/// registration, DPoP-bound tokens, `offline_access` for a refresh token.
class SolidLogin {
  final http.Client client;

  /// Opens a URL in the person's browser. Tests answer it without a browser.
  final Future<bool> Function(Uri url) openBrowser;

  /// The name the provider shows on its consent page.
  final String clientName;

  SolidLogin({required this.client, required this.openBrowser, this.clientName = 'CardKeep'});

  /// Finds the identity provider for what the person typed: a WebID (its profile
  /// names the provider) or the provider's own address.
  Future<Uri> issuerFor(String input) async {
    var text = input.trim();
    if (text.isEmpty) throw const SolidAuthException('Type your WebID or your pod provider.');
    if (!text.contains('://')) text = 'https://$text';
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) throw SolidAuthException('"$input" is not a web address.');
    // A WebID: read its profile for solid:oidcIssuer.
    if (uri.hasFragment || (uri.path.length > 1 && !uri.path.endsWith('/'))) {
      try {
        final r = await client.get(uri, headers: {'Accept': 'text/turtle'}).timeout(const Duration(seconds: 15));
        if (r.statusCode == 200) {
          final doc = uri.removeFragment().toString();
          final g = parseTurtle(utf8.decode(r.bodyBytes), base: doc);
          final me = Iri(uri.hasFragment ? uri.toString() : '$doc#me');
          final issuer =
              g.text(me, '${solidNs}oidcIssuer') ??
              g.triples.where((t) => t.p.value == '${solidNs}oidcIssuer').map((t) => (t.o as Iri).value).firstOrNull;
          if (issuer != null) return Uri.parse(issuer);
        }
      } on TurtleException {
        // Not a profile: try it as a provider below.
      } on TimeoutException {
        throw SolidAuthException('${uri.host} did not answer.');
      } on SocketException {
        throw SolidAuthException('Could not reach ${uri.host}. Check the address and your connection.');
      }
    }
    return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: '/');
  }

  Future<Map<String, Object?>> _config(Uri issuer) async {
    final url = issuer.resolve('/.well-known/openid-configuration');
    final http.Response r;
    try {
      r = await client.get(url).timeout(const Duration(seconds: 15));
    } on Exception {
      throw SolidAuthException('Could not reach ${issuer.host}. Check the address and your connection.');
    }
    if (r.statusCode != 200) throw SolidAuthException('${issuer.host} is not a Solid identity provider.');
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, Object?>;
    for (final k in ['authorization_endpoint', 'token_endpoint']) {
      if (j[k] is! String) throw SolidAuthException('${issuer.host} is not a Solid identity provider.');
    }
    if (j['registration_endpoint'] is! String) {
      throw SolidAuthException('${issuer.host} does not let apps register, so CardKeep cannot sign in there.');
    }
    return j;
  }

  /// Runs the whole sign-in. [cancel] completes to give up (the person closed the
  /// dialog); [timeout] gives up on its own.
  Future<SolidSession> login(
    String input, {
    Future<void>? cancel,
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final issuer = await issuerFor(input);
    final config = await _config(issuer);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirect = 'http://127.0.0.1:${server.port}/callback';
      final reg = await client.post(
        Uri.parse(config['registration_endpoint']! as String),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'client_name': clientName,
          'application_type': 'native',
          'redirect_uris': [redirect],
          'grant_types': ['authorization_code', 'refresh_token'],
          'response_types': ['code'],
          'token_endpoint_auth_method': 'none',
          'id_token_signed_response_alg': 'ES256',
          'scope': 'openid webid offline_access',
        }),
      );
      if (reg.statusCode != 201 && reg.statusCode != 200) {
        throw SolidAuthException('${issuer.host} would not register CardKeep (${reg.statusCode}).');
      }
      final client0 = jsonDecode(utf8.decode(reg.bodyBytes)) as Map<String, Object?>;
      final clientId = client0['client_id']! as String;
      final clientSecret = client0['client_secret'] as String?;

      final pkce = pkcePair();
      final state = randomToken();
      final authorize = Uri.parse(config['authorization_endpoint']! as String).replace(
        queryParameters: {
          'response_type': 'code',
          'client_id': clientId,
          'redirect_uri': redirect,
          'scope': 'openid webid offline_access',
          'code_challenge': pkce.challenge,
          'code_challenge_method': 'S256',
          'state': state,
          // offline_access (a refresh token) needs the consent page.
          'prompt': 'consent',
        },
      );

      final code = Completer<String>();
      final sub = server.listen((req) async {
        final q = req.uri.queryParameters;
        if (req.uri.path != '/callback') {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        final ok = q['state'] == state && q['code'] != null;
        req.response.headers.contentType = ContentType.html;
        req.response.write(
          _page(
            ok ? 'You are signed in' : 'Sign-in did not finish',
            ok
                ? 'CardKeep is connecting to your pod. You can close this tab.'
                : (q['error_description'] ?? q['error'] ?? 'Try again from CardKeep.'),
          ),
        );
        await req.response.close();
        if (code.isCompleted) return;
        if (ok) {
          code.complete(q['code']);
        } else if (q['state'] == state) {
          code.completeError(SolidAuthException(q['error_description'] ?? 'The pod provider did not sign you in.'));
        }
      });
      try {
        if (!await openBrowser(authorize)) throw const SolidAuthException('Could not open your browser.');
        final got = await Future.any([
          code.future,
          if (cancel != null) cancel.then((_) => throw const SolidAuthException('Cancelled.')),
          Future<String>.delayed(timeout, () => throw const SolidAuthException('Sign-in took too long. Try again.')),
        ]);
        final key = DpopKey.generate();
        final partial = SolidSession(
          issuer: issuer.toString(),
          tokenEndpoint: config['token_endpoint']! as String,
          clientId: clientId,
          clientSecret: clientSecret,
          webId: '',
          key: key,
          accessToken: '',
          expiresAt: DateTime.now(),
        );
        final tokens = await _tokenRequest(client, partial, Uri.parse(partial.tokenEndpoint), {
          'grant_type': 'authorization_code',
          'code': got,
          'redirect_uri': redirect,
          'code_verifier': pkce.verifier,
          if (clientSecret == null) 'client_id': clientId,
        });
        final webId = _webIdOf(tokens['id_token'] as String?);
        if (webId == null) throw SolidAuthException('${issuer.host} did not say which WebID signed in.');
        return SolidSession(
          issuer: partial.issuer,
          tokenEndpoint: partial.tokenEndpoint,
          clientId: clientId,
          clientSecret: clientSecret,
          webId: webId,
          key: key,
          accessToken: tokens['access_token']! as String,
          refreshToken: tokens['refresh_token'] as String?,
          expiresAt: DateTime.now().add(Duration(seconds: (tokens['expires_in'] as num?)?.toInt() ?? 300)),
        );
      } finally {
        await sub.cancel();
      }
    } finally {
      await server.close(force: true);
    }
  }

  static String? _webIdOf(String? idToken) {
    if (idToken == null) return null;
    final parts = idToken.split('.');
    if (parts.length < 2) return null;
    final claims = jsonDecode(utf8.decode(b64urlDecode(parts[1]))) as Map<String, Object?>;
    final webid = claims['webid'] ?? claims['sub'];
    return webid is String && webid.startsWith('http') ? webid : null;
  }

  static String _page(String title, String text) =>
      '<!doctype html><meta charset="utf-8"><title>CardKeep</title>'
      '<body style="font-family:system-ui,sans-serif;background:#F7F4ED;color:#24231F;display:grid;place-items:center;height:90vh">'
      '<div style="text-align:center"><h1 style="font-weight:600">$title</h1><p>${const HtmlEscape().convert(text)}</p></div>';
}

/// A token-endpoint request with a DPoP proof, retried once with the server's
/// nonce when it asks for one.
Future<Map<String, Object?>> _tokenRequest(
  http.Client client,
  SolidSession s,
  Uri endpoint,
  Map<String, String> form,
) async {
  for (var attempt = 0; attempt < 2; attempt++) {
    final headers = {
      'Content-Type': 'application/x-www-form-urlencoded',
      'DPoP': s.key.proof(method: 'POST', url: endpoint, nonce: s.nonces[endpoint.origin]),
      if (s.clientSecret != null)
        'Authorization':
            'Basic ${base64.encode(utf8.encode('${Uri.encodeComponent(s.clientId)}:${Uri.encodeComponent(s.clientSecret!)}'))}',
    };
    final r = await client.post(endpoint, headers: headers, body: form).timeout(const Duration(seconds: 20));
    final nonce = r.headers['dpop-nonce'];
    if (nonce != null) s.nonces[endpoint.origin] = nonce;
    final body = r.body.isEmpty ? <String, Object?>{} : jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, Object?>;
    if (r.statusCode == 200) return body;
    if (body['error'] == 'use_dpop_nonce' && attempt == 0) continue;
    if (body['error'] == 'invalid_grant') throw const SolidAuthException('The pod login has ended. Connect again.');
    throw SolidAuthException('The pod provider refused the sign-in (${body['error'] ?? r.statusCode}).');
  }
  throw const SolidAuthException('The pod provider refused the sign-in.');
}
