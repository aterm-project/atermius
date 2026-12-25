/// The two names an account signs in with, as an administrator enters them.
library;

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'admin_reauth.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';

final _plainUsername = RegExp(r'^[a-z0-9][a-z0-9._-]{0,62}[a-z0-9]$');
final _email = RegExp(r'^[^\s@]+@[^\s@]+$');

/// What the two fields hold and what is wrong with it. The rules are the
/// server's, so that most mistakes are named beside the field at once.
class AccountNamesDraft extends ChangeNotifier {
  /// Without [withEmail] the server knows one name only, an email address,
  /// and there is one field for it.
  AccountNamesDraft({
    required this.withEmail,
    this.current,
    this.usernameFixed = false,
  }) : usernameController = TextEditingController(
        // A username that is the email shows once, as the email.
        text: current == null ||
                (!usernameFixed && current.username == current.email)
            ? ''
            : current.username,
      ),
      emailController = TextEditingController(text: current?.email ?? '');

  final bool withEmail;

  /// The account being changed; it may keep a username of the older form.
  final AdminAccountMetadata? current;

  /// A root administrator is known to the server by this very username.
  final bool usernameFixed;

  final TextEditingController usernameController;
  final TextEditingController emailController;
  String? usernameError;
  String? emailError;

  String get _typedUsername => usernameController.text.trim().toLowerCase();
  String get _typedEmail => emailController.text.trim().toLowerCase();

  /// The names to send, or null after marking the fields that need work.
  ({String username, String? email})? read(AppLocalizations l10n) {
    final username = _typedUsername, email = _typedEmail;
    final kept = username.isNotEmpty && username == current?.username;
    usernameError = emailError = null;
    if (username.isEmpty && email.isEmpty) {
      if (withEmail) {
        usernameError = l10n.accountNameOrEmailRequired;
      } else {
        emailError = l10n.accountEmailInvalid;
      }
    } else {
      if (email.isNotEmpty && !_email.hasMatch(email)) {
        emailError = l10n.accountEmailInvalid;
      }
      if (!kept && username.isNotEmpty && !_plainUsername.hasMatch(username)) {
        if (!_email.hasMatch(username)) {
          usernameError = l10n.accountNameInvalid;
        } else if (emailError == null && email.isNotEmpty && email != username) {
          usernameError = l10n.accountNameEmailMismatch;
        }
      }
    }
    notifyListeners();
    if (usernameError != null || emailError != null) return null;
    return (
      username: username.isEmpty ? email : username,
      email: email.isNotEmpty
          ? email
          : !kept && username.contains('@')
          ? username
          : null,
    );
  }

  /// Puts a refusal by the server beside the field it is about. False when
  /// it is about neither.
  bool refuse(AppLocalizations l10n, String? code) {
    switch (code) {
      // With no username typed, the email was sent as the username too.
      case 'USERNAME_TAKEN' when _typedUsername.isEmpty:
      case 'EMAIL_TAKEN':
        emailError = l10n.accountEmailTaken;
      case 'INVALID_USERNAME' when _typedUsername.isEmpty:
      case 'INVALID_EMAIL':
        emailError = l10n.accountEmailInvalid;
      case 'USERNAME_TAKEN':
        usernameError = l10n.accountNameTaken;
      case 'INVALID_USERNAME':
        usernameError = l10n.accountNameInvalid;
      case 'ROOT_USERNAME_FIXED':
        usernameError = l10n.accountRootNameFixed;
      default:
        return false;
    }
    notifyListeners();
    return true;
  }

  void _edited() {
    if (usernameError == null && emailError == null) return;
    usernameError = emailError = null;
    notifyListeners();
  }

  @override
  void dispose() {
    usernameController.dispose();
    emailController.dispose();
    super.dispose();
  }
}

class AccountNamesFields extends StatelessWidget {
  const AccountNamesFields({
    required this.draft,
    required this.onSubmitted,
    this.enabled = true,
    super.key,
  });

