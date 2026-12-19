import 'dart:convert';
import 'dart:typed_data';

import '../model/vault.dart';
import 'remote_vault.dart';

/// Une clef de session passée: de quoi relire ce que le serveur porte encore
/// tant que le nouveau mot de passe n'y a pas été publié.
class PreviousKey {
  const PreviousKey({required this.salt, required this.key});

  final Uint8List salt;
  final Uint8List key;
}

/// Ce que cet appareil sait de sa synchronisation.
///
/// Vit dans `sync.safe`, scellé par la clef de session: rien n'en est lisible
/// coffre fermé.
class SyncState {
  SyncState({
    required this.key,
    required this.revision,
    required this.base,
    this.salt,
    this.previousKeys = const [],
    this.cleanup = const {},
    this.invite,
    this.history = const [],
    this.boundTo,
  });

  factory SyncState.fromBytes(Uint8List bytes) {
    try {
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      if (json['v'] != 1) {
        throw const FormatException('Version inconnue');
      }
      return SyncState(
        key: json['key']! as String,
        revision: json['rev']! as int,
        base: Vault.fromBytes(base64.decode(json['base']! as String)),
        salt: switch (json['salt']) {
          final String text => base64.decode(text),
          _ => null,
        },
        previousKeys: [
          for (final raw in json['previous']! as List<Object?>)
            if (raw case {'salt': final String salt, 'key': final String key})
              PreviousKey(salt: base64.decode(salt), key: base64.decode(key)),
        ],
        cleanup: {...(json['cleanup']! as List<Object?>).cast<String>()},
        invite: json['invite'] as String?,
        history: (json['history']! as List<Object?>).cast<String>(),
        boundTo: switch (json['boundTo']) {
          final String text => base64.decode(text),
          _ => null,
        },
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('État de synchronisation illisible');
    }
  }

  /// La clef longue.
  final String key;

  /// Dernière révision vue; zéro tant que rien n'a été publié.
  final int revision;

  /// Le coffre tel que le serveur le portait à [revision].
  final Vault base;

  /// Le sel du coffre à [revision]: il dit quel mot de passe l'ouvre.
  final Uint8List? salt;
  final List<PreviousKey> previousKeys;

  /// Blobs qui sont peut-être encore sur le serveur sans plus y servir.
  final Set<String> cleanup;

  /// Invitation pas encore consommée.
  final String? invite;

  /// Ascendance de [base], la plus récente d'abord; voir [RemoteVault].
  final List<String> history;

  /// Empreinte du fichier coffre que cet état accompagne. Ne sert qu'à
  /// l'état en attente: il n'est adopté que si ce coffre a bien été écrit.
  final Uint8List? boundTo;

  SyncState copyWith({
    int? revision,
    Vault? base,
    Uint8List? salt,
    List<PreviousKey>? previousKeys,
    Set<String>? cleanup,
    List<String>? history,
    Uint8List? boundTo,
    bool published = false,
  }) => SyncState(
    key: key,
    revision: revision ?? this.revision,
    base: base ?? this.base,
    salt: salt ?? this.salt,
    previousKeys: previousKeys ?? this.previousKeys,
    cleanup: cleanup ?? this.cleanup,
    invite: published ? null : invite,
    history: history ?? this.history,
    boundTo: boundTo ?? this.boundTo,
  );

  Uint8List toBytes() => Uint8List.fromList(
    JsonUtf8Encoder().convert({
      'v': 1,
      'key': key,
      'rev': revision,
      'base': base64.encode(base.toBytes()),
      'salt': salt == null ? null : base64.encode(salt!),
      'previous': [
        for (final previous in previousKeys)
          {
            'salt': base64.encode(previous.salt),
            'key': base64.encode(previous.key),
          },
      ],
      'cleanup': [...cleanup],
      'invite': invite,
      'history': history,
      'boundTo': boundTo == null ? null : base64.encode(boundTo!),
    }),
  );
}

bool sameBytes(List<int>? a, List<int>? b) {
  if (a == null || b == null || a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
