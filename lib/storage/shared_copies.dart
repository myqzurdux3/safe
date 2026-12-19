import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Efface ce que partager un fichier laisse derrière soi.
///
/// Sur Android, le partage et le sélecteur de fichiers déposent une copie dans
/// le cache privé de l'application — en clair pour une pièce jointe. Ailleurs,
/// le dossier temporaire est celui de tout le système: on n'y touche pas.
Future<void> eraseSharedCopies() async {
  if (!Platform.isAndroid) {
    return;
  }
  final cache = await getTemporaryDirectory();
  if (!await cache.exists()) {
    return;
  }
  await for (final entity in cache.list()) {
    await entity.delete(recursive: true);
  }
}
