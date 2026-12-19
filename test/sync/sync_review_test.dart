import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/model/vault.dart';
import 'package:safe/state/vault_session.dart';
import 'package:safe/storage/blob_store.dart';
import 'package:safe/storage/vault_file.dart';
import 'package:safe/sync/sync_client.dart';
import 'package:safe/sync/sync_crypto.dart';
import 'package:safe/sync/sync_engine.dart';
import 'package:safe/sync/sync_key.dart';
import 'package:safe/sync/sync_state.dart';
import 'package:safe/sync/sync_store.dart';
import 'package:safe/util/clipboard.dart';

import '../support/session_fixture.dart';
import '../support/sync_fixture.dart';

/// Les six défauts trouvés par la revue de sécurité, un test chacun.
class _FullDisk extends VaultFile {
  _FullDisk(super.directory);

  bool full = false;

  @override
  Future<void> write(Uint8List bytes, {bool keepPrevious = true}) {
    if (full) {
      throw const FileSystemException('Plus de place');
    }
    return super.write(bytes, keepPrevious: keepPrevious);
  }
}

class _StuckSync extends SyncFile {
  _StuckSync(super.directory);

  bool stuck = false;

  @override
  Future<void> commitNext() {
    if (stuck) {
      throw const FileSystemException('Renommage refusé');
    }
    return super.commitNext();
  }
}

