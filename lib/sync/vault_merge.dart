import '../model/vault.dart';

/// Fusionne deux évolutions, [local] et [remote], d'une même [base].
///
/// Rien n'est jamais perdu en silence: deux écritures qui se contredisent sont
/// gardées toutes les deux, et une modification l'emporte sur une suppression.
/// [base] vide donne une union.
///
/// [held] est l'ensemble des blobs présents sur cet appareil. Une pièce jointe
/// supprimée ailleurs, et dont le fichier n'est jamais arrivé ici, n'est pas
/// ranimée par une modification locale du texte: plus personne n'a le fichier.
///
/// Rend [local] lui-même quand il n'y a rien à y changer.
Vault mergeVaults({
  required Vault base,
  required Vault local,
  required Vault remote,
  required DateTime date,
  Set<String>? held,
}) {
  final bases = _index(base);
  final locals = _index(local);
  final remotes = _index(remote);
  final kept = <VaultEntry>[];
  final losers = <VaultEntry>[];

  for (final key in {...locals.keys, ...remotes.keys}) {
    final b = bases[key];
    final l = locals[key];
    final r = remotes[key];
    if (l == null || r == null) {
      final survivor = (l ?? r)!;
      // Présente d'un seul côté: supprimée de l'autre si la base la portait
      // telle quelle, nouvelle ou modifiée depuis sinon.
      if (b == null || !sameEntry(survivor, b)) {
        kept.add(survivor);
      }
      continue;
    }
    if (sameEntry(l, r) || (b != null && sameEntry(r, b))) {
      kept.add(l);
      continue;
    }
    if (b != null && sameEntry(l, b)) {
      kept.add(r);
      continue;
    }
    final newer = r.updated.isAfter(l.updated) ? r : l;
    final older = identical(newer, r) ? l : r;
    var value = newer.value;
    if (l.value != r.value) {
      if (b != null && l.value == b.value) {
        value = r.value;
      } else if (b != null && r.value == b.value) {
        value = l.value;
      } else {
        losers.add(older);
      }
    }
    kept.add(
      VaultEntry(
        key: l.key == b?.key ? r.key : l.key,
        value: value,
        created: l.created.isBefore(r.created) ? l.created : r.created,
        updated: newer.updated,
        attachments: _mergeAttachments(b, l, r),
      ),
    );
  }

  final gone = held == null
      ? const <String>{}
      : referencedBlobs(
          base,
        ).difference(referencedBlobs(remote)).difference(held);
  var merged = Vault([for (final entry in kept) _without(entry, gone)]);
  for (final loser in losers) {
    // Déjà mise de côté par une fusion précédente: pas de seconde copie.
    final prefix = canonicalKey('${loser.key} (conflit ');
    final known = merged.entries.any(
      (e) => canonicalKey(e.key).startsWith(prefix) && e.value == loser.value,
    );
    if (!known) {
      merged = merged.upsert(
        VaultEntry(
          key: merged.conflictKey(loser.key, date),
          value: loser.value,
          created: loser.created,
          updated: loser.updated,
          // Les pièces jointes sont réunies sur la fiche principale.
        ),
      );
    }
  }
  return sameVault(merged, local) ? local : merged;
}

VaultEntry _without(VaultEntry entry, Set<String> gone) =>
    entry.attachments.any((a) => gone.contains(a.id))
    ? VaultEntry(
        key: entry.key,
        value: entry.value,
        created: entry.created,
        updated: entry.updated,
        attachments: [
          for (final a in entry.attachments)
            if (!gone.contains(a.id)) a,
        ],
      )
    : entry;

/// Les deux coffres disent-ils la même chose ? Les dates n'entrent pas en
/// compte: elles ne sont pas du contenu.
bool sameVault(Vault a, Vault b) {
  if (a.entries.length != b.entries.length) {
    return false;
  }
  final others = _index(b);
  return a.entries.every((entry) {
    final other = others[canonicalKey(entry.key)];
    return other != null && sameEntry(entry, other);
  });
}

bool sameEntry(VaultEntry a, VaultEntry b) {
  final ids = _ids(a);
  final others = _ids(b);
  return a.key == b.key &&
      a.value == b.value &&
      ids.length == others.length &&
      ids.containsAll(others);
}

/// Les identifiants de tous les blobs cités par [vault].
Set<String> referencedBlobs(Vault vault) => {
  for (final entry in vault.entries) ..._ids(entry),
};

Set<String> _ids(VaultEntry entry) => {for (final a in entry.attachments) a.id};

Map<String, VaultEntry> _index(Vault vault) => {
  for (final entry in vault.entries) canonicalKey(entry.key): entry,
};

List<VaultAttachment> _mergeAttachments(
  VaultEntry? base,
  VaultEntry local,
  VaultEntry remote,
) {
  final b = base == null ? const <String>{} : _ids(base);
  final l = _ids(local);
  final r = _ids(remote);
  return [
    for (final a in local.attachments)
      if (r.contains(a.id) || !b.contains(a.id)) a,
    for (final a in remote.attachments)
      if (!l.contains(a.id) && !b.contains(a.id)) a,
  ];
}
