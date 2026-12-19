import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:sodium/sodium_sumo.dart';

import '../crypto/vault_crypto.dart';
import '../model/vault.dart';
import '../storage/blob_store.dart';
import '../storage/vault_store.dart';
import '../util/clipboard.dart';

/// Taille maximale d'une pièce jointe.
///
/// Une pièce jointe est déchiffrée d'un bloc en mémoire à l'ouverture: au-delà
/// de cette taille, l'app se ferait tuer sur un téléphone modeste.
const int maxAttachmentBytes = 25 * 1024 * 1024;

/// Levée quand un fichier dépasse [maxAttachmentBytes].
class AttachmentTooLargeException implements Exception {
  const AttachmentTooLargeException(this.size);

  /// Taille refusée, en octets.
  final int size;

  @override
  String toString() =>
      'AttachmentTooLargeException($size > $maxAttachmentBytes)';
}

/// État du coffre pour toute l'application: verrouillé ou déverrouillé.
///
/// Détient la clé dérivée tant que la session est ouverte, ce qui évite de
/// repayer Argon2id à chaque sauvegarde. Le mot de passe lui-même n'est jamais
/// conservé.
class VaultSession extends ChangeNotifier {
  VaultSession({
    required VaultCrypto crypto,
    required VaultStore storage,
    required BlobStore blobs,
    required SecureClipboard clipboard,
    Duration autoLockDelay = const Duration(minutes: 2),
    KdfParams kdfParams = KdfParams.defaults,
  }) : _crypto = crypto,
       _storage = storage,
       _blobs = blobs,
       _clipboard = clipboard,
       _autoLockDelay = autoLockDelay,
       _kdfParams = kdfParams;

  final VaultCrypto _crypto;
  final VaultStore _storage;
  final BlobStore _blobs;
  final SecureClipboard _clipboard;
  final KdfParams _kdfParams;

  Duration _autoLockDelay;
  Timer? _autoLockTimer;

  /// Numéro de la session ouverte, incrémenté à chaque verrouillage.
  ///
  /// Une écriture dure: le coffre peut être verrouillé pendant qu'elle est en
  /// vol. Sans ce jeton, la suite de l'écriture réaffecte `_vault` et rouvre le
  /// coffre après coup — contenu déchiffré réaffiché, alors que la clé, elle, a
  /// bien été libérée. Chaque opération relève le numéro avant son `await` et
  /// abandonne son effet en mémoire s'il a changé.
  int _generation = 0;

  /// Nombre de changements de clef du fichier. À la différence de
  /// [_generation], un verrouillage n'y touche pas.
  int _rekeys = 0;

  /// File d'attente des écritures.
  ///
  /// Deux sauvegardes en vol en même temps se marchent dessus: chacune part
  /// d'une photo du coffre prise avant son attente, et la dernière arrivée
  /// écrase les modifications de l'autre. Elles sont donc enchaînées, et toute
  /// modification calcule son nouveau coffre *dans* la file, à partir de l'état
  /// courant.
  Future<void> _writes = Future<void>.value();

  /// Depuis quand l'utilisateur n'a rien fait.
  ///
  /// Deux horloges, parce qu'aucune ne suffit seule: le `Stopwatch` est
  /// monotone et resiste a un changement d'heure systeme, mais il n'avance pas
  /// pendant la veille profonde d'Android; l'horloge murale couvre la veille,
  /// mais recule si on change l'heure. On retient l'ecart le plus grand des
  /// deux, ce qui verrouille toujours au plus tot.
  final Stopwatch _idleWatch = Stopwatch();
  DateTime _lastActivity = DateTime.now();
  SecureKey? _key;
  Uint8List? _salt;
  KdfParams? _fileParams;
  Vault? _vault;

  /// Contenu déchiffré, ou `null` quand le coffre est verrouillé.
  Vault? get vault => _vault;

  bool get isUnlocked => _vault != null;

  Duration get autoLockDelay => _autoLockDelay;

