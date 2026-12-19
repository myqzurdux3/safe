import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../crypto/vault_crypto.dart';
import '../l10n/app_localizations.dart';
import '../state/vault_session.dart';
import '../sync/sync_client.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_key.dart';
import '../util/clipboard.dart';
import 'theme/safe_theme.dart';
import 'widgets/primary_button.dart';
import 'widgets/safe_dialog.dart';
import 'widgets/safe_toast.dart';

/// L'état de la synchronisation en une phrase.
String syncStatusLabel(L t, SyncEngine sync) => switch (sync.status) {
  SyncStatus.off => t.syncOff,
  SyncStatus.syncing => t.syncSyncing,
  SyncStatus.upToDate => t.syncUpToDate,
  SyncStatus.offline => t.syncOffline,
  SyncStatus.needsPassword => t.syncNeedsPassword,
  SyncStatus.disconnected => t.syncDisconnected,
  SyncStatus.rejected => t.syncRejected,
  SyncStatus.full => t.syncFull,
  SyncStatus.failed => t.syncFailed,
};

String _explain(L t, Object error) => switch (error) {
  WrongPasswordException() => t.syncErrorPassword,
  ErasedVaultException() => t.syncErrorErased,
  RemotePasswordException() => t.syncNeedsPassword,
  OrderUncertainException() => t.syncErrorUncertain,
  SyncException(:final refusal) => switch (refusal) {
    SyncRefusal.invitation => t.syncErrorInvite,
    SyncRefusal.notFound => t.syncErrorNotFound,
    SyncRefusal.wiped => t.syncErrorErased,
    SyncRefusal.full => t.syncFull,
    SyncRefusal.throttled => t.syncErrorThrottled,
    SyncRefusal.conflict || SyncRefusal.invalid => t.syncErrorFailed,
  },
  IOException() || TimeoutException() => t.syncErrorOffline,
  _ => t.syncErrorFailed,
};

/// Connecte cet appareil avec la clef longue. Sert aussi depuis l'écran de
/// création: un appareil sans coffre reçoit alors celui du serveur.
Future<void> showJoinDialog(
  BuildContext context,
  SyncEngine sync, {
  required bool merging,
}) {
  final t = L.of(context);
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FormDialog(
      title: t.syncJoin,
      body: merging ? t.syncJoinMergeBody : t.syncJoinBody,
      fields: [
        (key: 'sync-key', label: t.syncLongKey, obscure: false),
        (key: 'sync-password', label: t.syncMasterPassword, obscure: true),
      ],
      confirm: t.syncJoinConfirm,
      submit: (values) async {
        try {
          await sync.join(values[0], values[1]);
          return null;
        } on FormatException {
          return t.syncErrorKey;
        }
      },
    ),
  );
}

/// Activer, rejoindre, suivre et effacer la synchronisation.
class SyncScreen extends StatefulWidget {
  const SyncScreen({
    required this.session,
    required this.sync,
    this.clipboard,
    super.key,
  });

  final VaultSession session;
  final SyncEngine sync;
  final SecureClipboard? clipboard;

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  L get t => L.of(context);
  SyncEngine get sync => widget.sync;

