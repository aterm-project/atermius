import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../app_controller.dart';
import '../cloud/cloud_access_service.dart' show CloudAccessService;
import '../domain/connection_source.dart';
import '../domain/host_merge.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../platform/server_hosted.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'cloud_access/team_vaults.dart';
import 'cloud_ssh.dart' show connectHostWithSource;
import 'connection_source_field.dart';
import 'credential_visibility/credential_visibility_widgets.dart';
import 'host_editor_panel.dart';
import 'keychain_page.dart';
import 'multi_protocol_dialogs.dart';
import 'password_field.dart';
import 'record_history_dialog.dart';
import 'workspace_widgets.dart';

/// Opens the usual editor for a Host or a credential of the open Vault.
Future<void> editRecordOfOpenVault(
  BuildContext context,
  AppController app, {
  required String recordId,
  HostProtocol? hostProtocol,
}) async {
  if (hostProtocol != null) {
    final host = app.hosts.where((item) => item.id == recordId).firstOrNull;
    if (host == null) return;
    await showCloudHostEditor(
      context,
      app,
      existing: host,
      initialProtocol: hostProtocol,
    );
    return;
  }
  final credential = app.credentials
      .where((item) => item.id == recordId)
      .firstOrNull;
  if (credential != null) await editVaultCredential(context, app, credential);
}

