import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:sodium/sodium_sumo.dart';

import '../crypto/vault_crypto.dart';
import '../model/vault.dart';
import '../state/vault_session.dart';
import 'remote_vault.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';
import 'sync_key.dart';
import 'sync_state.dart';
import 'vault_merge.dart';

enum SyncStatus {
  /// Jamais activée sur cet appareil, ou coffre verrouillé.
  off,
  syncing,
  upToDate,

  /// Le serveur ne répond pas. Le coffre local marche normalement.
  offline,

  /// Le mot de passe maître a changé sur un autre appareil.
  needsPassword,

  /// Le serveur ne connaît plus ce coffre. Rien n'est effacé ici.
  disconnected,

  /// Le serveur a présenté un contenu altéré, ou une version plus ancienne que
  /// la dernière vue. Rien n'a été accepté.
  rejected,

  /// Plus de place sur le serveur.
  full,
  failed,
}

/// Le serveur présente une révision antérieure à la dernière vue.
class RollbackException implements Exception {
  const RollbackException();
}

/// La clef mène à un coffre qui a été effacé partout.
class ErasedVaultException implements Exception {
  const ErasedVaultException();
}

/// Le serveur ne peut pas transmettre d'ordre d'effacement: il ne connaît plus
/// ce coffre, ou présente autre chose.
class OrderUndeliverableException implements Exception {
  const OrderUndeliverableException();
}

/// Un ordre d'effacement est parti sans confirmation. Le serveur l'a peut-être,
/// et il peut encore prendre effet.
class OrderUncertainException implements Exception {
  const OrderUncertainException();
}

/// Synchronise la session ouverte avec le serveur.
///
/// Ne travaille que coffre déverrouillé, et n'ouvre aucune connexion tant que
/// la synchronisation n'a pas été activée.
class SyncEngine extends ChangeNotifier {
  SyncEngine({
    required VaultSession session,
    required VaultCrypto crypto,
    SyncClient Function(String host, SyncSecrets secrets)? connect,
    this.debounce = const Duration(seconds: 3),
  }) : _session = session,
       _crypto = crypto,
       _connect = connect ?? SyncClient.new {
    _session.addListener(_onSession);
  }

  final VaultSession _session;
  final VaultCrypto _crypto;
  final SyncClient Function(String host, SyncSecrets secrets) _connect;

  /// Attente après une modification, pour n'envoyer qu'une fois une rafale.
  final Duration debounce;

  static const int _maxAttempts = 5;

  SyncStatus _status = SyncStatus.off;
  SyncStatus get status => _status;

  DateTime? _lastSync;
  DateTime? get lastSync => _lastSync;

  bool get isConnected => _status != SyncStatus.off;

  Timer? _timer;
  Future<void>? _running;
  bool _again = false;
  bool _paused = false;
  bool _disposed = false;

  /// La création du compte a-t-elle été demandée au serveur ?
  bool _creationSent = false;

  /// Et l'a-t-il confirmée ?
  bool _created = false;

  bool _wasUnlocked = false;
  Vault? _seenVault;
  int _seenRekeys = 0;

  SodiumSumo get _sodium => _crypto.sodium;

  void _onSession() {
    final unlocked = _session.isUnlocked;
    final opened = unlocked && !_wasUnlocked;
    _wasUnlocked = unlocked;
    if (!unlocked) {
      _timer?.cancel();
      _seenVault = null;
      _lastSync = null;
      _set(SyncStatus.off);
      return;
    }
    if (opened) {
      _remember();
      unawaited(syncNow());
    } else if (isConnected &&
        (!identical(_session.vault, _seenVault) ||
            _session.rekeys != _seenRekeys)) {
      _remember();
      _timer?.cancel();
      _timer = Timer(debounce, () => unawaited(syncNow()));
    }
  }

  void _remember() {
    _seenVault = _session.vault;
    _seenRekeys = _session.rekeys;
  }

  /// Au retour sur l'application. À appeler après que la session a décidé de
  /// se verrouiller ou non.
  void resumed() {
    if (_session.isUnlocked && isConnected) {
      unawaited(syncNow());
    }
  }

  void _set(SyncStatus status) {
    if (!_disposed && status != _status) {
      _status = status;
      notifyListeners();
    }
  }

  /// Synchronise, ou prolonge d'un tour la synchronisation en cours. Ne lève
  /// jamais: le résultat se lit dans [status].
  Future<void> syncNow() {
    if (_paused || _disposed) {
      return Future.value();
    }
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    _timer?.cancel();
    return _running = _loop().whenComplete(() => _running = null);
  }

