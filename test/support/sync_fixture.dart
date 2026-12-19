import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:safe/state/vault_session.dart';
import 'package:safe/storage/blob_store.dart';
import 'package:safe/storage/vault_file.dart';
import 'package:safe/sync/sync_client.dart';
import 'package:safe/sync/sync_engine.dart';
import 'package:safe/sync/sync_store.dart';
import 'package:safe/util/clipboard.dart';
import 'package:safe_server/server.dart';
import 'package:safe_server/store.dart';

import 'session_fixture.dart';

/// Le vrai serveur, sur la boucle locale, dans un dossier jetable.
class TestServer {
  TestServer._(this.directory, this.store, this.http);

  static Future<TestServer> start({int quota = 100 * 1024 * 1024}) async {
    final dir = await Directory.systemTemp.createTemp('safe_sync_serveur');
    final store = Store(dir, quota: quota);
    final http = SafeServer(
      store,
      limiter: FailureLimiter(max: 100000),
      log: (line) => fail('erreur du serveur: $line'),
    );
    await http.start(port: 0);
    final server = TestServer._(dir, store, http);
    addTearDown(() async {
      await http.stop();
      await dir.delete(recursive: true);
    });
    return server;
  }

  final Directory directory;
  final Store store;
  final SafeServer http;

  String get host => '127.0.0.1:${http.port}';

  Iterable<File> get files =>
      directory.listSync(recursive: true).whereType<File>();

  Directory get account =>
      Directory('${directory.path}/vaults').listSync().single as Directory;

  File get vault => File('${account.path}/vault');
}

/// Un appareil complet, sur de vrais fichiers.
class Device {
  Device._(this.directory);

  static Future<Device> start({Directory? directory}) async {
    final dir =
        directory ??
        await Directory.systemTemp.createTemp('safe_sync_appareil');
    final device = Device._(dir);
    final crypto = await testCrypto();
    device
      ..session = VaultSession(
        crypto: crypto,
        storage: VaultFile(dir),
        blobs: BlobFileStore(Directory('${dir.path}/blobs')),
        clipboard: SecureClipboard(),
        autoLockDelay: const Duration(minutes: 10),
        kdfParams: testKdfParams,
        sync: SyncFile(dir),
      )
      ..engine = SyncEngine(
        session: device.session,
        crypto: crypto,
        debounce: const Duration(hours: 1),
        connect: (host, secrets) =>
            device.client = FaultyClient(host, secrets, device.faults),
      );
    addTearDown(() async {
      device.engine.dispose();
      device.session.dispose();
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    });
    return device;
  }

  final Directory directory;
  final Faults faults = Faults();
  late final VaultSession session;
  late final SyncEngine engine;
  FaultyClient? client;

  Map<String, String> get content => {
    for (final e in session.vault!.entries) e.key: e.value,
  };

  Iterable<File> get files =>
      directory.listSync(recursive: true).whereType<File>();
}

/// Pannes à provoquer. Les appels sont comptés dans l'ordre.
class Faults {
  /// Coupe avant le n-ième appel: le serveur n'a rien reçu.
  int? cutBefore;

  /// Coupe après le n-ième appel: le serveur a agi, la réponse s'est perdue.
  int? cutAfter;
  int calls = 0;

  /// Appelé avant chaque publication, pour glisser un concurrent.
  Future<void> Function()? beforePublish;

  /// Remplace les octets reçus.
  Uint8List Function(Uint8List)? corrupt;

  /// Tous les corps envoyés.
  final List<Uint8List> sent = [];

  void reset() {
    cutBefore = cutAfter = null;
    beforePublish = null;
    corrupt = null;
    calls = 0;
  }
}

class FaultyClient extends SyncClient {
  FaultyClient(super.host, super.secrets, this.faults)
    : super(insecureLoopback: true);

  final Faults faults;

  Future<T> _run<T>(Future<T> Function() action) async {
    final n = ++faults.calls;
    if (n == faults.cutBefore) {
      throw const SocketException('coupure avant');
    }
    final result = await action();
    if (n == faults.cutAfter) {
      throw const SocketException('coupure après');
    }
    return result;
  }

  Uint8List _out(Uint8List body) {
    faults.sent.add(body);
    return body;
  }

  Uint8List _in(Uint8List body) => faults.corrupt?.call(body) ?? body;

  @override
  Future<void> create(String invite, Uint8List body) =>
      _run(() => super.create(invite, _out(body)));

  @override
  Future<(int, Uint8List)?> fetch({int? known}) => _run(() async {
    final answer = await super.fetch(known: known);
    return answer == null ? null : (answer.$1, _in(answer.$2));
  });

  @override
  Future<void> publish(int expected, Uint8List body) async {
    final hook = faults.beforePublish;
    faults.beforePublish = null;
    await hook?.call();
    return _run(() => super.publish(expected, _out(body)));
  }

  @override
  Future<void> wipe(int expected, Uint8List body) =>
      _run(() => super.wipe(expected, _out(body)));

  @override
  Future<void> remove() => _run(super.remove);

  @override
  Future<Set<String>> blobIds() => _run(super.blobIds);

  @override
  Future<Uint8List> readBlob(String id) =>
      _run(() async => _in(await super.readBlob(id)));

  @override
  Future<void> writeBlob(String id, Uint8List body) =>
      _run(() => super.writeBlob(id, _out(body)));

  @override
  Future<void> deleteBlob(String id) => _run(() => super.deleteBlob(id));
}