Future<void> editVaultCredential(
  BuildContext context,
  AppController app, [
  CredentialRecord? existing,
]) async {
  final result = await showAppDialog<CredentialRecord>(
    context: context,
    builder: (_) => _CredentialEditorDialog(existing: existing),
  );
  if (result == null) return;
  try {
    await app.saveCredential(result);
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

/// Shows a saved credential of a read-only Vault. Nothing can be changed or
/// saved from it; the secrets stay obscured until the eye button is used.
Future<void> viewVaultCredential(
  BuildContext context,
  CredentialRecord existing,
) => showAppDialog<void>(
  context: context,
  builder: (_) => _CredentialEditorDialog(existing: existing, readOnly: true),
);

class _CredentialEditorDialog extends StatefulWidget {
  const _CredentialEditorDialog({this.existing, this.readOnly = false});

  final CredentialRecord? existing;

  /// View only: every field is read-only and there is no Save button.
  final bool readOnly;

  @override
  State<_CredentialEditorDialog> createState() =>
      _CredentialEditorDialogState();
}

class _CredentialEditorDialogState extends State<_CredentialEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _username;
  late final TextEditingController _secret;
  late final TextEditingController _privateKey;
  late final TextEditingController _passphrase;
  late final TextEditingController _certificate;
  late AuthKind _kind;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _certificate = TextEditingController(text: existing?.certificate ?? '');
    _name = TextEditingController(text: existing?.name ?? '');
    _username = TextEditingController(text: existing?.username ?? '');
    _secret = TextEditingController(text: existing?.secret ?? '');
    _privateKey = TextEditingController(text: existing?.privateKey ?? '');
    _passphrase = TextEditingController(text: existing?.passphrase ?? '');
    _kind = existing?.kind ?? AuthKind.password;
  }

  @override
  void dispose() {
    _name.dispose();
    _username.dispose();
    _secret.dispose();
    _privateKey.dispose();
    _passphrase.dispose();
    _certificate.dispose();
    super.dispose();
  }

  CredentialRecord? _buildCredential() {
    // Saving would refuse these only after the dialog is gone, together with
    // everything typed into it.
    final missing = _name.text.trim().isEmpty
        ? context.l10n.theCredentialNameCantBeEmpty
        : _username.text.trim().isEmpty
        ? context.l10n.theCredentialUserNameCantBe
        : _kind == AuthKind.password && _secret.text.isEmpty
        ? context.l10n.thePasswordCantBeEmpty
        : _kind == AuthKind.privateKey && _privateKey.text.isEmpty
        ? context.l10n.thePrivateKeyCantBeEmpty
        : null;
    if (missing != null) {
      setState(() => _error = missing);
      return null;
    }
    KeychainKeyCheck? check;
    if (_kind == AuthKind.privateKey) {
      check = checkKeychainKey(
        privateKey: _privateKey.text,
        passphrase: _passphrase.text,
        certificateText: _certificate.text,
      );
      if (check.error != null) {
        setState(() => _error = check!.error);
        return null;
      }
    }
    return CredentialRecord(
      id: widget.existing?.id ?? const Uuid().v4(),
      name: _name.text.trim(),
      username: _username.text.trim(),
      kind: _kind,
      secret: _kind == AuthKind.password ? _secret.text : null,
      privateKey: _kind == AuthKind.privateKey ? _privateKey.text : null,
      passphrase: _kind == AuthKind.privateKey ? _passphrase.text : null,
      fingerprint: check?.fingerprint,
      certificate: check?.certificate,
      manifest: widget.existing?.manifest,
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.readOnly
          ? context.l10n.keychainViewCredential
          : widget.existing == null
          ? context.l10n.newSshCredential
          : context.l10n.editCredential2,
    ),
    content: SizedBox(
      width: 510,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              readOnly: widget.readOnly,
              decoration: InputDecoration(
                labelText: context.l10n.credentialName2,
              ),
            ),
            const SizedBox(height: 11),
            TextField(
              controller: _username,
              readOnly: widget.readOnly,
              decoration: InputDecoration(labelText: context.l10n.sshUsername),
            ),
            const SizedBox(height: 11),
            SegmentedButton<AuthKind>(
              // On a narrow phone the icons and the tick leave no room for
              // the labels, which then break inside a word.
              showSelectedIcon: MediaQuery.sizeOf(context).width >= 360,
              segments: [
                ButtonSegment(
                  value: AuthKind.password,
                  label: Text(context.l10n.password),
                  icon: MediaQuery.sizeOf(context).width < 360
                      ? null
                      : const Icon(Icons.password_outlined),
                ),
                ButtonSegment(
                  value: AuthKind.privateKey,
                  label: Text(context.l10n.privateKey),
                  icon: MediaQuery.sizeOf(context).width < 360
                      ? null
                      : const Icon(Icons.key_outlined),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: widget.readOnly
                  ? null
                  : (values) => setState(() => _kind = values.first),
            ),
            const SizedBox(height: 12),
            if (_kind == AuthKind.password)
              // Holds the saved password (see initState); the eye shows it.
              PasswordField(
                fieldKey: const ValueKey('ssh-credential-password'),
                controller: _secret,
                readOnly: widget.readOnly,
                decoration: InputDecoration(
                  labelText: context.l10n.password,
                  prefixIcon: const Icon(Icons.lock_outline),
                ),
              )
            else ...[
              if (widget.readOnly)
                // View only: the key is obscured until it is asked for.
                PasswordField(
                  fieldKey: const ValueKey('ssh-credential-private-key'),
                  controller: _privateKey,
                  readOnly: true,
                  revealedMaxLines: 8,
                  showTooltip: context.l10n.showKey,
                  hideTooltip: context.l10n.hideKey,
                  decoration: InputDecoration(
                    labelText: context.l10n.pemPrivateKey,
                    prefixIcon: const Icon(Icons.key_rounded),
                  ),
                )
              else ...[
                TextField(
                  key: const ValueKey('ssh-credential-private-key'),
                  controller: _privateKey,
                  minLines: 4,
                  maxLines: 8,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  decoration: InputDecoration(
                    labelText: context.l10n.pemPrivateKey,
                    alignLabelWithHint: true,
                    prefixIcon: const Icon(Icons.key_rounded),
                  ),
                ),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: KeychainKeyFileButton(
                    onLoaded: (text) => setState(() {
                      _privateKey.text = text;
                      _error = null;
                    }),
                    onError: (message) => setState(() => _error = message),
                  ),
                ),
              ],
              if (widget.readOnly) const SizedBox(height: 11),
              if (!widget.readOnly || _passphrase.text.isNotEmpty)
                PasswordField(
                  fieldKey: const ValueKey('ssh-credential-passphrase'),
                  controller: _passphrase,
                  readOnly: widget.readOnly,
                  decoration: InputDecoration(
                    labelText: context.l10n.keyPassphraseOptional,
                  ),
                ),
              if (!widget.readOnly) ...[
                const SizedBox(height: 10),
                KeychainCertificateField(controller: _certificate),
              ],
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: const ValueKey('ssh-credential-error'),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            if (widget.readOnly) ...[
              const SizedBox(height: 9),
              Text(
                context.l10n.youHaveReadOnlyAccessTo,
                style: TextStyle(color: context.palette.muted, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      if (widget.readOnly)
        TextButton(
          key: const ValueKey('ssh-credential-view-close'),
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.close),
        )
      else ...[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () {
            final credential = _buildCredential();
            if (credential != null) Navigator.pop(context, credential);
          },
          child: Text(context.l10n.saveEncryptedCredential2),
        ),
      ],
    ],
  );
}

/// The Connection Source choices of the Host editor in this account
/// workspace (design §13.2; local profiles have their own editor flow and
/// no field).
Future<ConnectionSourceOptions> hostEditorConnectionSources(
  AppController app,
) async {
  final sshDefault = app.cloudSshAvailable && await app.prefersCloudSsh();
  return ConnectionSourceOptions(
    remoteDirectory: app.remoteDirectory,
    selfDeviceId: app.session?.deviceId ?? app.identity?.deviceId,
    serverAvailable: app.serverSourceAvailable,
    sshDefaultServer: sshDefault,
    web: serverHostedClient,
  );
}

/// A filter never moves credentials. When the editor would otherwise open
/// on a hidden Vault, choose a writable destination before loading its data.
Future<bool> chooseHomeWriteVault(
  BuildContext context,
  AppController app,
) async {
  if (app.page != WorkspacePage.hosts ||
      app.homeFilter == VaultScopeFilter.all ||
      (app.homeIncludesVault(app.currentVaultId) &&
          app.activeVault?.canWrite == true)) {
    return true;
  }
  final auth = app.authScopeToken;
  final filter = app.homeFilter;
  final options = app.vaults
      .where(
        (v) =>
            v.canWrite && v.status == 'active' && app.homeIncludesVault(v.id),
      )
      .toList();
  if (options.isEmpty) {
    showWorkspaceNotice(
      context,
      context.l10n.hostsCantBeAddedInThe,
      error: true,
    );
    return false;
  }
  final target = await showAppDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(context.l10n.teamVaultSaveTo),
      children: [
        for (final vault in options)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, vault.id),
            child: Text(
              credentialVisibilityVaultMenuLabel(
                context.l10n,
                vault,
                teamVaultDisplayName(app, vault.id),
              ),
            ),
          ),
      ],
    ),
  );
  bool current() =>
      context.mounted &&
      app.authScopeToken == auth &&
      app.homeFilter == filter &&
      app.page == WorkspacePage.hosts;
  if (target == null || !current() || !app.homeIncludesVault(target)) {
    return false;
  }
  try {
    final token = await app.selectVaultForOperation(target);
    return current() &&
        token != null &&
        token == app.vaultSelectionToken &&
        app.currentVaultId == target &&
        app.activeVault?.canWrite == true &&
        app.homeIncludesVault(target);
  } catch (error) {
    if (context.mounted && current()) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
    return false;
  }
}

