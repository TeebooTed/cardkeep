import 'dart:io';

/// A Community Solid Server to test against, from the environment:
///
///   CARDKEEP_SOLID_SERVER=http://localhost:3000/   (the server's base URL)
///   CARDKEEP_SOLID_EMAIL / CARDKEEP_SOLID_PASSWORD / CARDKEEP_SOLID_POD
///
/// `python3 tool/solid_test_server.py setup ...` makes the account; CI does both.
/// Without it the tests that need a server are skipped.
class SolidTestServer {
  final String issuer, email, password, pod;
  const SolidTestServer(this.issuer, this.email, this.password, this.pod);

  static const skipReason = 'No Solid test server (set CARDKEEP_SOLID_SERVER; see test/solid/solid_test_server.dart)';

  static SolidTestServer? fromEnvironment() {
    final e = Platform.environment;
    final base = e['CARDKEEP_SOLID_SERVER'];
    if (base == null || base.isEmpty) return null;
    return SolidTestServer(
      base.endsWith('/') ? base : '$base/',
      e['CARDKEEP_SOLID_EMAIL'] ?? 'alice@example.org',
      e['CARDKEEP_SOLID_PASSWORD'] ?? 's3cret-pass',
      e['CARDKEEP_SOLID_POD'] ?? 'alice',
    );
  }

  String get podRoot => '$issuer$pod/';
  String get webId => '${podRoot}profile/card#me';

  /// The person in the browser: logs in and consents through the server's API,
  /// then calls CardKeep's loopback callback (tool/solid_test_server.py login).
  Future<bool> browser(Uri url) async {
    final p = await Process.start('python3', [
      '-I',
      'tool/solid_test_server.py',
      'login',
      url.toString(),
      email,
      password,
    ]);
    p.stderr.listen(stderr.add);
    return true;
  }
}