  /// Change le délai d'inactivité et réarme la minuterie en cours.
  set autoLockDelay(Duration value) {
    _autoLockDelay = value;
    if (isUnlocked) {
      // Repartir de la dernière activité, pas de maintenant: choisir « 30 s »
      // dans les réglages ne doit pas offrir 30 s de sursis supplémentaire.
      final remaining = value - idleTime;
      _autoLockTimer?.cancel();
      _autoLockTimer = remaining.isNegative
          ? Timer(Duration.zero, lock)
          : Timer(remaining, lock);
    }
    notifyListeners();
  }

  /// Y a-t-il déjà un coffre sur le disque ? Décide entre création et
  /// déverrouillage au démarrage.
  Future<bool> vaultExists() => _storage.exists();

  /// Crée un coffre vide protégé par [password] et ouvre la session.
  Future<void> create(String password) async {
    final salt = _crypto.newSalt();
    final key = await _crypto.deriveKeyAsync(password, salt, _kdfParams);
    final empty = Vault.empty;
    final generation = _generation;
    try {
      await _storage.write(_crypto.seal(empty, key, salt, _kdfParams));
    } catch (_) {
      key.dispose();
      rethrow;
    }
    if (generation != _generation) {
      key.dispose();
      return;
    }
    _adopt(key: key, salt: salt, params: _kdfParams, vault: empty);
  }

  /// Ouvre le coffre existant.
  ///
  /// Lève [WrongPasswordException] si le mot de passe ne convient pas, et
  /// [FormatException] si le fichier n'est pas un coffre lisible.
  Future<void> unlock(String password) async {
    final bytes = await _storage.read();
    final header = VaultHeader.parse(bytes);
    final key = await _crypto.deriveKeyAsync(
      password,
      header.salt,
      header.params,
    );
    final Vault opened;
    try {
      opened = _crypto.openWithKey(bytes, key);
    } catch (_) {
      key.dispose();
      rethrow;
    }
    // Converti avant d'ouvrir la session: rien ne peut alors modifier le
    // coffre pendant ce temps. Une seule fois par coffre.
    Vault current = opened;
    try {
      current = await _withContentKeys(opened, key);
      if (!identical(current, opened)) {
        await _storage.write(
          _crypto.seal(current, key, header.salt, header.params),
        );
      }
    } catch (_) {
      // Disque plein, par exemple. Le coffre sur le disque n'a pas bougé et ses
      // blobs non plus: on ouvre tel quel, la conversion sera retentée.
      current = opened;
    }
    _adopt(key: key, salt: header.salt, params: header.params, vault: current);
    await purgeOrphanBlobs();
  }

  /// Pièces jointes que le mot de passe courant n'ouvre pas.
  ///
  /// Elles datent d'avant un changement de mot de passe, du temps où celui-ci
  /// ne suivait pas les blobs. Leur fichier est laissé en place.
  Set<String> get unreadableAttachments => Set.unmodifiable(_unreadable);

  Set<String> _unreadable = {};

  /// Donne sa propre clef à chaque pièce jointe qui n'en a pas.
  ///
  /// Le contenu est ré-écrit sous un identifiant neuf: l'ancien blob reste
  /// intact tant que le coffre n'a pas été sauvegardé, et part ensuite en
  /// quarantaine, d'où la copie de sauvegarde sait le reprendre. Rend [vault]
  /// lui-même s'il n'y avait rien à convertir.
  Future<Vault> _withContentKeys(Vault vault, SecureKey key) async {
    final unreadable = <String>{};
    final converted = <String, VaultAttachment>{};
    for (final entry in vault.entries) {
      for (final attachment in entry.attachments) {
        if (attachment.contentKey != null) {
          continue;
        }
        final Uint8List plain;
        try {
          plain = _crypto.openBytes(await _blobs.get(attachment.id), key);
        } catch (_) {
          // Blob absent, abîmé, ou scellé par un ancien mot de passe.
          unreadable.add(attachment.id);
          continue;
        }
        final contentKey = _crypto.newContentKey();
        final id = _crypto.newBlobId();
        final Uint8List sealed;
        try {
          sealed = _crypto.sealAttachment(plain, contentKey);
        } finally {
          plain.fillRange(0, plain.length, 0);
        }
        await _blobs.put(id, sealed);
        converted[attachment.id] = VaultAttachment(
          id: id,
          name: attachment.name,
          mimeType: attachment.mimeType,
          size: attachment.size,
          created: attachment.created,
          contentKey: contentKey,
        );
      }
    }
    _unreadable = unreadable;
    if (converted.isEmpty) {
      return vault;
    }
    return Vault([
      for (final entry in vault.entries)
        VaultEntry(
          key: entry.key,
          value: entry.value,
          created: entry.created,
          updated: entry.updated,
          attachments: [
            for (final a in entry.attachments) converted[a.id] ?? a,
          ],
        ),
    ]);
  }

