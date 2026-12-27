part of '../auth_flow.dart';

/// Presentation only. The controller, credentials, origin confirmation and
/// challenge stay in AuthFlow, including across rotations and size changes.
extension _IosAuthFlow on _AuthFlowState {
  Widget _buildIosAuth(BuildContext context) {
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final stage = app.stage;
    final challenge = stage == ClientStage.login ? _loginChallenge : null;
    final (icon, title) = switch (stage) {
      ClientStage.server => (IosIcons.hosts, l10n.connectToYourServer),
      ClientStage.register => (IosIcons.keychain, l10n.setUpYourPrivateVault),
      ClientStage.login when challenge != null => (
        IosIcons.verified,
        l10n.verifyYourIdentity,
      ),
      ClientStage.login => (IosIcons.lock, l10n.unlockYourWorkspace),
      ClientStage.workspace => (IosIcons.lock, l10n.workspace3),
    };
    final address = app.serverUrl;
    final form = Column(
      key: const ValueKey('auth_form_card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IosEntryHeader(
          icon: icon,
          title: title,
          subtitle: stage == ClientStage.server || address == null
              ? 'Atermius · ${l10n.selfHosted}'
              : address,
        ),
        if (app.insecureServerOrigin case final origin?)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: InsecureServerIndicator(
              key: const ValueKey('insecure_server_indicator'),
              origin: origin,
            ),
          ),
        if (app.errorMessage != null && _pendingIdentityReview == null)
          IosAuthMessage(app.errorMessage!, error: true),
        if (app.noticeMessage != null && stage != ClientStage.workspace)
          IosAuthMessage(app.noticeMessage!),
        if (stage == ClientStage.server)
          ..._iosServerForm()
        else if (stage == ClientStage.register)
          ..._iosRegistrationForm()
        else if (challenge != null)
          ..._iosMfaForm(challenge)
        else if (stage == ClientStage.login)
          ..._iosLoginForm(),
      ],
    );
    return IosEntryLayout(
      resizeToAvoidBottomInset: true,
      action: _iosToolbar(stage, c),
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              // A new step must not inherit scroll position or revealed secrets.
              key: ValueKey((stage, challenge != null)),
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.only(top: 12, bottom: 24),
              child: form,
            ),
          ),
        ),
      ),
    );
  }

  Widget _iosToolbar(ClientStage stage, IosColors c) {
    final nextTheme = c.isDark
        ? AppThemePreference.light
        : AppThemePreference.dark;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 16),
      child: Row(
        children: [
          if (stage == ClientStage.register)
            IosGlassCircle(
              semanticLabel: MaterialLocalizations.of(context)
                  .backButtonTooltip,
              onPressed: app.busy
                  ? null
                  : () {
                      FocusScope.of(context).unfocus();
                      _password.clear();
                      _confirmPassword.clear();
                      _bootstrap.clear();
                      app.setStage(
                        app.instance?.setupRequired == true
                            ? ClientStage.server
                            : ClientStage.login,
                      );
                    },
              child: const IosBackChevron(),
            )
          else if (stage == ClientStage.login && _loginChallenge == null)
            IosPullDownButton(
              key: const ValueKey('auth_login_options'),
              semanticLabel: context.l10n.more,
              sections: () => [_loginActions()],
              child: IosGlassSurface(
                child: SizedBox.square(
                  dimension: 44,
                  child: Icon(Icons.tune_rounded, size: 21, color: c.tint),
                ),
              ),
            ),
          const Spacer(),
          IosGlassSurface(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CupertinoButton(
                  key: const ValueKey('auth_theme_toggle'),
                  padding: EdgeInsets.zero,
                  onPressed: () => selectAppTheme(nextTheme),
                  child: Icon(
                    nextTheme == AppThemePreference.light
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    semanticLabel: nextTheme.label(context.l10n),
                    size: 21,
                    color: c.tint,
                  ),
                ),
                const AppLanguageMenuButton(),
              ],
            ),
          ),
          if (widget.iosSettingsButton case final settings?) ...[
            const SizedBox(width: 8),
            settings,
          ],
        ],
      ),
    );
  }

  List<Widget> _iosServerForm() {
    final l10n = context.l10n;
    return [
      IosListSection(
        header: l10n.serverUrl,
        footer: _isWeb
            ? l10n.allowInsecureServerWarningWeb
            : l10n.allowInsecureServerWarning,
        children: [
          Semantics(
            label: l10n.serverUrl,
            child: IosTextFieldRow(
              fieldKey: const ValueKey('auth_server_url'),
              controller: _server,
              placeholder: 'https://vault.example.com',
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              enabled: !app.busy,
              onSubmitted: app.busy ? null : (_) => _connect(),
            ),
          ),
          IosSwitchRow(
            label: l10n.allowInsecureServerTitle,
            switchKey: const ValueKey('allow_insecure_server'),
            value: _allowInsecure,
            onChanged: app.busy ? null : _setAllowInsecure,
          ),
        ],
      ),
      IosAuthButton(
        key: const ValueKey('auth_connect'),
        label: _allowInsecure
            ? l10n.insecureServerConnect
            : l10n.connectSecurely,
        destructive: _allowInsecure,
        busy: app.busy,
        onPressed: _connect,
      ),
    ];
  }

  List<Widget> _iosLoginForm() {
    final l10n = context.l10n;
    final enabled = !app.busy && !app.hasPreparedFullAccountRecovery;
    return [
      AutofillGroup(
        onDisposeAction: AutofillContextAction.cancel,
        child: IosListSection(
          children: [
            IosTextFieldRow(
              fieldKey: const ValueKey('auth_username'),
              controller: _username,
              placeholder: l10n.emailOrUsername,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              enabled: enabled,
            ),
            IosTextFieldRow(
              fieldKey: const ValueKey('auth_master_password'),
              controller: _password,
              placeholder: l10n.masterPassword,
              secret: true,
              enabled: enabled,
              textInputAction: TextInputAction.go,
              autofillHints: const [AutofillHints.password],
              onSubmitted: enabled ? (_) => _login() : null,
            ),
          ],
        ),
      ),
      IosAuthButton(
        key: const ValueKey('auth_sign_in'),
        label: l10n.signInAndUnlock,
        busy: app.busy,
        onPressed: enabled ? _login : null,
      ),
      const SizedBox(height: 24),
      IosListSection(
        children: [
          if (app.instance?.capabilities.contains(passwordResetCapability) ==
              true)
            IosListRow(
              key: const ValueKey('password_reset_open'),
              title: Text(l10n.resetWithAdminCode),
              onTap: _resetPassword,
              enabled: enabled,
              accessory: IosRowAccessory.chevron,
            ),
          IosListRow(
            key: const ValueKey('account_recovery_open'),
            title: Text(l10n.recoverAccountWithRecoveryCode),
            onTap: _recoverAccount,
            enabled: enabled,
            accessory: IosRowAccessory.chevron,
          ),
          if (app.hasPreparedFullAccountRecovery)
            IosListRow(
              key: const ValueKey('account_recovery_complete_retry'),
              title: Text(l10n.retryRecoveryCompletion),
              onTap: _retryRecoveryCompletion,
              enabled: !app.accountRecoveryBusy,
              tinted: true,
            ),
          if (app.instance?.setupRequired != true)
            IosListRow(
              key: const ValueKey('auth_register_open'),
              title: Text(l10n.haveAnInstanceInvitationCreateAccount),
              enabled: enabled,
              onTap: () {
                FocusScope.of(context).unfocus();
                _password.clear();
                app.setStage(ClientStage.register);
              },
              tinted: true,
              accessory: IosRowAccessory.chevron,
            ),
        ],
      ),
    ];
  }

  List<Widget> _iosRegistrationForm() {
    final l10n = context.l10n;
    final bootstrap = app.instance?.setupRequired == true;
    return [
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: IosMetrics.sectionMargin,
        ),
        child: CredentialVisibilityRegistrationNotice(instance: app.instance),
      ),
      IosListSection(
        children: [
          IosTextFieldRow(
            fieldKey: const ValueKey('auth_username'),
            controller: _username,
            label: bootstrap
                ? l10n.emailOrUsername
                : l10n.accountNameOrEmailOnInvitation,
            textInputAction: TextInputAction.next,
            enabled: !app.busy,
          ),
          IosTextFieldRow(
            fieldKey: const ValueKey('auth_new_master_password'),
            controller: _password,
            label: l10n.masterPassword12Characters,
            secret: true,
            textInputAction: TextInputAction.next,
            enabled: !app.busy,
          ),
          IosTextFieldRow(
            fieldKey: const ValueKey('auth_confirm_master_password'),
            controller: _confirmPassword,
            label: l10n.confirmMasterPassword,
            secret: true,
            textInputAction: TextInputAction.next,
            enabled: !app.busy,
          ),
          IosTextFieldRow(
            fieldKey: const ValueKey('auth_registration_token'),
            controller: _bootstrap,
            label: bootstrap
                ? l10n.oneTimeBootstrapToken
                : l10n.instanceInvitationToken,
            secret: true,
            textInputAction: TextInputAction.next,
            enabled: !app.busy,
          ),
        ],
      ),
      IosListSection(
        children: [
          IosTextFieldRow(
            fieldKey: const ValueKey('auth_device_name'),
            controller: _deviceName,
            label: l10n.deviceName,
            textInputAction: TextInputAction.next,
            enabled: !app.busy,
          ),
          IosTextFieldRow(
            fieldKey: const ValueKey('auth_vault_name'),
            controller: _vaultName,
            label: l10n.firstVault,
            enabled: !app.busy,
            textInputAction: TextInputAction.go,
            onSubmitted: app.busy ? null : (_) => _register(),
          ),
        ],
      ),
      IosAuthButton(
        key: const ValueKey('auth_register'),
        label: bootstrap ? l10n.createOwnerAccount : l10n.createInvitedAccount,
        busy: app.busy,
        onPressed: _register,
      ),
    ];
  }

  List<Widget> _iosMfaForm(MfaLoginChallenge challenge) {
    final l10n = context.l10n;
    final recovery = _useMfaRecoveryCode;
    final expiry = challenge.expiresAt.toLocal();
    return [
      IosAuthMessage(
        recovery
            ? l10n.mfaChallengeRecovery(expiry)
            : l10n.mfaChallengeTotp(expiry),
      ),
      IosListSection(
        children: [
          IosTextFieldRow(
            key: ValueKey(recovery),
            fieldKey: ValueKey(
              recovery ? 'mfa_recovery_code' : 'mfa_totp_code',
            ),
            controller: _mfaCode,
            placeholder: recovery ? l10n.recoveryCode : l10n.authenticatorCode,
            secret: recovery,
            mono: true,
            enabled: !app.busy,
            autofocus: true,
            textAlign: TextAlign.center,
            keyboardType: recovery ? TextInputType.text : TextInputType.number,
            autofillHints: recovery ? null : const [AutofillHints.oneTimeCode],
            inputFormatters: [
              recovery
                  ? FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9-]'))
                  : FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(recovery ? 19 : 6),
            ],
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _submitMfaLogin(),
          ),
        ],
      ),
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: _mfaCode,
        builder: (context, value, _) {
          final ready = recovery
              ? value.text.isNotEmpty
              : value.text.length == 6;
          return IosAuthButton(
            key: const ValueKey('mfa_login_continue'),
            label: l10n.verifyAndUnlock,
            busy: app.busy,
            onPressed: ready ? _submitMfaLogin : null,
          );
        },
      ),
      const SizedBox(height: 12),
      if (challenge.methods.contains('recovery_code'))
        CupertinoButton(
          key: const ValueKey('mfa_use_recovery_code'),
          onPressed: app.busy ? null : _switchMfaMethod,
          child: Text(
            recovery ? l10n.useAuthenticatorCode : l10n.useARecoveryCode,
            textAlign: TextAlign.center,
          ),
        ),
      CupertinoButton(
        key: const ValueKey('mfa_login_cancel'),
        onPressed: app.busy ? null : _cancelMfaLogin,
        child: Text(l10n.cancelSignIn),
      ),
    ];
  }
}
