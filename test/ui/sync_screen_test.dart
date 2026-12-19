import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safe/crypto/vault_crypto.dart';
import 'package:safe/state/vault_session.dart';
import 'package:safe/sync/sync_client.dart';
import 'package:safe/sync/sync_engine.dart';
import 'package:safe/sync/sync_store.dart';
import 'package:safe/ui/settings_screen.dart';
import 'package:safe/ui/sync_screen.dart';
import 'package:safe/ui/unlock_screen.dart';
import 'package:safe/util/clipboard.dart';

import '../support/session_fixture.dart';

class _MemorySyncStore implements SyncStore {
  Uint8List? current;
  Uint8List? next;

  @override
  Future<Uint8List?> read() async => current;
  @override
  Future<Uint8List?> readNext() async => next;
  @override
  Future<void> write(Uint8List bytes) async => current = bytes;
  @override
  Future<void> writeNext(Uint8List bytes) async => next = bytes;
  @override
  Future<void> commitNext() async {
    current = next ?? current;
    next = null;
  }

  @override
  Future<void> dropNext() async => next = null;

  @override
  Future<void> delete() async => current = next = null;
}

/// Le serveur réduit à une variable: ces tests portent sur l'écran.
class _Cloud {
  int revision = 0;
  Uint8List? vault;
  bool wiped = false;
}

class _Client extends SyncClient {
  _Client(super.host, super.secrets, this.cloud);

  final _Cloud cloud;

  @override
  Future<void> create(String invite, Uint8List body) async {
    if (invite != 'bonne') {
      throw const SyncException(SyncRefusal.invitation);
    }
    cloud
      ..revision = 1
      ..vault = body;
  }

  @override
  Future<(int, Uint8List)?> fetch({int? known}) async {
    final vault = cloud.vault;
    if (vault == null) {
      throw const SyncException(SyncRefusal.notFound);
    }
    return known == cloud.revision ? null : (cloud.revision, vault);
  }

  @override
  Future<void> publish(int expected, Uint8List body) async {
    cloud
      ..revision = expected + 1
      ..vault = body;
  }

  @override
  Future<void> wipe(int expected, Uint8List body) async {
    await publish(expected, body);
    cloud.wiped = true;
  }

  @override
  Future<void> remove() async => cloud.vault = null;

  @override
  Future<Set<String>> blobIds() async => {};
}

Future<(VaultSession, SyncEngine)> _appareil(
  _Cloud cloud, {
  bool ouvert = true,
}) async {
  final VaultCrypto crypto = await testCrypto();
  final session = VaultSession(
    crypto: crypto,
    storage: MemoryVaultStore(),
    blobs: MemoryBlobStore(),
    clipboard: SecureClipboard(),
    autoLockDelay: const Duration(minutes: 10),
    kdfParams: testKdfParams,
    sync: _MemorySyncStore(),
  );
  final engine = SyncEngine(
    session: session,
    crypto: crypto,
    connect: (host, secrets) => _Client(host, secrets, cloud),
  );
  if (ouvert) {
    await session.create(testPassword);
  }
  return (session, engine);
}