  /// Ferme la session: clé libérée, contenu oublié, presse-papier nettoyé.
  void lock() {
    _generation++;
    _autoLockTimer?.cancel();
    _autoLockTimer = null;
    _key?.dispose();
    _key = null;
    _salt = null;
    _fileParams = null;
    _vault = null;
    _unreadable = {};
    unawaited(_clipboard.clearNow());
    notifyListeners();
  }

  /// Chiffre et écrit [vault], puis en fait le contenu courant.
  ///
  /// Si le coffre est verrouillé pendant l'écriture, celle-ci va jusqu'au bout
  /// — ce qui est écrit reste écrit — mais la session ne se rouvre pas.
  Future<void> save(Vault vault) {
    // Chiffré tout de suite, mis en file ensuite: le coffre peut être
    // verrouillé — et la clé libérée — avant que la file ne se libère, alors
    // que la sauvegarde, elle, a bien été demandée avant.
    final sealed = _seal(vault);
    final generation = _generation;
    final rekeys = _rekeys;
    return _serialized(() {
      if (rekeys == _rekeys) {
        return _commit(vault, sealed, generation);
      }
      // Le mot de passe a changé pendant l'attente: écrire ces octets-là
      // ramènerait l'ancien. `_seal` lève si le coffre s'est verrouillé depuis.
      return _commit(vault, _seal(vault), _generation);
    });
  }

  /// Enchaîne [action] derrière les écritures déjà en cours.
  ///
  /// L'erreur est rendue à l'appelant, mais ne bloque pas la file: une écriture
  /// ratée ne doit pas condamner les suivantes.
  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Modifie le coffre à partir de son état courant, une fois la file libre.
  ///
  /// [change] n'est appelée qu'au moment d'écrire: elle voit donc l'état réel,
  /// pas une photo prise avant l'attente. Lève si le coffre a été verrouillé
  /// entre-temps — on ne modifie pas un coffre fermé.
  ///
  /// [background] pour ce qui n'est pas un geste de l'utilisateur: le délai de
  /// verrouillage n'est alors pas repoussé. Si [change] rend le coffre reçu,
  /// rien n'est écrit.
  Future<void> mutate(
    Vault Function(Vault current) change, {
    bool background = false,
  }) => _serialized(() async {
    final current = _vault;
    if (current == null) {
      throw StateError('Le coffre est verrouillé');
    }
    final next = change(current);
    if (identical(next, current)) {
      return;
    }
    await _commit(next, _seal(next), _generation, background: background);
  });

  /// Chiffre [vault] avec la clé de session. Lève si le coffre est verrouillé.
  Uint8List _seal(Vault vault) {
    final key = _key;
    final salt = _salt;
    final params = _fileParams;
    if (key == null || salt == null || params == null) {
      throw StateError('Le coffre est verrouillé');
    }
    return _crypto.seal(vault, key, salt, params);
  }

  /// Écrit les octets déjà chiffrés, puis adopte [vault] — sauf si la session
  /// a été verrouillée depuis [generation].
  Future<void> _commit(
    Vault vault,
    Uint8List sealed,
    int generation, {
    bool background = false,
  }) async {
    await _storage.write(sealed);
    if (generation != _generation) {
      return;
    }
    _vault = vault;
    if (!background) {
      _restartAutoLock();
    }
    notifyListeners();
  }

