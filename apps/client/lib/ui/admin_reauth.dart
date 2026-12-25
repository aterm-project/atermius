/// Shared by everything that changes accounts, roles or organizations from a
/// panel: the password entered again, the side sheet and the error texts.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'cloud_access/cloud_access_common.dart';
import 'ios_native/ios_native.dart';
import 'mcp_ui_protected.dart';
import 'password_field.dart';

/// Stable error codes of the administration routes, as short texts.
String adminErrorText(BuildContext context, Object error) {
  final l10n = context.l10n;
  if (error is ApiException) {
    if (error.statusCode == 429) return l10n.cloudAccessErrorRateLimited;
    final text = switch (error.code) {
      'INSTANCE_ROLE_PROTECTED' => l10n.adminRoleProtected,
      'INSTANCE_ADMIN_MFA_REQUIRED' => l10n.adminRoleBlockedTitle,
      'INSTANCE_ADMIN_REQUIRED' => l10n.adminRoleErrorNotAllowed,
      'INSTANCE_ROLE_ROOT' => l10n.adminRoleErrorRoot,
      'MEMBER_OWNS_VAULTS' => l10n.offboardErrorOwnsVaults,
      'REAUTH_REQUIRED' => l10n.adminRoleWrongPassword,
      _ => null,
    };
    if (text != null) return text;
  }
  return cloudAccessErrorText(context, error);
}

String instanceRoleLabel(AppLocalizations l10n, String? role) => switch (role) {
  'root' => l10n.adminRoleRoot,
  'admin' => l10n.adminRoleAdmin,
  'auditor' => l10n.adminRoleAuditor,
  _ => l10n.adminRoleNone,
};

/// The password entered again, asked once and kept only by the panel that
/// owns this object. [forget] it when the panel goes.
class AdminReauth {
  AdminReauth(this.app);

  final AppController app;
  String? _verifier;

  /// True while a question is up: a panel shows no progress then.
  final ValueNotifier<bool> asking = ValueNotifier(false);

  void forget() => _verifier = null;