void main() {
  Future<void> fermer(
    WidgetTester tester,
    VaultSession session,
    SyncEngine engine,
  ) async {
    session.lock();
    await tester.pumpAndSettle();
    engine.dispose();
    session.dispose();
  }

  Future<String> activer(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('sync-set-up')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('sync-host')),
      'sync.exemple.fr',
    );
    await tester.enterText(find.byKey(const Key('sync-invite')), 'bonne');
    await tester.tap(find.byKey(const Key('sync-confirm')));
    await tester.pumpAndSettle();
    final cle = tester.widget<Text>(find.byKey(const Key('long-key'))).data!;
    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    return cle;
  }

  testWidgets('éteinte, la ligne des réglages le dit', (tester) async {
    final (session, engine) = await _appareil(_Cloud());
    await tester.pumpWidget(
      wrapScreen(
        SettingsScreen(session: session, settings: null, sync: engine),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Éteinte: rien ne quitte cet appareil'), findsOneWidget);
    await tester.tap(find.byKey(const Key('sync')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sync-set-up')), findsOneWidget);
    await fermer(tester, session, engine);
  });

  testWidgets('activer montre la clef longue, une faute garde la saisie', (
    tester,
  ) async {
    final (session, engine) = await _appareil(_Cloud());
    await tester.pumpWidget(
      wrapScreen(SyncScreen(session: session, sync: engine)),
    );
    await tester.tap(find.byKey(const Key('sync-set-up')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('sync-host')), 'http://x');
    await tester.tap(find.byKey(const Key('sync-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Adresse invalide'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('sync-host')), 'a.fr');
    await tester.enterText(find.byKey(const Key('sync-invite')), 'fausse');
    await tester.tap(find.byKey(const Key('sync-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Invitation refusée'), findsOneWidget);
    expect(find.text('a.fr'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();

    expect(await activer(tester), startsWith('safe1:sync.exemple.fr:'));
    expect(find.text('À jour'), findsOneWidget);
    await fermer(tester, session, engine);
  });

  testWidgets('un appareil sans coffre rejoint depuis l\'accueil', (
    tester,
  ) async {
    final cloud = _Cloud();
    final (a, moteurA) = await _appareil(cloud);
    final cle = await moteurA.setUp('a.fr', 'bonne');
    final (b, moteurB) = await _appareil(cloud, ouvert: false);
    await tester.pumpWidget(
      wrapScreen(UnlockScreen(session: b, isCreation: true, sync: moteurB)),
    );
    await tester.ensureVisible(find.byKey(const Key('join-sync')));
    await tester.tap(find.byKey(const Key('join-sync')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('sync-key')), 'nimporte');
    await tester.enterText(find.byKey(const Key('sync-password')), 'x');
    await tester.tap(find.byKey(const Key('sync-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('mal recopiée'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('sync-key')), cle);
    await tester.tap(find.byKey(const Key('sync-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Mot de passe incorrect'), findsOneWidget);
    expect(b.isUnlocked, isFalse);
    await tester.enterText(
      find.byKey(const Key('sync-password')),
      testPassword,
    );
    await tester.tap(find.byKey(const Key('sync-confirm')));
    await tester.pumpAndSettle();
    expect(b.isUnlocked, isTrue);
    await fermer(tester, a, moteurA);
    await fermer(tester, b, moteurB);
  });

  testWidgets('effacer partout exige le mot et le mot de passe', (
    tester,
  ) async {
    final cloud = _Cloud();
    final (session, engine) = await _appareil(cloud);
    await tester.pumpWidget(
      wrapScreen(SyncScreen(session: session, sync: engine)),
    );
    await activer(tester);
    await tester.ensureVisible(find.byKey(const Key('sync-erase-all')));
    await tester.tap(find.byKey(const Key('sync-erase-all')));
    await tester.pumpAndSettle();

    Future<void> essayer(String mot, String passe) async {
      await tester.enterText(find.byKey(const Key('sync-word')), mot);
      await tester.enterText(find.byKey(const Key('sync-password')), passe);
      await tester.tap(find.byKey(const Key('sync-confirm')));
      await tester.pumpAndSettle();
    }

    await essayer('', testPassword);
    expect(find.text('Taper EFFACER pour confirmer'), findsOneWidget);
    await essayer('EFFACER', 'mauvais');
    expect(find.text('Mot de passe incorrect'), findsOneWidget);
    expect(cloud.wiped, isFalse);
    expect(await session.vaultExists(), isTrue);

    await essayer('EFFACER', testPassword);
    expect(cloud.wiped, isTrue);
    expect(await session.vaultExists(), isFalse);
    expect(session.isUnlocked, isFalse);
    await fermer(tester, session, engine);
  });
}