  Future<void> _loop() async {
    do {
      _again = false;
      final outcome = await _guarded(_sync);
      _set(_session.isUnlocked ? outcome : SyncStatus.off);
    } while (_again && !_paused && !_disposed && _session.isUnlocked);
  }

  Future<SyncStatus> _guarded(Future<SyncStatus> Function() action) async {
    try {
      return await action();
    } catch (error) {
      return statusFor(error);
    }
  }

  /// L'état qui correspond à une erreur.
  static SyncStatus statusFor(Object error) => switch (error) {
    RemotePasswordException() => SyncStatus.needsPassword,
    RollbackException() ||
    WrongPasswordException() ||
    FormatException() => SyncStatus.rejected,
    SyncException(refusal: SyncRefusal.notFound) => SyncStatus.disconnected,
    SyncException(refusal: SyncRefusal.full) => SyncStatus.full,
    SyncException(refusal: SyncRefusal.throttled) ||
    IOException() ||
    TimeoutException() => SyncStatus.offline,
    _ => SyncStatus.failed,
  };

  /// Ouvre une connexion le temps de [use].
  Future<T> _with<T>(
    SyncKey key,
    Future<T> Function(SyncClient client, SyncCrypto outer, SyncSecrets secrets)
    use,
  ) async {
    final secrets = key.derive(_sodium);
    final client = _connect(key.host, secrets);
    try {
      return await use(client, SyncCrypto(_crypto, secrets), secrets);
    } finally {
      client.close();
      secrets.dispose();
    }
  }

  void _checkSession(int generation) {
    if (_paused || generation != _session.generation) {
      throw StateError('Synchronisation abandonnée');
    }
  }

  Future<SyncStatus> _sync() async {
    final generation = _session.generation;
    if (!_session.isUnlocked) {
      return SyncStatus.off;
    }
    final state = await _session.readSync();
    if (state == null) {
      return SyncStatus.off;
    }
    _set(SyncStatus.syncing);
    return _with(SyncKey.parse(_sodium, state.key), (
      client,
      outer,
      secrets,
    ) async {
      for (var attempt = 0; attempt < _maxAttempts; attempt++) {
        try {
          return await _attempt(generation, client, outer, secrets);
        } on SyncException catch (error) {
          if (error.refusal != SyncRefusal.conflict) {
            rethrow;
          }
        }
      }
      return SyncStatus.failed;
    });
  }

