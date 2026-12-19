import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/crypto/vault_crypto.dart';
import 'package:safe/model/vault.dart';
import 'package:safe/storage/vault_file.dart';
import 'package:safe/storage/vault_transfer.dart';
import 'package:safe/sync/sync_client.dart';
import 'package:safe/sync/sync_engine.dart';
import 'package:safe/sync/sync_key.dart';

import '../support/session_fixture.dart';
import '../support/sync_fixture.dart';

void main() {
  late TestServer server;

  setUp(() async => server = await TestServer.start());

  Future<void> ecrire(Device d, String key, String value) =>
      d.session.mutate((v) {
        final old = v.find(key);
        return v.upsert(
          VaultEntry.now(
            key: key,
            value: value,
            attachments: old?.attachments ?? const [],
          ),
        );
      });

  Future<void> joindre(Device d, String key, List<int> bytes) =>
      d.session.attach(
        entryKey: key,
        name: 'secret-$key.bin',
        mimeType: 'application/octet-stream',
        bytes: Uint8List.fromList(bytes),
      );

  Future<List<int>> lire(Device d, String key) =>
      d.session.readAttachment(d.session.vault!.find(key)!.attachments.single);

  Future<(Device, String)> premier() async {
    final a = await Device.start();
    await a.session.create(testPassword);
    await ecrire(a, 'gmail', 'un');
    await joindre(a, 'gmail', [1, 2, 3]);
    final cle = await a.engine.setUp(server.host, await server.store.invite());
    expect(a.engine.status, SyncStatus.upToDate);
    return (a, cle);
  }

  Future<(Device, Device)> deux() async {
    final (a, cle) = await premier();
    final b = await Device.start();
    await b.engine.join(cle, testPassword);
    expect(b.engine.status, SyncStatus.upToDate);
    return (a, b);
  }

  Future<void> sync(
    Device d, [
    SyncStatus attendu = SyncStatus.upToDate,
  ]) async {
    await d.engine.syncNow();
    expect(d.engine.status, attendu);
  }

  test('sans activation, aucune connexion', () async {
    final a = await Device.start();
    await a.session.create(testPassword);
    await ecrire(a, 'x', 'y');
    await a.engine.syncNow();
    expect(a.client, isNull);
    expect(a.engine.status, SyncStatus.off);
  });

  test('un appareil neuf reçoit le coffre et ses pièces jointes', () async {
    final (_, b) = await deux();
    expect(b.content, {'gmail': 'un'});
    expect(await lire(b, 'gmail'), [1, 2, 3]);
  });

  test('les modifications passent dans les deux sens', () async {
    final (a, b) = await deux();
    await ecrire(a, 'a', '1');
    await ecrire(b, 'b', '2');
    await sync(a);
    await sync(b);
    await sync(a);
    expect(a.content, {'gmail': 'un', 'a': '1', 'b': '2'});
    expect(b.content, a.content);
  });

  test('la suppression d\'une fiche emporte son blob partout', () async {
    final (a, b) = await deux();
    await a.session.deleteEntry('gmail');
    await sync(a);
    await sync(b);
    expect(b.content, isEmpty);
    expect(server.files.where((f) => f.path.contains('/blobs/')), isEmpty);
    expect(b.files.where((f) => f.path.contains('/blobs/')), isEmpty);
  });

  test('supprimée ici, modifiée là-bas: la modification et sa pièce jointe '
      'survivent', () async {
    final (a, b) = await deux();
    await a.session.deleteEntry('gmail');
    await ecrire(b, 'gmail', 'deux');
    await sync(a);
    await sync(b);
    await sync(a);
    expect(a.content, {'gmail': 'deux'});
    expect(await lire(a, 'gmail'), [1, 2, 3]);
  });

  test('publication concurrente: rien n\'est perdu', () async {
    final (a, b) = await deux();
    await ecrire(a, 'gmail', 'de a');
    await ecrire(b, 'gmail', 'de b');
    a.faults.beforePublish = () => sync(b);
    await sync(a);
    await sync(b);
    expect(a.content, b.content);
    expect(a.content.values, containsAll(['de a', 'de b']));
  });

  test('rejoindre avec un coffre déjà rempli réunit les deux', () async {
    final (a, cle) = await premier();
    final b = await Device.start();
    await b.session.create('un-autre-mot-de-passe');
    await ecrire(b, 'banque', 'b');
    await ecrire(b, 'gmail', 'autre');
    await joindre(b, 'banque', [9]);

    await expectLater(
      b.engine.join(cle, 'un-autre-mot-de-passe'),
      throwsA(isA<WrongPasswordException>()),
    );
    expect(b.content, {'banque': 'b', 'gmail': 'autre'});

    await b.engine.join(cle, testPassword);
    await sync(a);
    expect(a.content, b.content);
    expect(a.content.values, containsAll(['un', 'autre', 'b']));
    expect(await lire(a, 'banque'), [9]);
    // Le mot de passe de cet appareil est désormais celui du coffre partagé.
    b.session.lock();
    await expectLater(
      b.session.unlock('un-autre-mot-de-passe'),
      throwsA(isA<WrongPasswordException>()),
    );
    await b.session.unlock(testPassword);
    expect(b.content, hasLength(3));
  });

  test(
    'la clef longue seule, ou le mot de passe seul, n\'ouvre rien',
    () async {
      final (_, cle) = await premier();
      final b = await Device.start();
      await expectLater(
        b.engine.join(cle, 'mauvais-mot-de-passe'),
        throwsA(isA<WrongPasswordException>()),
      );
      expect(b.files, isEmpty);
    },
  );

  test('mot de passe changé: l\'autre appareil le demande', () async {
    final (a, b) = await deux();
    await a.session.changePassword('nouveaumotdepasse');
    await ecrire(a, 'a', '1');
    await sync(a);

    await ecrire(b, 'b', '2');
    await sync(b, SyncStatus.needsPassword);
    expect(b.content, {'gmail': 'un', 'b': '2'});
    await expectLater(
      b.engine.submitPassword('toujours-pas-le-bon'),
      throwsA(isA<WrongPasswordException>()),
    );
    await b.engine.submitPassword('nouveaumotdepasse');
    expect(b.engine.status, SyncStatus.upToDate);
    await sync(a);
    expect(a.content, {'gmail': 'un', 'a': '1', 'b': '2'});
    expect(b.content, a.content);
    b.session.lock();
    await b.session.unlock('nouveaumotdepasse');
  });

  test('mot de passe changé ici pendant que l\'autre publiait', () async {
    final (a, b) = await deux();
    await ecrire(b, 'b', '2');
    await sync(b);
    await a.session.changePassword('nouveaumotdepasse');
    a.session.lock();
    await a.session.unlock('nouveaumotdepasse');
    await sync(a);
    expect(a.content, {'gmail': 'un', 'b': '2'});
    await sync(b, SyncStatus.needsPassword);
  });

  test('importer un coffre déconnecte l\'appareil', () async {
    final (a, b) = await deux();
    final transfer = VaultTransfer(
      crypto: await testCrypto(),
      storage: VaultFile(a.directory),
      session: a.session,
    );
    final autre = await Device.start();
    await autre.session.create('motdepasse-importe');
    await transfer.importBytes(
      await VaultFile(autre.directory).read(),
      'motdepasse-importe',
    );
    await a.session.unlock('motdepasse-importe');
    await a.engine.syncNow();
    expect(a.engine.status, SyncStatus.off);
    await sync(b);
    expect(b.content, {'gmail': 'un'});
  });

  test('l\'export ne contient pas la clef longue', () async {
    final (a, cle) = await premier();
    final exporte = (await testCrypto()).open(
      await VaultFile(a.directory).read(),
      testPassword,
    );
    expect(utf8.decode(exporte.toBytes()), isNot(contains(cle)));
  });

  test('invitation fausse: rien n\'est connecté', () async {
    final a = await Device.start();
    await a.session.create(testPassword);
    await expectLater(
      a.engine.setUp(server.host, 'fausse'),
      throwsA(isA<SyncException>()),
    );
    expect(a.engine.status, SyncStatus.off);
    expect(a.files.any((f) => f.path.contains('sync.safe')), isFalse);
  });

  group('coupures', () {
    for (final apres in [false, true]) {
      test('à chaque étape, ${apres ? 'après' : 'avant'} l\'appel', () async {
        for (var n = 1; n <= 8; n++) {
          final (a, b) = await deux();
          await ecrire(a, 'a', '$n');
          await a.session.deleteEntry('gmail');
          await joindre(a, 'a', [n]);
          await ecrire(b, 'b', '$n');
          await sync(b);
          a.faults.calls = 0;
          if (apres) {
            a.faults.cutAfter = n;
          } else {
            a.faults.cutBefore = n;
          }
          await a.engine.syncNow();
          a.faults.reset();
          // Verrouiller et rouvrir: ce que garde le disque doit suffire.
          a.session.lock();
          await a.session.unlock(testPassword);
          await sync(a);
          await sync(b);
          expect(a.content, {'a': '$n', 'b': '$n'}, reason: 'étape $n');
          expect(b.content, a.content);
          expect(await lire(b, 'a'), [n]);
          expect(
            server.files.where((f) => f.path.contains('/blobs/')),
            hasLength(1),
            reason: 'un blob inutile reste sur le serveur, étape $n',
          );
          await a.engine.eraseServer();
        }
      });
    }

    test('à la création: le compte n\'est pas orphelin', () async {
      for (var n = 1; n <= 4; n++) {
        for (final apres in [false, true]) {
          final a = await Device.start();
          await a.session.create(testPassword);
          await ecrire(a, 'x', 'y');
          await joindre(a, 'x', [n]);
          if (apres) {
            a.faults.cutAfter = n;
          } else {
            a.faults.cutBefore = n;
          }
          final invite = await server.store.invite();
          String cle;
          try {
            cle = await a.engine.setUp(server.host, invite);
          } on IOException {
            a.faults.reset();
            expect(a.engine.status, SyncStatus.off);
            if (await server.store.vaultIds() case final ids
                when ids.isNotEmpty) {
              fail('compte orphelin après la coupure $n (après: $apres)');
            }
            continue;
          }
          a.faults.reset();
          await sync(a);
          final b = await Device.start();
          await b.engine.join(cle, testPassword);
          expect(await lire(b, 'x'), [n]);
          await a.engine.eraseServer();
        }
      }
    });
  });

  group('serveur hostile: le coffre local ne bouge pas', () {
    Future<void> attaquer(
      void Function(Device a, Device b) piege,
      SyncStatus attendu,
    ) async {
      final (a, b) = await deux();
      await ecrire(b, 'b', '2');
      await sync(b);
      final avant = await VaultFile(a.directory).read();
      piege(a, b);
      await sync(a, attendu);
      expect(await VaultFile(a.directory).read(), avant);
      expect(await lire(a, 'gmail'), [1, 2, 3]);
    }

    test(
      'octets altérés',
      () => attaquer((a, _) {
        a.faults.corrupt = (bytes) => Uint8List.fromList(bytes)..[100] ^= 1;
      }, SyncStatus.rejected),
    );

    test(
      'réponse vide',
      () => attaquer((a, _) {
        a.faults.corrupt = (_) => Uint8List(0);
      }, SyncStatus.rejected),
    );

    test(
      'compte disparu',
      () => attaquer((_, _) {
        server.account.deleteSync(recursive: true);
      }, SyncStatus.disconnected),
    );

    test('ancienne version sous un numéro neuf', () async {
      final (a, b) = await deux();
      final ancien = server.vault.readAsBytesSync();
      await ecrire(b, 'b', '2');
      await sync(b);
      await sync(a);
      // Remise en place telle quelle: révision dépassée.
      server.vault.writeAsBytesSync(ancien);
      await sync(a, SyncStatus.rejected);
      // Puis renumérotée.
      final menteur = Uint8List.fromList(ancien);
      ByteData.sublistView(menteur).setUint64(0, 99);
      server.vault.writeAsBytesSync(menteur);
      await sync(a, SyncStatus.rejected);
      expect(a.content, {'gmail': 'un', 'b': '2'});
    });

    test(
      'faux ordre d\'effacement, fabriqué avec la seule clef longue',
      () async {
        final (a, b) = await deux();
        // Un ordre authentique, mais scellé par un autre mot de passe.
        await b.session.changePassword('mot-de-passe-du-voleur');
        await b.engine.eraseEverywhere('mot-de-passe-du-voleur');
        final avant = await VaultFile(a.directory).read();
        await sync(a, SyncStatus.needsPassword);
        expect(await VaultFile(a.directory).read(), avant);
        await expectLater(
          a.engine.submitPassword(testPassword),
          throwsA(isA<WrongPasswordException>()),
        );
        expect(await VaultFile(a.directory).read(), avant);
      },
    );

    test('blobs intervertis', () async {
      final (a, cle) = await premier();
      await ecrire(a, 'b', 'v');
      await joindre(a, 'b', [4, 5, 6]);
      await sync(a);
      final blobs = Directory(
        '${server.account.path}/blobs',
      ).listSync().cast<File>();
      final un = blobs[0].readAsBytesSync();
      blobs[0].writeAsBytesSync(blobs[1].readAsBytesSync());
      blobs[1].writeAsBytesSync(un);
      final b = await Device.start();
      await b.engine.join(cle, testPassword);
      expect(b.engine.status, SyncStatus.rejected);
      expect(b.files.where((f) => f.path.endsWith('.blob')), isEmpty);
    });
  });

  test('aucun clair ne part, ni n\'est gardé par le serveur', () async {
    final a = await Device.start();
    await a.session.create(testPassword);
    await ecrire(a, 'MARQUEUR-NOM', 'MARQUEUR-VALEUR');
    await joindre(a, 'MARQUEUR-NOM', utf8.encode('MARQUEUR-CONTENU' * 10));
    final cle = await a.engine.setUp(server.host, await server.store.invite());
    await a.session.changePassword('MARQUEUR-MOT-DE-PASSE');
    await sync(a);
    final vus = [
      ...a.faults.sent,
      for (final f in server.files) f.readAsBytesSync(),
    ].map(latin1.decode).toList();
    expect(a.faults.sent.length, greaterThanOrEqualTo(3));
    for (final texte in vus) {
      expect(texte, isNot(contains('MARQUEUR')));
      expect(texte, isNot(contains('secret-')));
      expect(texte, isNot(contains('SAFEVLT1')));
      expect(texte, isNot(contains(cle.split(':').last)));
    }
    // Ni sur l'appareil, hors du coffre ouvert en mémoire.
    for (final f in a.files) {
      expect(latin1.decode(f.readAsBytesSync()), isNot(contains('MARQUEUR')));
    }
  });

  group('effacer', () {
    test(
      'du serveur: il n\'y reste rien, les coffres locaux restent',
      () async {
        final (a, b) = await deux();
        await a.engine.eraseServer();
        expect(server.files, isEmpty);
        expect(a.engine.status, SyncStatus.off);
        expect(a.files.any((f) => f.path.contains('sync.safe')), isFalse);
        await sync(b, SyncStatus.disconnected);
        expect(b.content, {'gmail': 'un'});
        expect(await lire(a, 'gmail'), [1, 2, 3]);
      },
    );

    test('partout: les deux appareils et les blobs du serveur', () async {
      final (a, b) = await deux();
      await ecrire(b, 'pas encore envoyé', 'x');
      await expectLater(
        a.engine.eraseEverywhere('mauvais-mot-de-passe'),
        throwsA(isA<WrongPasswordException>()),
      );
      expect(a.content, {'gmail': 'un'});

      await a.engine.eraseEverywhere(testPassword);
      expect(a.files, isEmpty);
      expect(a.session.isUnlocked, isFalse);
      expect(server.files.map((f) => f.path.split('/').last).toSet(), {
        'meta.json',
        'vault',
      });

      await b.engine.syncNow();
      expect(b.files, isEmpty);
      expect(b.session.isUnlocked, isFalse);
      expect(await b.session.vaultExists(), isFalse);
    });

    test('partout, serveur injoignable: rien n\'est effacé', () async {
      final (a, _) = await deux();
      a.faults
        ..calls = 0
        ..cutBefore = 1;
      await expectLater(
        a.engine.eraseEverywhere(testPassword),
        throwsA(isA<SocketException>()),
      );
      expect(a.content, {'gmail': 'un'});
    });

    test('un appareil au vieux mot de passe obéit avec le nouveau', () async {
      final (a, b) = await deux();
      await a.session.changePassword('nouveaumotdepasse');
      await a.engine.eraseEverywhere('nouveaumotdepasse');
      await sync(b, SyncStatus.needsPassword);
      await b.engine.submitPassword('nouveaumotdepasse');
      expect(b.files, isEmpty);
    });

    test('une sauvegarde en attente ne fait pas revenir le coffre', () async {
      final a = await Device.start();
      await a.session.create(testPassword);
      final efface = a.session.eraseEverything();
      final sauve = a.session.save(
        a.session.vault!.upsert(VaultEntry.now(key: 'x', value: 'y')),
      );
      await efface;
      await expectLater(sauve, throwsStateError);
      expect(a.files, isEmpty);
    });

    test('la clef d\'un coffre effacé partout est refusée', () async {
      final (a, cle) = await premier();
      await a.engine.eraseEverywhere(testPassword);
      final b = await Device.start();
      await expectLater(
        b.engine.join(cle, testPassword),
        throwsA(isA<ErasedVaultException>()),
      );
    });
  });

  test('plus de place: signalé, rien de perdu', () async {
    final petit = await TestServer.start(quota: 8000);
    final a = await Device.start();
    await a.session.create(testPassword);
    await a.engine.setUp(petit.host, await petit.store.invite());
    await ecrire(a, 'x', 'y');
    await joindre(a, 'x', List.filled(20000, 7));
    await sync(a, SyncStatus.full);
    expect(await lire(a, 'x'), hasLength(20000));

    // Dès la création: le compte existe, sa clef ne doit pas être jetée.
    final b = await Device.start();
    await b.session.create(testPassword);
    await ecrire(b, 'x', 'y');
    await joindre(b, 'x', List.filled(20000, 7));
    final cle = await b.engine.setUp(petit.host, await petit.store.invite());
    expect(b.engine.status, SyncStatus.full);
    expect(await b.engine.longKey(), cle);
  });

  test('le HTTP en clair est refusé hors de la boucle locale', () async {
    final sodium = (await testCrypto()).sodium;
    final secrets = SyncKey.generate(sodium, 'a.fr').derive(sodium);
    expect(
      () => SyncClient('sync.example.org', secrets, insecureLoopback: true),
      throwsArgumentError,
    );
  });
}