  final AccountNamesDraft draft;
  final VoidCallback onSubmitted;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (context, _) {
      final l10n = context.l10n;
      final helper = TextStyle(fontSize: 12, color: context.palette.muted);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (draft.withEmail) ...[
            if (draft.usernameFixed)
              InputDecorator(
                key: const ValueKey('admin_account_username_fixed'),
                decoration: InputDecoration(
                  labelText: l10n.username,
                  helperText: l10n.accountRootNameFixed,
                  helperMaxLines: 4,
                  helperStyle: helper,
                  enabled: false,
                ),
                child: Text(draft.usernameController.text),
              )
            else
              TextField(
                key: const ValueKey('admin_account_username'),
                controller: draft.usernameController,
                enabled: enabled,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                onChanged: (_) => draft._edited(),
                decoration: InputDecoration(
                  labelText: l10n.username,
                  errorText: draft.usernameError,
                  errorMaxLines: 4,
                ),
              ),
            const SizedBox(height: 12),
          ],
          TextField(
            key: const ValueKey('admin_account_email'),
            controller: draft.emailController,
            enabled: enabled,
            autofocus: !draft.withEmail || draft.usernameFixed,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.emailAddress,
            onChanged: (_) => draft._edited(),
            onSubmitted: (_) => onSubmitted(),
            decoration: InputDecoration(
              labelText: l10n.accountEmailLabel,
              helperText: draft.withEmail && !draft.usernameFixed
                  ? l10n.accountNamesHint
                  : null,
              helperMaxLines: 3,
              helperStyle: helper,
              errorText: draft.emailError,
              errorMaxLines: 3,
            ),
          ),
        ],
      );
    },
  );
}

/// Changes [account]'s names; the outcome is reported where the account's
/// other actions report theirs.
Future<void> editAdminAccountNames(
  BuildContext context,
  AppController app,
  AdminReauth reauth,
  AdminAccountMetadata account, {
  required bool usernameFixed,
}) => showAppDialog<void>(
  context: context,
  builder: (_) => _AccountNamesDialog(
    app: app,
    reauth: reauth,
    account: account,
    usernameFixed: usernameFixed,
  ),
);

class _AccountNamesDialog extends StatefulWidget {
  const _AccountNamesDialog({
    required this.app,
    required this.reauth,
    required this.account,
    required this.usernameFixed,
  });

  final AppController app;
  final AdminReauth reauth;
  final AdminAccountMetadata account;
  final bool usernameFixed;

  @override
  State<_AccountNamesDialog> createState() => _AccountNamesDialogState();
}

class _AccountNamesDialogState extends State<_AccountNamesDialog> {
  late final _draft = AccountNamesDraft(
    withEmail: true,
    current: widget.account,
    usernameFixed: widget.usernameFixed,
  );
  late final Object _scope = widget.app.authScopeToken;
  ModalRoute<Object?>? _route;
  var _busy = false;
  Object? _error;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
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
    _draft.dispose();
    super.dispose();
  }

  void _onAppChanged() {
    if (!mounted) return;
    if (app.authScopeToken == _scope &&
        !app.workspaceLocked &&
        app.page == WorkspacePage.admin) {
      return;
    }
    final route = _route;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  Future<void> _save() async {
    if (_busy) return;
    final account = widget.account;
    final l10n = context.l10n;
    final names = _draft.read(l10n);
    if (names == null) return;
    if (names.username == account.username && names.email == account.email) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    Future<void> change(String? verifier) => app.setAdminAccountNames(
      userId: account.userId,
      username: names.username,
      email: names.email,
      loginVerifier: verifier,
    );
    var saved = false;
    Object? failure;
    try {
      // Only stored administrators are asked for their password again.
      if (app.isInstanceAdmin) {
        await change(null);
        saved = true;
      } else {
        saved = await widget.reauth.run(context, change);
      }
    } catch (error) {
      failure = error;
    }
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context);
      return;
    }
    if (failure is ApiException && _draft.refuse(l10n, failure.code)) {
      failure = null;
    }
    setState(() {
      _busy = false;
      _error = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      key: const ValueKey('admin_account_names_dialog'),
      scrollable: true,
      title: Text(l10n.adminEditAccountNames),
      content: SizedBox(
        width: appDialogWidth(context, 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Room for the first field's floating label.
            const SizedBox(height: 6),
            AccountNamesFields(
              draft: _draft,
              enabled: !_busy,
              onSubmitted: _save,
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  adminErrorText(context, error),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(l10n.cancel2),
        ),
        FilledButton(
          key: const ValueKey('admin_account_names_save'),
          onPressed: _busy ? null : _save,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.save),
        ),
      ],
    );
  }
}