  Future<SyncStatus> _attempt(
    int generation,
    SyncClient client,
    SyncCrypto outer,
    SyncSecrets secrets,
  ) async {
    var state = await _session.readSync();
    if (state == null) {
      return SyncStatus.off;
    }
    final fetched = await _fetch(client, state, outer);
    if (fetched != null && fetched.isWipe) {
      await _session.checkWipe(
        fetched.inner,
        secrets.vaultId,
        fetched.revision,
        state,
      );
      _checkSession(generation);
      await _session.eraseEverything();
      return SyncStatus.off;
    }
    final received = fetched == null
        ? null
        : _session.openRemote(
            fetched.inner,
            secrets.vaultId,
            fetched.revision,
            state,
          );
    final base = _baseFor(state, received);
    final remote = received?.vault ?? state.base;
    final history = received?.history ?? state.history;
    final revision = fetched?.revision ?? state.revision;
    final remoteSalt = fetched == null ? state.salt : fetched.salt;

    final held = await _held();
    late Vault before;
    late Vault merged;
    await _session.mutate((current) {
      _checkSession(generation);
      before = current;
      return merged = mergeVaults(
        base: base,
        local: current,
        remote: remote,
        date: DateTime.now(),
        held: held,
      );
    }, background: true);
    _remember();

    final nextHistory = [
      toHex(_sodium.randombytes.buf(RemoteVault.idLength)),
      ...history.take(RemoteVault.maxHistory - 1),
    ];
    final snapshot = _session.sealForSync(
      secrets.vaultId,
      revision + 1,
      nextHistory,
    );
    final cited = referencedBlobs(snapshot.vault);
    // Tout blob qui a pu atteindre le serveur y est noté avant l'envoi: après
    // une coupure, celui qui ne sert plus sera encore effacé.
    final candidates = {
      ...state.cleanup,
      ...referencedBlobs(state.base),
      ...referencedBlobs(remote),
      ...cited,
    };
    state = await _update(
      generation,
      (s) => s.copyWith(
        revision: revision,
        base: remote,
        salt: remoteSalt,
        history: history,
        cleanup: candidates,
      ),
    );
    await _session.dropBlobs(
      referencedBlobs(before).difference(referencedBlobs(merged)),
    );

    final onServer = candidates.isEmpty || revision == 0
        ? const <String>{}
        : await client.blobIds();
    final local = await _session.localBlobs();

    Future<void> upload() async {
      for (final id in cited.difference(onServer).intersection(local)) {
        _checkSession(generation);
        await client.writeBlob(
          id,
          outer.sealBlob(await _session.readSealedBlob(id), id),
        );
      }
    }

    var published = revision;
    if (revision == 0) {
      // Premier envoi: le compte n'existe pas encore, il faut le créer avant
      // d'y déposer des pièces jointes.
      _creationSent = true;
      await client.create(state.invite!, outer.sealVault(snapshot.sealed, 1));
      _created = true;
      published = 1;
    } else {
      await upload();
      if (!sameVault(snapshot.vault, remote) ||
          !sameBytes(snapshot.salt, remoteSalt)) {
        await client.publish(
          revision,
          outer.sealVault(snapshot.sealed, revision + 1),
        );
        published = revision + 1;
      }
    }
    if (published != revision) {
      await _update(
        generation,
        (s) => s.copyWith(
          revision: published,
          base: snapshot.vault,
          salt: snapshot.salt,
          history: nextHistory,
          // Le serveur ne porte plus rien que les anciennes clefs ouvrent —
          // sauf si le mot de passe a encore changé pendant l'envoi.
          previousKeys: [
            for (final previous in s.previousKeys)
              if (sameBytes(previous.salt, snapshot.salt)) previous,
          ],
          published: true,
        ),
      );
    }
    if (revision == 0) {
      await upload();
    }

    for (final id in candidates.difference(cited).intersection(onServer)) {
      await client.deleteBlob(id);
    }
    await _update(generation, (s) => s.copyWith(cleanup: const {}));

    for (final id in cited.difference(local)) {
      _checkSession(generation);
      await _session.recoverBlob(id);
      if (onServer.contains(id) &&
          !(await _session.localBlobs()).contains(id)) {
        await _session.storeBlob(
          id,
          outer.openBlob(await client.readBlob(id), id),
        );
      }
    }
    _lastSync = DateTime.now();
    return SyncStatus.upToDate;
  }

  /// Les blobs présents ici, ceux mis de côté mais encore cités compris.
  Future<Set<String>> _held() async {
    final vault = _session.vault;
    final local = await _session.localBlobs();
    final missing = vault == null
        ? const <String>{}
        : referencedBlobs(vault).difference(local);
    for (final id in missing) {
      await _session.recoverBlob(id);
    }
    return missing.isEmpty ? local : await _session.localBlobs();
  }

  /// La base de la fusion. Si la version reçue ne descend pas de la dernière
  /// vue, il n'y en a pas: la fusion est alors une union, et rien de ce que
  /// l'autre branche ignore ne passe pour supprimé.
  Vault _baseFor(SyncState state, RemoteVault? received) =>
      received == null || received.descendsFrom(state.history)
      ? state.base
      : Vault.empty;

  Future<SyncState> _update(
    int generation,
    SyncState Function(SyncState state) change,
  ) async {
    late SyncState next;
    await _session.updateSync((current) {
      _checkSession(generation);
      if (current == null) {
        throw StateError('Synchronisation abandonnée');
      }
      return next = change(current);
    });
    return next;
  }

  Future<_Fetched?> _fetch(
    SyncClient client,
    SyncState state,
    SyncCrypto outer,
  ) async {
    final (int, Uint8List)? answer;
    try {
      answer = await client.fetch(
        known: state.revision == 0 ? null : state.revision,
      );
    } on SyncException catch (error) {
      // Compte pas encore créé: c'est ce tour-ci qui le fera.
      if (error.refusal == SyncRefusal.notFound &&
          state.revision == 0 &&
          state.invite != null) {
        return null;
      }
      rethrow;
    }
    if (answer == null) {
      return null;
    }
    final (revision, bytes) = answer;
    if (revision <= state.revision) {
      throw const RollbackException();
    }
    return _Fetched(revision, outer.openVault(bytes, revision));
  }

  // --- Gestes de l'utilisateur ----------------------------------------------