  /// Ré-chiffre le coffre courant sous [newPassword], avec un sel neuf.
  ///
  /// Un verrouillage avant l'écriture abandonne le changement. Pendant
  /// l'écriture, il ne l'annule pas — le nouveau mot de passe est bien celui du
  /// fichier — mais la session ne se rouvre pas.
  Future<void> changePassword(String newPassword) async {
    if (_vault == null) {
      throw StateError('Le coffre est verrouillé');
    }
    final salt = _crypto.newSalt();
    final generation = _generation;
    // La dérivation est longue: le coffre peut être verrouillé pendant. Rien
    // n'ayant encore été écrit, on abandonne franchement.
    final key = await _crypto.deriveKeyAsync(newPassword, salt, _kdfParams);
    return _serialized(() async {
      // Relu une fois la file libre: une sauvegarde demandée pendant la
      // dérivation vient peut-être seulement d'aboutir, et sceller une photo
      // prise avant elle l'effacerait.
      final oldKey = _key;
      final open = _vault;
      if (generation != _generation || open == null || oldKey == null) {
        key.dispose();
        throw StateError('Le coffre est verrouillé');
      }
      final Vault current;
      try {
        // Les pièces jointes encore scellées par l'ancien mot de passe doivent
        // recevoir leur clef maintenant: après, plus rien ne les ouvrirait. Un
        // échec ici abandonne le changement.
        current = await _withContentKeys(open, oldKey);
        if (generation != _generation) {
          throw StateError('Le coffre est verrouillé');
        }
        // Pas de copie de l'ancienne génération: l'ancien mot de passe
        // l'ouvrirait encore, et changer de mot de passe se fait justement
        // parce qu'il a fuité.
        await _storage.write(
          _crypto.seal(current, key, salt, _kdfParams),
          keepPrevious: false,
        );
        _rekeys++;
      } catch (_) {
        key.dispose();
        rethrow;
      }
      if (generation != _generation) {
        key.dispose();
        return;
      }
      _adopt(key: key, salt: salt, params: _kdfParams, vault: current);
    });
  }

  /// Combien d'entrées contient la copie de sauvegarde ?
  ///
  /// `null` s'il n'y en a pas, ou si elle est illisible. Sert à dire à
  /// l'utilisateur ce qu'il récupérerait avant qu'il ne se décide: une
  /// restauration à l'aveugle sur un coffre-fort n'est pas une offre honnête.
  Future<int?> previousEntryCount() async {
    final key = _key;
    if (key == null) {
      return null;
    }
    final bytes = await _storage.readPrevious();
    if (bytes == null) {
      return null;
    }
    try {
      return _crypto.openWithKey(bytes, key).entries.length;
    } catch (_) {
      // Copie tronquée, ou écrite sous un autre mot de passe: rien à proposer.
      return null;
    }
  }

  /// Remplace le coffre courant par la copie de sauvegarde.
  ///
  /// Vérifie d'abord qu'elle s'ouvre, puis passe par la file d'écriture
  /// habituelle — la copie de sauvegarde est donc refaite au passage, à partir
  /// de l'état qu'on abandonne: la restauration est elle-même annulable.
  ///
  /// Lève [StateError] si le coffre est verrouillé ou s'il n'y a pas de copie,
  /// et [WrongPasswordException] ou [FormatException] si elle est illisible.
  Future<void> restorePrevious() async {
    final key = _key;
    if (key == null) {
      throw StateError('Le coffre est verrouillé');
    }
    final bytes = await _storage.readPrevious();
    if (bytes == null) {
      throw StateError('Aucune sauvegarde à restaurer');
    }
    final restored = _crypto.openWithKey(bytes, key);
    // La copie peut désigner des blobs mis de côté depuis qu'elle a été faite.
    for (final entry in restored.entries) {
      for (final attachment in entry.attachments) {
        await _blobs.unquarantine(attachment.id);
      }
    }
    final usable = await _withContentKeys(restored, key);
    await mutate((_) => usable);
  }

