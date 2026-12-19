import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Refus explicite, rendu tel quel en code HTTP.
class Refusal implements Exception {
  const Refusal(this.status);
  final int status;
}

/// Refus d'identification: compte inconnu, mauvais jeton, invitation fausse.
/// Seuls ceux-là comptent pour le limiteur.
class AccessRefusal extends Refusal {
  const AccessRefusal(super.status);
}

final RegExp _idShape = RegExp(r'^[0-9a-f]{32}$');
final RegExp _tokenShape = RegExp(r'^[0-9a-f]{64}$');

bool isId(String text) => _idShape.hasMatch(text);

String hashOf(String secret) => sha256.convert(utf8.encode(secret)).toString();

/// Égalité sans sortie anticipée.
bool _same(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

/// Les comptes, sur le disque:
///
/// ```
/// invites/<sha256 de l'invitation>     date d'expiration
/// vaults/<id>/meta.json                empreinte du jeton, effacement éventuel
/// vaults/<id>/vault                    révision (8 octets) puis octets opaques
/// vaults/<id>/blobs/<id>               octets opaques
/// trash/                               en cours de suppression
/// tmp/                                 envois en cours
/// ```
///
/// Rien n'est gardé en mémoire entre deux requêtes: les commandes
/// d'administration agissent sur le même dossier que le serveur en marche.
class Store {
  Store(
    this.root, {
    this.quota = 1024 * 1024 * 1024,
    DateTime Function() now = DateTime.now,
  }) : _now = now;

  final Directory root;

  /// Octets par compte, coffre et pièces jointes réunis.
  final int quota;
  final DateTime Function() _now;

  static const Duration inviteLife = Duration(days: 7);
  static const Duration wipeLife = Duration(days: 90);

  final Random _random = Random.secure();
  final Map<String, Future<void>> _locks = {};

  Directory get _vaults => Directory('${root.path}/vaults');
  Directory get _invites => Directory('${root.path}/invites');
  Directory get _trash => Directory('${root.path}/trash');
  Directory get _tmp => Directory('${root.path}/tmp');

  Directory _dir(String id) {
    if (!isId(id)) {
      throw const Refusal(HttpStatus.notFound);
    }
    return Directory('${_vaults.path}/$id');
  }

  File _meta(String id) => File('${_dir(id).path}/meta.json');
  File _vault(String id) => File('${_dir(id).path}/vault');
  Directory _blobs(String id) => Directory('${_dir(id).path}/blobs');
  File _blob(String id, String blob) {
    if (!isId(blob)) {
      throw const Refusal(HttpStatus.notFound);
    }
    return File('${_blobs(id).path}/$blob');
  }

  String _hex(int bytes) => [
    for (var i = 0; i < bytes; i++)
      _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();

  Future<void> prepare() async {
    for (final dir in [root, _vaults, _invites, _trash, _tmp]) {
      await dir.create(recursive: true);
    }
    if (!Platform.isWindows) {
      final result = await Process.run('chmod', ['700', root.path]);
      if (result.exitCode != 0) {
        throw FileSystemException('chmod 700 refusé', root.path);
      }
    }
  }

  /// Au démarrage: les envois interrompus ne reprendront pas.
  Future<void> clearTemporaries() async {
    await for (final entity in _tmp.list()) {
      await entity.delete(recursive: true);
    }
  }

  /// Termine les suppressions interrompues et applique les expirations.
  Future<void> sweep() async {
    await for (final entity in _trash.list()) {
      await entity.delete(recursive: true);
    }
    await for (final entity in _invites.list()) {
      if (entity is File && await _expired(entity)) {
        await entity.delete();
      }
    }
    for (final id in await vaultIds()) {
      await _locked(id, () async {
        final meta = await _readMeta(id);
        final wiped = meta?['wipedUntil'];
        if (wiped is! int) {
          return;
        }
        if (_now().millisecondsSinceEpoch >= wiped) {
          await _discard(id);
        } else if (await _blobs(id).exists()) {
          await _blobs(id).delete(recursive: true);
        }
      });
    }
  }

  // --- Invitations ---------------------------------------------------------

  Future<String> invite() async {
    final code = _hex(20);
    final until = _now().add(inviteLife).millisecondsSinceEpoch;
    await File(
      '${_invites.path}/${hashOf(code)}',
    ).writeAsString('$until', flush: true);
    return code;
  }

  Future<bool> _expired(File invite) async {
    final until = int.tryParse(await invite.readAsString());
    return until == null || _now().millisecondsSinceEpoch >= until;
  }

  Future<void> checkInvite(String code) async {
    final ticket = File('${_invites.path}/${hashOf(code)}');
    if (!await ticket.exists() || await _expired(ticket)) {
      throw const AccessRefusal(HttpStatus.forbidden);
    }
  }

  // --- Comptes -------------------------------------------------------------

  Future<List<String>> vaultIds() async => [
    await for (final entity in _vaults.list())
      if (entity is Directory && isId(_name(entity))) _name(entity),
  ];

  Future<void> create({
    required String id,
    required String token,
    required String invite,
    required File body,
  }) => _locked(id, () async {
    final dir = _dir(id);
    if (!_tokenShape.hasMatch(token)) {
      throw const Refusal(HttpStatus.forbidden);
    }
    await _checkQuota(id, await body.length());
    await checkInvite(invite);
    if (await dir.exists()) {
      throw const AccessRefusal(HttpStatus.forbidden);
    }
    final ticket = File('${_invites.path}/${hashOf(invite)}');
    // L'effacement du fichier est ce qui consomme l'invitation: de deux
    // demandes simultanées, une seule y parvient.
    try {
      await ticket.delete();
    } on FileSystemException {
      throw const Refusal(HttpStatus.forbidden);
    }
    final draft = await _tmp.createTemp('compte');
    await File(
      '${draft.path}/meta.json',
    ).writeAsString(jsonEncode({'token': hashOf(token)}), flush: true);
    await Directory('${draft.path}/blobs').create();
    await _writeRevision(File('${draft.path}/vault'), 1, body);
    await draft.rename(dir.path);
  });

  /// Un compte inconnu et un mauvais jeton donnent la même réponse.
  Future<void> authorize(String id, String token) async {
    final expected = (await _readMeta(id))?['token'];
    // L'empreinte est calculée dans tous les cas, pour un temps comparable.
    final actual = hashOf(token);
    if (expected is! String || !_same(expected, actual)) {
      throw const AccessRefusal(HttpStatus.notFound);
    }
  }

  Future<Map<String, Object?>?> _readMeta(String id) async {
    try {
      final decoded = jsonDecode(await _meta(id).readAsString());
      return decoded is Map<String, Object?> ? decoded : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> remove(String id) => _locked(id, () async {
    if (!await _dir(id).exists()) {
      throw const Refusal(HttpStatus.notFound);
    }
    await _discard(id);
  });

  /// Le renommage d'abord: le compte disparaît d'un coup, même si
  /// l'effacement des fichiers est interrompu.
  Future<void> _discard(String id) async {
    final grave = Directory('${_trash.path}/${_hex(16)}');
    await _dir(id).rename(grave.path);
    await grave.delete(recursive: true);
  }

  // --- Coffre --------------------------------------------------------------

  Future<int> revision(String id) async {
    final handle = await _open(_vault(id));
    try {
      return _revisionOf(await handle.read(8));
    } finally {
      await handle.close();
    }
  }

  /// Révision et contenu lus par la même poignée: un remplacement simultané ne
  /// peut pas les désaccorder.
  Future<(int, Uint8List)> readVault(String id) async {
    final handle = await _open(_vault(id));
    try {
      final bytes = await handle.read(await handle.length());
      return (_revisionOf(bytes), Uint8List.sublistView(bytes, 8));
    } finally {
      await handle.close();
    }
  }

  Future<int> writeVault(String id, int expected, File body) =>
      _locked(id, () async {
        await _refuseWiped(id);
        await _matching(id, expected);
        await _checkQuota(id, await body.length(), replacing: _vault(id));
        await _writeRevision(_vault(id), expected + 1, body);
        return expected + 1;
      });

  /// Remplace le coffre par un ordre d'effacement et détruit les blobs.
  Future<int> wipe(String id, int expected, File body) => _locked(id, () async {
    await _refuseWiped(id);
    await _matching(id, expected);
    final meta = (await _readMeta(id))!;
    meta['wipedUntil'] = _now().add(wipeLife).millisecondsSinceEpoch;
    await _writeRevision(_vault(id), expected + 1, body);
    await _replace(_meta(id), utf8.encode(jsonEncode(meta)));
    if (await _blobs(id).exists()) {
      await _blobs(id).delete(recursive: true);
    }
    return expected + 1;
  });

  Future<void> _matching(String id, int expected) async {
    if (await revision(id) != expected) {
      throw const Refusal(HttpStatus.preconditionFailed);
    }
  }

  Future<void> _refuseWiped(String id) async {
    if ((await _readMeta(id))?['wipedUntil'] != null) {
      throw const Refusal(HttpStatus.gone);
    }
  }

  // --- Pièces jointes ------------------------------------------------------

  Future<List<String>> blobIds(String id) async {
    final dir = _blobs(id);
    if (!await dir.exists()) {
      return [];
    }
    return [
      await for (final entity in dir.list())
        if (entity is File && isId(_name(entity))) _name(entity),
    ];
  }

  Future<Uint8List> readBlob(String id, String blob) async {
    try {
      return await _blob(id, blob).readAsBytes();
    } on FileSystemException {
      throw const Refusal(HttpStatus.notFound);
    }
  }

  Future<void> writeBlob(String id, String blob, File body) =>
      _locked(id, () async {
        final destination = _blob(id, blob);
        await _refuseWiped(id);
        await _checkQuota(id, await body.length(), replacing: destination);
        await body.rename(destination.path);
      });

  Future<void> deleteBlob(String id, String blob) => _locked(id, () async {
    final file = _blob(id, blob);
    if (await file.exists()) {
      await file.delete();
    }
  });

  // --- Outils --------------------------------------------------------------

  Future<int> usage(String id) async {
    var total = 0;
    if (!await _dir(id).exists()) {
      return 0;
    }
    await for (final entity in _dir(id).list(recursive: true)) {
      if (entity is File) {
        total += await entity.length();
      }
    }
    return total;
  }

  Future<void> _checkQuota(String id, int added, {File? replacing}) async {
    final freed = replacing != null && await replacing.exists()
        ? await replacing.length()
        : 0;
    if (await usage(id) - freed + added > quota) {
      throw const Refusal(HttpStatus.insufficientStorage);
    }
  }

  File newTemporary() => File('${_tmp.path}/${_hex(16)}');

  Future<void> _writeRevision(File target, int revision, File body) async {
    final header = Uint8List(8);
    ByteData.sublistView(header).setUint64(0, revision);
    await _replace(target, [...header, ...await body.readAsBytes()]);
  }

  Future<void> _replace(File target, List<int> bytes) async {
    final temp = newTemporary();
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(target.path);
    } catch (_) {
      if (await temp.exists()) {
        await temp.delete();
      }
      rethrow;
    }
  }

  Future<RandomAccessFile> _open(File file) async {
    try {
      return await file.open();
    } on FileSystemException {
      throw const Refusal(HttpStatus.notFound);
    }
  }

  static int _revisionOf(Uint8List bytes) =>
      ByteData.sublistView(bytes).getUint64(0);

  static String _name(FileSystemEntity entity) =>
      entity.path.split(Platform.pathSeparator).last;

  /// Une seule écriture à la fois par compte.
  Future<T> _locked<T>(String id, Future<T> Function() action) async {
    final previous = _locks[id];
    final done = Completer<void>();
    _locks[id] = done.future;
    try {
      await previous;
      return await action();
    } finally {
      done.complete();
      if (identical(_locks[id], done.future)) {
        _locks.remove(id);
      }
    }
  }
}