  Future<void> _form(_FormDialog dialog) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => dialog,
  );

  Future<void> _setUp() async {
    final t = this.t;
    String? key;
    await _form(
      _FormDialog(
        title: t.syncSetUp,
        body: t.syncSetUpBody,
        fields: [
          (key: 'sync-host', label: t.syncHost, obscure: false),
          (key: 'sync-invite', label: t.syncInvite, obscure: false),
        ],
        confirm: t.syncActivate,
        submit: (values) async {
          try {
            SyncKey.checkHost(values[0]);
          } on FormatException {
            return t.syncErrorHost;
          }
          key = await sync.setUp(values[0], values[1]);
          return null;
        },
      ),
    );
    if (key != null && mounted) {
      await _showKey(key!);
    }
  }

  Future<void> _showKey([String? known]) async {
    final key = known ?? await sync.longKey();
    if (key == null || !mounted) {
      return;
    }
    final tokens = SafeTokens.of(context);
    await showDialog<void>(
      context: context,
      builder: (context) => safeDialog(
        context,
        title: t.syncLongKey,
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t.syncKeyBody),
              const SizedBox(height: 16),
              Text(
                key,
                key: const Key('long-key'),
                style: TextStyle(
                  fontFamily: safeMono,
                  fontWeight: FontWeight.w500,
                  fontSize: 14,
                  height: 1.6,
                  color: tokens.ink,
                ),
              ),
            ],
          ),
        ),
        cancel: SafeSecondaryButton(
          label: t.close,
          onPressed: () => Navigator.of(context).pop(),
        ),
        confirm: SafePrimaryButton(
          key: const Key('copy-long-key'),
          label: t.syncKeyCopy,
          onPressed: () async {
            widget.session.touch();
            showSafeToast(context, t.copied);
            try {
              await (widget.clipboard ?? SecureClipboard()).copy(key);
            } catch (_) {
              if (context.mounted) {
                showSafeToast(context, t.copyFailed);
              }
            }
          },
        ),
      ),
    );
  }

  Future<void> _enterPassword() => _form(
    _FormDialog(
      title: t.syncEnterPassword,
      body: t.syncEnterPasswordBody,
      fields: [
        (key: 'sync-password', label: t.syncMasterPassword, obscure: true),
      ],
      confirm: t.syncValidate,
      submit: (values) async {
        await sync.submitPassword(values[0]);
        return null;
      },
    ),
  );

  Future<void> _disconnect() => _form(
    _FormDialog(
      title: t.syncDisconnect,
      body: t.syncDisconnectBody,
      confirm: t.syncDisconnect,
      submit: (_) async {
        await sync.disconnect();
        return null;
      },
    ),
  );

  Future<void> _eraseServer() async {
    var done = false;
    await _form(
      _FormDialog(
        title: t.syncEraseServer,
        body: t.syncEraseServerBody,
        confirm: t.syncErase,
        submit: (_) async {
          await sync.eraseServer();
          done = true;
          return null;
        },
      ),
    );
    if (done && mounted) {
      showSafeToast(context, t.syncServerErased);
    }
  }

  Future<void> _eraseAll() async {
    final t = this.t;
    String? orphan;
    await _form(
      _FormDialog(
        title: t.syncEraseAll,
        body: t.syncEraseAllBody,
        fields: [
          (
            key: 'sync-word',
            label: t.syncEraseWordHint(t.syncEraseWord),
            obscure: false,
          ),
          (key: 'sync-password', label: t.syncMasterPassword, obscure: true),
        ],
        confirm: t.syncErase,
        submit: (values) async {
          if (values[0].trim() != t.syncEraseWord) {
            return t.syncEraseWordWrong(t.syncEraseWord);
          }
          try {
            await sync.eraseEverywhere(values[1]);
          } on OrderUndeliverableException {
            orphan = values[1];
          }
          return null;
        },
      ),
    );
    if (orphan != null && mounted) {
      await _form(
        _FormDialog(
          title: t.syncEraseAll,
          body: t.syncEraseOnlyHereBody,
          confirm: t.syncEraseOnlyHere,
          submit: (_) async {
            await sync.eraseThisDevice(orphan!);
            return null;
          },
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = SafeTokens.of(context);
    return Scaffold(
      backgroundColor: tokens.pageBackground,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: SafeMetrics.gutter),
          child: ListenableBuilder(
            listenable: sync,
            builder: (context, _) => ListView(
              padding: const EdgeInsets.only(bottom: 28),
              children: [
                _header(tokens),
                if (sync.isConnected)
                  ..._connected(tokens)
                else
                  ..._off(tokens),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(SafeTokens tokens) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).maybePop(),
        child: Semantics(
          button: true,
          label: t.back,
          child: Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 20, right: 30),
            child: Icon(
              Icons.arrow_back,
              size: 18,
              color: tokens.secondaryText,
            ),
          ),
        ),
      ),
      Semantics(
        header: true,
        namesRoute: true,
        child: Text(
          t.syncTitle,
          style: SafeText.screenTitle.copyWith(color: tokens.ink),
        ),
      ),
      const SizedBox(height: 16),
    ],
  );

  List<Widget> _off(SafeTokens tokens) => [
    Text(t.syncIntro, style: safeParagraph.copyWith(color: tokens.ink)),
    const SizedBox(height: 24),
    SafePrimaryButton(
      key: const Key('sync-set-up'),
      label: t.syncSetUp,
      onPressed: _setUp,
    ),
    const SizedBox(height: 10),
    SafeSecondaryButton(
      key: const Key('sync-join'),
      label: t.syncJoin,
      onPressed: () => showJoinDialog(context, sync, merging: true),
    ),
  ];

  List<Widget> _connected(SafeTokens tokens) {
    final last = sync.lastSync;
    final needsPassword = sync.status == SyncStatus.needsPassword;
    return [
      Text(
        syncStatusLabel(t, sync),
        key: const Key('sync-status'),
        style: safeParagraph.copyWith(color: tokens.ink),
      ),
      if (last != null)
        Text(
          t.syncLast(TimeOfDay.fromDateTime(last).format(context)),
          style: SafeText.meta.copyWith(color: tokens.secondaryText),
        ),
      const SizedBox(height: 16),
      SafePrimaryButton(
        key: const Key('sync-now'),
        label: needsPassword ? t.syncEnterPassword : t.syncNow,
        busy: sync.status == SyncStatus.syncing,
        onPressed: sync.status == SyncStatus.syncing
            ? null
            : needsPassword
            ? _enterPassword
            : () {
                widget.session.touch();
                unawaited(sync.syncNow());
              },
      ),
      const SizedBox(height: 20),
      _card(tokens, [
        _tile(
          tokens,
          'sync-show-key',
          Icons.key_outlined,
          t.syncShowKey,
          t.syncShowKeySubtitle,
          _showKey,
        ),
        _tile(
          tokens,
          'sync-disconnect',
          Icons.link_off,
          t.syncDisconnect,
          t.syncDisconnectSubtitle,
          _disconnect,
        ),
      ]),
      const SizedBox(height: 20),
      _card(tokens, [
        _tile(
          tokens,
          'sync-erase-server',
          Icons.cloud_off_outlined,
          t.syncEraseServer,
          t.syncEraseServerSubtitle,
          _eraseServer,
        ),
        _tile(
          tokens,
          'sync-erase-all',
          Icons.delete_forever_outlined,
          t.syncEraseAll,
          t.syncEraseAllSubtitle,
          _eraseAll,
          danger: true,
        ),
      ]),
    ];
  }

  Widget _card(SafeTokens tokens, List<Widget> tiles) => Material(
    color: tokens.cardSurface,
    borderRadius: BorderRadius.circular(SafeMetrics.cardRadius),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (i, tile) in tiles.indexed) ...[
          if (i > 0) Divider(height: 1, thickness: 1, color: tokens.hairline),
          tile,
        ],
      ],
    ),
  );

  Widget _tile(
    SafeTokens tokens,
    String key,
    IconData icon,
    String title,
    String subtitle,
    Future<void> Function() onTap, {
    bool danger = false,
  }) {
    final color = danger ? Theme.of(context).colorScheme.error : null;
    return ListTile(
      key: Key(key),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      minVerticalPadding: 14,
      minLeadingWidth: 20,
      horizontalTitleGap: 14,
      leading: Icon(icon, size: 18, color: color ?? tokens.secondaryText),
      title: Text(
        title,
        style: SafeText.listTitle.copyWith(color: color ?? tokens.ink),
      ),
      subtitle: Text(
        subtitle,
        style: SafeText.meta.copyWith(color: tokens.secondaryText),
      ),
      onTap: () {
        widget.session.touch();
        unawaited(onTap());
      },
    );
  }
}