  /// Active la synchronisation: crée le compte sur [host] et y publie le
  /// coffre. Rend la clef longue à recopier sur les autres appareils.
  ///
  /// Lève si le compte n'a pas pu être créé; rien n'est alors connecté.
  Future<String> setUp(String host, String invite) async {
    final key = SyncKey.generate(_sodium, host).encode(_sodium);
    await _idle();
    final generation = _session.generation;
    await _refuseIfConnected();
    // Écrit avant l'envoi: si la réponse se perd, le compte créé n'est pas
    // orphelin, la clef est là.
    await _session.updateSync(
      (_) => SyncState(
        key: key,
        revision: 0,
        base: Vault.empty,
        invite: invite.trim(),
      ),
    );
    _set(SyncStatus.syncing);
    _creationSent = _created = false;
    final task = _sync();
    // Vue comme la synchronisation en cours: aucune autre ne démarre à côté.
    _running = task.then<void>((_) {}, onError: (_) {});
    try {
      _set(await task);
    } catch (error) {
      if (_created || (_creationSent && error is! SyncException)) {
        // Le compte existe, ou peut-être: la réponse s'est perdue. Jeter la
        // clef le rendrait orphelin; la prochaine synchronisation reprendra.
        _set(statusFor(error));
        return key;
      }
      if (generation == _session.generation) {
        await _session.updateSync((_) => null);
      }
      _set(SyncStatus.off);
      rethrow;
    } finally {
      _running = null;
    }
    return key;
  }

  /// Remplacer une connexion existante perdrait la seule copie de sa clef.
  Future<void> _refuseIfConnected() async {
    if (await _session.readSync() != null) {
      throw StateError('Déjà connecté');
    }
  }

  /// Connecte cet appareil à un coffre déjà synchronisé.
  ///
  /// [password] est le mot de passe maître de ce coffre; il devient celui de
  /// cet appareil, dont le contenu est fusionné. Rien ne change ici tant que
  /// les deux secrets n'ont pas été vérifiés.
  Future<void> join(String longKey, String password) async {
    final key = SyncKey.parse(_sodium, longKey);
    if (_session.isUnlocked) {
      await _refuseIfConnected();
    }
    await _exclusive(
      () => _with(key, (client, outer, secrets) async {
        final (revision, bytes) = (await client.fetch())!;
        final inner = outer.openVault(bytes, revision);
        if (VaultCrypto.hasMagic(inner, RemoteVault.wipeMagic)) {
          throw const ErasedVaultException();
        }
        await _adopt(
          inner,
          secrets.vaultId,
          revision,
          password,
          SyncState(
            key: key.encode(_sodium),
            revision: revision,
            base: Vault.empty,
          ),
        );
      }),
    );
    await syncNow();
  }

  /// Donne le nouveau mot de passe choisi sur un autre appareil.
  ///
  /// Lève [WrongPasswordException] s'il ne convient pas; le coffre local n'a
  /// alors pas bougé.
  Future<void> submitPassword(String password) async {
    await _exclusive(() => _submitPassword(password));
    await syncNow();
  }

  Future<void> _submitPassword(String password) async {
    final state = await _session.readSync();
    if (state == null) {
      return;
    }
    await _with(SyncKey.parse(_sodium, state.key), (
      client,
      outer,
      secrets,
    ) async {
      final fetched = await _fetch(client, state, outer);
      if (fetched == null) {
        return;
      }
      if (fetched.isWipe) {
        await _session.checkWipe(
          fetched.inner,
          secrets.vaultId,
          fetched.revision,
          state,
          password: password,
        );
        await _session.eraseEverything();
        return;
      }
      await _adopt(
        fetched.inner,
        secrets.vaultId,
        fetched.revision,
        password,
        state,
      );
    });
  }

  Future<void> _adopt(
    Uint8List inner,
    Uint8List vaultId,
    int revision,
    String password,
    SyncState state,
  ) async {
    final held = await _held();
    await _session.adoptRemote(
      sealed: inner,
      vaultId: vaultId,
      revision: revision,
      password: password,
      merge: (local, remote) => mergeVaults(
        base: _baseFor(state, remote),
        local: local,
        remote: remote.vault,
        date: DateTime.now(),
        held: held,
      ),
      state: (remote, salt) => state.copyWith(
        revision: revision,
        base: remote.vault,
        salt: salt,
        history: remote.history,
        previousKeys: const [],
        cleanup: {...state.cleanup, ...referencedBlobs(state.base)},
      ),
    );
  }

  /// La clef longue, pour connecter un autre appareil.
  Future<String?> longKey() async => (await _session.readSync())?.key;

  /// Déconnecte cet appareil, sans rien effacer d'autre.
  Future<void> disconnect() => _exclusive(() async {
    await _session.updateSync((_) => null);
    _set(SyncStatus.off);
  });

