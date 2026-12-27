import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_menu.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../keychain_page.dart';
import '../ios_native/ios_native.dart';
import '../page_kit.dart';
import '../record_history_dialog.dart';
import '../surfaces.dart';
import '../vault_record_editors.dart';
import '../workspace_widgets.dart';
import 'page_widgets.dart';
import 'sync_status.dart';

/// Whether any protocol of [host] signs in with Keychain item [id].
bool _hostUsesCredential(HostRecord host, String id) =>
    host.endpoints.any((endpoint) => endpoint.credentialId == id);

/// Cloud Home "Keychain": shared keys, certificates and passwords of the
/// active Vault. Hosts keep their direct per-host sign-in as before.
class CloudCredentialsPage extends StatefulWidget {
  const CloudCredentialsPage({super.key, required this.app});
  final AppController app;

  @override
  State<CloudCredentialsPage> createState() => _CredentialsPageState();
}

class _CredentialsPageState extends State<CloudCredentialsPage> {
  final _search = TextEditingController();
  KeychainFilter _filter = KeychainFilter.all;

  AppController get app => widget.app;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<String> _usedBy(BuildContext context, String id) => [
    for (final host in app.hosts)
      if (_hostUsesCredential(host, id)) host.name,
    for (final group in app.groups)
      if (group.defaultCredentialId == id) context.l10n.groupName(group.name),
  ];

  /// "2 hosts · 1 group": how many records sign in with [id].
  String? _usageCount(BuildContext context, String id) {
    final hosts = app.hosts
        .where((host) => _hostUsesCredential(host, id))
        .length;
    final groups = app.groups
        .where((group) => group.defaultCredentialId == id)
        .length;
    if (hosts == 0 && groups == 0) return null;
    return [
      if (hosts > 0) context.l10n.groupHostCount(hosts),
      if (groups > 0) context.l10n.groupsSummaryGroups(groups),
    ].join(' · ');
  }

