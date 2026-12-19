import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sodium/sodium_sumo.dart';

import 'crypto/vault_crypto.dart';
import 'l10n/app_localizations.dart';
import 'state/vault_session.dart';
import 'storage/app_settings.dart';
import 'storage/blob_store.dart';
import 'storage/private_directory.dart';
import 'storage/shared_copies.dart';
import 'storage/vault_file.dart';
import 'storage/vault_transfer.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_store.dart';
import 'ui/home_screen.dart';
import 'ui/theme/safe_theme.dart';
import 'ui/unlock_screen.dart';
import 'util/clipboard.dart';
import 'util/screen_security.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final sodium = await SodiumSumoInit.init();
  final crypto = VaultCrypto(sodium);
  final directory = await VaultFile.defaultDirectory();
  // Au démarrage et pas seulement à la première écriture: une installation
  // antérieure au resserrement des droits resterait sinon ouverte aux autres
  // comptes jusqu'à la prochaine sauvegarde.
  await createPrivateDirectory(directory);
  final storage = VaultFile(directory);
  final blobs = BlobFileStore(Directory('${directory.path}/blobs'));
  final clipboard = SecureClipboard();

  // Réglages lus avant de construire quoi que ce soit: le délai de
  // verrouillage doit être le bon dès la première seconde.
  final settings = SettingsFile(directory);
  final loaded = await settings.read();

  // Le natif démarre en mode bloqué; on ne le relâche que si l'utilisateur l'a
  // explicitement demandé.
  if (!loaded.blockScreenshots) {
    await const ScreenSecurity().setBlocked(false);
  }

  final session = VaultSession(
    crypto: crypto,
    storage: storage,
    blobs: blobs,
    clipboard: clipboard,
    autoLockDelay: loaded.autoLockDelay,
    sync: SyncFile(directory),
    onErase: () async {
      await settings.erase();
      await eraseSharedCopies();
    },
  );

  runApp(
    SafeApp(
      session: session,
      // Construit même si rien n'est activé: il n'ouvre aucune connexion tant
      // que l'utilisateur n'a pas connecté cet appareil.
      sync: SyncEngine(session: session, crypto: crypto),
      transfer: VaultTransfer(
        crypto: crypto,
        storage: storage,
        session: session,
      ),
      clipboard: clipboard,
      settings: settings,
      // Initialisée depuis le disque: l'application ne doit pas s'afficher une
      // fraction de seconde dans la mauvaise langue avant de se corriger.
      language: ValueNotifier(loaded.language),
    ),
  );
}

class SafeApp extends StatelessWidget {
  SafeApp({
    required this.session,
    required this.transfer,
    required this.clipboard,
    this.settings,
    this.sync,
    ValueNotifier<AppLanguage>? language,
    super.key,
  }) : language = language ?? ValueNotifier(AppLanguage.system);

  final VaultSession session;
  final VaultTransfer transfer;
  final SecureClipboard clipboard;
  final SettingsStore? settings;

  /// Absent dans les tests qui ne s'occupent pas de synchronisation.
  final SyncEngine? sync;

  /// La langue choisie, qui peut changer sans quitter l'application: l'écran
  /// de réglages écrit ici, et tout se redessine.
  final ValueNotifier<AppLanguage> language;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppLanguage>(
    valueListenable: language,
    builder: (context, langue, _) => _app(langue),
  );

