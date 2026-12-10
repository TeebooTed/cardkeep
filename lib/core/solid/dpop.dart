import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:pointycastle/export.dart';
import 'package:uuid/uuid.dart';

/// The key a Solid session's tokens are bound to (DPoP, RFC 9449), and the
/// signed proofs that go with every request. ES256 on P-256.
class DpopKey {
  final ECPrivateKey privateKey;
  final ECPublicKey publicKey;
  DpopKey._(this.privateKey, this.publicKey);

  static final _curve = ECCurve_secp256r1();

  /// A new key pair.
  factory DpopKey.generate() {
    final random = FortunaRandom()
      ..seed(KeyParameter(Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)))));
    final gen = ECKeyGenerator()..init(ParametersWithRandom(ECKeyGeneratorParameters(_curve), random));
    final pair = gen.generateKeyPair();
    return DpopKey._(pair.privateKey, pair.publicKey);
  }

  /// The public half as a JWK, as it goes in every proof's header.
  Map<String, String> get publicJwk {
    final q = publicKey.Q!;
    return {
      'kty': 'EC',
      'crv': 'P-256',
      'x': b64url(_fixed(q.x!.toBigInteger()!)),
      'y': b64url(_fixed(q.y!.toBigInteger()!)),
    };
  }

  /// The whole key as a JWK, for keeping the session between launches.
  Map<String, String> toJwk() => {...publicJwk, 'd': b64url(_fixed(privateKey.d!))};

  factory DpopKey.fromJwk(Map<String, Object?> jwk) {
    BigInt big(String k) => _bigOf(b64urlDecode(jwk[k]! as String));
    final q = _curve.curve.createPoint(big('x'), big('y'));
    return DpopKey._(ECPrivateKey(big('d'), _curve), ECPublicKey(q, _curve));
  }

  /// A DPoP proof for one request. [accessToken] adds its hash (`ath`), which
  /// resource requests need; [nonce] is the server's latest DPoP-Nonce, if any.
  String proof({required String method, required Uri url, String? accessToken, String? nonce, DateTime? now}) {
    final header = {'typ': 'dpop+jwt', 'alg': 'ES256', 'jwk': publicJwk};
    // The request URL without query or fragment (RFC 9449 §4.2).
    final htu = Uri(
      scheme: url.scheme,
      userInfo: url.userInfo,
      host: url.host,
      port: url.hasPort ? url.port : null,
      path: url.path,
    ).toString();
    final payload = {
      'htu': htu,
      'htm': method.toUpperCase(),
      'jti': const Uuid().v4(),
      'iat': (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000,
      if (accessToken != null) 'ath': b64url(hash.sha256.convert(utf8.encode(accessToken)).bytes),
      'nonce': ?nonce,
    };
    final input = '${b64url(utf8.encode(jsonEncode(header)))}.${b64url(utf8.encode(jsonEncode(payload)))}';
    return '$input.${b64url(sign(utf8.encode(input)))}';
  }

  /// ES256: an ECDSA signature over SHA-256, as raw r || s (64 bytes).
  Uint8List sign(List<int> data) {
    final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
      ..init(true, PrivateKeyParameter<ECPrivateKey>(privateKey));
    final sig = signer.generateSignature(Uint8List.fromList(data)) as ECSignature;
    return Uint8List.fromList([..._fixed(sig.r), ..._fixed(sig.s)]);
  }

  /// Checks an ES256 signature made by [sign] (tests, and the proofs' self-check).
  bool verify(List<int> data, List<int> signature) {
    if (signature.length != 64) return false;
    final verifier = ECDSASigner(SHA256Digest())..init(false, PublicKeyParameter<ECPublicKey>(publicKey));
    return verifier.verifySignature(
      Uint8List.fromList(data),
      ECSignature(_bigOf(signature.sublist(0, 32)), _bigOf(signature.sublist(32))),
    );
  }

  static Uint8List _fixed(BigInt v) {
    final out = Uint8List(32);
    var x = v;
    for (var k = 31; k >= 0; k--) {
      out[k] = (x & BigInt.from(0xff)).toInt();
      x >>= 8;
    }
    return out;
  }

  static BigInt _bigOf(List<int> bytes) => bytes.fold(BigInt.zero, (a, b) => (a << 8) | BigInt.from(b));
}

String b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

List<int> b64urlDecode(String s) => base64Url.decode(s.padRight((s.length + 3) ~/ 4 * 4, '='));

/// PKCE (RFC 7636): a random verifier and its S256 challenge.
({String verifier, String challenge}) pkcePair() {
  final r = Random.secure();
  final verifier = b64url(List.generate(48, (_) => r.nextInt(256)));
  return (verifier: verifier, challenge: b64url(hash.sha256.convert(ascii.encode(verifier)).bytes));
}

/// A random URL-safe string (state, and the like).
String randomToken([int bytes = 24]) => b64url(List.generate(bytes, (_) => Random.secure().nextInt(256)));