  /// Attache un fichier à l'entrée [entryKey].
  ///
  /// Le contenu part chiffré dans son propre blob; seules ses métadonnées
  /// entrent dans le coffre. Lève [AttachmentTooLargeException] au-delà de
  /// [maxAttachmentBytes], et [StateError] si la clef n'existe pas.
  ///
  /// [bytes] est remis à zéro dès que le contenu est chiffré — sauf si le
  /// fichier est refusé d'entrée pour sa taille, auquel cas rien n'a été lu et
  /// le tampon reste celui de l'appelant.
  Future<VaultAttachment> attach({
    required String entryKey,
    required String name,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    if (bytes.length > maxAttachmentBytes) {
      throw AttachmentTooLargeException(bytes.length);
    }
    final vault = _vault;
    if (vault == null) {
      throw StateError('Le coffre est verrouillé');
    }
    if (vault.entries.where((e) => _sameKey(e.key, entryKey)).isEmpty) {
      throw StateError('Aucune entrée nommée $entryKey');
    }

    final contentKey = _crypto.newContentKey();
    final attachment = VaultAttachment(
      id: _crypto.newBlobId(),
      name: name,
      mimeType: mimeType,
      size: bytes.length,
      created: DateTime.now().toUtc(),
      contentKey: contentKey,
    );
    // Le blob d'abord, la référence ensuite: l'ordre inverse laisserait le
    // coffre pointer vers un fichier absent si l'écriture échouait.
    final Uint8List sealedBytes;
    try {
      sealedBytes = _crypto.sealAttachment(bytes, contentKey);
    } finally {
      // Le contenu en clair vient d'un fichier choisi par l'utilisateur: une
      // fois chiffré, il n'a plus de raison de traîner sur le tas. Le tampon
      // appartient à l'appelant, mais `attach` en est le dernier usage.
      bytes.fillRange(0, bytes.length, 0);
    }
    await _blobs.put(attachment.id, sealedBytes);
    await mutate((current) {
      // Relu ici et pas plus haut: écrire une pièce jointe prend du temps, et
      // l'utilisateur a pu enregistrer autre chose entre-temps.
      final entry = current.entries
          .where((e) => _sameKey(e.key, entryKey))
          .firstOrNull;
      if (entry == null) {
        throw StateError('Aucune entrée nommée $entryKey');
      }
      return current.upsert(
        VaultEntry(
          key: entry.key,
          value: entry.value,
          created: entry.created,
          updated: DateTime.now().toUtc(),
          attachments: [...entry.attachments, attachment],
        ),
      );
    });
    return attachment;
  }

  /// Déchiffre le contenu d'une pièce jointe.
  ///
  /// Lève [AttachmentTooLargeException] si le blob sur le disque dépasse la
  /// taille annoncée: le plafond n'était vérifié qu'à l'écriture, si bien qu'un
  /// blob importé ou abîmé faisait exploser la mémoire à l'ouverture.
  Future<Uint8List> readAttachment(VaultAttachment attachment) async {
    final key = _key;
    if (key == null) {
      throw StateError('Le coffre est verrouillé');
    }
    final bytes = await _blobs.get(attachment.id);
    if (bytes.length > maxAttachmentBytes + BlobHeader.length + 16) {
      throw AttachmentTooLargeException(bytes.length);
    }
    final contentKey = attachment.contentKey;
    return contentKey == null
        ? _crypto.openBytes(bytes, key)
        : _crypto.openAttachment(bytes, contentKey);
  }

  /// Détache un fichier et efface son blob.
  Future<void> removeAttachment({
    required String entryKey,
    required VaultAttachment attachment,
  }) async {
    // La référence d'abord, le blob ensuite: si l'effacement échoue, il ne
    // reste qu'un orphelin, nettoyé au prochain déverrouillage.
    await mutate((current) {
      final entry = current.entries
          .where((e) => _sameKey(e.key, entryKey))
          .firstOrNull;
      if (entry == null) {
        throw StateError('Aucune entrée nommée $entryKey');
      }
      return current.upsert(
        VaultEntry(
          key: entry.key,
          value: entry.value,
          created: entry.created,
          updated: DateTime.now().toUtc(),
          attachments: [
            for (final existing in entry.attachments)
              if (existing.id != attachment.id) existing,
          ],
        ),
      );
    });
    await _blobs.delete(attachment.id);
  }

  /// Supprime une entrée et toutes ses pièces jointes.
  Future<void> deleteEntry(String entryKey) async {
    var detached = const <VaultAttachment>[];
    await mutate((current) {
      detached =
          current.entries
              .where((e) => _sameKey(e.key, entryKey))
              .firstOrNull
              ?.attachments ??
          const <VaultAttachment>[];
      return current.remove(entryKey);
    });
    for (final attachment in detached) {
      await _blobs.delete(attachment.id);
    }
  }

  /// Met de côté les blobs qu'aucune entrée ne référence, et rend leur nombre.
  ///
  /// Une écriture interrompue entre le blob et le coffre laisse un orphelin.
  /// Mais un blob peut être orphelin sans être du déchet: après un import — le
  /// seul chemin de synchronisation entre Linux et Android, et l'export ne
  /// contient pas les pièces jointes — tous ceux de l'ancien coffre le
  /// deviennent d'un coup. Les effacer détruirait définitivement des pièces
  /// jointes que personne n'a demandé à supprimer, alors elles sont déplacées
  /// dans `blobs/orphelins/`.
  ///
  /// Les temporaires d'un `put` interrompu, eux, sont effacés: ils sont
  /// incomplets et ne valent rien.
  Future<int> purgeOrphanBlobs() async {
    final vault = _vault;
    if (vault == null) {
      return 0;
    }
    final referenced = {
      for (final entry in vault.entries)
        for (final attachment in entry.attachments) attachment.id,
    };
    await _blobs.sweepTemporaries();
    var removed = 0;
    for (final id in await _blobs.ids()) {
      if (!referenced.contains(id)) {
        await _blobs.quarantine(id);
        removed++;
      }
    }
    return removed;
  }

  /// Signale une activité de l'utilisateur: repousse le verrouillage.
  void touch() {
    if (isUnlocked) {
      _restartAutoLock();
    }
  }

  /// Temps écoulé depuis la dernière activité réelle.
  Duration get idleTime {
    final monotonic = _idleWatch.elapsed;
    final wall = DateTime.now().difference(_lastActivity);
    return wall > monotonic ? wall : monotonic;
  }

  /// Passer en arrière-plan ne verrouille pas: seul le délai d'inactivité
  /// décide.
  ///
  /// Le temps passé en arrière-plan compte comme de l'inactivité. La minuterie
  /// continue de tourner, mais Android peut geler le processus et l'empêcher de
  /// se déclencher: au retour, on recalcule donc l'inactivité réelle plutôt que
  /// de faire confiance à la minuterie.
  ///
  /// La contrepartie — un coffre ouvert survit en arrière-plan — est compensée
  /// par `FLAG_SECURE` côté Android, qui vide la vignette du sélecteur
  /// d'applications.
  ///
  /// `detached` reste un verrouillage immédiat: le processus s'arrête.
  void handleLifecycle(AppLifecycleState state) {
    if (!isUnlocked) {
      return;
    }
    if (state == AppLifecycleState.detached) {
      lock();
      return;
    }
    if (state == AppLifecycleState.resumed) {
      if (idleTime >= _autoLockDelay) {
        lock();
      } else {
        // Réarmer sur le temps restant, sans remettre le compteur à zéro:
        // revenir sur l'app n'est pas une activité.
        _autoLockTimer?.cancel();
        _autoLockTimer = Timer(_autoLockDelay - idleTime, lock);
      }
    }
  }

  /// Deux clefs désignent-elles la même entrée ?
  ///
  /// Même règle que le modèle: casse ignorée, écritures Unicode confondues.
  static bool _sameKey(String a, String b) =>
      canonicalKey(a) == canonicalKey(b);

  void _adopt({
    required SecureKey key,
    required Uint8List salt,
    required KdfParams params,
    required Vault vault,
  }) {
    _key?.dispose();
    _key = key;
    _salt = salt;
    _fileParams = params;
    _vault = vault;
    _restartAutoLock();
    notifyListeners();
  }

  void _restartAutoLock() {
    _autoLockTimer?.cancel();
    _lastActivity = DateTime.now();
    _idleWatch
      ..reset()
      ..start();
    _autoLockTimer = Timer(_autoLockDelay, lock);
  }

  @override
  void dispose() {
    _autoLockTimer?.cancel();
    _key?.dispose();
    _key = null;
    _vault = null;
    _clipboard.dispose();
    super.dispose();
  }
}