  Widget _app(AppLanguage langue) => MaterialApp(
    title: 'safe',
    debugShowCheckedModeBanner: false,
    // Le détecteur d'activité est posé ici, et non dans `VaultGate`: `home:`
    // est *à l'intérieur* de la première route du `Navigator`, alors que les
    // écrans empilés — édition, réglages, dialogues, générateur, visionneuse —
    // en sont des frères dans l'`Overlay`. Un détecteur placé plus bas ne
    // voyait donc rien de ce qui s'y passait, et le coffre se verrouillait
    // sous les doigts. `builder` enveloppe le `Navigator` entier.
    builder: (context, child) => Focus(
      canRequestFocus: false,
      // Les frappes remontent jusqu'ici depuis le champ qui a le focus:
      // clavier matériel comme logiciel, toute frappe vaut activité.
      onKeyEvent: (_, _) {
        session.touch();
        return KeyEventResult.ignored;
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => session.touch(),
        onPointerSignal: (_) => session.touch(),
        child: child ?? const SizedBox.shrink(),
      ),
    ),
    // `null` = suivre l'appareil. Une langue ni française ni anglaise retombe
    // sur la première de `supportedLocales`, le français.
    locale: langue.locale,
    localizationsDelegates: L.localizationsDelegates,
    supportedLocales: L.supportedLocales,
    theme: safeLightTheme(),
    // Clair uniquement: voir la note de safe_theme.dart et la section « ce qui
    // n'est pas fait » de la spec.
    themeMode: ThemeMode.light,
    home: VaultGate(
      session: session,
      transfer: transfer,
      clipboard: clipboard,
      settings: settings,
      sync: sync,
      language: language,
    ),
  );
}

/// Aiguillage entre l'écran de verrou et la liste, et point d'ancrage du
/// verrouillage automatique.
///
/// C'est ici que passe le cycle de vie de l'application. Les signaux
/// d'activité, eux, sont captés plus haut, au-dessus du `Navigator`.
class VaultGate extends StatefulWidget {
  const VaultGate({
    required this.session,
    required this.transfer,
    required this.clipboard,
    this.settings,
    this.sync,
    this.language,
    super.key,
  });

  final VaultSession session;
  final VaultTransfer transfer;
  final SecureClipboard clipboard;
  final SettingsStore? settings;
  final SyncEngine? sync;

  /// Transmise jusqu'aux réglages, qui sont le seul écran à l'écrire.
  final ValueNotifier<AppLanguage>? language;

  @override
  State<VaultGate> createState() => _VaultGateState();
}

class _VaultGateState extends State<VaultGate> with WidgetsBindingObserver {
  late Future<bool> _vaultExists;
  late bool _etaitOuvert = widget.session.isUnlocked;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.session.addListener(_onSessionChanged);
    _vaultExists = widget.session.vaultExists();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.session.removeListener(_onSessionChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.session.handleLifecycle(state);
    if (state == AppLifecycleState.resumed) {
      widget.sync?.resumed();
    }
  }

  void _onSessionChanged() {
    if (!mounted) {
      return;
    }
    final unlocked = widget.session.isUnlocked;
    final justLocked = _etaitOuvert && !unlocked;
    _etaitOuvert = unlocked;

    if (!unlocked) {
      // Un écran empilé (fiche, création, réglages) survivrait au verrouillage
      // et resterait affiché par-dessus l'écran de verrou: on le dépile. Après
      // la frame, pour que les écrans concernés aient d'abord pu réagir au
      // verrouillage — la fiche et la création effacent leur saisie à ce
      // moment-là, et c'est le clair à l'écran que ce délai fait disparaître,
      // pas un obstacle au dépilement: `popUntil` ne consulte pas `PopScope`.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        final navigator = Navigator.maybeOf(context);
        if (navigator != null && navigator.canPop()) {
          navigator.popUntil((route) => route.isFirst);
        }
      });
    }

    if (justLocked) {
      // Relu seulement ici: cette valeur ne sert qu'à l'écran de verrou, et la
      // relire à chaque notification faisait un accès disque par sauvegarde,
      // plus une reconstruction complète de la liste par-dessus la sienne.
      //
      // Corps en bloc, pas en flèche: une lambda en flèche rend la valeur
      // assignée, donc un Future, ce que setState refuse.
      final exists = widget.session.vaultExists();
      setState(() {
        _vaultExists = exists;
      });
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.session.isUnlocked
      ? HomeScreen(
          session: widget.session,
          clipboard: widget.clipboard,
          transfer: widget.transfer,
          settings: widget.settings,
          sync: widget.sync,
          language: widget.language,
        )
      : FutureBuilder<bool>(
          future: _vaultExists,
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }
            return UnlockScreen(
              session: widget.session,
              isCreation: !snapshot.data!,
              sync: widget.sync,
            );
          },
        );
}
