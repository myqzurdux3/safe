import 'dart:typed_data';

import '../model/vault.dart';

/// Une version du coffre telle qu'elle est publiée, sous le mot de passe.
///
/// L'ascendance y est: un numéro de révision plus grand ne prouve pas qu'une
/// version descend de la dernière vue. Après la restauration d'une sauvegarde
/// du serveur, l'histoire bifurque, et prendre l'autre branche pour une suite
/// ferait passer ses absences pour des suppressions.
class RemoteVault {
  RemoteVault({required this.vault, required this.history});

  factory RemoteVault.fromBytes(Uint8List bytes) {
    if (bytes.length < 2) {
      throw const FormatException('Version publiée tronquée');
    }
    final count = ByteData.sublistView(bytes).getUint16(0);
    final start = 2 + count * idLength;
    if (count == 0 || count > maxHistory || bytes.length < start) {
      throw const FormatException('Ascendance invalide');
    }
    return RemoteVault(
      history: [
        for (var i = 2; i < start; i += idLength)
          _hex(Uint8List.sublistView(bytes, i, i + idLength)),
      ],
      vault: Vault.fromBytes(Uint8List.sublistView(bytes, start)),
    );
  }

  static const String vaultMagic = 'SAFEVER1';
  static const String wipeMagic = 'SAFEWIP1';
  static const int idLength = 16;

  /// Au-delà, un appareil absent trop longtemps est traité comme une
  /// bifurcation: union, donc rien de perdu.
  static const int maxHistory = 1000;

  final Vault vault;

  /// Identifiants des versions, la plus récente d'abord, elle comprise.
  final List<String> history;

  /// Cette version descend-elle de la dernière vue ?
  bool descendsFrom(List<String> seen) =>
      seen.isEmpty || history.contains(seen.first);

  Uint8List toBytes() {
    final content = vault.toBytes();
    final start = 2 + history.length * idLength;
    final out = Uint8List(start + content.length);
    ByteData.sublistView(out).setUint16(0, history.length);
    for (final (i, id) in history.indexed) {
      for (var j = 0; j < idLength; j++) {
        out[2 + i * idLength + j] = int.parse(
          id.substring(j * 2, j * 2 + 2),
          radix: 16,
        );
      }
    }
    out.setRange(start, out.length, content);
    content.fillRange(0, content.length, 0);
    return out;
  }

  static String _hex(Uint8List bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// Ce que le mot de passe authentifie en plus du contenu: le coffre et la
  /// révision. Sans cela, la clef longue seule suffirait à re-publier une
  /// vieille version sous un numéro neuf.
  static Uint8List context(Uint8List vaultId, int revision) {
    final out = Uint8List(vaultId.length + 8)
      ..setRange(0, vaultId.length, vaultId);
    ByteData.sublistView(out).setUint64(vaultId.length, revision);
    return out;
  }
}

/// Un ordre d'effacement ne vaut qu'un temps: le serveur qui en aurait gardé un
/// sous le coude ne peut pas le ressortir des années plus tard.
class WipeOrder {
  static const Duration life = Duration(days: 91);

  static Uint8List seal(DateTime now) =>
      Uint8List(8)..buffer.asByteData().setInt64(0, now.millisecondsSinceEpoch);

  static void check(Uint8List bytes, DateTime now) {
    if (bytes.length != 8) {
      throw const FormatException('Ordre d\'effacement invalide');
    }
    final age =
        now.millisecondsSinceEpoch - ByteData.sublistView(bytes).getInt64(0);
    if (age > life.inMilliseconds) {
      throw const FormatException('Ordre d\'effacement périmé');
    }
  }
}
