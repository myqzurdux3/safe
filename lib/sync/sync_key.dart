import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart';

/// La clef longue: l'adresse du serveur et le secret partagé entre appareils.
///
/// Elle ne suffit pas à lire le coffre — il faut aussi le mot de passe maître —
/// mais elle suffit à effacer la copie du serveur.
class SyncKey {
  SyncKey._(this.host, this._secret);

  /// Tire une clef neuve pour [host].
  factory SyncKey.generate(SodiumSumo sodium, String host) =>
      SyncKey._(checkHost(host), sodium.randombytes.buf(secretLength));

  /// Relit une clef collée par l'utilisateur: casse, espaces et tirets sont
  /// ignorés. Lève [FormatException] au moindre caractère faux.
  factory SyncKey.parse(SodiumSumo sodium, String text) {
    final clean = text.replaceAll(RegExp(r'\s'), '');
    final first = clean.indexOf(':');
    final last = clean.lastIndexOf(':');
    if (first < 0 ||
        last <= first ||
        clean.substring(0, first).toLowerCase() != _prefix) {
      throw const FormatException('Ce n\'est pas une clef de synchronisation');
    }
    final host = checkHost(clean.substring(first + 1, last));
    final raw = _decode(clean.substring(last + 1));
    if (raw.length != secretLength + _checkLength) {
      throw const FormatException('Clef de synchronisation incomplète');
    }
    final secret = raw.sublist(0, secretLength);
    final expected = _check(sodium, host, secret);
    for (var i = 0; i < _checkLength; i++) {
      if (raw[secretLength + i] != expected[i]) {
        throw const FormatException('Clef de synchronisation mal recopiée');
      }
    }
    return SyncKey._(host, secret);
  }

  static const int secretLength = 32;
  static const int _checkLength = 4;
  static const String _prefix = 'safe1';
  static const String _alphabet = '0123456789abcdefghjkmnpqrstvwxyz';

  /// Hôte, avec un port facultatif. Ni schéma ni chemin.
  final String host;
  final Uint8List _secret;

  /// Normalise et vérifie une adresse saisie. Un `https://` de tête est toléré;
  /// tout autre schéma, un chemin ou un identifiant est refusé.
  static String checkHost(String input) {
    var host = input.trim().toLowerCase();
    if (host.startsWith('https://')) {
      host = host.substring('https://'.length);
    }
    if (host.endsWith('/')) {
      host = host.substring(0, host.length - 1);
    }
    final shape = RegExp(
      r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*(:[0-9]{1,5})?$',
    );
    if (host.length > 253 || !shape.hasMatch(host)) {
      throw const FormatException('Adresse de serveur invalide');
    }
    return host;
  }

  /// La forme à recopier, en groupes de cinq caractères.
  String encode(SodiumSumo sodium) {
    final raw = [..._secret, ..._check(sodium, host, _secret)];
    final text = _encode(raw);
    final groups = [
      for (var i = 0; i < text.length; i += 5)
        text.substring(i, i + 5 > text.length ? text.length : i + 5),
    ];
    return '$_prefix:$host:${groups.join('-')}';
  }

  SyncSecrets derive(SodiumSumo sodium) {
    final master = SecureKey.fromList(sodium, _secret);
    SecureKey sub(int id, int length) => sodium.crypto.kdf.deriveFromKey(
      masterKey: master,
      context: 'safesync',
      subkeyId: BigInt.from(id),
      subkeyLen: length,
    );
    final id = sub(1, 16);
    final token = sub(2, 32);
    try {
      return SyncSecrets(
        vaultId: id.extractBytes(),
        authToken: token.extractBytes(),
        outerKey: sub(3, 32),
      );
    } finally {
      master.dispose();
      id.dispose();
      token.dispose();
    }
  }

  static Uint8List _check(SodiumSumo sodium, String host, Uint8List secret) =>
      sodium.crypto
          .genericHash(
            message: Uint8List.fromList([...utf8.encode(host), 0, ...secret]),
            outLen: 32,
          )
          .sublist(0, _checkLength);

  static String _encode(List<int> bytes) {
    final out = StringBuffer();
    var buffer = 0;
    var bits = 0;
    for (final byte in bytes) {
      buffer = (buffer << 8) | byte;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.write(_alphabet[(buffer >> bits) & 31]);
      }
      buffer &= (1 << bits) - 1;
    }
    if (bits > 0) {
      out.write(_alphabet[(buffer << (5 - bits)) & 31]);
    }
    return out.toString();
  }

  static Uint8List _decode(String text) {
    final out = BytesBuilder();
    var buffer = 0;
    var bits = 0;
    // Crockford: les lettres qu'on confond avec un chiffre valent ce chiffre.
    final clean = text
        .toLowerCase()
        .replaceAll('-', '')
        .replaceAll('o', '0')
        .replaceAll(RegExp('[il]'), '1');
    for (final char in clean.split('')) {
      final value = char.isEmpty ? -1 : _alphabet.indexOf(char);
      if (value < 0) {
        throw const FormatException('Caractère inattendu dans la clef');
      }
      buffer = (buffer << 5) | value;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.addByte((buffer >> bits) & 255);
      }
      buffer &= (1 << bits) - 1;
    }
    if (buffer != 0) {
      throw const FormatException('Clef de synchronisation mal recopiée');
    }
    return out.toBytes();
  }
}

/// Les trois valeurs dérivées de la clef longue.
class SyncSecrets {
  SyncSecrets({
    required this.vaultId,
    required this.authToken,
    required this.outerKey,
  });

  final Uint8List vaultId;
  final Uint8List authToken;
  final SecureKey outerKey;

  String get vaultIdHex => toHex(vaultId);
  String get tokenHex => toHex(authToken);

  void dispose() => outerKey.dispose();
}

String toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List fromHex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);
