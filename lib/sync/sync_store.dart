import 'dart:io';
import 'dart:typed_data';

import '../storage/private_directory.dart';

/// Où vit l'état chiffré de la synchronisation.
///
/// Deux emplacements: un changement de mot de passe doit remplacer ce fichier
/// **et** le coffre, et rien ne remplace deux fichiers d'un coup. Le suivant
/// est écrit d'abord; au déverrouillage, celui que la clef ouvre est le bon.
abstract interface class SyncStore {
  Future<Uint8List?> read();
  Future<Uint8List?> readNext();
  Future<void> write(Uint8List bytes);
  Future<void> writeNext(Uint8List bytes);

  /// Le suivant devient le courant. Sans effet s'il n'y en a pas.
  Future<void> commitNext();

  /// Oublie le suivant.
  Future<void> dropNext();

  /// Efface les deux.
  Future<void> delete();
}

class SyncFile implements SyncStore {
  SyncFile(this.directory);

  final Directory directory;

  File get file => File('${directory.path}/sync.safe');
  File get nextFile => File('${directory.path}/sync.safe.next');
  File get _temp => File('${directory.path}/sync.safe.tmp');

  @override
  Future<Uint8List?> read() => _read(file);

  @override
  Future<Uint8List?> readNext() => _read(nextFile);

  Future<Uint8List?> _read(File source) async =>
      await source.exists() ? source.readAsBytes() : null;

  @override
  Future<void> write(Uint8List bytes) => _write(file, bytes);

  @override
  Future<void> writeNext(Uint8List bytes) => _write(nextFile, bytes);

  /// Un seul temporaire suffit: la session met ces écritures en file.
  Future<void> _write(File target, Uint8List bytes) async {
    await createPrivateDirectory(directory);
    try {
      await _temp.writeAsBytes(bytes, flush: true);
      await _temp.rename(target.path);
    } catch (_) {
      if (await _temp.exists()) {
        await _temp.delete();
      }
      rethrow;
    }
  }

  @override
  Future<void> commitNext() async {
    if (await nextFile.exists()) {
      await nextFile.rename(file.path);
    }
  }

  @override
  Future<void> dropNext() async {
    if (await nextFile.exists()) {
      await nextFile.delete();
    }
  }

  @override
  Future<void> delete() async {
    for (final target in [file, nextFile, _temp]) {
      if (await target.exists()) {
        await target.delete();
      }
    }
  }
}