  /// Efface le coffre du serveur et déconnecte cet appareil. Lève, sans rien
  /// changer, si le serveur n'a pas confirmé.
  Future<void> eraseServer() => _exclusive(() async {
    final state = await _session.readSync();
    if (state == null) {
      return;
    }
    await _with(SyncKey.parse(_sodium, state.key), (client, _, _) async {
      try {
        await client.remove();
      } on SyncException catch (error) {
        // Déjà parti.
        if (error.refusal != SyncRefusal.notFound) {
          rethrow;
        }
      }
    });
    await _session.updateSync((_) => null);
    _set(SyncStatus.off);
  });

  /// Ordonne l'effacement de tous les appareils, puis efface celui-ci.
  ///
  /// Cet appareil ne s'efface qu'une fois l'ordre confirmé par le serveur. Sinon
  /// lève [WrongPasswordException] si [password] est faux,
  /// [OrderUndeliverableException] si le serveur ne peut pas le transmettre, et
  /// [OrderUncertainException] s'il est parti sans confirmation.
  Future<void> eraseEverywhere(String password) => _exclusive(() async {
    await _session.checkPassword(password);
    final state = await _session.readSync();
    if (state == null) {
      throw StateError('Synchronisation inactive');
    }
    await _with(
      SyncKey.parse(_sodium, state.key),
      (client, outer, secrets) => _order(client, outer, secrets, state),
    );
    await _session.eraseEverything();
  });

  Future<void> _order(
    SyncClient client,
    SyncCrypto outer,
    SyncSecrets secrets,
    SyncState state,
  ) async {
    var sent = false;
    for (var attempt = 0; attempt < _maxAttempts; attempt++) {
      final int revision;
      try {
        final fetched = await _fetch(client, state, outer);
        if (fetched != null && fetched.isWipe) {
          // Un ordre est déjà là: encore faut-il que les autres l'acceptent.
          await _session.checkWipe(
            fetched.inner,
            secrets.vaultId,
            fetched.revision,
            state,
          );
          return;
        }
        if (fetched != null) {
          // La révision annoncée n'est crue qu'une fois authentifiée: sceller
          // un ordre pour un numéro choisi par le serveur lui donnerait de quoi
          // effacer plus tard.
          _session.openRemote(
            fetched.inner,
            secrets.vaultId,
            fetched.revision,
            state,
          );
        }
        revision = fetched?.revision ?? state.revision;
      } catch (error) {
        if (sent) {
          throw const OrderUncertainException();
        }
        switch (statusFor(error)) {
          case SyncStatus.disconnected || SyncStatus.rejected:
            throw const OrderUndeliverableException();
          default:
            rethrow;
        }
      }
      if (revision == 0) {
        throw const OrderUndeliverableException();
      }
      sent = true;
      try {
        await client.wipe(
          revision,
          outer.sealVault(
            _session.sealWipe(secrets.vaultId, revision + 1),
            revision + 1,
          ),
        );
        return;
      } on SyncException catch (error) {
        // Publication concurrente, ou ordre déjà là: relire et vérifier.
        if (error.refusal != SyncRefusal.conflict &&
            error.refusal != SyncRefusal.wiped) {
          throw const OrderUncertainException();
        }
      } catch (_) {
        throw const OrderUncertainException();
      }
    }
    throw const OrderUncertainException();
  }

  /// Efface cet appareil seul. Pour quand le serveur ne connaît plus le coffre
  /// et qu'aucun ordre ne peut donc atteindre les autres.
  Future<void> eraseThisDevice(String password) => _exclusive(() async {
    await _session.checkPassword(password);
    await _session.eraseEverything();
  });

  /// Attend la fin du travail en cours.
  Future<void> _idle() async {
    _timer?.cancel();
    await _running;
  }

  /// Fait [action] sans qu'aucune synchronisation ne tourne en même temps.
  Future<void> _exclusive(Future<void> Function() action) async {
    _paused = true;
    try {
      await _idle();
      await action();
    } finally {
      _paused = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _session.removeListener(_onSession);
    super.dispose();
  }
}

class _Fetched {
  _Fetched(this.revision, this.inner);

  final int revision;
  final Uint8List inner;

  Uint8List get salt => Uint8List.fromList(
    VaultCrypto.headerOf(inner, RemoteVault.vaultMagic).salt,
  );

  bool get isWipe => VaultCrypto.hasMagic(inner, RemoteVault.wipeMagic);
}