void main() {
  late TestServer server;
  setUp(() async => server = await TestServer.start());

  Future<void> put(Device d, String key, String value) => d.session.mutate(
    (v) => v.upsert(
      VaultEntry.now(
        key: key,
        value: value,
        attachments: v.find(key)?.attachments ?? const [],
      ),
    ),
  );

  Future<(Device, Device, String)> pair() async {
    final a = await Device.start();
    await a.session.create(testPassword);
    await put(a, 'gmail', 'un');
    final key = await a.engine.setUp(server.host, await server.store.invite());
    final b = await Device.start();
    await b.engine.join(key, testPassword);
    expect(b.engine.status, SyncStatus.upToDate);
    return (a, b, key);
  }

  Future<(SyncClient, SyncCrypto)> keyHolder(String key) async {
    final crypto = await testCrypto();
    final secrets = SyncKey.parse(crypto.sodium, key).derive(crypto.sodium);
    return (
      SyncClient(server.host, secrets, insecureLoopback: true),
      SyncCrypto(crypto, secrets),
    );
  }

  test('la clef longue seule ne fait pas revenir en arrière', () async {
    final (a, b, key) = await pair();
    final (client, outer) = await keyHolder(key);
    final (first, old) = (await client.fetch())!;
    final inner = outer.openVault(old, first);
    await put(a, 'gmail', 'NOUVEAU');
    await put(a, 'banque', 'x');
    await a.engine.syncNow();
    await b.engine.syncNow();
    final (last, _) = (await client.fetch())!;
    await client.publish(last, outer.sealVault(inner, last + 1));
    await a.engine.syncNow();
    await b.engine.syncNow();
    for (final d in [a, b]) {
      expect(d.content, {'gmail': 'NOUVEAU', 'banque': 'x'});
      expect(d.engine.status, SyncStatus.rejected);
    }
  });

  test('une sauvegarde du serveur restaurée ne supprime rien', () async {
    final (a, b, _) = await pair();
    final backup = server.vault.readAsBytesSync();
    await put(b, 'banque', 'x');
    await b.engine.syncNow();
    server.vault.writeAsBytesSync(backup);
    await put(a, 'n1', '1');
    await a.engine.syncNow();
    await put(a, 'n2', '2');
    await a.engine.syncNow();
    await b.engine.syncNow();
    await a.engine.syncNow();
    const all = {'gmail': 'un', 'banque': 'x', 'n1': '1', 'n2': '2'};
    expect(b.content, all);
    expect(a.content, all);
  });

  test('rejoindre à nouveau, interrompu, ne supprime rien ailleurs', () async {
    final (a, _, key) = await pair();
    final crypto = await testCrypto();
    final dir = await Directory.systemTemp.createTemp('safe-review');
    addTearDown(() => dir.delete(recursive: true));
    final storage = _FullDisk(dir);
    final session = VaultSession(
      crypto: crypto,
      storage: storage,
      blobs: BlobFileStore(Directory('${dir.path}/blobs')),
      clipboard: SecureClipboard(),
      autoLockDelay: const Duration(minutes: 10),
      kdfParams: testKdfParams,
      sync: SyncFile(dir),
    );
    final engine = SyncEngine(
      session: session,
      crypto: crypto,
      debounce: const Duration(hours: 1),
      connect: (host, secrets) =>
          SyncClient(host, secrets, insecureLoopback: true),
    );
    addTearDown(() {
      engine.dispose();
      session.dispose();
    });
    await engine.join(key, testPassword);
    await engine.disconnect();
    await put(a, 'banque', 'x');
    await a.engine.syncNow();
    storage.full = true;
    await expectLater(engine.join(key, testPassword), throwsA(anything));
    storage.full = false;
    session.lock();
    await session.unlock(testPassword);
    await engine.syncNow();
    await a.engine.syncNow();
    expect(a.content, {'gmail': 'un', 'banque': 'x'});
    expect(await SyncFile(dir).readNext(), isNull);
  });

  group('un disque qui résiste ne fait pas perdre la clef longue', () {
    late _FullDisk storage;
    late _StuckSync sync;
    late VaultSession session;
    final state = SyncState(key: 'la clef', revision: 3, base: Vault.empty);

    setUp(() async {
      final dir = await Directory.systemTemp.createTemp('safe-review');
      storage = _FullDisk(dir);
      sync = _StuckSync(dir);
      session = VaultSession(
        crypto: await testCrypto(),
        storage: storage,
        blobs: BlobFileStore(Directory('${dir.path}/blobs')),
        clipboard: SecureClipboard(),
        autoLockDelay: const Duration(minutes: 10),
        kdfParams: testKdfParams,
        sync: sync,
      );
      addTearDown(() async {
        session.dispose();
        await dir.delete(recursive: true);
      });
      await session.create(testPassword);
      await session.updateSync((_) => state);
    });

    test('import raté', () async {
      final other = await storage.read();
      storage.full = true;
      await expectLater(session.replaceVault(other), throwsA(anything));
      storage.full = false;
      expect((await session.readSync())?.key, 'la clef');
    });

    test('état non mis en place après un changement de mot de passe', () async {
      sync.stuck = true;
      await session.changePassword('un autre mot de passe');
      sync.stuck = false;
      await session.mutate(
        (v) => v.upsert(VaultEntry.now(key: 'k', value: 'v')),
      );
      session.lock();
      await session.unlock('un autre mot de passe');
      expect((await session.readSync())?.key, 'la clef');
      expect(session.vault!.find('k')?.value, 'v');
    });
  });

  test('un effacement avorté ne sert pas plus tard', () async {
    final (a, b, _) = await pair();
    final good = server.vault.readAsBytesSync();
    final meta = File('${server.account.path}/meta.json');
    final goodMeta = meta.readAsBytesSync();
    // Le serveur annonce la révision 1000, garde l'ordre, et coupe.
    final lie = Uint8List.fromList(good);
    ByteData.sublistView(lie).setUint64(0, 1000);
    server.vault.writeAsBytesSync(lie);
    a.faults.calls = 0;
    a.faults.cutAfter = 2;
    await expectLater(
      a.engine.eraseEverywhere(testPassword),
      throwsA(anything),
    );
    a.faults.reset();
    final kept = server.vault.readAsBytesSync().sublist(8);
    meta.writeAsBytesSync(goodMeta);
    Directory('${server.account.path}/blobs').createSync();
    server.vault.writeAsBytesSync(good);
    await put(a, 'plus-tard', 'v');
    await a.engine.syncNow();
    await b.engine.syncNow();
    final header = Uint8List(8);
    ByteData.sublistView(header).setUint64(0, 1001);
    server.vault.writeAsBytesSync([...header, ...kept]);
    await a.engine.syncNow();
    await b.engine.syncNow();
    for (final d in [a, b]) {
      expect(d.session.isUnlocked, isTrue);
      expect(d.content, {'gmail': 'un', 'plus-tard': 'v'});
    }
  });

  test('un ordre authentique mais dépassé n\'efface plus', () async {
    final (a, b, _) = await pair();
    final good = server.vault.readAsBytesSync();
    final meta = File('${server.account.path}/meta.json');
    final goodMeta = meta.readAsBytesSync();
    a.faults.calls = 0;
    a.faults.cutAfter = 2;
    await expectLater(
      a.engine.eraseEverywhere(testPassword),
      throwsA(isA<OrderUncertainException>()),
    );
    a.faults.reset();
    expect(a.session.isUnlocked, isTrue);
    final order = server.vault.readAsBytesSync();
    meta.writeAsBytesSync(goodMeta);
    Directory('${server.account.path}/blobs').createSync();
    server.vault.writeAsBytesSync(good);
    for (final n in ['1', '2']) {
      await put(a, 'n', n);
      await a.engine.syncNow();
    }
    await b.engine.syncNow();
    // Le même ordre, renuméroté par le serveur.
    ByteData.sublistView(order).setUint64(0, 50);
    server.vault.writeAsBytesSync(order);
    await a.engine.syncNow();
    await b.engine.syncNow();
    expect(a.content, {'gmail': 'un', 'n': '2'});
    expect(b.content, {'gmail': 'un', 'n': '2'});
  });

  test('un effacement sans confirmation se reprend', () async {
    final (a, b, _) = await pair();
    a.faults.calls = 0;
    a.faults.cutAfter = 2;
    await expectLater(
      a.engine.eraseEverywhere(testPassword),
      throwsA(isA<OrderUncertainException>()),
    );
    a.faults.reset();
    await a.engine.eraseEverywhere(testPassword);
    await b.engine.syncNow();
    expect(a.files, isEmpty);
    expect(b.files, isEmpty);
  });

  test('supprimer un doublon garde la pièce jointe de l\'autre', () async {
    final (a, b, _) = await pair();
    await a.session.attach(
      entryKey: 'gmail',
      name: 'f',
      mimeType: 'x/y',
      bytes: Uint8List.fromList([1, 2]),
    );
    await a.engine.syncNow();
    await b.engine.syncNow();
    await put(a, 'gmail', 'deux');
    await b.session.mutate((v) {
      final entry = v.find('gmail')!;
      return v
          .remove('gmail')
          .upsert(
            VaultEntry.now(
              key: 'google',
              value: entry.value,
              attachments: entry.attachments,
            ),
          );
    });
    await b.engine.syncNow();
    await a.engine.syncNow();
    await b.engine.syncNow();
    await b.engine.disconnect();
    await b.session.deleteEntry('gmail');
    final kept = b.session.vault!.find('google')!.attachments.single;
    expect(await b.session.readAttachment(kept), [1, 2]);
  });

  test('un faux ordre déjà en place n\'est pas un succès', () async {
    final (a, _, key) = await pair();
    final (client, _) = await keyHolder(key);
    final (revision, _) = (await client.fetch())!;
    await client.wipe(revision, Uint8List(1024));
    await expectLater(
      a.engine.eraseEverywhere(testPassword),
      throwsA(isA<OrderUndeliverableException>()),
    );
    expect(a.content, {'gmail': 'un'});
  });
}
