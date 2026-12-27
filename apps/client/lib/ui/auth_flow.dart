import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../auth/password_reset.dart';
import '../platform/server_hosted.dart';
import '../web/page_address.dart';
import '../api/insecure_server.dart';
import '../app_controller.dart';
import '../credential_visibility/sensitive_clipboard.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'app_theme_mode.dart';
import '../l10n/l10n.dart';
import 'app_language_settings.dart';
import 'app_density.dart';
import 'insecure_server_widgets.dart';
import 'ios_native/ios_auth_form.dart';
import 'ios_native/ios_entry_header.dart';
import 'ios_native/ios_native.dart';
import 'mcp_ui_protected.dart';
import 'password_field.dart';
import 'password_reset_dialog.dart';
import 'credential_visibility/credential_visibility_widgets.dart';
import 'wallpaper.dart' show wallpaperWindowActive;
import 'window_caption.dart';
import 'workspace_controls.dart';

part 'ios_native/auth_flow_ios.dart';

class _RecoveryInput {
  const _RecoveryInput({
    required this.username,
    required this.recoveryCode,
    required this.newPassword,
    required this.confirmationPassword,
    required this.deviceName,
  });

  final String username;
  final String recoveryCode;
  final String newPassword;
  final String confirmationPassword;
  final String deviceName;
}

class AuthFlow extends StatefulWidget {
  const AuthFlow({
    required this.controller,
    this.iosSettingsButton,
    @visibleForTesting this.webForTesting,
    super.key,
  });

  final AppController controller;

  /// Optional workspace switcher alongside the iPhone language and theme controls.
  final Widget? iosSettingsButton;

  /// The sign-in form and the window caption share a solid canvas.
  static BoxDecoration? background(BuildContext context) =>
      wallpaperWindowActive(context)
      ? null
      : BoxDecoration(color: context.palette.background);

  /// Overrides browser detection for the insecure-connection option, whose
  /// wording and abilities differ in a browser.
  final bool? webForTesting;

  @override
  State<AuthFlow> createState() => _AuthFlowState();
}

class _AuthFlowState extends State<AuthFlow> {
  final _server = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _mfaCode = TextEditingController();
  final _confirmPassword = TextEditingController();
  final _bootstrap = TextEditingController();
  final _deviceName = TextEditingController();
  bool _initializedDeviceName = false;
  String get _defaultDeviceName =>
      isIosPhone(context) ? 'Atermius iPhone' : 'Atermius Web';
  final _vaultName = TextEditingController(text: currentL10n.personalVault);
  final _recoveryUsername = TextEditingController();
  final _recoveryCode = TextEditingController();
  final _recoveryNewPassword = TextEditingController();
  final _recoveryConfirmation = TextEditingController();
  final _recoveryDeviceName = TextEditingController();
  MfaLoginChallenge? _loginChallenge;
  bool _useMfaRecoveryCode = false;
  bool _identityWarningOpen = false;
  Object? _shownIdentityReview;

  /// Origin (scheme, host and port) for which the development-only insecure
  /// option was confirmed. The option counts as on only while the address
  /// field still names exactly this origin, so it can never follow the user
  /// to a different server.
  String? _insecureOrigin;
  bool _allowInsecure = false;

  AppController get app => widget.controller;

  bool get _isWeb => widget.webForTesting ?? kIsWeb;

  /// The browser build signs in to the server that serves it: there is no
  /// address to type and no other server to change to.
  bool get _hosted => serverHostedClient;

  /// The browser was opened at the admin console's address and has not
  /// followed it yet: signing in here leads to the console.
  bool get _opensAdminConsole {
    final bar = browserPageAddressBar();
    return _hosted &&
        bar != null &&
        bar.linkPending &&
        pageForPath(bar.linkPath) == WorkspacePage.admin;
  }

