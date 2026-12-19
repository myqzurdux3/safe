import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/model/vault.dart';
import 'package:safe/sync/sync_engine.dart';
import 'package:safe/sync/vault_merge.dart';

import '../support/session_fixture.dart';
import '../support/sync_fixture.dart';

/// La même fiche sur plusieurs appareils: rien de ce qui a été écrit ne doit
/// disparaître, et tous doivent finir avec le même coffre.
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

  Future<void> rename(Device d, String from, String to) =>
      d.session.mutate((v) {
        final entry = v.find(from)!;
        return v
            .remove(from)
            .upsert(
              VaultEntry.now(
                key: to,
                value: entry.value,
                attachments: entry.attachments,
              ),
            );
      });

  Future<void> attach(Device d, String key, List<int> bytes) =>
      d.session.attach(
        entryKey: key,
        name: 'f${bytes.first}',
        mimeType: 'x/y',
        bytes: Uint8List.fromList(bytes),
      );

  Future<List<Device>> devices(int count) async {
    final first = await Device.start();
    await first.session.create(testPassword);
    await put(first, 'gmail', 'départ');
    final key = await first.engine.setUp(
      server.host,
      await server.store.invite(),
    );
    final all = [first];
    while (all.length < count) {
      final next = await Device.start();
      await next.engine.join(key, testPassword);
      all.add(next);
    }
    return all;
  }

  /// Synchronise jusqu'au calme, puis exige le même coffre partout et chaque
  /// pièce jointe lisible.
  Future<void> settle(List<Device> all, {String? reason}) async {
    for (var round = 0; round < 3; round++) {
      for (final d in all) {
        await d.engine.syncNow();
      }
    }
    for (final d in all) {
      expect(d.engine.status, SyncStatus.upToDate, reason: reason);
      expect(
        sameVault(d.session.vault!, all.first.session.vault!),
        isTrue,
        reason: reason,
      );
      for (final entry in d.session.vault!.entries) {
        for (final a in entry.attachments) {
          expect(
            await d.session.readAttachment(a),
            hasLength(a.size),
            reason: reason,
          );
        }
      }
    }
  }

  Set<String> values(Device d) => d.content.values.toSet();

  test('modifiée sur trois appareils à la fois: les trois versions', () async {
    final all = await devices(3);
    for (final (i, d) in all.indexed) {
      await put(d, 'gmail', 'version $i');
    }
    await settle(all);
    expect(values(all.first), {'version 0', 'version 1', 'version 2'});
    expect(all.first.content['gmail'], 'version 2');
    expect(all.first.content, hasLength(3));
  });

  test('créée sous le même nom des deux côtés: les deux', () async {
    final all = await devices(2);
    await put(all[0], 'Banque', 'a');
    await put(all[1], 'banque', 'b');
    await settle(all);
    expect(values(all[0]), {'départ', 'a', 'b'});
  });

  test('créée identique des deux côtés: une seule', () async {
    final all = await devices(2);
    await put(all[0], 'banque', 'a');
    await put(all[1], 'banque', 'a');
    await settle(all);
    expect(all[0].content, {'gmail': 'départ', 'banque': 'a'});
  });

  test('renommée ici, modifiée là-bas: les deux', () async {
    final all = await devices(2);
    await rename(all[0], 'gmail', 'google');
    await put(all[1], 'gmail', 'nouveau');
    await settle(all);
    expect(all[0].content, {'google': 'départ', 'gmail': 'nouveau'});
  });

  test('renommée différemment des deux côtés: les deux noms', () async {
    final all = await devices(2);
    await attach(all[0], 'gmail', [1]);
    await settle(all);
    await rename(all[0], 'gmail', 'google');
    await rename(all[1], 'gmail', 'courriel');
    await settle(all);
    expect(all[0].content.keys, unorderedEquals(['google', 'courriel']));
  });

  test('texte et pièces jointes des deux côtés: tout est lisible', () async {
    final all = await devices(2);
    await attach(all[0], 'gmail', [1, 1]);
    await put(all[0], 'gmail', 'a');
    await attach(all[1], 'gmail', [2, 2, 2]);
    await put(all[1], 'gmail', 'b');
    await settle(all);
    expect(values(all[0]), {'a', 'b'});
    expect(all[0].session.vault!.find('gmail')!.attachments, hasLength(2));
  });

  test('supprimée ici, pièce ajoutée là-bas: la fiche reste', () async {
    final all = await devices(2);
    await all[0].session.deleteEntry('gmail');
    await attach(all[1], 'gmail', [1]);
    await settle(all);
    expect(all[0].content, {'gmail': 'départ'});
  });

  test('fichier jamais arrivé, puis fiche supprimée ailleurs', () async {
    final all = await devices(2);
    await attach(all[0], 'gmail', [1]);
    await all[0].engine.syncNow();
    // Le texte arrive ici, mais la connexion tombe avant le fichier.
    await put(all[1], 'gmail', 'à moi');
    all[1].faults.calls = 0;
    all[1].faults.cutBefore = 3;
    await all[1].engine.syncNow();
    all[1].faults.reset();
    expect(await all[1].session.localBlobs(), isEmpty);
    expect(referencedBlobs(all[1].session.vault!), hasLength(1));
    await all[0].session.deleteEntry('gmail');
    await all[0].engine.syncNow();
    await settle(all);
    expect(all[1].content, {'gmail': 'à moi'});
    expect(referencedBlobs(all[1].session.vault!), isEmpty);
  });

  test('un conflit sur une copie de conflit ne perd rien', () async {
    final all = await devices(2);
    await put(all[0], 'gmail', 'a1');
    await put(all[1], 'gmail', 'b1');
    await settle(all);
    final copy = all[0].content.keys.firstWhere((k) => k != 'gmail');
    for (final (i, d) in all.indexed) {
      await put(d, 'gmail', 'principal $i');
      await put(d, copy, 'copie $i');
    }
    await settle(all);
    expect(
      values(all[0]),
      containsAll(['principal 0', 'principal 1', 'copie 0', 'copie 1']),
    );
  });

  test(
    'au hasard: rien de perdu, tout lisible, tous d\'accord',
    () async {
      final seeds = int.parse(Platform.environment['SAFE_SEEDS'] ?? '15');
      for (var seed = 0; seed < seeds; seed++) {
        server = await TestServer.start();
        final random = Random(seed);
        final all = await devices(3);
        // Ce qu'un utilisateur a lui-même remplacé ou supprimé, là où il l'a vu.
        final replaced = <String>{};
        final written = <String>{};
        final removedFiles = <String>{};
        final files = <String>{};
        for (var step = 0; step < 40; step++) {
          final d = all[random.nextInt(3)];
          final entries = d.session.vault!.entries;
          final key = ['gmail', 'banque', 'wifi'][random.nextInt(3)];
          final some = entries.isEmpty
              ? null
              : entries[random.nextInt(entries.length)];
          switch (random.nextInt(10)) {
            case < 4:
              final old = d.session.vault!.find(key);
              if (old != null) {
                replaced.add(old.value);
              }
              await put(d, key, 'v$step');
              written.add('v$step');
            case 4 when some != null:
              replaced.add(some.value);
              removedFiles.addAll(some.attachments.map((a) => a.id));
              await d.session.deleteEntry(some.key);
            case 5 when some != null:
              await attach(d, some.key, [step, step]);
              files.addAll(referencedBlobs(d.session.vault!));
            case 6 when some != null:
              if (d.session.vault!.find('renommée $step') == null) {
                await rename(d, some.key, 'renommée $step');
              }
            default:
              d.faults.reset();
              if (random.nextBool()) {
                d.faults.cutAfter = 1 + random.nextInt(6);
              }
              await d.engine.syncNow();
              d.faults.reset();
          }
        }
        await settle(all, reason: 'graine $seed');
        expect(
          values(all[0]),
          containsAll(written.difference(replaced)),
          reason: 'graine $seed',
        );
        expect(
          referencedBlobs(all[0].session.vault!),
          containsAll(files.difference(removedFiles)),
          reason: 'graine $seed',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
