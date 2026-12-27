import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../keychain_page.dart';
import '../password_field.dart';

class LocalCredentialEditorDialog extends StatefulWidget {
  const LocalCredentialEditorDialog({super.key, this.existing});

  final CredentialRecord? existing;

  @override
  State<LocalCredentialEditorDialog> createState() =>
      _LocalCredentialEditorDialogState();
}

class _LocalCredentialEditorDialogState
    extends State<LocalCredentialEditorDialog> {
  final _uuid = const Uuid();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _username = TextEditingController(
    text: widget.existing?.username ?? '',
  );
  late AuthKind _kind = widget.existing?.kind ?? AuthKind.password;

  // The saved secret is shown (obscured) so it can be read again with the eye
  // button. It comes from the record the unlocked Profile already decrypted
  // for this editor and lives only in these controllers.
  late final TextEditingController _secret = TextEditingController(
    text: _savedSecret(_kind) ?? '',
  );
  late final TextEditingController _passphrase = TextEditingController(
    text: widget.existing?.kind == AuthKind.privateKey
        ? widget.existing?.passphrase ?? ''
        : '',
  );
  late final TextEditingController _certificate = TextEditingController(
    text: widget.existing?.certificate ?? '',
  );
  String? _error;

  /// The saved password or private key, when the credential is of [kind].
  String? _savedSecret(AuthKind kind) {
    final existing = widget.existing;
    if (existing == null || existing.kind != kind) return null;
    return kind == AuthKind.password ? existing.secret : existing.privateKey;
  }

  void _selectKind(AuthKind kind) {
    if (kind == _kind) return;
    setState(() {
      // An untouched field follows the type: it never offers the saved
      // password as a private key or the other way round. Typed text stays.
      if (_secret.text == (_savedSecret(_kind) ?? '')) {
        _secret.text = _savedSecret(kind) ?? '';
      }
      _kind = kind;
    });
  }

  @override
  void dispose() {
    _secret.clear();
    _passphrase.clear();
    _certificate.dispose();
    _name.dispose();
    _username.dispose();
    _secret.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final username = _username.text.trim();
    final secret = _secret.text.isEmpty ? null : _secret.text;
    final passphrase = _passphrase.text.isEmpty ? null : _passphrase.text;
    if (name.isEmpty || username.isEmpty) {
      setState(() => _error = context.l10n.enterACredentialNameAndUser);
      return;
    }
    if ((_kind == AuthKind.password || _kind == AuthKind.privateKey) &&
        secret == null &&
        (widget.existing == null || widget.existing!.kind != _kind)) {
      setState(
        () => _error = _kind == AuthKind.password
            ? context.l10n.enterAPassword
            : context.l10n.enterTheSshPrivateKey,
      );
      return;
    }
    KeychainKeyCheck? keyCheck;
    if (_kind == AuthKind.privateKey) {
      final sameKind = widget.existing?.kind == AuthKind.privateKey;
      final effectiveKey =
          secret ?? (sameKind ? widget.existing?.privateKey : null);
      final effectivePassphrase =
          passphrase ?? (sameKind ? widget.existing?.passphrase : null);
      if (effectiveKey != null) {
        keyCheck = checkKeychainKey(
          privateKey: effectiveKey,
          passphrase: effectivePassphrase,
          certificateText: _certificate.text,
        );
        if (keyCheck.error != null) {
          setState(() => _error = keyCheck!.error);
          return;
        }
      }
    }
    Navigator.pop(
      context,
      CredentialRecord(
        id: widget.existing?.id ?? _uuid.v4(),
        name: name,
        username: username,
        kind: _kind,
        secret: _kind == AuthKind.password ? secret : null,
        privateKey: _kind == AuthKind.privateKey ? secret : null,
        passphrase: _kind == AuthKind.privateKey ? passphrase : null,
        fingerprint:
            keyCheck?.fingerprint ??
            (_kind == AuthKind.password ? null : widget.existing?.fingerprint),
        certificate: _kind == AuthKind.privateKey
            ? keyCheck?.certificate
            : null,
        manifest: widget.existing?.manifest,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.existing == null
          ? context.l10n.addLocalCredential
          : context.l10n.editLocalCredential,
    ),
    scrollable: true,
    content: SizedBox(
      width: appDialogWidth(context, 520),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('local_credential_name'),
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(labelText: context.l10n.credentialName),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('local_credential_username'),
            controller: _username,
            decoration: InputDecoration(labelText: context.l10n.userName),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<AuthKind>(
            borderRadius: dropdownRadius(context),
            key: const ValueKey('local_credential_kind'),
            isExpanded: true,
            initialValue: _kind,
            decoration: InputDecoration(
              labelText: context.l10n.authenticationType,
            ),
            items: [
              DropdownMenuItem(
                value: AuthKind.password,
                child: Text(context.l10n.password2),
              ),
              DropdownMenuItem(
                value: AuthKind.privateKey,
                child: Text(context.l10n.sshPrivateKey),
              ),
            ],
            onChanged: (value) {
              if (value != null) _selectKind(value);
            },
          ),
          const SizedBox(height: 10),
          PasswordField(
            // A new type starts obscured again.
            key: ValueKey('local_credential_secret_field_${_kind.name}'),
            fieldKey: ValueKey(
              _kind == AuthKind.password
                  ? 'local_credential_secret'
                  : 'local_credential_private_key',
            ),
            controller: _secret,
            revealedMaxLines: _kind == AuthKind.privateKey ? 5 : 1,
            showTooltip: _kind == AuthKind.privateKey
                ? context.l10n.showKey
                : null,
            hideTooltip: _kind == AuthKind.privateKey
                ? context.l10n.hideKey
                : null,
            decoration: InputDecoration(
              labelText: _kind == AuthKind.password
                  ? context.l10n.password2
                  : context.l10n.sshPrivateKey,
              helperText: widget.existing == null
                  ? null
                  : context.l10n.leaveBlankToKeepTheCurrent,
            ),
          ),
          if (_kind == AuthKind.privateKey) ...[
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: KeychainKeyFileButton(
                onLoaded: (text) => setState(() {
                  _secret.text = text;
                  _error = null;
                }),
                onError: (message) => setState(() => _error = message),
              ),
            ),
            PasswordField(
              fieldKey: const ValueKey('local_credential_passphrase'),
              controller: _passphrase,
              decoration: InputDecoration(
                labelText: context.l10n.privateKeyPassphraseOptional,
              ),
            ),
            const SizedBox(height: 10),
            KeychainCertificateField(controller: _certificate),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _error!,
                  key: const ValueKey('local_credential_editor_error'),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const ValueKey('local_credential_cancel'),
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton.icon(
        key: const ValueKey('local_credential_save'),
        onPressed: _save,
        icon: const Icon(Icons.save_outlined),
        label: Text(context.l10n.saveEncryptedCredential),
      ),
    ],
  );
}
