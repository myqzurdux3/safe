import 'dart:typed_data';

import '../crypto/vault_crypto.dart';
import '../storage/blob_store.dart';
import 'sync_key.dart';

/// La couche extérieure: ce que le serveur reçoit.
///
/// Le contenu est déjà chiffré par le mot de passe maître; cette couche exige
/// en plus la clef longue, et cache au serveur le sel, les paramètres et la
/// taille exacte.
class SyncCrypto {
  SyncCrypto(this._crypto, this._secrets);

  final VaultCrypto _crypto;
  final SyncSecrets _secrets;

  static const String magic = 'SAFESYN1';

  /// En deçà, tous les objets ont la même taille.
  static const int minPadded = 1024;

  Uint8List sealVault(Uint8List inner, int revision) =>
      _seal(inner, _context(1, null, revision));

  Uint8List openVault(Uint8List outer, int revision) =>
      _open(outer, _context(1, null, revision));

  Uint8List sealBlob(Uint8List blob, String id) =>
      _seal(blob, _context(2, id, 0));

  Uint8List openBlob(Uint8List outer, String id) =>
      _open(outer, _context(2, id, 0));

  Uint8List _seal(Uint8List inner, Uint8List context) => _crypto.sealLabeled(
    pad(inner),
    _secrets.outerKey,
    magic: magic,
    context: context,
  );

  Uint8List _open(Uint8List outer, Uint8List context) => unpad(
    _crypto.openLabeled(
      outer,
      _secrets.outerKey,
      magic: magic,
      context: context,
    ),
  );

  Uint8List _context(int type, String? id, int revision) {
    final out = Uint8List(16 + 1 + 16 + 8);
    out.setRange(0, 16, _secrets.vaultId);
    out[16] = type;
    if (id != null) {
      out.setRange(17, 33, fromHex(checkBlobId(id)));
    }
    ByteData.sublistView(out).setUint64(33, revision, Endian.little);
    return out;
  }

  /// Taille Padmé: au plus 12 % de plus, et très peu de tailles distinctes.
  static int paddedLength(int length) {
    if (length <= minPadded) {
      return minPadded;
    }
    final exponent = length.bitLength - 1;
    final dropped = exponent - exponent.bitLength;
    final mask = (1 << dropped) - 1;
    return (length + mask) & ~mask;
  }

  static Uint8List pad(Uint8List data) =>
      Uint8List(paddedLength(data.length + 1))
        ..setRange(0, data.length, data)
        ..[data.length] = 0x80;

  /// N'est appelé que sur un contenu déjà authentifié.
  static Uint8List unpad(Uint8List padded) {
    var end = padded.length - 1;
    while (end >= 0 && padded[end] == 0) {
      end--;
    }
    if (end < 0 || padded[end] != 0x80) {
      throw const FormatException('Complément invalide');
    }
    return Uint8List.sublistView(padded, 0, end);
  }
}
