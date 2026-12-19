import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/model/vault.dart';
import 'package:safe/sync/vault_merge.dart';

void main() {
  final date = DateTime.utc(2026, 12, 19);

  VaultAttachment piece(int n) => VaultAttachment(
    id: n.toRadixString(16).padLeft(32, '0'),
    name: '$n',
    mimeType: 'text/plain',
    size: 1,
    created: date,
  );

  VaultEntry fiche(
    String key,
    String value, {
    int at = 0,
    List<int> att = const [],
  }) => VaultEntry(
    key: key,
    value: value,
    created: date,
    updated: date.add(Duration(minutes: at)),
    attachments: [for (final n in att) piece(n)],
  );

  Map<String, String> fusion(
    List<VaultEntry> base,
    List<VaultEntry> local,
    List<VaultEntry> remote,
  ) => {
    for (final e in mergeVaults(
      base: Vault(base),
      local: Vault(local),
      remote: Vault(remote),
      date: date,
    ).entries)
      e.key: e.value,
  };

  final a1 = fiche('a', '1');
  final a2 = fiche('a', '2', at: 1);
  final a3 = fiche('a', '3', at: 2);

  // (base, local, distant) -> attendu
  final cas =
      <
        (
          String,
          List<VaultEntry>,
          List<VaultEntry>,
          List<VaultEntry>,
          Map<String, String>,
        )
      >[
        ('rien', [], [], [], {}),
        ('inchangée', [a1], [a1], [a1], {'a': '1'}),
        ('ajoutée ici', [], [a1], [], {'a': '1'}),
        ('ajoutée là-bas', [], [], [a1], {'a': '1'}),
        ('ajoutée des deux, identique', [], [a1], [a1], {'a': '1'}),
        (
          'ajoutée des deux, différente',
          [],
          [a1],
          [a2],
          {'a': '2', 'a (conflit 2026-12-19)': '1'},
        ),
        ('modifiée ici', [a1], [a2], [a1], {'a': '2'}),
        ('modifiée là-bas', [a1], [a1], [a2], {'a': '2'}),
        (
          'modifiée des deux',
          [a1],
          [a3],
          [a2],
          {'a': '3', 'a (conflit 2026-12-19)': '2'},
        ),
        ('supprimée ici', [a1], [], [a1], {}),
        ('supprimée là-bas', [a1], [a1], [], {}),
        ('supprimée des deux', [a1], [], [], {}),
        ('supprimée ici, modifiée là-bas', [a1], [], [a2], {'a': '2'}),
        ('modifiée ici, supprimée là-bas', [a1], [a2], [], {'a': '2'}),
      ];
  for (final (nom, base, local, remote, attendu) in cas) {
    test(nom, () => expect(fusion(base, local, remote), attendu));
  }

  test('les pièces jointes se fusionnent une à une', () {
    final merged = mergeVaults(
      base: Vault([
        fiche('a', 'v', att: [1, 2]),
      ]),
      local: Vault([
        fiche('a', 'v', att: [2, 3]),
      ]),
      remote: Vault([
        fiche('a', 'nouveau', att: [1, 2, 4]),
      ]),
      date: date,
    ).entries.single;
    expect(merged.value, 'nouveau');
    expect(merged.attachments.map((e) => e.name), ['2', '3', '4']);
  });

  test('refusionner ne multiplie pas les copies de conflit', () {
    final une = mergeVaults(
      base: Vault.empty,
      local: Vault([a1]),
      remote: Vault([a2]),
      date: date,
    );
    final deux = mergeVaults(
      base: Vault.empty,
      local: Vault([a1]),
      remote: une,
      date: date,
    );
    expect(sameVault(une, deux), isTrue);
  });

  test('sans rien à changer, rend le coffre local lui-même', () {
    final local = Vault([a1]);
    expect(
      mergeVaults(
        base: Vault([a1]),
        local: local,
        remote: Vault([a1]),
        date: date,
      ),
      same(local),
    );
  });

  test('au hasard: toute écriture survit, et les deux côtés convergent', () {
    for (var seed = 0; seed < 3000; seed++) {
      final random = Random(seed);
      var serial = 0;
      List<VaultEntry> evoluer(List<VaultEntry> from, String cote) => [
        for (final e in from)
          if (random.nextInt(4) != 0)
            random.nextBool()
                ? e
                : fiche(e.key, '$cote${serial++}', at: random.nextInt(9)),
        for (final k in ['x', 'y', 'z'])
          if (from.every((e) => e.key != k) && random.nextInt(3) == 0)
            fiche(k, '$cote${serial++}', at: random.nextInt(9)),
      ];
      final base = evoluer([fiche('w', 'b')], 'b');
      final local = evoluer(base, 'l');
      final remote = evoluer(base, 'r');
      final anciennes = {for (final e in base) e.value};
      final ici = mergeVaults(
        base: Vault(base),
        local: Vault(local),
        remote: Vault(remote),
        date: date,
      );
      final labas = mergeVaults(
        base: Vault(base),
        local: Vault(remote),
        remote: Vault(local),
        date: date,
      );
      final valeurs = {for (final e in ici.entries) e.value};
      for (final e in [...local, ...remote]) {
        if (!anciennes.contains(e.value)) {
          expect(valeurs, contains(e.value), reason: 'graine $seed');
        }
      }
      expect({for (final e in labas.entries) e.value}, valeurs);
    }
  });
}