/// Returns whether the Host was saved. [existing] may be a view of one of
/// its protocols: the editor opens on that protocol and the whole Host is
/// saved. A new Host whose address is already saved can instead add its
/// protocol to that Host ([showSameAddressHostPrompt]); [onSaved] gets the
/// Host that was saved, as a view of the protocol that was added.
Future<bool> showCloudHostEditor(
  BuildContext context,
  AppController app, {
  HostRecord? existing,
  HostRecord? initialDraft,
  String? submitLabel,
  HostProtocol initialProtocol = HostProtocol.ssh,
  bool chooseVault = true,
  bool allowSaveAndConnect = true,
  void Function(HostRecord saved)? onSaved,
}) async {
  if (existing == null &&
      chooseVault &&
      app.homeFilter != VaultScopeFilter.all &&
      (!await chooseHomeWriteVault(context, app) || !context.mounted)) {
    return false;
  }
  // Exact scope the editor (its groups/hosts/keychain/permissions) belongs to.
  final vaultId = app.activeVault?.id, accountId = app.session?.accountId;
  final api = app.api, selectionGeneration = app.vaultSelectionGeneration;
  // A NEW Host can be saved straight into another Vault the user can write
  // (a team Vault); the editor still works on this Vault's groups and
  // keychain, and what the Host needs is copied along on save.
  final cloudAccess = CloudAccessService(app);
  final saveVault = ValueNotifier<String>(vaultId ?? '');
  final saveVaultChoices = existing != null || vaultId == null || !chooseVault
      ? const <HostSaveVaultChoice>[]
      : [
          HostSaveVaultChoice(
            id: vaultId,
            label: teamVaultDisplayName(app, vaultId),
            icon: teamVaultIcon(app, vaultId),
          ),
          for (final vault in cloudAccess.transferTargets)
            HostSaveVaultChoice(
              id: vault.id,
              label: teamVaultDisplayName(app, vault.id),
              icon: teamVaultIcon(app, vault.id),
            ),
        ];
  final sources = await hostEditorConnectionSources(app);
  if (!context.mounted) {
    saveVault.dispose();
    return false;
  }
  bool current() =>
      context.mounted &&
      app.activeVault?.id == vaultId &&
      app.session?.accountId == accountId &&
      identical(app.api, api) &&
      app.vaultSelectionGeneration == selectionGeneration;
  var connect = false;
  void didSave(HostRecord saved) {
    onSaved?.call(saved);
    if (!connect || !context.mounted || !current() || app.workspaceLocked) return;
    unawaited(
      connectHostWithSource(context, app, saved).catchError((Object error) {
        if (context.mounted && current()) {
          showWorkspaceNotice(context, app.friendlyError(error), error: true);
        }
      }),
    );
  }

  HostRecord? result;
  var draft = initialDraft;
  String saveVaultId;
  while (true) {
    if (!context.mounted) {
      saveVault.dispose();
      return false;
    }
    connect = false;
    result = await showHostEditorPanel(
      context,
      onSaveAndConnect: allowSaveAndConnect && submitLabel == null
          ? () => connect = true
          : null,
      existing: existing,
      initialDraft: draft,
      submitLabel: submitLabel,
      initialProtocol: initialProtocol,
      groups: app.groups,
      hosts: app.hosts,
      initialCredential: existing == null
          ? null
          : app
                .resolveHostCredential(
                  host: existing,
                  groupId: existing.groupId,
                  hostCredentialId: existing.credentialId,
                )
                .credential,
      keychain: [
        for (final item in app.credentials)
          HostKeychainChoice(
            id: item.id,
            label: '${item.name} (${item.username})',
          ),
      ],
      onValidate: app.validateHostReferences,
      connectionSources: sources,
      canEdit: app.activeVault?.canWrite == true,
      saveVault: saveVault,
      saveVaultChoices: saveVaultChoices,
      onShowHistory: existing != null && app.recordHistorySupported
          ? () => showRecordHistoryDialog(
              context,
              app: app,
              recordId: existing.id,
              recordName: existing.name,
            )
          : null,
    );
    saveVaultId = saveVault.value;
    if (result == null || existing != null || !context.mounted || !current()) {
      break;
    }
    // A new Host at an address that is already saved: add its protocol to
    // that Host, save it separately, or go back to the editor. Only within
    // the Vault the editor shows.
    if (saveVaultId != vaultId && saveVaultId.isNotEmpty) break;
    final answer = await showSameAddressHostPrompt(
      context,
      draft: result,
      existing: hostsAtAddress(app.hosts, result.address),
    );
    if (!current()) {
      result = null;
      break;
    }
    switch (answer.choice) {
      case SameAddressChoice.separate:
        break;
      case SameAddressChoice.cancel:
        draft = result;
        continue;
      case SameAddressChoice.addToExisting:
        final target = answer.target!;
        final latest =
            app.hosts.where((host) => host.id == target.id).firstOrNull ??
            target;
        final added = newProtocolsFor(latest, result);
        final merged = hostWithProtocolsFrom(latest, result);
        saveVault.dispose();
        try {
          await app.saveHostFromEditor(
            original: latest.canonical,
            edited: merged,
          );
          if (context.mounted) {
            showWorkspaceNotice(
              context,
              context.l10n.mpUiAddedProtocolsNotice(
                protocolListLabel(context, added),
                merged.name,
              ),
            );
          }
          final saved =
              app.hosts.where((host) => host.id == merged.id).firstOrNull ??
              merged;
          didSave(
            (added.isEmpty ? null : saved.tryForProtocol(added.first)) ?? saved,
          );
          return true;
        } catch (error) {
          if (context.mounted) {
            showWorkspaceNotice(context, app.friendlyError(error), error: true);
          }
          return false;
        }
    }
    break;
  }
  saveVault.dispose();
  // Never save into a scope other than the one the editor opened for. Same
  // IDs can survive a server/session change or a Vault A->B->A reselection.
  if (result == null || !current()) {
    return false;
  }
  try {
    // The editor saves whole Hosts; a view it was opened with is the same
    // Host.
    final original = existing?.canonical;
    if (original == null && saveVaultId != vaultId && saveVaultId.isNotEmpty) {
      await cloudAccess.transferHostsToVault(
        cloudAccess.planShare([result]),
        saveVaultId,
        move: false,
      );
      if (context.mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.teamVaultTransferDone(
            '1',
            teamVaultDisplayName(app, saveVaultId),
          ),
        );
      }
    } else if (original == null) {
      await app.saveHost(result);
    } else {
      await app.saveHostFromEditor(original: original, edited: result);
    }
    // A new Host this device's editor saved as Server is acknowledged (I35);
    // saveHostFromEditor records an edited one itself.
    if (original == null &&
        result.connectionSource == HostConnectionSource.server) {
      await app.acknowledgeServerSource(result);
    }
    if (onSaved != null || connect) {
      final saved =
          app.hosts.where((host) => host.id == result!.id).firstOrNull ??
          result;
      if (saveVaultId != vaultId) connect = false;
      final view = existing?.isProtocolView == true
          ? saved.tryForProtocol(existing!.protocol)
          : null;
      didSave(view ?? saved);
    }
    return true;
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(
        context,
        teamVaultErrorText(context, app, error),
        error: true,
      );
    }
    return false;
  }
}