  @override
  void initState() {
    super.initState();
    _server.text = _hosted ? serverHostedOrigin : (app.serverUrl ?? '');
    // A server that is already in use with the option keeps showing it as on
    // for that same address; this is where it can be switched off again.
    _insecureOrigin = app.insecureServerOrigin;
    _allowInsecure = _insecureAppliesToAddress();
    _server.addListener(_onServerAddressChanged);
    app.addListener(_scheduleServerIdentityWarning);
    _scheduleServerIdentityWarning();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initializedDeviceName) {
      _initializedDeviceName = true;
      _deviceName.text = _defaultDeviceName;
    }
  }

  @override
  void didUpdateWidget(covariant AuthFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != app) {
      oldWidget.controller.removeListener(_scheduleServerIdentityWarning);
      app.addListener(_scheduleServerIdentityWarning);
      _shownIdentityReview = null;
      _scheduleServerIdentityWarning();
    }
    if (_server.text.isEmpty && app.serverUrl != null) {
      _insecureOrigin = app.insecureServerOrigin;
      _server.text = app.serverUrl!;
    }
  }

  bool _insecureAppliesToAddress() =>
      _insecureOrigin != null &&
      serverOriginOf(_server.text) == _insecureOrigin;

  void _onServerAddressChanged() {
    final allow = _insecureAppliesToAddress();
    if (allow != _allowInsecure && mounted) {
      setState(() => _allowInsecure = allow);
    }
  }

  Future<void> _setAllowInsecure(bool value) async {
    if (!value) {
      setState(() {
        _insecureOrigin = null;
        _allowInsecure = false;
      });
      return;
    }
    final origin = serverOriginOf(_server.text);
    if (origin == null) {
      _showError(context.l10n.allowInsecureServerNeedsAddress);
      return;
    }
    if (_isWeb && Uri.parse(origin).scheme == 'https') {
      // A browser cannot skip certificate validation: do not pretend.
      _showError(context.l10n.allowInsecureServerWebHttpsUnsupported);
      return;
    }
    final confirmed = await confirmAllowInsecureServer(
      context,
      origin: origin,
      web: _isWeb,
    );
    // The dialog is an await: the confirmation only counts for the origin it
    // named, and only if the field still names it.
    if (!confirmed || !mounted || serverOriginOf(_server.text) != origin) {
      return;
    }
    setState(() {
      _insecureOrigin = origin;
      _allowInsecure = true;
    });
  }

  @override
  void dispose() {
    app.removeListener(_scheduleServerIdentityWarning);
    _server.removeListener(_onServerAddressChanged);
    _server.dispose();
    _username.dispose();
    _password.dispose();
    _confirmPassword.dispose();
    _mfaCode.clear();
    _mfaCode.dispose();
    _bootstrap.dispose();
    _deviceName.dispose();
    _vaultName.dispose();
    // Not cleared here: a recovery dialog still open over this page would
    // redraw mid-teardown. [_recoverAccount] clears them when it closes.
    _recoveryUsername.dispose();
    _recoveryCode.dispose();
    _recoveryNewPassword.dispose();
    _recoveryConfirmation.dispose();
    _recoveryDeviceName.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isIosPhone(context) && !_hosted) {
      return ListenableBuilder(
        listenable: app,
        builder: (context, _) => _buildIosAuth(context),
      );
    }
    final stage = app.stage;
    final framed = WindowChromeScope.hasBackgroundOf(context);
    final background = framed ? null : AuthFlow.background(context);
    return Scaffold(
      backgroundColor: framed ? Colors.transparent : null,
      body: LayoutBuilder(
        builder: (context, bounds) {
          final narrow = bounds.maxWidth < 420;
          return Stack(
            children: [
              if (background != null)
                Positioned.fill(child: DecoratedBox(decoration: background)),
              SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.symmetric(
                      horizontal: narrow ? 12 : 20,
                      vertical: narrow ? 16 : 28,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: appDialogWidth(context, 440),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _brandPanel(),
                          if (stage == ClientStage.login &&
                              _opensAdminConsole) ...[
                            const SizedBox(height: 12),
                            _adminBadge(),
                          ],
                          const SizedBox(height: 24),
                          Card(
                            key: const ValueKey('auth_form_card'),
                            semanticContainer: false,
                            child: Padding(
                              padding: EdgeInsets.all(narrow ? 20 : 28),
                              child: _formPanel(stage),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (app.busy)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    color: context.palette.lime,
                    backgroundColor: context.palette.surface,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _brandPanel() => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          color: context.palette.accent,
          borderRadius: BorderRadius.circular(AppDensity.of(context).radiusLg),
        ),
        child: Icon(
          Icons.terminal_rounded,
          color: context.palette.onAccent,
          size: 26,
        ),
      ),
      const SizedBox(width: 13),
      // The badge moves under the name rather than cutting it off.
      Flexible(
        child: Wrap(
          spacing: 9,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              'Atermius',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.fade,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                letterSpacing: -.4,
              ),
            ),
            _Pill(label: context.l10n.selfHosted),
          ],
        ),
      ),
    ],
  );

  Widget _adminBadge() => Container(
    key: const ValueKey('sign_in_admin_console'),
    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
    decoration: BoxDecoration(
      color: context.palette.lime.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.admin_panel_settings_outlined,
          size: 15,
          color: context.palette.lime,
        ),
        const SizedBox(width: 6),
        Text(
          context.l10n.adminSiteTitle,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: context.palette.lime,
          ),
        ),
      ],
    ),
  );

  Widget _formPanel(ClientStage stage) {
    final heading = switch (stage) {
      ClientStage.server => context.l10n.connectToYourServer,
      ClientStage.register => context.l10n.setUpYourPrivateVault,
      ClientStage.login => context.l10n.unlockYourWorkspace,
      ClientStage.workspace => context.l10n.workspace3,
    };
    final nextTheme = context.palette.isDark
        ? AppThemePreference.light
        : AppThemePreference.dark;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          heading,
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 24),
        if (app.insecureServerOrigin case final insecureOrigin?) ...[
          InsecureServerIndicator(
            key: const ValueKey('insecure_server_indicator'),
            origin: insecureOrigin,
          ),
          const SizedBox(height: 16),
        ],
        if (stage == ClientStage.server) _serverForm(),
        if (stage == ClientStage.login) _loginForm(),
        if (stage == ClientStage.register) _registerForm(),
        if (app.errorMessage != null && _pendingIdentityReview == null) ...[
          const SizedBox(height: 16),
          _MessageBox(text: app.errorMessage!, error: true),
        ],
        if (app.noticeMessage != null && stage != ClientStage.workspace) ...[
          const SizedBox(height: 16),
          _MessageBox(text: app.noticeMessage!, error: false),
        ],
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (stage == ClientStage.login &&
                !_hosted &&
                _loginChallenge == null)
              _loginOptions(),
            IconButton(
              key: const ValueKey('auth_theme_toggle'),
              tooltip: nextTheme.label(context.l10n),
              onPressed: () => selectAppTheme(nextTheme),
              icon: Icon(
                nextTheme == AppThemePreference.light
                    ? Icons.light_mode_outlined
                    : Icons.dark_mode_outlined,
              ),
            ),
            const AppLanguageMenuButton(),
          ],
        ),
      ],
    );
  }

  /// Shown by the browser build only while its own server cannot be reached:
  /// the address is fixed, so all there is to do is try again.
  Widget _hostedServerForm() => Column(
    key: const ValueKey('hosted_server_form'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Icon(Icons.dns_outlined, size: 18, color: context.palette.muted),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              serverHostedOrigin,
              key: const ValueKey('hosted_server_origin'),
              maxLines: 1,
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
      FilledButton.icon(
        key: const ValueKey('hosted_server_retry'),
        onPressed: app.busy ? null : _connect,
        icon: const Icon(Icons.refresh_rounded),
        label: Text(context.l10n.hostedServerRetry),
      ),
    ],
  );

  Widget _serverForm() => _hosted ? _hostedServerForm() : _typedServerForm();

  Widget _typedServerForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        textAlignVertical: TextAlignVertical.center,
        controller: _server,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(
          labelText: context.l10n.serverUrl,
          hintText: 'https://vault.example.com',
          prefixIcon: const Icon(Icons.dns_outlined),
        ),
        onSubmitted: (_) => _connect(),
      ),
      const SizedBox(height: 12),
      AllowInsecureServerOption(
        value: _allowInsecure,
        onChanged: app.busy ? null : (value) => _setAllowInsecure(value),
        web: _isWeb,
      ),
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: app.busy ? null : _connect,
        icon: Icon(
          _allowInsecure
              ? Icons.warning_amber_rounded
              : Icons.arrow_forward_rounded,
        ),
        label: Text(
          _allowInsecure
              ? context.l10n.insecureServerConnect
              : context.l10n.connectSecurely,
        ),
      ),
    ],
  );

  Widget _loginForm() =>
      _loginChallenge == null ? _standardLoginForm() : _mfaLoginForm();

  Widget _loginOptions() => WorkspaceOverflowMenu(
    key: const ValueKey('auth_login_options'),
    icon: const Icon(Icons.tune_rounded),
    actions: _loginActions(),
  );

  List<WorkspaceAction> _loginActions() {
    final legacyEnrollment =
        app.instance != null &&
        !app.instance!.capabilities.contains('password_device_enrollment');
    final enabled = !app.busy && !app.hasPreparedFullAccountRecovery;
    return [
      WorkspaceAction(
        'auth_change_server',
        context.l10n.changeServer,
        Icons.dns_outlined,
        () {
          _password.clear();
          app.setStage(ClientStage.server);
        },
        enabled: enabled,
      ),
      if (legacyEnrollment) ...[
        WorkspaceAction(
          'auth_request_device',
          context.l10n.addThisDevice,
          Icons.add_to_home_screen_rounded,
          _requestDevice,
          enabled: enabled,
        ),
        WorkspaceAction(
          'auth_import_approval',
          context.l10n.importApproval,
          Icons.qr_code_2_rounded,
          _importDeviceApproval,
          enabled: enabled,
        ),
      ],
      WorkspaceAction(
        'auth_cancel_deletion',
        context.l10n.cancelScheduledAccountDeletion,
        Icons.restore_rounded,
        _cancelAccountDeletion,
        enabled: enabled && !app.accountLifecycleBusy,
      ),
    ];
  }

  Widget _standardLoginForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _text(
          _username,
          context.l10n.emailOrUsername,
          icon: Icons.alternate_email_rounded,
        ),
        const SizedBox(height: 14),
        _passwordField(
          _password,
          context.l10n.masterPassword,
          id: 'master_password',
          onSubmitted: app.busy || app.hasPreparedFullAccountRecovery
              ? null
              : (_) => _login(),
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: app.busy || app.hasPreparedFullAccountRecovery
              ? null
              : _login,
          icon: const Icon(Icons.lock_open_rounded),
          label: Text(context.l10n.signInAndUnlock),
        ),
        if (app.instance?.capabilities.contains(passwordResetCapability) ==
            true)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('password_reset_open'),
              onPressed: app.busy || app.hasPreparedFullAccountRecovery
                  ? null
                  : _resetPassword,
              icon: const Icon(Icons.lock_reset_rounded, size: 17),
              label: Text(context.l10n.resetWithAdminCode),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('account_recovery_open'),
            onPressed: app.busy || app.hasPreparedFullAccountRecovery
                ? null
                : _recoverAccount,
            icon: const Icon(Icons.key_rounded, size: 17),
            label: Text(context.l10n.recoverAccountWithRecoveryCode),
          ),
        ),
        if (app.hasPreparedFullAccountRecovery)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('account_recovery_complete_retry'),
              onPressed: app.accountRecoveryBusy
                  ? null
                  : _retryRecoveryCompletion,
              icon: const Icon(Icons.restart_alt_rounded, size: 17),
              label: Text(context.l10n.retryRecoveryCompletion),
            ),
          ),
        if (app.instance?.setupRequired != true)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () {
                app.setStage(ClientStage.register);
              },
              child: Text(context.l10n.haveAnInstanceInvitationCreateAccount),
            ),
          ),
      ],
    );
  }

  Widget _mfaLoginForm() {
    final challenge = _loginChallenge!;
    final recoveryAvailable = challenge.methods.contains('recovery_code');
    final usingRecovery = _useMfaRecoveryCode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.l10n.verifyYourIdentity,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
        ),
        const SizedBox(height: 6),
        Text(
          usingRecovery
              ? context.l10n.mfaChallengeRecovery(challenge.expiresAt.toLocal())
              : context.l10n.mfaChallengeTotp(challenge.expiresAt.toLocal()),
          style: TextStyle(color: context.palette.muted, height: 1.45),
        ),
        const SizedBox(height: 14),
        if (usingRecovery)
          PasswordField(
            fieldKey: const ValueKey('mfa_recovery_code'),
            controller: _mfaCode,
            autofocus: true,
            keyboardType: TextInputType.text,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9-]')),
              LengthLimitingTextInputFormatter(19),
            ],
            maxLength: 19,
            decoration: InputDecoration(
              labelText: context.l10n.recoveryCode,
              counterText: '',
            ),
            onSubmitted: (_) => _submitMfaLogin(),
          )
        else
          TextField(
            key: const ValueKey('mfa_totp_code'),
            controller: _mfaCode,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            maxLength: 6,
            decoration: InputDecoration(
              labelText: context.l10n.authenticatorCode,
              counterText: '',
            ),
            onSubmitted: (_) => _submitMfaLogin(),
          ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const ValueKey('mfa_login_continue'),
          onPressed: app.busy ? null : _submitMfaLogin,
          icon: const Icon(Icons.verified_user_outlined),
          label: Text(context.l10n.verifyAndUnlock),
        ),
        if (recoveryAvailable)
          TextButton(
            key: const ValueKey('mfa_use_recovery_code'),
            onPressed: app.busy ? null : _switchMfaMethod,
            child: Text(
              usingRecovery
                  ? context.l10n.useAuthenticatorCode
                  : context.l10n.useARecoveryCode,
            ),
          ),
        TextButton(
          key: const ValueKey('mfa_login_cancel'),
          onPressed: app.busy ? null : _cancelMfaLogin,
          child: Text(context.l10n.cancelSignIn),
        ),
      ],
    );
  }

  void _switchMfaMethod() {
    setState(() {
      _useMfaRecoveryCode = !_useMfaRecoveryCode;
      _mfaCode.clear();
    });
  }

  void _cancelMfaLogin() {
    setState(() {
      _loginChallenge = null;
      _useMfaRecoveryCode = false;
      _mfaCode.clear();
      _password.clear();
    });
  }

  Future<void> _submitMfaLogin() async {
    final challenge = _loginChallenge;
    if (challenge == null || app.busy) return;
    var code = _mfaCode.text.trim();
    final useRecoveryCode = _useMfaRecoveryCode;
    if (useRecoveryCode) {
      code = code.toUpperCase();
      if (code.isEmpty || !challenge.methods.contains('recovery_code')) return;
    } else if (!RegExp(r'^\d{6}$').hasMatch(code) ||
        !challenge.methods.contains('totp')) {
      return;
    }
    _mfaCode.clear();
    try {
      await app.completeMfaLogin(
        username: _username.text.trim(),
        password: _password.text,
        challenge: challenge,
        code: code,
        useRecoveryCode: useRecoveryCode,
      );
      if (mounted) {
        setState(() {
          _loginChallenge = null;
          _useMfaRecoveryCode = false;
          _password.clear();
          _mfaCode.clear();
        });
      }
    } catch (_) {
      // AppController reports the safe inline login error; rebuild this form
      // because it does not otherwise listen to the controller.
      if (mounted) setState(() {});
    } finally {
      code = '';
    }
  }

  Widget _registerForm() {
    final isBootstrap = app.instance?.setupRequired ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // credential-visibility: instance default is admin-visible.
        CredentialVisibilityRegistrationNotice(instance: app.instance),
        _text(
          _username,
          isBootstrap
              ? context.l10n.emailOrUsername
              : context.l10n.accountNameOrEmailOnInvitation,
          icon: Icons.alternate_email_rounded,
        ),
        const SizedBox(height: 12),
        _passwordField(
          _password,
          context.l10n.masterPassword12Characters,
          id: 'new_master_password',
        ),
        const SizedBox(height: 12),
        _passwordField(
          _confirmPassword,
          context.l10n.confirmMasterPassword,
          id: 'confirm_master_password',
        ),
        const SizedBox(height: 12),
        _text(
          _bootstrap,
          isBootstrap
              ? context.l10n.oneTimeBootstrapToken
              : context.l10n.instanceInvitationToken,
          icon: Icons.key_rounded,
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, bounds) {
            final device = _text(
              _deviceName,
              context.l10n.deviceName,
              icon: Icons.devices_rounded,
            );
            final vault = _text(
              _vaultName,
              context.l10n.firstVault,
              icon: Icons.folder_outlined,
            );
            return bounds.maxWidth < 380
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [device, const SizedBox(height: 12), vault],
                  )
                : Row(
                    children: [
                      Expanded(child: device),
                      const SizedBox(width: 10),
                      Expanded(child: vault),
                    ],
                  );
          },
        ),
        const SizedBox(height: 17),
        FilledButton.icon(
          onPressed: app.busy ? null : _register,
          icon: const Icon(Icons.verified_user_outlined),
          label: Text(
            isBootstrap
                ? context.l10n.createOwnerAccount
                : context.l10n.createInvitedAccount,
          ),
        ),
      ],
    );
  }

  Widget _text(
    TextEditingController controller,
    String label, {
    required IconData icon,
  }) => TextField(
    textAlignVertical: TextAlignVertical.center,
    controller: controller,
    decoration: InputDecoration(labelText: label, prefixIcon: Icon(icon)),
  );

  Widget _passwordField(
    TextEditingController controller,
    String label, {
    required String id,
    ValueChanged<String>? onSubmitted,
  }) => PasswordField(
    fieldKey: ValueKey('auth_$id'),
    controller: controller,
    textInputAction: onSubmitted == null ? null : TextInputAction.go,
    onSubmitted: onSubmitted,
    decoration: InputDecoration(
      labelText: label,
      prefixIcon: const Icon(Icons.password_rounded),
    ),
  );

  Future<void> _connect() async {
    FocusScope.of(context).unfocus();
    try {
      if (_hosted) {
        await app.configureHostedServer();
      } else if (_allowInsecure) {
        await app.configureInsecureServer(_server.text);
      } else {
        await app.configureServer(_server.text);
      }
    } catch (_) {
      if (mounted && _pendingIdentityReview == null) {
        _showError(app.errorMessage ?? context.l10n.couldntConnectToTheServer);
      }
    }
  }

  Object? get _pendingIdentityReview =>
      app.pendingInstanceReplacement ?? app.pendingInstanceIdentityRecovery;

  void _scheduleServerIdentityWarning() {
    final review = _pendingIdentityReview;
    if (review == null) {
      _shownIdentityReview = null;
      return;
    }
    if (_identityWarningOpen ||
        app.busy ||
        identical(_shownIdentityReview, review)) {
      return;
    }

    _identityWarningOpen = true;
    final controller = app;
    bool reviewingSameCandidate() =>
        mounted &&
        identical(app, controller) &&
        identical(_pendingIdentityReview, review);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!reviewingSameCandidate() || controller.busy) return;
        _shownIdentityReview = review;
        final proceed = await _showServerIdentityWarning(review);
        if (!reviewingSameCandidate()) return;
        if (proceed != true) {
          await controller.cancelPendingInstanceIdentityRecovery();
        } else if (review is PendingInstanceReplacement) {
          await controller.confirmPendingInstanceReplacement();
        } else if (review is PendingInstanceIdentityRecovery) {
          await controller.confirmPendingInstanceIdentityRecovery(
            candidateFingerprint: review.candidateFingerprint,
          );
        }
      } catch (error) {
        if (mounted && identical(app, controller)) {
          _showError(controller.friendlyError(error));
        }
      } finally {
        _identityWarningOpen = false;
        if (mounted) _scheduleServerIdentityWarning();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<bool?> _showServerIdentityWarning(Object review) {
    final (baseUrl, candidate, previous, insecureOrigin) = switch (review) {
      PendingInstanceReplacement pending => (
        pending.baseUrl,
        pending.candidateFingerprint,
        null,
        pending.insecureServerOrigin,
      ),
      PendingInstanceIdentityRecovery pending => (
        pending.baseUrl,
        pending.candidateFingerprint,
        pending.pinnedFingerprint,
        pending.insecureServerOrigin,
      ),
      _ => throw StateError('Unknown server identity review'),
    };

    return showAppDialog<bool>(
      context: context,
      motion: _authFormMotion,
      barrierDismissible: false,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        const fingerprintStyle = TextStyle(
          fontFamily: 'monospace',
          fontSize: 12,
        );
        final replaced = review is PendingInstanceReplacement;
        final confirmKey = ValueKey(
          replaced
              ? 'confirm_instance_replacement'
              : 'confirm_instance_identity_recovery',
        );
        final details = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectableText(baseUrl),
            const SizedBox(height: 8),
            Text(
              replaced
                  ? l10n.serverReinstalledBody
                  : l10n.theServerReturnedADifferentSigning,
            ),
            if (insecureOrigin != null) ...[
              const SizedBox(height: 10),
              InsecureServerIndicator(
                key: const ValueKey('insecure_server_recovery_indicator'),
                origin: insecureOrigin,
              ),
            ],
            if (previous != null) ...[
              const SizedBox(height: 12),
              Text(l10n.previouslyTrustedFingerprintSha256),
              SelectableText(previous, style: fingerprintStyle),
            ],
            const SizedBox(height: 12),
            Text(l10n.fingerprintReturnedByThisServerSha),
            SelectableText(candidate, style: fingerprintStyle),
          ],
        );
        void confirm() => Navigator.of(dialogContext).pop(true);
        if (isIosPhone(dialogContext)) {
          return IosSheetScaffold(
            key: const ValueKey('server_identity_warning'),
            title: l10n.serverIdentityChangedPrompt,
            cancelLabel: l10n.cancel2,
            children: [
              IosListSection(
                children: [
                  Padding(padding: const EdgeInsets.all(16), child: details),
                ],
              ),
              IosAuthButton(
                key: confirmKey,
                label: l10n.continueLabel,
                destructive: true,
                onPressed: confirm,
              ),
            ],
          );
        }
        return AlertDialog(
          key: const ValueKey('server_identity_warning'),
          scrollable: true,
          title: Text(l10n.serverIdentityChangedPrompt),
          content: SizedBox(
            width: appDialogWidth(dialogContext, 480),
            child: details,
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.cancel2),
            ),
            FilledButton(
              key: confirmKey,
              onPressed: confirm,
              child: Text(l10n.continueLabel),
            ),
          ],
        );
      },
    );
  }

  Future<void> _login() async {
    FocusScope.of(context).unfocus();
    try {
      final challenge = await app.login(
        username: _username.text,
        password: _password.text,
      );
      if (challenge != null && mounted) {
        setState(() {
          _loginChallenge = challenge;
          _useMfaRecoveryCode = false;
          _mfaCode.clear();
        });
      } else if (mounted) {
        _password.clear();
      }
    } catch (_) {
      if (mounted) _showError(app.errorMessage ?? context.l10n.signInFailed);
    }
  }

  Future<void> _resetPassword() async {
    final name = await showAppDialog<String>(
      motion: _authFormMotion,
      context: context,
      barrierDismissible: false,
      builder: (_) => McpUiProtected(
        child: PasswordResetDialog(app: app, username: _username.text),
      ),
    );
    if (!mounted || name == null) return;
    _username.text = name;
    _password.clear();
    _showSuccess(context.l10n.resetSucceeded);
  }

  Future<void> _recoverAccount() async {
    _recoveryUsername.text = _username.text;
    _recoveryCode.clear();
    _recoveryNewPassword.clear();
    _recoveryConfirmation.clear();
    _recoveryDeviceName.text = context.l10n.recoveredDevice;
    _RecoveryInput? input;
    try {
      input = await showAppDialog<_RecoveryInput>(
        motion: _authFormMotion,
        context: context,
        builder: (dialogContext) {
          void submit() => Navigator.pop(
            dialogContext,
            _RecoveryInput(
              username: _recoveryUsername.text,
              recoveryCode: _recoveryCode.text,
              newPassword: _recoveryNewPassword.text,
              confirmationPassword: _recoveryConfirmation.text,
              deviceName: _recoveryDeviceName.text,
            ),
          );
          if (isIosPhone(dialogContext)) {
            return IosSheetScaffold(
              title: dialogContext.l10n.recoverAccount,
              children: [
                IosRecoveryFields(
                  username: _recoveryUsername,
                  code: _recoveryCode,
                  password: _recoveryNewPassword,
                  confirmation: _recoveryConfirmation,
                  deviceName: _recoveryDeviceName,
                  onSubmit: submit,
                ),
                IosAuthButton(
                  label: dialogContext.l10n.verifyRecoveryCode,
                  onPressed: submit,
                ),
              ],
            );
          }
          return AlertDialog(
            scrollable: true,
            title: Text(context.l10n.recoverAccount),
            content: SizedBox(
              width: appDialogWidth(context, 470),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    key: const ValueKey('account_recovery_username'),
                    controller: _recoveryUsername,
                    autofocus: true,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: context.l10n.emailOrUsername,
                    ),
                  ),
                  const SizedBox(height: 10),
                  PasswordField(
                    fieldKey: const ValueKey('account_recovery_code'),
                    controller: _recoveryCode,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: context.l10n.recoveryCode,
                    ),
                  ),
                  const SizedBox(height: 10),
                  PasswordField(
                    fieldKey: const ValueKey('account_recovery_new_password'),
                    controller: _recoveryNewPassword,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: context.l10n.newMasterPassword12Characters,
                    ),
                  ),
                  const SizedBox(height: 10),
                  PasswordField(
                    fieldKey: const ValueKey(
                      'account_recovery_confirm_password',
                    ),
                    controller: _recoveryConfirmation,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: context.l10n.confirmNewMasterPassword,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _recoveryDeviceName,
                    onSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                      labelText: context.l10n.newDeviceName,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(context.l10n.cancel2),
              ),
              FilledButton(
                onPressed: submit,
                child: Text(context.l10n.verifyRecoveryCode),
              ),
            ],
          );
        },
      );
    } finally {
      _recoveryUsername.clear();
      _recoveryCode.clear();
      _recoveryNewPassword.clear();
      _recoveryConfirmation.clear();
      _recoveryDeviceName.clear();
    }
    if (input == null || !mounted) return;
    if (input.username.trim().isEmpty ||
        input.recoveryCode.isEmpty ||
        input.newPassword.length < 12 ||
        input.newPassword != input.confirmationPassword) {
      _showError(context.l10n.enterAValidRecoveryCodeAnd);
      return;
    }
    setState(() {});
    try {
      final prepared = await app.prepareFullAccountRecovery(
        username: input.username,
        recoveryCode: input.recoveryCode,
        newPassword: input.newPassword,
        confirmationPassword: input.confirmationPassword,
        deviceName: input.deviceName,
      );
      if (!mounted) {
        await app.cancelPreparedAccountRecovery();
        return;
      }
      final stored = await _confirmNewRecoveryCode(prepared.recoveryCode);
      if (!stored) {
        await app.cancelPreparedAccountRecovery();
        if (mounted) setState(() {});
        _showError(currentL10n.recoveryWasCancelledNoAccountChanges);
        return;
      }
      await app.completePreparedAccountRecovery();
      _username.text = input.username.trim();
      _password.clear();
      if (mounted) {
        _showSuccess(context.l10n.accountRecoveredSignInWithYour);
      }
    } catch (error) {
      await app.cancelPreparedAccountRecovery();
      if (mounted) {
        setState(() {});
        _showError(app.errorMessage ?? app.friendlyError(error));
      }
    }
  }

  Future<void> _retryRecoveryCompletion() async {
    try {
      await app.completePreparedAccountRecovery();
      if (mounted) {
        _showSuccess(context.l10n.accountRecoveredSignInWithThe);
      }
    } catch (error) {
      if (mounted) _showError(app.errorMessage ?? app.friendlyError(error));
    }
  }

  Future<bool> _confirmNewRecoveryCode(String code) async {
    var confirmed = false;
    // Stable outcome (null = none); the label is formatted at render time so
    // a runtime language switch never changes the success/failure meaning.
    bool? copyFeedback;
    return await showAppDialog<bool>(
          context: context,
          motion: _authFormMotion,
          barrierDismissible: false,
          builder: (dialogContext) => StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              final l10n = dialogContext.l10n;
              Future<void> copy() async {
                setDialogState(() => copyFeedback = null);
                try {
                  SensitiveClipboard.markSecret(code);
                  await Clipboard.setData(ClipboardData(text: code));
                  if (dialogContext.mounted) {
                    setDialogState(() => copyFeedback = true);
                  }
                } catch (_) {
                  if (dialogContext.mounted) {
                    setDialogState(() => copyFeedback = false);
                  }
                }
              }

              final display = Semantics(
                key: const ValueKey('full_recovery_new_code_semantics'),
                label: l10n.newAccountRecoveryCodeCode(code),
                excludeSemantics: true,
                child: SelectableText(
                  code,
                  key: const ValueKey('full_recovery_new_code'),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 16),
                ),
              );
              final feedback = copyFeedback == null
                  ? null
                  : copyFeedback!
                  ? l10n.recoveryCodeCopiedFeedback
                  : l10n.recoveryCodeCopyFailedFeedback;
              void change(bool? value) =>
                  setDialogState(() => confirmed = value == true);
              void commit() => Navigator.pop(dialogContext, true);
              if (isIosPhone(dialogContext)) {
                return IosSheetScaffold(
                  title: l10n.storeTheNewRecoveryCode,
                  cancelLabel: l10n.cancelRecovery,
                  children: [
                    IosAuthMessage(l10n.thisReplacesTheOldCodeStore),
                    IosListSection(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: display,
                        ),
                        IosListRow(
                          title: Text(l10n.copyCode),
                          tinted: true,
                          onTap: copy,
                        ),
                      ],
                    ),
                    if (feedback != null)
                      IosAuthMessage(feedback, error: copyFeedback == false),
                    IosListSection(
                      children: [
                        Semantics(
                          checked: confirmed,
                          child: IosListRow(
                            title: Text(l10n.iStoredThisCodeSecurely),
                            accessory: confirmed
                                ? IosRowAccessory.checkmark
                                : IosRowAccessory.none,
                            onTap: () => change(!confirmed),
                          ),
                        ),
                      ],
                    ),
                    IosAuthButton(
                      label: l10n.commitRecovery,
                      onPressed: confirmed ? commit : null,
                    ),
                  ],
                );
              }
              return AlertDialog(
                scrollable: true,
                title: Text(l10n.storeTheNewRecoveryCode),
                content: SizedBox(
                  width: appDialogWidth(dialogContext, 440),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.thisReplacesTheOldCodeStore),
                      const SizedBox(height: 14),
                      display,
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: copy,
                          icon: const Icon(Icons.copy_rounded),
                          label: Text(l10n.copyCode),
                        ),
                      ),
                      if (feedback != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4, right: 8),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              feedback,
                              style: Theme.of(dialogContext).textTheme.bodySmall
                                  ?.copyWith(
                                    color: copyFeedback!
                                        ? context.palette.teal
                                        : Theme.of(dialogContext)
                                              .colorScheme
                                              .error,
                                  ),
                            ),
                          ),
                        ),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: confirmed,
                        onChanged: change,
                        title: Text(l10n.iStoredThisCodeSecurely),
                        controlAffinity: ListTileControlAffinity.leading,
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: Text(l10n.cancelRecovery),
                  ),
                  FilledButton(
                    onPressed: confirmed ? commit : null,
                    child: Text(l10n.commitRecovery),
                  ),
                ],
              );
            },
          ),
        ) ??
        false;
  }

  Future<void> _cancelAccountDeletion() async {
    FocusScope.of(context).unfocus();
    try {
      await app.cancelAccountDeletion(
        username: _username.text,
        password: _password.text,
      );
      _password.clear();
    } catch (_) {
      if (mounted) {
        _showError(
          app.errorMessage ?? context.l10n.couldntCancelAccountDeletion,
        );
      }
    }
  }

  Future<void> _register() async {
    if (_password.text != _confirmPassword.text) {
      _showError(context.l10n.theMasterPasswordsDontMatch);
      return;
    }
    FocusScope.of(context).unfocus();
    try {
      await app.register(
        username: _username.text,
        password: _password.text,
        bootstrapToken: app.instance?.setupRequired == true
            ? _bootstrap.text
            : null,
        instanceInvitationToken: app.instance?.setupRequired == true
            ? null
            : _bootstrap.text,
        deviceName: _deviceName.text,
        vaultName: _vaultName.text,
      );
    } catch (_) {
      if (mounted) {
        _showError(app.errorMessage ?? context.l10n.registrationFailed);
      }
    }
  }

  Future<void> _requestDevice() async {
    final email = TextEditingController(text: _username.text);
    final name = TextEditingController(text: _defaultDeviceName);
    String? request;
    await showAppDialog<void>(
      context: context,
      motion: _authFormMotion,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final l10n = context.l10n;
          Future<void> copy() async {
            await Clipboard.setData(ClipboardData(text: request!));
            if (context.mounted) _showSuccess(l10n.requestJsonCopied);
          }

          Future<void> generate() async {
            try {
              final value = await app.createDeviceEnrollmentRequest(
                username: email.text,
                name: name.text,
              );
              if (context.mounted) setDialogState(() => request = value);
            } catch (error) {
              if (context.mounted) _showError(app.friendlyError(error));
            }
          }

          if (isIosPhone(context)) {
            return IosSheetScaffold(
              title: l10n.requestThisDevice,
              cancelLabel: l10n.close,
              children: [
                IosListSection(
                  children: [
                    IosTextFieldRow(
                      label: l10n.emailOrUsername,
                      controller: email,
                      textInputAction: TextInputAction.next,
                      enabled: request == null,
                    ),
                    IosTextFieldRow(
                      label: l10n.deviceName,
                      controller: name,
                      enabled: request == null,
                    ),
                  ],
                ),
                if (request != null)
                  IosListSection(
                    header: l10n.copyThisEnrollmentJson,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: SelectableText(request!, style: IosType.mono),
                      ),
                    ],
                  ),
                IosAuthButton(
                  label: request == null ? l10n.generateRequest : l10n.copy,
                  onPressed: request == null ? generate : copy,
                ),
              ],
            );
          }
          return AlertDialog(
            scrollable: true,
            title: Text(l10n.requestThisDevice),
            content: SizedBox(
              width: appDialogWidth(context, 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: email,
                    decoration: InputDecoration(
                      labelText: l10n.emailOrUsername,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: name,
                    decoration: InputDecoration(labelText: l10n.deviceName),
                  ),
                  if (request != null) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 180,
                      child: TextField(
                        controller: TextEditingController(text: request),
                        readOnly: true,
                        maxLines: 8,
                        decoration: InputDecoration(
                          labelText: l10n.copyThisEnrollmentJson,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              if (request != null)
                TextButton.icon(
                  onPressed: copy,
                  icon: const Icon(Icons.copy_rounded),
                  label: Text(l10n.copy),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(l10n.close),
              ),
              FilledButton(
                onPressed: request == null ? generate : null,
                child: Text(l10n.generateRequest),
              ),
            ],
          );
        },
      ),
    );
    email.dispose();
    name.dispose();
  }

  Future<void> _importDeviceApproval() async {
    final controller = TextEditingController();
    await showAppDialog<void>(
      context: context,
      motion: _authFormMotion,
      builder: (context) {
        final l10n = context.l10n;
        const hint = '{ "format": "atermius-device-approval-v1", … }';
        Future<void> submit() async {
          try {
            await app.importDeviceApproval(controller.text);
            if (context.mounted) Navigator.pop(context);
          } catch (error) {
            if (context.mounted) _showError(app.friendlyError(error));
          }
        }

        if (isIosPhone(context)) {
          return IosSheetScaffold(
            title: l10n.importApprovedDevice,
            children: [
              IosListSection(
                header: l10n.pasteApprovalJson,
                children: [
                  IosTextFieldRow(
                    controller: controller,
                    placeholder: hint,
                    mono: true,
                    minLines: 6,
                    maxLines: 12,
                  ),
                ],
              ),
              IosAuthButton(label: l10n.importDeviceKeys, onPressed: submit),
            ],
          );
        }
        return AlertDialog(
          scrollable: true,
          title: Text(l10n.importApprovedDevice),
          content: SizedBox(
            width: appDialogWidth(context, 500),
            child: TextField(
              controller: controller,
              minLines: 6,
              maxLines: 12,
              decoration: InputDecoration(
                labelText: l10n.pasteApprovalJson,
                hintText: hint,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.cancel2),
            ),
            FilledButton(onPressed: submit, child: Text(l10n.importDeviceKeys)),
          ],
        );
      },
    );
    controller.dispose();
  }

  AppDialogMotion get _authFormMotion =>
      isIosPhone(context) ? AppDialogMotion.sideSheet : AppDialogMotion.center;

  void _showError(String text) => _showFeedback(text, IosToastKind.error);
  void _showSuccess(String text) => _showFeedback(text, IosToastKind.success);

  void _showFeedback(String text, IosToastKind kind) {
    if (!mounted) return;
    if (isIosPhone(context)) {
      IosToast.show(context, text, kind: kind);
    } else {
      AppNotices.of(context).show(text);
    }
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(
      color: context.palette.lime.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 9,
        letterSpacing: .9,
        color: context.palette.lime,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _MessageBox extends StatelessWidget {
  const _MessageBox({required this.text, required this.error});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final color = error ? context.palette.red : context.palette.teal;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            error ? Icons.error_outline : Icons.info_outline,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: context.palette.text,
                height: 1.4,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
