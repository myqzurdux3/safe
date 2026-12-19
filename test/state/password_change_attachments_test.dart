import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/crypto/vault_crypto.dart';
import 'package:safe/model/vault.dart';
import 'package:safe/state/vault_session.dart';
import 'package:safe/storage/vault_store.dart';
import 'package:safe/util/clipboard.dart';

import '../support/session_fixture.dart';

/// Changer de mot de passe ne doit pas rendre les pièces jointes illisibles.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'une pièce jointe se relit après un changement de mot de passe',
    () async {
      final session = await makeUnlockedSession(keys: ['Gmail']);
      final VaultAttachment attachment = await session.attach(
        entryKey: 'Gmail',
        name: 'photo.png',
        mimeType: 'image/png',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
      );
      expect(await session.readAttachment(attachment), [1, 2, 3, 4]);

      await session.changePassword('nouveaumotdepasse');
      final relue = session.vault!.entries.single.attachments.single;
      expect(await session.readAttachment(relue), [1, 2, 3, 4]);

      session.lock();
      await session.unlock('nouveaumotdepasse');
      final rouverte = session.vault!.entries.single.attachments.single;
      expect(await session.readAttachment(rouverte), [1, 2, 3, 4]);
    },
  );

  const ancienId = '0123456789abcdef0123456789abcdef';

  /// Écrit un coffre comme le faisait la version d'avant: blob scellé par la
  /// clef dérivée du mot de passe, sans clef propre.
  Future<void> ancienCoffre(
    VaultStore store,
    MemoryBlobStore blobs, {
    String motDePasseDuBlob = testPassword,
  }) async {
    final crypto = await testCrypto();
    final salt = crypto.newSalt();
    final key = crypto.deriveKey(testPassword, salt, testKdfParams);
    final blobKey = crypto.deriveKey(motDePasseDuBlob, salt, testKdfParams);
    blobs.contents[ancienId] = crypto.sealBytes(
      Uint8List.fromList([7, 8, 9]),
      blobKey,
    );
    final vault = Vault([
      VaultEntry.now(
        key: 'Gmail',
        value: 'v',
        attachments: [
          VaultAttachment(
            id: ancienId,
            name: 'a.bin',
            mimeType: 'application/octet-stream',
            size: 3,
            created: DateTime.utc(2026),
          ),
        ],
      ),
    ]);
    await store.write(crypto.seal(vault, key, salt, testKdfParams));
    key.dispose();
    blobKey.dispose();
  }

  test('une ancienne pièce jointe est convertie au déverrouillage', () async {
    final store = MemoryVaultStore();
    final blobs = MemoryBlobStore();
    await ancienCoffre(store, blobs);
    final session = await makeTestSession(store: store, blobs: blobs);
    await session.unlock(testPassword);

    final convertie = session.vault!.entries.single.attachments.single;
    expect(convertie.contentKey, isNotNull);
    expect(convertie.id, isNot(ancienId));
    expect(blobs.quarantined.keys, [ancienId]);
    await session.changePassword('nouveaumotdepasse');
    expect(await session.readAttachment(convertie), [7, 8, 9]);
  });

  test('la copie d\'avant conversion se restaure avec son contenu', () async {
    final store = MemoryVaultStore();
    final blobs = MemoryBlobStore();
    await ancienCoffre(store, blobs);
    final session = await makeTestSession(store: store, blobs: blobs);
    await session.unlock(testPassword);
    await session.restorePrevious();
    final restauree = session.vault!.entries.single.attachments.single;
    expect(await session.readAttachment(restauree), [7, 8, 9]);
  });

  test('une pièce jointe illisible est signalée et laissée en place', () async {
    final store = MemoryVaultStore();
    final blobs = MemoryBlobStore();
    await ancienCoffre(store, blobs, motDePasseDuBlob: 'un-mot-de-passe-perdu');
    final session = await makeTestSession(store: store, blobs: blobs);
    await session.unlock(testPassword);
    expect(session.unreadableAttachments, {ancienId});
    expect(blobs.contents.keys, [ancienId]);
    final jointe = session.vault!.entries.single.attachments.single;
    await expectLater(
      session.readAttachment(jointe),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('si la conversion échoue, le coffre s\'ouvre quand même', () async {
    final store = MemoryVaultStore();
    final blobs = _DisquePlein();
    await ancienCoffre(store, blobs);
    final session = await makeTestSession(store: store, blobs: blobs);
    await session.unlock(testPassword);
    final jointe = session.vault!.entries.single.attachments.single;
    expect(jointe.id, ancienId);
    expect(await session.readAttachment(jointe), [7, 8, 9]);
    // Changer de mot de passe à cet instant la perdrait: on refuse.
    await expectLater(
      session.changePassword('nouveaumotdepasse'),
      throwsStateError,
    );
    session.lock();
    await session.unlock(testPassword);
  });

  test('une sauvegarde mise en file derrière le changement garde le nouveau '
      'mot de passe', () async {
    final store = GatedVaultStore();
    final session = VaultSession(
      crypto: await testCrypto(),
      storage: store,
      blobs: MemoryBlobStore(),
      clipboard: SecureClipboard(),
      autoLockDelay: const Duration(minutes: 10),
      kdfParams: testKdfParams,
    );
    addTearDown(session.dispose);
    await session.create(testPassword);
    final gate = Completer<void>();
    store.gate = gate;
    final changement = session.changePassword('nouveaumotdepasse');
    while (store.writeOrder.length < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    final sauvegarde = session.save(
      session.vault!.upsert(VaultEntry.now(key: 'banque', value: 's')),
    );
    store.gate = null;
    gate.complete();
    await Future.wait([changement, sauvegarde]);
    session.lock();
    await session.unlock('nouveaumotdepasse');
    expect(session.vault!.entries.single.key, 'banque');
  });

  test(
    'une sauvegarde demandée pendant le changement n\'est pas perdue',
    () async {
      final session = await makeUnlockedSession();
      final changement = session.changePassword('nouveaumotdepasse');
      final sauvegarde = session.save(
        session.vault!.upsert(VaultEntry.now(key: 'banque', value: 's')),
      );
      await Future.wait([changement, sauvegarde]);
      session.lock();
      await session.unlock('nouveaumotdepasse');
      expect(session.vault!.entries.single.key, 'banque');
    },
  );
}

class _DisquePlein extends MemoryBlobStore {
  @override
  Future<void> put(String id, Uint8List bytes) async =>
      throw StateError('disque plein');
}