  /// Runs [action] with the login verifier, asking for the password when none
  /// is held and again after the server refused one. A server without
  /// instance roles is never sent one. False when the person cancelled.
  Future<bool> run(
    BuildContext context,
    Future<void> Function(String? loginVerifier) action,
  ) async {
    if (!app.instanceRolesAvailable) {
      await action(null);
      return true;
    }
    var wrong = false;
    while (true) {
      var verifier = _verifier;
      if (verifier == null) {
        if (!context.mounted) return false;
        asking.value = true;
        verifier = await showAppDialog<String>(
          context: context,
          builder: (_) => McpUiProtected(
            child: _PasswordDialog(app: app, wrong: wrong),
          ),
        );
        asking.value = false;
        if (verifier == null) return false;
        _verifier = verifier;
      }
      try {
        await action(verifier);
        return true;
      } on ApiException catch (error) {
        if (error.code != 'REAUTH_REQUIRED') rethrow;
        _verifier = null;
        wrong = true;
      }
    }
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.app, required this.wrong});

  final AppController app;
  final bool wrong;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  late final String? _accountId = widget.app.currentAccountId;
  late final Object _scope = widget.app.authScopeToken;
  ModalRoute<Object?>? _route;
  bool _busy = false;
  Object? _error;

  AppController get app => widget.app;

  bool get _live =>
      app.currentAccountId == _accountId &&
      app.authScopeToken == _scope &&
      !app.workspaceLocked;

  @override
  void initState() {
    super.initState();
    _accountId;
    _scope;
    app.addListener(_onAppChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    app.removeListener(_onAppChanged);
    _password.clear();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _onAppChanged() {
    if (!mounted || _live) return;
    final route = _route;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  Future<void> _submit() async {
    final username = (app.authenticatedUsername ?? _username.text)
        .trim()
        .toLowerCase();
    final password = _password.text;
    final client = app.api;
    if (_busy || username.isEmpty || password.isEmpty || client == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? encoded;
    Object? error;
    try {
      // The same derivation account deletion uses.
      final prelogin = app.authenticatedUsername == null
          ? await client.prelogin(username)
          : await app.preloginCurrentAccount(client);
      if (prelogin['account_id'] != _accountId) {
        throw const _WrongAccount();
      }
      final verifier = await app.crypto.deriveLoginVerifier(
        password,
        KdfParameters.fromJson(
          Map<String, dynamic>.from(prelogin['kdf'] as Map),
        ),
      );
      try {
        encoded = encodeBase64Url(verifier);
      } finally {
        verifier.fillRange(0, verifier.length, 0);
      }
    } catch (caught) {
      error = caught;
    }
    if (!mounted || !_live) return;
    if (encoded != null) {
      Navigator.pop(context, encoded);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final red = TextStyle(color: context.palette.red);
    return AlertDialog(
      key: const ValueKey('admin_password_dialog'),
      scrollable: true,
      title: Text(l10n.adminRolePasswordTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (app.authenticatedUsername == null)
            TextField(
              key: const ValueKey('admin_password_username'),
              controller: _username,
              decoration: InputDecoration(
                labelText: l10n.adminRoleUsernameLabel,
              ),
            ),
          PasswordField(
            fieldKey: const ValueKey('admin_password_field'),
            controller: _password,
            autofocus: true,
            decoration: InputDecoration(labelText: l10n.adminRolePasswordLabel),
            onSubmitted: (_) => unawaited(_submit()),
          ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                error is _WrongAccount
                    ? l10n.adminRoleWrongAccount
                    : adminErrorText(context, error),
                style: red,
              ),
            )
          else if (widget.wrong)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(l10n.adminRoleWrongPassword, style: red),
            ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cloudAccessCancel),
        ),
        FilledButton(
          key: const ValueKey('admin_password_confirm'),
          onPressed: _busy ? null : () => unawaited(_submit()),
          child: Text(l10n.adminRoleConfirm),
        ),
      ],
    );
  }
}

class _WrongAccount implements Exception {
  const _WrongAccount();
}

/// Opens [builder] as a panel over the right edge. It closes itself when the
/// account, server or lock state it was opened for goes, or when [allowed]
/// stops holding.
Future<void> showAdminSideSheet({
  required BuildContext context,
  required AppController app,
  required String title,
  required WidgetBuilder builder,
  bool Function()? allowed,
  String closeKey = 'admin_sheet_close',
}) => showAppDialog<void>(
  context: context,
  motion: AppDialogMotion.sideSheet,
  builder: (_) => _AdminSideSheet(
    app: app,
    title: title,
    builder: builder,
    allowed: allowed,
    closeKey: closeKey,
  ),
);

class _AdminSideSheet extends StatefulWidget {
  const _AdminSideSheet({
    required this.app,
    required this.title,
    required this.builder,
    required this.allowed,
    required this.closeKey,
  });

  final AppController app;
  final String title;
  final WidgetBuilder builder;
  final bool Function()? allowed;
  final String closeKey;

  @override
  State<_AdminSideSheet> createState() => _AdminSideSheetState();
}

class _AdminSideSheetState extends State<_AdminSideSheet> {
  late final Object _scope = widget.app.authScopeToken;
  late final String? _accountId = widget.app.currentAccountId;
  late final Object? _client = widget.app.api;
  ModalRoute<Object?>? _route;

  AppController get app => widget.app;

  bool get _live =>
      app.authScopeToken == _scope &&
      app.currentAccountId == _accountId &&
      identical(app.api, _client) &&
      !app.workspaceLocked &&
      (widget.allowed?.call() ?? true);

  @override
  void initState() {
    super.initState();
    _scope;
    _accountId;
    _client;
    app.addListener(_onAppChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    app.removeListener(_onAppChanged);
    super.dispose();
  }

  void _onAppChanged() {
    if (!mounted || _live) return;
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || !route.isActive) return;
    // Whatever was opened over this panel goes with it.
    navigator.popUntil((other) => other == route);
    navigator.removeRoute(route);
  }

  @override
  Widget build(BuildContext context) {
    final density = AppDensity.of(context);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            IconButton(
              key: ValueKey(widget.closeKey),
              tooltip: context.l10n.close,
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        SizedBox(height: density.space4),
        Expanded(
          child: SingleChildScrollView(child: widget.builder(context)),
        ),
      ],
    );
    // iPhone: the route is a system sheet that brings its own surface.
    if (isIosPhone(context)) {
      return SafeArea(
        child: Padding(padding: density.dialogPadding, child: content),
      );
    }
    return Dialog(
      insetPadding: EdgeInsets.zero,
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: density.dialogLg,
        height: double.infinity,
        child: Padding(padding: density.dialogPadding, child: content),
      ),
    );
  }
}