typedef _Field = ({String key, String label, bool obscure});

/// Une boîte qui garde la saisie et dit ce qui a échoué, au lieu de se fermer
/// sur une erreur et d'obliger à recoller une clef de soixante caractères.
class _FormDialog extends StatefulWidget {
  const _FormDialog({
    required this.title,
    required this.body,
    required this.confirm,
    required this.submit,
    this.fields = const [],
  });

  final String title;
  final String body;
  final String confirm;
  final List<_Field> fields;

  /// Rend un message d'erreur, ou `null` quand c'est fait.
  final Future<String?> Function(List<String> values) submit;

  @override
  State<_FormDialog> createState() => _FormDialogState();
}

class _FormDialogState extends State<_FormDialog> {
  late final List<TextEditingController> _controllers = [
    for (final _ in widget.fields) TextEditingController(),
  ];
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) {
      return;
    }
    final t = L.of(context);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.submit([for (final c in _controllers) c.text]);
    } catch (failure) {
      error = _explain(t, failure);
    }
    if (!mounted) {
      return;
    }
    // Un verrouillage ou un effacement a pu déjà dépiler cette boîte.
    if (error == null && (route?.isCurrent ?? false)) {
      navigator.pop();
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = SafeTokens.of(context);
    return PopScope(
      canPop: !_busy,
      child: safeDialog(
        context,
        title: widget.title,
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.body),
              for (final (i, field) in widget.fields.indexed)
                safeField(
                  tokens,
                  key: Key(field.key),
                  controller: _controllers[i],
                  label: field.label,
                  obscure: field.obscure,
                  autofocus: i == 0,
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    key: const Key('sync-error'),
                    style: SafeText.meta.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
        cancel: SafeSecondaryButton(
          label: L.of(context).cancel,
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        confirm: SafePrimaryButton(
          key: const Key('sync-confirm'),
          label: widget.confirm,
          busy: _busy,
          onPressed: _busy ? null : _submit,
        ),
      ),
    );
  }
}