  Future<void> _onAction(
    BuildContext context,
    CredentialRecord credential,
    String value,
  ) async {
    if (value == 'view') {
      await viewVaultCredential(context, credential);
    } else if (value == 'history') {
      await showRecordHistoryDialog(
        context,
        app: app,
        recordId: credential.id,
        recordName: credential.name,
      );
    } else if (value == 'delete') {
      if (isIosPhone(context)) {
        final generation = app.vaultSelectionGeneration;
        final auth = app.authScopeToken;
        final confirmed = await showIosDestructiveConfirm(
          context,
          title: credential.name,
          action: context.l10n.deleteCredential,
        );
        if (!confirmed ||
            !context.mounted ||
            app.authScopeToken != auth ||
            app.vaultSelectionGeneration != generation ||
            app.workspaceLocked ||
            app.activeVault?.canWrite != true ||
            !app.credentials.contains(credential) ||
            _usedBy(context, credential.id).isNotEmpty) {
          return;
        }
      } else if (await confirmRecordDeletion(context, credential.name) !=
          true) {
        return;
      }
      try {
        await app.deleteCredential(credential);
      } catch (error) {
        if (context.mounted) {
          showWorkspaceNotice(context, app.friendlyError(error), error: true);
        }
      }
    } else {
      await editVaultCredential(context, app, credential);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = app.activeVault?.canWrite == true;
    if (isIosPhone(context)) {
      final generation = app.vaultSelectionGeneration;
      final auth = app.authScopeToken;
      void open(KeychainEntry entry, String action) {
        if (!mounted ||
            app.workspaceLocked ||
            app.authScopeToken != auth ||
            app.vaultSelectionGeneration != generation) {
          return;
        }
        final credential = app.credentials
            .where((c) => c.id == entry.id)
            .firstOrNull;
        if (credential != null) {
          unawaited(_onAction(context, credential, action));
        }
      }

      return KeychainPage(
        key: ValueKey(app.currentVaultId),
        entries: [
          for (final credential in app.credentials)
            KeychainEntry(
              id: credential.id,
              name: credential.name,
              username: credential.username,
              kind: credential.kind,
              keyFingerprint: credential.fingerprint,
              certificate: credential.certificate,
              usedBy: _usedBy(context, credential.id),
            ),
        ],
        canWrite: canWrite,
        scopeLabel: app.currentVaultName,
        rowKeyPrefix: 'cloud_credential_',
        emptyText: context.l10n.noCredentialsSaved,
        onRefresh: () => runSyncFromUi(app),
        onAdd: () => editVaultCredential(context, app),
        onView: (entry) => open(entry, 'view'),
        onEdit: (entry) => open(entry, 'edit'),
        onHistory: app.recordHistorySupported
            ? (entry) => open(entry, 'history')
            : null,
        canDelete: (entry) => entry.usedBy.isEmpty,
        onDelete: (entry) => open(entry, 'delete'),
      );
    }
    final query = _search.text.trim().toLowerCase();
    final kinds = {
      for (final credential in app.credentials)
        credential.id: _keychainKindOf(credential),
    };
    bool inFilter(KeychainFilter filter, CredentialRecord credential) =>
        switch (filter) {
          KeychainFilter.all => true,
          KeychainFilter.passwords => credential.kind == AuthKind.password,
          KeychainFilter.keys => credential.kind == AuthKind.privateKey,
          KeychainFilter.certificates =>
            kinds[credential.id] == _KeychainKind.certificate,
        };
    final visible = app.credentials.where((credential) {
      if (!inFilter(_filter, credential)) return false;
      if (query.isEmpty) return true;
      return credential.name.toLowerCase().contains(query) ||
          credential.username.toLowerCase().contains(query) ||
          (credential.fingerprint?.toLowerCase().contains(query) ?? false) ||
          // The hint promises the names of the hosts (and groups) using it.
          app.hosts.any(
            (host) =>
                _hostUsesCredential(host, credential.id) &&
                host.name.toLowerCase().contains(query),
          ) ||
          app.groups.any(
            (group) =>
                group.defaultCredentialId == credential.id &&
                group.name.toLowerCase().contains(query),
          );
    }).toList();
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WorkspacePageHeading(
            title: context.l10n.r7NavKeychain,
            trailing: FilledButton.icon(
              onPressed: canWrite
                  ? () => editVaultCredential(context, app)
                  : null,
              icon: const Icon(Icons.add),
              label: Text(context.l10n.addCredential2),
            ),
          ),
          const SizedBox(height: 18),
          if (app.credentials.isEmpty)
            WorkspacePageEmptyPanel(
              child: WorkspaceEmptyState(
                icon: Icons.key_outlined,
                title: context.l10n.noCredentialsSaved,
                action: FilledButton.icon(
                  onPressed: canWrite
                      ? () => editVaultCredential(context, app)
                      : null,
                  icon: const Icon(Icons.add),
                  label: Text(context.l10n.createCredential),
                ),
              ),
            )
          else ...[
            _KeychainToolbar(
              search: TextField(
                textAlignVertical: TextAlignVertical.center,
                key: const ValueKey('keychain_search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search, size: 18),
                  hintText: context.l10n.r7NavKeychainSearchHint,
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: context.l10n.clearSearch,
                          icon: const Icon(Icons.close_rounded, size: 16),
                          onPressed: () => setState(_search.clear),
                        ),
                ),
              ),
              filters: [
                for (final filter in KeychainFilter.values)
                  _KeychainFilterChip(
                    key: ValueKey('cloud_keychain_filter_${filter.name}'),
                    icon: switch (filter) {
                      KeychainFilter.all => Icons.apps_rounded,
                      KeychainFilter.passwords => Icons.password_rounded,
                      KeychainFilter.keys => Icons.key_rounded,
                      KeychainFilter.certificates =>
                        Icons.workspace_premium_outlined,
                    },
                    label: switch (filter) {
                      KeychainFilter.all => context.l10n.r7NavLogFilterAll,
                      KeychainFilter.passwords =>
                        context.l10n.r7NavFilterPasswords,
                      KeychainFilter.keys => context.l10n.r7NavFilterKeys,
                      KeychainFilter.certificates =>
                        context.l10n.r7NavFilterCertificates,
                    },
                    count: app.credentials
                        .where((credential) => inFilter(filter, credential))
                        .length,
                    selected: _filter == filter,
                    onTap: () => setState(() => _filter = filter),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            if (visible.isEmpty)
              EmptyRow(
                icon: Icons.search_off_rounded,
                title: context.l10n.r7NavLogNoMatches,
                body: context.l10n.keychainNoMatchesHint,
              )
            else
              _KeychainList(
                rows: [
                  for (final credential in visible)
                    Semantics(
                      container: true,
                      explicitChildNodes: true,
                      identifier: 'ssh-credential-${credential.id}',
                      label: context.l10n.credentialNameUsernameValuevalue(
                        credential.name,
                        credential.username,
                        credential.kind == AuthKind.password
                            ? context.l10n.password
                            : context.l10n.privateKey,
                      ),
                      child: _CloudKeychainRow(
                        credential: credential,
                        kind: kinds[credential.id]!,
                        usedBy: _usedBy(context, credential.id),
                        usageCount: _usageCount(context, credential.id),
                        onTap: canWrite
                            ? () =>
                                  editVaultCredential(context, app, credential)
                            : () => viewVaultCredential(context, credential),
                        menu: PopupMenuButton<String>(
                          popUpAnimationStyle: AppMotion.menuStyle(context),
                          tooltip: context.l10n.credentialActionsName(
                            credential.name,
                          ),
                          icon: Icon(
                            Icons.more_vert,
                            size: 18,
                            color: context.palette.muted,
                          ),
                          onSelected: (value) =>
                              _onAction(context, credential, value),
                          itemBuilder: (_) => [
                            // A read-only Vault can still read what it saved.
                            if (!canWrite)
                              appMenuItem(
                                context,
                                value: 'view',
                                child: AppMenuLabel(
                                  Icons.visibility_outlined,
                                  context.l10n.keychainViewCredential,
                                ),
                              ),
                            if (canWrite)
                              appMenuItem(
                                context,
                                value: 'edit',
                                child: AppMenuLabel(
                                  Icons.edit_outlined,
                                  context.l10n.edit2,
                                ),
                              ),
                            if (app.recordHistorySupported)
                              appMenuItem(
                                context,
                                key: ValueKey(
                                  'credential_history_${credential.id}',
                                ),
                                value: 'history',
                                child: AppMenuLabel(
                                  Icons.history_rounded,
                                  context.l10n.recordHistoryTitle,
                                ),
                              ),
                            if (canWrite) ...[
                              // Referenced credentials cannot be deleted (no
                              // silent relink); AppController enforces the
                              // same rule.
                              appMenuItem(
                                context,
                                value: 'delete',
                                enabled: _usedBy(
                                  context,
                                  credential.id,
                                ).isEmpty,
                                child: AppMenuLabel(
                                  Icons.delete_outline,
                                  context.l10n.delete2,
                                  color: _usedBy(context, credential.id).isEmpty
                                      ? context.palette.red
                                      : null,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}

enum _KeychainKind { password, key, certificate }

_KeychainKind _keychainKindOf(CredentialRecord credential) =>
    credential.kind == AuthKind.password
    ? _KeychainKind.password
    : tryParseCertificate(credential.certificate) != null
    ? _KeychainKind.certificate
    : _KeychainKind.key;

/// Icon, colour and short name of a Keychain item's type.
(IconData, Color, String) _keychainKindLook(
  BuildContext context,
  _KeychainKind kind,
) => switch (kind) {
  _KeychainKind.password => (
    Icons.password_rounded,
    context.palette.hostBlue,
    context.l10n.password,
  ),
  _KeychainKind.key => (
    Icons.key_rounded,
    context.palette.teal,
    context.l10n.sshKey,
  ),
  _KeychainKind.certificate => (
    Icons.workspace_premium_outlined,
    context.palette.orange,
    context.l10n.keychainTypeCertificate,
  ),
};

/// Search beside the type filters; the filters move under the search on a
/// narrow page.
class _KeychainToolbar extends StatelessWidget {
  const _KeychainToolbar({required this.search, required this.filters});

  final Widget search;
  final List<Widget> filters;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final chips = Wrap(spacing: 6, runSpacing: 6, children: filters);
      if (box.maxWidth < 820) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [search, const SizedBox(height: 10), chips],
        );
      }
      return Row(
        children: [
          Expanded(child: search),
          const SizedBox(width: 12),
          chips,
        ],
      );
    },
  );
}

/// A type filter of the Keychain that also counts its items.
class _KeychainFilterChip extends StatelessWidget {
  const _KeychainFilterChip({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tone = selected ? palette.teal : palette.muted;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? palette.teal.withValues(alpha: .18) : palette.fill,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: tone),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? palette.text : palette.muted,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? palette.teal.withValues(alpha: .2)
                        : palette.fill,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: selected ? palette.teal : palette.muted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The Keychain items as one filled block with soft separators.
class _KeychainList extends StatelessWidget {
  const _KeychainList({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Material(
    color: workspaceBlockFill(context),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const Divider(height: 1, thickness: 1),
          rows[i],
        ],
      ],
    ),
  );
}

/// One Keychain item: type badge, name, sign-in details and where it is
/// used. On a wide page the usage gets a column of its own.
class _CloudKeychainRow extends StatelessWidget {
  const _CloudKeychainRow({
    required this.credential,
    required this.kind,
    required this.usedBy,
    required this.usageCount,
    required this.onTap,
    required this.menu,
  });

  final CredentialRecord credential;
  final _KeychainKind kind;
  final List<String> usedBy;
  final String? usageCount;
  final VoidCallback onTap;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final (icon, tone, typeLabel) = _keychainKindLook(context, kind);
    final storedHint = switch (kind) {
      _KeychainKind.password => context.l10n.credentialPasswordStoredEncrypted,
      _KeychainKind.key => context.l10n.credentialPrivateKeyStoredEncrypted,
      _KeychainKind.certificate => context.l10n.r7NavKindKeyWithCertificate,
    };
    return InkWell(
      onTap: onTap,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 720;
          final badge = Tooltip(
            message: storedHint,
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: tone.withValues(alpha: .14),
                // 12px in from the list's corner.
                borderRadius: BorderRadius.circular(
                  concentricRadius(
                    workspaceBlockRadius(context),
                    12,
                    floor: AppDensity.of(context).radiusSm,
                  ),
                ),
              ),
              child: Icon(icon, size: 19, color: tone),
            ),
          );
          // A phone with large text: the details take the row's full width
          // under the badge instead of a narrow column beside it.
          final textScale = MediaQuery.textScalerOf(context).scale(10) / 10;
          final compact = box.maxWidth < 280 * textScale;
          final title = Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                credential.name,
                maxLines: compact ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              _KeychainTypePill(label: typeLabel, tone: tone),
            ],
          );
          final details = _CloudKeychainDetails(
            credential: credential,
            usedBy: usedBy,
            showUsage: !wide,
          );
          if (compact) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      badge,
                      const SizedBox(width: 10),
                      Expanded(child: title),
                      SizedBox(
                        width: 40,
                        height: 38,
                        child: Center(child: menu),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: details,
                  ),
                ],
              ),
            );
          }
          final info = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, const SizedBox(height: 5), details],
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(wide ? 16 : 12, 12, 4, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                badge,
                SizedBox(width: wide ? 14 : 12),
                Expanded(flex: 5, child: info),
                if (wide) ...[
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 3,
                    child: _KeychainUsage(
                      usedBy: usedBy,
                      usageCount: usageCount,
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                SizedBox(width: 40, height: 38, child: Center(child: menu)),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _KeychainTypePill extends StatelessWidget {
  const _KeychainTypePill({required this.label, required this.tone});

  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: tone.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(AppDensity.of(context).radiusSm),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 11,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: tone,
      ),
    ),
  );
}

/// Wide-page usage column: how many hosts and groups sign in with the
/// item, then their names.
class _KeychainUsage extends StatelessWidget {
  const _KeychainUsage({required this.usedBy, required this.usageCount});

  final List<String> usedBy;
  final String? usageCount;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final used = usageCount != null;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  used ? Icons.link_rounded : Icons.link_off_rounded,
                  size: 15,
                  color: used ? palette.teal : palette.hint,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  usageCount ?? context.l10n.r7NavNotUsed,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: used ? FontWeight.w600 : FontWeight.w400,
                    color: used ? palette.text : palette.hint,
                  ),
                ),
              ),
            ],
          ),
          if (usedBy.isNotEmpty) ...[
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.only(left: 21),
              child: Text(
                usedBy.join(', '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: palette.muted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// User, key fingerprint, certificate facts and (unless the page shows it
/// in a column of its own) where a Keychain item is used.
class _CloudKeychainDetails extends StatelessWidget {
  const _CloudKeychainDetails({
    required this.credential,
    required this.usedBy,
    this.showUsage = true,
  });

  final CredentialRecord credential;
  final List<String> usedBy;
  final bool showUsage;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final cert = tryParseCertificate(credential.certificate);
    final muted = TextStyle(color: palette.muted, fontSize: 12, height: 1.4);
    final certValid = cert?.isValidAt(DateTime.now()) ?? true;
    Widget line(IconData icon, Widget text, {Color? iconColor}) => Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 13, color: iconColor ?? palette.hint),
        ),
        const SizedBox(width: 5),
        Flexible(child: text),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 3,
          children: [
            if (credential.username.isNotEmpty)
              line(
                Icons.person_outline_rounded,
                Text(
                  credential.username,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
            if (credential.fingerprint != null)
              line(
                Icons.fingerprint_rounded,
                Text(
                  credential.fingerprint!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted.copyWith(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: palette.hint,
                  ),
                ),
              ),
          ],
        ),
        if (cert != null) ...[
          const SizedBox(height: 4),
          line(
            certValid ? Icons.verified_outlined : Icons.error_outline_rounded,
            iconColor: certValid ? palette.hint : palette.orange,
            Text(
              [
                if (cert.keyId.isNotEmpty) 'ID ${cert.keyId}',
                cert.principals.isEmpty
                    ? l10n.r7NavCertAnyPrincipal
                    : l10n.r7NavCertPrincipals(cert.principals.join(', ')),
                certificateValidityLabel(l10n, cert),
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: muted.copyWith(
                color: certValid ? palette.muted : palette.orange,
              ),
            ),
          ),
        ],
        if (showUsage) ...[
          const SizedBox(height: 4),
          line(
            usedBy.isEmpty ? Icons.link_off_rounded : Icons.link_rounded,
            iconColor: usedBy.isEmpty ? palette.hint : palette.teal,
            Text(
              usedBy.isEmpty
                  ? l10n.r7NavNotUsed
                  : l10n.r7NavUsedBy(usedBy.length, usedBy.take(3).join(', ')),
              style: muted.copyWith(
                color: usedBy.isEmpty ? palette.hint : palette.muted,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );
  }
}
