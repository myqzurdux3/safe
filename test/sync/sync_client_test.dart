import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/sync/sync_client.dart';
import 'package:safe/sync/sync_key.dart';

import '../support/session_fixture.dart';

void main() {
  late SyncSecrets secrets;
  late Directory dir;

  setUp(() async {
    final sodium = (await testCrypto()).sodium;
    secrets = SyncKey.generate(sodium, 'a.fr').derive(sodium);
    dir = await Directory.systemTemp.createTemp('safe_tls');
  });
  tearDown(() => dir.delete(recursive: true));

  test('un certificat qui n\'est pas de confiance est refusé', () async {
    // Fabriqué à la volée: une clef privée n'a rien à faire dans le dépôt.
    final made = await Process.run('openssl', [
      ...['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1'],
      ...['-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost'],
      ...['-keyout', '${dir.path}/k.pem', '-out', '${dir.path}/c.pem'],
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      SecurityContext()
        ..useCertificateChain('${dir.path}/c.pem')
        ..usePrivateKey('${dir.path}/k.pem'),
    );
    addTearDown(() => server.close(force: true));
    var received = 0;
    server.listen((request) {
      received++;
      request.response.close();
    }, onError: (_) {});
    final client = SyncClient('localhost:${server.port}', secrets);
    addTearDown(client.close);
    await expectLater(client.fetch(), throwsA(isA<HandshakeException>()));
    expect(received, 0);
  });

  Future<SyncClient> devant(void Function(HttpRequest) repondre) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen(repondre);
    final client = SyncClient(
      '127.0.0.1:${server.port}',
      secrets,
      insecureLoopback: true,
    );
    addTearDown(client.close);
    return client;
  }

  test('une redirection n\'est pas suivie', () async {
    final chemins = <String>[];
    final client = await devant((request) {
      chemins.add(request.uri.path);
      request.response
        ..statusCode = 307
        ..headers.set('location', '/ailleurs')
        ..close();
    });
    await expectLater(client.fetch(), throwsA(isA<SyncException>()));
    expect(chemins, hasLength(1));
  });

  test('une réponse démesurée est abandonnée', () async {
    final client = await devant((request) async {
      final bloc = List.filled(1024 * 1024, 0);
      try {
        for (var i = 0; i < 64; i++) {
          request.response.add(bloc);
          await request.response.flush();
        }
        await request.response.close();
      } catch (_) {
        // Le client a raccroché, c'est le but.
      }
    });
    await expectLater(client.fetch(), throwsA(isA<SyncException>()));
  });

  test('la requête ne dit pas quelle application parle', () async {
    String? agent = 'absent';
    final client = await devant((request) {
      agent = request.headers.value('user-agent');
      request.response.close();
    });
    await expectLater(client.fetch(), throwsA(isA<SyncException>()));
    expect(agent, isNull);
  });
}
