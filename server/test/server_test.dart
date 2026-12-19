import 'dart:convert';
import 'dart:io';

import 'package:safe_server/server.dart';
import 'package:safe_server/store.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Store store;
  late SafeServer server;
  late HttpClient client;
  late DateTime now;
  final logs = <String>[];

  final id = 'a' * 32;
  final token = 'b' * 64;
  final blob = 'c' * 32;

  Future<(int, List<int>, HttpHeaders)> call(
    String method,
    String path, {
    String? auth,
    Map<String, String> headers = const {},
    List<int> body = const [],
  }) async {
    final request = await client.open(
      method,
      '127.0.0.1',
      server.port,
      '/v1/vaults$path',
    );
    request.headers.set('authorization', 'Bearer ${auth ?? token}');
    headers.forEach(request.headers.set);
    request.contentLength = body.length;
    request.add(body);
    final response = await request.close();
    final bytes = await response.fold(<int>[], (a, b) => a..addAll(b));
    return (response.statusCode, bytes, response.headers);
  }

  Future<void> start({int max = 1000, int quota = 100000}) async {
    store = Store(dir, quota: quota, now: () => now);
    server = SafeServer(
      store,
      maxBody: 50000,
      limiter: FailureLimiter(max: max, now: () => now),
      log: logs.add,
    );
    await server.start(port: 0);
  }

  Future<int> create({String? invite, String? vault, String? auth}) async {
    final (status, _, _) = await call(
      'POST',
      '',
      auth: auth,
      headers: {
        'x-safe-vault': vault ?? id,
        'x-safe-invite': invite ?? await store.invite(),
      },
      body: [1, 2, 3],
    );
    return status;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('safe_server');
    client = HttpClient();
    now = DateTime.utc(2026, 12, 19);
    logs.clear();
    await start();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    await dir.delete(recursive: true);
  });

  test('créer, lire, remplacer', () async {
    expect(await create(), 201);
    var (status, bytes, headers) = await call('GET', '/$id');
    expect((status, headers.value('etag')), (200, '"1"'));
    expect(bytes, [1, 2, 3]);
    (status, _, headers) = await call(
      'PUT',
      '/$id',
      headers: {'if-match': '"1"'},
      body: [4],
    );
    expect((status, headers.value('etag')), (204, '"2"'));
    (status, _, _) = await call(
      'GET',
      '/$id',
      headers: {'if-none-match': '"2"'},
    );
    expect(status, 304);
  });

  test('une révision dépassée est refusée, et rien ne change', () async {
    await create();
    await call('PUT', '/$id', headers: {'if-match': '1'}, body: [4]);
    expect(
      (await call('PUT', '/$id', headers: {'if-match': '1'}, body: [5])).$1,
      412,
    );
    expect((await call('PUT', '/$id', body: [5])).$1, 428);
    expect((await call('GET', '/$id')).$2, [4]);
  });

  test('dix écritures simultanées: une seule passe', () async {
    await create();
    final codes = await Future.wait([
      for (var i = 0; i < 10; i++)
        call('PUT', '/$id', headers: {'if-match': '1'}, body: [i]),
    ]);
    expect(codes.where((c) => c.$1 == 204), hasLength(1));
    expect(codes.where((c) => c.$1 == 412), hasLength(9));
  });

  test('une invitation ne sert qu\'une fois, même en parallèle', () async {
    final invite = await store.invite();
    final codes = await Future.wait([
      for (var i = 0; i < 5; i++) create(invite: invite, vault: '$i' * 32),
    ]);
    expect(codes.where((c) => c == 201), hasLength(1));
    expect(await store.vaultIds(), hasLength(1));
  });

  test('une invitation fausse ou périmée est refusée', () async {
    expect(await create(invite: 'f' * 40), 403);
    final invite = await store.invite();
    now = now.add(const Duration(days: 8));
    expect(await create(invite: invite), 403);
    await store.sweep();
    expect(Directory('${dir.path}/invites').listSync(), isEmpty);
  });

  test('compte inconnu et mauvais jeton: même réponse partout', () async {
    await create();
    for (final (method, suite) in [
      ('GET', ''),
      ('PUT', ''),
      ('DELETE', ''),
      ('POST', '/wipe'),
      ('GET', '/blobs'),
      ('GET', '/blobs/$blob'),
      ('PUT', '/blobs/$blob'),
      ('DELETE', '/blobs/$blob'),
    ]) {
      final mauvais = await call(
        method,
        '/$id$suite',
        auth: 'd' * 64,
        headers: {'if-match': '1'},
      );
      final inconnu = await call(
        method,
        '/${'e' * 32}$suite',
        headers: {'if-match': '1'},
      );
      expect(mauvais.$1, 404, reason: '$method $suite');
      expect(inconnu.$1, 404);
      expect(mauvais.$2, inconnu.$2);
    }
    expect((await call('GET', '/$id')).$2, [1, 2, 3]);
  });

  test('un compte ne peut pas être recréé par-dessus', () async {
    await create();
    expect(await create(auth: 'd' * 64), 403);
    expect((await call('GET', '/$id')).$1, 200);
  });

  test('les identifiants ne sortent pas du dossier', () async {
    await create();
    for (final faux in ['..%2f..%2fmeta.json', '..', 'A' * 32, 'x']) {
      expect((await call('PUT', '/$id/blobs/$faux', body: [1])).$1, isNot(204));
    }
    expect(
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.path.split('/').last)
          .toSet(),
      {'meta.json', 'vault'},
    );
  });

  test('pièces jointes: écrire, lister, lire, effacer', () async {
    await create();
    expect((await call('PUT', '/$id/blobs/$blob', body: [9])).$1, 204);
    expect(jsonDecode(utf8.decode((await call('GET', '/$id/blobs')).$2)), [
      blob,
    ]);
    expect((await call('GET', '/$id/blobs/$blob')).$2, [9]);
    await call('DELETE', '/$id/blobs/$blob');
    expect((await call('GET', '/$id/blobs/$blob')).$1, 404);
  });

  test('taille et quota sont bornés, sans laisser de temporaire', () async {
    await create();
    expect(
      (await call('PUT', '/$id/blobs/$blob', body: List.filled(50001, 0))).$1,
      413,
    );
    for (var i = 0; i < 3; i++) {
      final (status, _, _) = await call(
        'PUT',
        '/$id/blobs/${'$i' * 32}',
        body: List.filled(40000, 0),
      );
      expect(status, i < 2 ? 204 : 507);
    }
    expect(Directory('${dir.path}/tmp').listSync(), isEmpty);
  });

  test('effacer le compte ne laisse aucun fichier', () async {
    await create();
    await call('PUT', '/$id/blobs/$blob', body: [9]);
    expect((await call('DELETE', '/$id')).$1, 204);
    expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    expect((await call('GET', '/$id')).$1, 404);
  });

  test('l\'ordre d\'effacement détruit les blobs, puis expire', () async {
    await create();
    await call('PUT', '/$id/blobs/$blob', body: [9]);
    final (status, _, headers) = await call(
      'POST',
      '/$id/wipe',
      headers: {'if-match': '1'},
      body: [7, 7],
    );
    expect((status, headers.value('etag')), (204, '"2"'));
    expect((await call('GET', '/$id')).$2, [7, 7]);
    expect((await call('PUT', '/$id', headers: {'if-match': '2'})).$1, 410);
    expect((await call('PUT', '/$id/blobs/$blob', body: [1])).$1, 410);
    expect(Directory('${dir.path}/vaults/$id/blobs').existsSync(), isFalse);

    now = now.add(const Duration(days: 89));
    await store.sweep();
    expect((await call('GET', '/$id')).$1, 200);
    now = now.add(const Duration(days: 2));
    await store.sweep();
    expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('trop d\'échecs bloquent l\'adresse, pour un temps', () async {
    await server.stop();
    await start(max: 3);
    await create();
    for (var i = 0; i < 3; i++) {
      await call('GET', '/$id', auth: 'd' * 64);
    }
    expect((await call('GET', '/$id')).$1, 429);
    now = now.add(const Duration(minutes: 11));
    expect((await call('GET', '/$id')).$1, 200);
  });

  test(
    'ni jeton ni invitation en clair sur le disque, ni au journal',
    () async {
      final invite = await store.invite();
      await create();
      final contenu = [
        for (final f in dir.listSync(recursive: true).whereType<File>())
          '${f.path} ${latin1.decode(f.readAsBytesSync())}',
      ].join();
      expect(contenu, isNot(contains(token)));
      expect(contenu, isNot(contains(invite)));
      // Une panne provoquée: le coffre remplacé par un dossier.
      File('${dir.path}/vaults/$id/vault').deleteSync();
      File('${dir.path}/vaults/$id/vault').writeAsBytesSync([1]);
      expect((await call('GET', '/$id')).$1, 500);
      expect(logs, isNotEmpty);
      expect(logs.join(), isNot(contains(id)));
    },
  );

  test('le dossier est fermé aux autres comptes', () {
    expect(dir.statSync().modeString(), 'rwx------');
  });
}
