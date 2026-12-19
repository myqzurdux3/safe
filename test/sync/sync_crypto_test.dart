import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/crypto/vault_crypto.dart';
import 'package:safe/sync/sync_crypto.dart';
import 'package:safe/sync/sync_key.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/session_fixture.dart';

void main() {
  late SodiumSumo sodium;
  late VaultCrypto crypto;
  const id = '0123456789abcdef0123456789abcdef';
  const autre = 'fedcba9876543210fedcba9876543210';

  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
    crypto = await testCrypto();
  });

  group('clef longue', () {
    test('se relit, quelles que soient casse, tirets et espaces', () {
      final key = SyncKey.generate(sodium, 'sync.example.org:8443');
      final text = key.encode(sodium);
      for (final forme in [
        text,
        text.toUpperCase(),
        '  ${text.replaceAll('-', ' ')}\n',
      ]) {
        final relue = SyncKey.parse(sodium, forme);
        expect(relue.host, 'sync.example.org:8443');
        expect(relue.derive(sodium).vaultIdHex, key.derive(sodium).vaultIdHex);
      }
    });

    test('toute faute d\'un caractère est refusée, hôte compris', () {
      final text = SyncKey.generate(sodium, 'sync.example.org').encode(sodium);
      for (var i = 0; i < text.length; i++) {
        if (text[i] == '-') {
          continue;
        }
        final faute = text.replaceRange(i, i + 1, text[i] == '7' ? '8' : '7');
        expect(
          () => SyncKey.parse(sodium, faute),
          throwsFormatException,
          reason: 'position $i',
        );
      }
    });

    test('une clef tronquée ou étrangère est refusée', () {
      final text = SyncKey.generate(sodium, 'a.fr').encode(sodium);
      for (final faux in [
        '',
        'bonjour',
        'safe1:a.fr:',
        text.substring(0, text.length - 3),
        'safe2${text.substring(5)}',
      ]) {
        expect(() => SyncKey.parse(sodium, faux), throwsFormatException);
      }
    });

    test('l\'adresse n\'accepte ni http, ni chemin, ni identifiant', () {
      expect(
        SyncKey.checkHost(' https://Sync.Example.org/ '),
        'sync.example.org',
      );
      for (final faux in [
        'http://a.fr',
        'a.fr/chemin',
        'moi@a.fr',
        'a.fr?x',
        'a.fr#x',
        '',
        '-a.fr',
      ]) {
        expect(() => SyncKey.checkHost(faux), throwsFormatException);
      }
    });

    test('les trois valeurs dérivées sont distinctes', () {
      final s = SyncKey.generate(sodium, 'a.fr').derive(sodium);
      final outer = toHex(s.outerKey.extractBytes());
      expect({outer, s.tokenHex}, hasLength(2));
      expect(outer.startsWith(s.vaultIdHex), isFalse);
      expect(s.tokenHex.startsWith(s.vaultIdHex), isFalse);
    });
  });

  group('couche extérieure', () {
    late SyncCrypto sync;
    final contenu = Uint8List.fromList(utf8.encode('contenu scellé'));
    setUp(() {
      sync = SyncCrypto(
        crypto,
        SyncKey.generate(sodium, 'a.fr').derive(sodium),
      );
    });

    test('aller-retour', () {
      expect(sync.openVault(sync.sealVault(contenu, 3), 3), contenu);
      expect(sync.openBlob(sync.sealBlob(contenu, id), id), contenu);
    });

    test('révision, identifiant, type et clef sont authentifiés', () {
      final coffre = sync.sealVault(contenu, 3);
      final blob = sync.sealBlob(contenu, id);
      final etranger = SyncCrypto(
        crypto,
        SyncKey.generate(sodium, 'a.fr').derive(sodium),
      );
      for (final faux in <void Function()>[
        () => sync.openVault(coffre, 4),
        () => sync.openBlob(blob, autre),
        () => sync.openVault(blob, 0),
        () => etranger.openVault(coffre, 3),
      ]) {
        expect(faux, throwsA(isA<WrongPasswordException>()));
      }
    });

    test('un octet altéré, où qu\'il soit, est détecté', () {
      final coffre = sync.sealVault(contenu, 1);
      for (final i in [0, 8, 31, 32, 500, coffre.length - 1]) {
        final altere = Uint8List.fromList(coffre)..[i] ^= 1;
        expect(() => sync.openVault(altere, 1), throwsA(isA<Exception>()));
      }
    });

    test('la taille exacte ne se voit pas', () {
      final tailles = {
        for (final n in [0, 1, 500, 1023])
          sync.sealVault(Uint8List(n), 1).length,
      };
      expect(tailles, hasLength(1));
    });
  });

  test('le complément se retire exactement, zéros de fin compris', () {
    for (var n = 0; n < 5000; n += 7) {
      final data = Uint8List(n);
      if (n > 0) {
        data[0] = 0x80;
      }
      final padded = SyncCrypto.pad(data);
      expect(padded.length, greaterThan(n));
      expect(padded.length, lessThanOrEqualTo(n < 1024 ? 1024 : n * 1.13 + 1));
      expect(SyncCrypto.unpad(padded), data);
    }
  });
}
