import 'dart:async';
import 'dart:io';

import 'package:safe_server/server.dart';
import 'package:safe_server/store.dart';

const _usage = '''
safe-server — dépôt d'octets chiffrés pour safe

  serve [port]     écoute sur 127.0.0.1 (8787 par défaut)
  invite           crée une invitation, valable 7 jours, pour un coffre
  list             comptes et espace occupé
  remove <id>      efface un compte et tout son contenu

SAFE_DATA          dossier des données (défaut: /var/lib/safe-server)
SAFE_QUOTA_MB      espace par compte, en Mio (défaut: 1024)
''';

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  final quota = int.tryParse(env['SAFE_QUOTA_MB'] ?? '1024');
  if (quota == null || quota < 1) {
    _fail('SAFE_QUOTA_MB doit être un entier positif');
  }
  final store = Store(
    Directory(env['SAFE_DATA'] ?? '/var/lib/safe-server'),
    quota: quota * 1024 * 1024,
  );
  switch (args) {
    case ['serve']:
      await _serve(store, 8787);
    case ['serve', final port] when int.tryParse(port) != null:
      await _serve(store, int.parse(port));
    case ['invite']:
      await store.prepare();
      stdout.writeln(await store.invite());
    case ['list']:
      await store.prepare();
      for (final id in await store.vaultIds()) {
        final size = (await store.usage(id)) / (1024 * 1024);
        stdout.writeln('$id  ${size.toStringAsFixed(1)} Mio');
      }
    case ['remove', final id]:
      await store.prepare();
      try {
        await store.remove(id);
      } on Refusal {
        _fail('Compte inconnu');
      }
      stdout.writeln('Effacé');
    default:
      _fail(_usage);
  }
}

Future<void> _serve(Store store, int port) async {
  final server = SafeServer(store);
  await server.start(port: port);
  stdout.writeln('safe-server écoute sur 127.0.0.1:${server.port}');
  await Future.any([
    ProcessSignal.sigterm.watch().first,
    ProcessSignal.sigint.watch().first,
  ]);
  await server.stop();
  exit(0);
}

Never _fail(String message) {
  stderr.writeln(message);
  exit(64);
}
