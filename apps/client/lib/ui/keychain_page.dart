import 'app_menu.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback, PlatformException;
import 'package:intl/intl.dart';

import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../ssh/openssh_certificate.dart';
import 'app_theme.dart';
import 'ios_native/ios_native.dart';

/// Upper bound for an imported private key / certificate file.
const int keychainMaxImportBytes = 256 * 1024;

/// Public view of one Keychain credential. Never carries a password, private
/// key or passphrase; only the key fingerprint and the (public) certificate.
@immutable
class KeychainEntry {
  const KeychainEntry({
    required this.id,
    required this.name,
    required this.username,
    required this.kind,
    this.keyFingerprint,
    this.certificate,
    this.usedBy = const [],
  });

  final String id;
  final String name;
  final String username;
  final AuthKind kind;
  final String? keyFingerprint;
  final String? certificate;

  /// Localized "Host “x”" / "Group “y”" labels of records referencing it.
  final List<String> usedBy;
}

enum KeychainFilter { all, passwords, keys, certificates }

/// Certificate facts for display; `null` for absent/unparseable text.
OpenSshCertificate? tryParseCertificate(String? text) {
  if (text == null || text.trim().isEmpty) return null;
  try {
    return OpenSshCertificate.parse(text);
  } on OpenSshCertificateException {
    return null;
  }
}

String certificateProblemLabel(
  AppLocalizations l10n,
  OpenSshCertificateProblem problem,
) => switch (problem) {
  OpenSshCertificateProblem.malformed => l10n.r7NavCertMalformed,
  OpenSshCertificateProblem.unsupportedAlgorithm => l10n.r7NavCertUnsupported,
  OpenSshCertificateProblem.notUserCertificate => l10n.r7NavCertNotUser,
  OpenSshCertificateProblem.keyMismatch => l10n.r7NavCertKeyMismatch,
  OpenSshCertificateProblem.privateKeyUnreadable => l10n.r7NavCertKeyUnreadable,
};

String _date(DateTime value) =>
    DateFormat.yMMMd(currentL10n.localeName).add_Hm().format(value.toLocal());

/// Short validity text: "Valid until …", "Expired …", "Not valid before …".
String certificateValidityLabel(
  AppLocalizations l10n,
  OpenSshCertificate certificate, [
  DateTime? now,
]) {
  final at = now ?? DateTime.now();
  if (certificate.isExpiredAt(at)) {
    return l10n.r7NavCertExpired(_date(certificate.validBefore!));
  }
  if (certificate.isNotYetValidAt(at)) {
    return l10n.r7NavCertNotYetValid(
      _date(certificate.validAfter!),
    );
  }
  final before = certificate.validBefore;
  return before == null
      ? l10n.r7NavCertValidForever
      : l10n.r7NavCertValidUntil(_date(before));
}

/// Reads a small text file chosen by the user (private key / certificate).
/// Bytes are zeroed after decoding. Returns `null` when cancelled.
Future<String?> pickKeychainTextFile({
  Future<Uint8List?> Function()? pickBytesForTesting,
}) async {
  Uint8List? bytes;
  if (pickBytesForTesting != null) {
    bytes = await pickBytesForTesting();
  } else {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      allowMultiple: false,
      withData: true,
    );
    final file = result?.files.single;
    if (file == null) return null;
    bytes = file.bytes;
    if (file.size > keychainMaxImportBytes) {
      bytes?.fillRange(0, bytes.length, 0);
      throw FormatException(currentL10n.r7NavImportFileTooLarge);
    }
  }
  if (bytes == null) return null;
  try {
    if (bytes.length > keychainMaxImportBytes) {
      throw FormatException(currentL10n.r7NavImportFileTooLarge);
    }
    return utf8.decode(bytes);
  } on FormatException catch (error) {
    if (error.message == currentL10n.r7NavImportFileTooLarge) rethrow;
    throw FormatException(currentL10n.r7NavImportFileNotText);
  } finally {
    bytes.fillRange(0, bytes.length, 0);
  }
}

/// Result of validating the key/certificate fields of a credential editor.
/// [fingerprint] is the SHA256 fingerprint of the private key's public half.
typedef KeychainKeyCheck = ({
  String? error,
  String? fingerprint,
  String? certificate,
});

/// Validates a key credential before saving. A certificate must be an OpenSSH
/// *user* certificate certifying exactly this key; otherwise saving is refused
/// so a non-working certificate login is never stored as usable.
KeychainKeyCheck checkKeychainKey({
  required String privateKey,
  String? passphrase,
  String? certificateText,
}) {
  final l10n = currentL10n;
  final described = describePrivateKey(privateKey, passphrase: passphrase);
  final cert = certificateText?.trim() ?? '';
  if (cert.isEmpty) {
    // Unreadable (for example passphrase-protected without passphrase) keys
    // keep the previous behaviour: saved, verified at connect time.
    return (error: null, fingerprint: described?.fingerprint, certificate: null);
  }
  if (OpenSshCertificate.looksLikeCertificate(privateKey)) {
    return (error: l10n.r7NavCertInKeyField, fingerprint: null, certificate: null);
  }
  try {
    final parsed = validateUserCertificateForPrivateKey(
      certificateText: cert,
      privateKey: privateKey,
      passphrase: passphrase,
    );
    return (
      error: null,
      fingerprint: described?.fingerprint,
      certificate: parsed.canonicalLine,
    );
  } on OpenSshCertificateException catch (error) {
    return (
      error: certificateProblemLabel(l10n, error.problem),
      fingerprint: null,
      certificate: null,
    );
  }
}

/// Certificate input used by both credential editors: paste or import a
/// `*-cert.pub` file, with live structural status (no secret involved).
class KeychainCertificateField extends StatefulWidget {
  const KeychainCertificateField({
    super.key,
    required this.controller,
    this.pickBytesForTesting,
  });

  final TextEditingController controller;
  final Future<Uint8List?> Function()? pickBytesForTesting;

  @override
  State<KeychainCertificateField> createState() =>
      _KeychainCertificateFieldState();
}

class _KeychainCertificateFieldState extends State<KeychainCertificateField> {
  String? _importError;

  Future<void> _import() async {
    try {
      final text = await pickKeychainTextFile(
        pickBytesForTesting: widget.pickBytesForTesting,
      );
      if (text == null || !mounted) return;
      setState(() {
        _importError = null;
        widget.controller.text = text.trim();
      });
    } on FormatException catch (error) {
      if (mounted) setState(() => _importError = error.message);
    } on PlatformException {
      if (mounted) {
        setState(() => _importError = currentL10n.r7ImportFileUnreadable);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      builder: (context, value, _) {
        final text = value.text.trim();
        String? status;
        var bad = false;
        if (text.isNotEmpty) {
          try {
            final cert = OpenSshCertificate.parse(text);
            if (!cert.isUserCertificate) {
              status = l10n.r7NavCertNotUser;
              bad = true;
            } else {
              status = [
                cert.keyType,
                if (cert.keyId.isNotEmpty) 'ID ${cert.keyId}',
                cert.principals.isEmpty
                    ? l10n.r7NavCertAnyPrincipal
                    : l10n.r7NavCertPrincipals(cert.principals.join(', ')),
                certificateValidityLabel(l10n, cert),
              ].join(' · ');
              bad = !cert.isValidAt(DateTime.now());
            }
          } on OpenSshCertificateException catch (error) {
            status = certificateProblemLabel(l10n, error.problem);
            bad = true;
          }
        }
        if (isIosPhone(context)) {
          final c = IosColors.of(context);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IosTextFieldRow(
                fieldKey: const ValueKey('keychain_certificate'),
                controller: widget.controller,
                label: l10n.r7NavCertificateOptional,
                placeholder: l10n.r7NavCertificateHelper,
                minLines: 1,
                maxLines: 4,
                mono: true,
              ),
              IosListActionRow(
                key: const ValueKey('keychain_certificate_import'),
                icon: Icons.upload_file_rounded,
                label: l10n.r7NavImportCertificateFile,
                onTap: _import,
              ),
              if (status != null || _importError != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    IosMetrics.rowPaddingH,
                    4,
                    IosMetrics.rowPaddingH,
                    8,
                  ),
                  child: Text(
                    _importError ?? status!,
                    key: const ValueKey('keychain_certificate_status'),
                    style: IosType.footnote.copyWith(
                      color: _importError != null || bad ? c.warning : c.tint,
                    ),
                  ),
                ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              textAlignVertical: TextAlignVertical.center,
              key: const ValueKey('keychain_certificate'),
              controller: widget.controller,
              minLines: 1,
              maxLines: 4,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: l10n.r7NavCertificateOptional,
                helperText: l10n.r7NavCertificateHelper,
                helperMaxLines: 3,
                alignLabelWithHint: true,
                suffixIcon: IconButton(
                  key: const ValueKey('keychain_certificate_import'),
                  tooltip: l10n.r7NavImportCertificateFile,
                  onPressed: _import,
                  icon: const Icon(Icons.upload_file_outlined),
                ),
              ),
            ),
            if (status != null || _importError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _importError ?? status!,
                  key: const ValueKey('keychain_certificate_status'),
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _importError != null || bad
                        ? context.palette.orange
                        : context.palette.accentText,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Small "Import key file" button for private key fields.
class KeychainKeyFileButton extends StatelessWidget {
  const KeychainKeyFileButton({
    super.key,
    required this.onLoaded,
    this.onError,
    this.pickBytesForTesting,
  });

  final ValueChanged<String> onLoaded;
  final ValueChanged<String>? onError;
  final Future<Uint8List?> Function()? pickBytesForTesting;

  @override
  Widget build(BuildContext context) {
    Future<void> importKey() async {
      try {
        final text = await pickKeychainTextFile(
          pickBytesForTesting: pickBytesForTesting,
        );
        if (!context.mounted || text == null) return;
        if (OpenSshCertificate.looksLikeCertificate(text) ||
            !text.contains('PRIVATE KEY')) {
          onError?.call(currentL10n.r7NavNotAPrivateKey);
          return;
        }
        onLoaded(text);
      } on FormatException catch (error) {
        if (context.mounted) onError?.call(error.message);
      } on PlatformException {
        if (context.mounted) onError?.call(currentL10n.r7ImportFileUnreadable);
      }
    }

    const key = ValueKey('keychain_private_key_import');
    if (isIosPhone(context)) {
      return IosListActionRow(
        key: key,
        icon: Icons.file_open_rounded,
        label: context.l10n.r7NavImportKeyFile,
        onTap: importKey,
      );
    }
    return TextButton.icon(
      key: key,
      onPressed: importKey,
      icon: const Icon(Icons.file_open_outlined, size: 18),
      label: Text(context.l10n.r7NavImportKeyFile),
    );
  }
}

/// Home "Keychain" destination shared by Local and cloud workspaces.
class KeychainPage extends StatefulWidget {
  const KeychainPage({
    super.key,
    required this.entries,
    required this.canWrite,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
    this.addButtonKey,
    this.emptyText,
    this.rowKeyPrefix = 'keychain_entry_',
    this.busy = false,
    this.error,
    this.onRetry,
    this.scopeLabel,
    this.footer,
    this.onView,
    this.onHistory,
    this.canDelete,
    this.onRefresh,
    this.onOpenKnownHosts,
    this.backLabel,
  });

  final List<KeychainEntry> entries;
  final bool canWrite;
  final bool busy;
  final String? error;
  final VoidCallback? onRetry;
  /// Opens the credential editor (kind is chosen inside the editor).
  final VoidCallback onAdd;
  final Key? addButtonKey;
  final String? emptyText;

  /// Row (ListTile) key prefix; the local Profile keeps `local_credential_`.
  final String rowKeyPrefix;
  final ValueChanged<KeychainEntry> onEdit;
  final ValueChanged<KeychainEntry> onDelete;
  final ValueChanged<KeychainEntry>? onView;
  final ValueChanged<KeychainEntry>? onHistory;
  final bool Function(KeychainEntry)? canDelete;
  final Future<void> Function()? onRefresh;
  final String? scopeLabel;
  final Widget? footer;

  /// iOS Phone 首组「已知主机」入口回调；若未显式传入，自动从 [IosWorkspaceScope] 查找。
  final VoidCallback? onOpenKnownHosts;
  final String? backLabel;

  @override
  State<KeychainPage> createState() => _KeychainPageState();
}

class _KeychainPageState extends State<KeychainPage> {
  final _search = TextEditingController();
  KeychainFilter _filter = KeychainFilter.all;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(KeychainEntry entry) {
    final ok = switch (_filter) {
      KeychainFilter.all => true,
      KeychainFilter.passwords => entry.kind == AuthKind.password,
      KeychainFilter.keys => entry.kind == AuthKind.privateKey,
      KeychainFilter.certificates => entry.certificate != null,
    };
    if (!ok) return false;
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return true;
    return entry.name.toLowerCase().contains(q) ||
        entry.username.toLowerCase().contains(q) ||
        (entry.keyFingerprint?.toLowerCase().contains(q) ?? false) ||
        entry.usedBy.any((label) => label.toLowerCase().contains(q));
  }

  VoidCallback? _resolveKnownHostsCallback(BuildContext context) {
    if (widget.onOpenKnownHosts != null) return widget.onOpenKnownHosts;
    final scope = IosWorkspaceScope.maybeOf(context);
    if (scope == null) return null;
    for (final section in [...scope.moreMenu, ...scope.addMenu]) {
      for (final action in section) {
        if (action.id.contains('known_host')) {
          return action.enabled ? () => unawaited(Future.sync(action.run)) : null;
        }
      }
    }
    return null;
  }

  Widget _buildIosPhone(BuildContext context, List<KeychainEntry> rows) {
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final isSubpage = ModalRoute.of(context)?.canPop ?? false;
    final knownHostsCallback = _resolveKnownHostsCallback(context);
    final hasKnownHostsEntry =
        widget.onOpenKnownHosts != null ||
        (IosWorkspaceScope.maybeOf(context)?.moreMenu
                .expand((s) => s)
                .any((a) => a.id.contains('known_host')) ??
            false);

    final searchField = buildIosSearchTextField(
      context,
      key: const ValueKey('keychain_search'),
      controller: _search,
      placeholder: l10n.r7NavKeychainSearchHint,
      onChanged: (_) => setState(() {}),
      onSuffixTap: () => setState(() {}),
    );

    final addButton = IosBarButton(
      key: widget.addButtonKey ?? const ValueKey('keychain_add'),
      icon: IosIcons.add,
      semanticLabel: l10n.r7NavAdd,
      onPressed: widget.canWrite && !widget.busy ? widget.onAdd : null,
    );

    final trailing = widget.busy
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(),
              const SizedBox(width: 8),
              addButton,
            ],
          )
        : addButton;

    final slivers = <Widget>[];

    if (isSubpage) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.sectionMargin,
              0,
              IosMetrics.sectionMargin,
              12,
            ),
            child: searchField,
          ),
        ),
      );
    }

    if (widget.error != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: IosListSection(
            separatorIndent: IosListSection.indentForIcon(),
            children: [
              IosListRow(
                leading: IosIconTile(icon: IosIcons.warning, color: c.warning),
                title: Text(
                  widget.error!,
                  key: const ValueKey('keychain_error'),
                ),
              ),
              if (widget.onRetry != null)
                IosListActionRow(
                  icon: Icons.refresh_rounded,
                  label: l10n.retryRefresh,
                  onTap: widget.onRetry,
                ),
            ],
          ),
        ),
      );
    }

    // 分段过滤（全部 / 密码 / 密钥 / 证书）
    slivers.add(
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            IosMetrics.sectionMargin,
            0,
            IosMetrics.sectionMargin,
            18,
          ),
          child: SizedBox(
            width: double.infinity,
            child: LayoutBuilder(
              builder: (context, constraints) => CupertinoSlidingSegmentedControl<KeychainFilter>(
              groupValue: _filter,
              backgroundColor: c.fill,
              thumbColor: c.isDark ? const Color(0xFF636366) : Colors.white,
              onValueChanged: (next) {
                if (next == null) return;
                HapticFeedback.selectionClick().catchError((Object _) {});
                setState(() => _filter = next);
              },
              children: {
                for (final filter in KeychainFilter.values)
                  filter: Padding(
                    key: ValueKey('keychain_filter_${filter.name}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    child: IosSegmentLabel(
                      switch (filter) {
                        KeychainFilter.all => l10n.r7NavLogFilterAll,
                        KeychainFilter.passwords => l10n.r7NavFilterPasswords,
                        KeychainFilter.keys => l10n.r7NavFilterKeys,
                        KeychainFilter.certificates =>
                          l10n.r7NavFilterCertificates,
                      },
                      width: IosSegmentLabel.widthIn(
                        constraints.maxWidth,
                        KeychainFilter.values.length,
                        6,
                      ),
                      style: IosType.footnote.copyWith(
                        color: c.label,
                        fontWeight: _filter == filter
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
              },
            ),
            ),
          ),
        ),
      ),
    );

    // 首组：「已知主机」信任管理入口
    if (hasKnownHostsEntry) {
      slivers.add(
        SliverToBoxAdapter(
          child: IosListSection(
            separatorIndent: IosListSection.indentForIcon(),
            children: [
              IosListRow(
                key: const ValueKey('keychain_known_hosts_row'),
                leading: IosIconTile(icon: IosIcons.verified, color: c.online),
                title: Text(l10n.knownHost),
                subtitle: Text(l10n.manageSshHostKeyTrust),
                accessory: IosRowAccessory.chevron,
                enabled: !widget.busy && knownHostsCallback != null,
                onTap: !widget.busy ? knownHostsCallback : null,
              ),
            ],
          ),
        ),
      );
    }

    // 次组：「凭据」列表或空状态
    if (rows.isEmpty) {
      slivers.add(
        SliverIosEmptyState(
          child: IosEmptyState(
            key: const ValueKey('keychain_empty'),
            icon: IosIcons.keychain,
            title: widget.entries.isEmpty
                ? (widget.emptyText ?? l10n.r7NavKeychainEmpty)
                : l10n.r7NavLogNoMatches,
            message: widget.scopeLabel,
            actionLabel: widget.entries.isEmpty && widget.canWrite
                ? l10n.r7NavAdd
                : null,
            onAction: widget.canWrite && !widget.busy ? widget.onAdd : null,
          ),
        ),
      );
    } else {
      final enabled = widget.canWrite && !widget.busy;
      slivers.add(
        SliverToBoxAdapter(
          child: IosListSection(
            key: const ValueKey('keychain_list'),
            header: l10n.credentials,
            footer: widget.scopeLabel,
            separatorIndent: IosListSection.indentForIcon(),
            children: [
              for (final entry in rows)
                _IosKeychainRow(
                  rowKeyPrefix: widget.rowKeyPrefix,
                  entry: entry,
                  enabled: enabled,
                  onEdit: () => widget.onEdit(entry),
                  onView:
                      !widget.busy && !widget.canWrite && widget.onView != null
                      ? () => widget.onView!(entry)
                      : null,
                  onHistory: !widget.busy && widget.onHistory != null
                      ? () => widget.onHistory!(entry)
                      : null,
                  onDelete: widget.canDelete?.call(entry) == false
                      ? null
                      : () => widget.onDelete(entry),
                ),
            ],
          ),
        ),
      );
    }

    return KeyedSubtree(
      key: const ValueKey('keychain_page'),
      child: IosLargeTitlePage(
        title: l10n.r7NavKeychain,
        largeTitle: !isSubpage,
        showBackButton: isSubpage,
        backLabel: widget.backLabel,
        trailing: trailing,
        searchField: isSubpage ? null : searchField,
        onRefresh:
            widget.onRefresh ?? IosWorkspaceScope.maybeOf(context)?.refresh,
        slivers: slivers,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rows = widget.entries.where(_matches).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (isIosPhone(context)) {
      return _buildIosPhone(context, rows);
    }
    return Column(
      key: const ValueKey('keychain_page'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: LayoutBuilder(
            builder: (context, box) {
              // A narrow phone has no room for the title beside a worded
              // button.
              final compact =
                  box.maxWidth <
                  MediaQuery.textScalerOf(context).scale(10) * 30;
              final onAdd = widget.canWrite && !widget.busy
                  ? widget.onAdd
                  : null;
              final addKey =
                  widget.addButtonKey ?? const ValueKey('keychain_add');
              return Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.r7NavKeychain,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    if (widget.scopeLabel != null)
                      Text(
                        widget.scopeLabel!,
                        style: TextStyle(
                          fontSize: 12,
                          color: context.palette.muted,
                        ),
                      ),
                  ],
                ),
              ),
              if (compact)
                IconButton.filled(
                  key: addKey,
                  tooltip: l10n.r7NavAdd,
                  onPressed: onAdd,
                  icon: const Icon(Icons.add, size: 18),
                )
              else
                FilledButton.icon(
                  key: addKey,
                  onPressed: onAdd,
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(l10n.r7NavAdd),
                ),
            ],
              );
            },
          ),
        ),
        if (widget.busy) const LinearProgressIndicator(),
        if (widget.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.error!,
                    key: const ValueKey('keychain_error'),
                    style: TextStyle(color: context.palette.orange),
                  ),
                ),
                if (widget.onRetry != null)
                  IconButton(
                    tooltip: l10n.retryRefresh,
                    onPressed: widget.onRetry,
                    icon: const Icon(Icons.refresh),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          child: TextField(
            textAlignVertical: TextAlignVertical.center,
            key: const ValueKey('keychain_search'),
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: l10n.r7NavKeychainSearchHint,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final filter in KeychainFilter.values)
                  ChoiceChip(
                    key: ValueKey('keychain_filter_${filter.name}'),
                    label: Text(switch (filter) {
                      KeychainFilter.all => l10n.r7NavLogFilterAll,
                      KeychainFilter.passwords => l10n.r7NavFilterPasswords,
                      KeychainFilter.keys => l10n.r7NavFilterKeys,
                      KeychainFilter.certificates =>
                        l10n.r7NavFilterCertificates,
                    }),
                    selected: _filter == filter,
                    onSelected: (_) => setState(() => _filter = filter),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.entries.isEmpty
                          ? widget.emptyText ?? l10n.r7NavKeychainEmpty
                          : l10n.r7NavLogNoMatches,
                      key: const ValueKey('keychain_empty'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.muted),
                    ),
                  ),
                )
              : ListView.builder(
                  key: const ValueKey('keychain_list'),
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
                  itemCount: rows.length,
                  itemBuilder: (context, index) => _KeychainRow(
                    rowKeyPrefix: widget.rowKeyPrefix,
                    entry: rows[index],
                    enabled: widget.canWrite && !widget.busy,
                    onEdit: () => widget.onEdit(rows[index]),
                    onDelete: () => widget.onDelete(rows[index]),
                  ),
                ),
        ),
        ?widget.footer,
      ],
    );
  }
}

class _KeychainRow extends StatelessWidget {
  const _KeychainRow({
    required this.entry,
    required this.enabled,
    required this.onEdit,
    required this.onDelete,
    required this.rowKeyPrefix,
  });

  final KeychainEntry entry;
  final bool enabled;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final String rowKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cert = tryParseCertificate(entry.certificate);
    final kindLabel = entry.kind == AuthKind.password
        ? l10n.r7NavKindPassword
        : cert != null
        ? l10n.r7NavKindKeyWithCertificate
        : l10n.r7NavKindPrivateKey;
    final referenced = entry.usedBy.isNotEmpty;
    final certOk = cert != null && cert.isValidAt(DateTime.now());
    final muted = TextStyle(fontSize: 12, color: context.palette.muted);
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        key: ValueKey('$rowKeyPrefix${entry.id}'),
        contentPadding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        horizontalTitleGap: 10,
        minLeadingWidth: 20,
        onTap: enabled ? onEdit : null,
        leading: Icon(
          entry.kind == AuthKind.password
              ? Icons.password_rounded
              : cert != null
              ? Icons.workspace_premium_outlined
              : Icons.key_rounded,
          size: 20,
          color: context.palette.accentText,
        ),
        title: Text(
          entry.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${entry.username} · $kindLabel', style: muted),
            if (entry.keyFingerprint != null)
              Text(
                entry.keyFingerprint!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: muted.copyWith(fontFamily: 'monospace', fontSize: 11),
              ),
            if (cert != null)
              Text(
                [
                  if (cert.keyId.isNotEmpty) 'ID ${cert.keyId}',
                  cert.principals.isEmpty
                      ? l10n.r7NavCertAnyPrincipal
                      : l10n.r7NavCertPrincipals(cert.principals.join(', ')),
                  certificateValidityLabel(l10n, cert),
                  l10n.r7NavCertCa(cert.caFingerprint),
                ].join(' · '),
                key: ValueKey('keychain_cert_${entry.id}'),
                style: muted.copyWith(
                  fontSize: 11.5,
                  color: certOk ? context.palette.muted : context.palette.orange,
                ),
              ),
            Text(
              referenced
                  ? l10n.r7NavUsedBy(
                      entry.usedBy.length,
                      entry.usedBy.take(3).join(', '),
                    )
                  : l10n.r7NavNotUsed,
              key: ValueKey('keychain_usage_${entry.id}'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: muted.copyWith(fontSize: 11.5),
            ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          key: ValueKey('keychain_actions_${entry.id}'),
          enabled: enabled,
          tooltip: l10n.credentialActions,
          icon: Icon(appMoreIcon(context)),
          onSelected: (value) => value == 'edit' ? onEdit() : onDelete(),
          itemBuilder: (_) => [
            appMenuItem(context,value: 'edit', child: Text(l10n.editCredential)),
            // Deleting a referenced item is refused by the repository with a
            // notice naming the references (never a silent relink).
            appMenuItem(context,
              value: 'delete',
              child: Text(
                l10n.deleteCredential,
                style: referenced
                    ? TextStyle(color: context.palette.muted)
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IosKeychainRow extends StatelessWidget {
  const _IosKeychainRow({
    required this.entry,
    required this.enabled,
    required this.onEdit,
    required this.onDelete,
    this.onView,
    this.onHistory,
    required this.rowKeyPrefix,
  });

  final KeychainEntry entry;
  final bool enabled;
  final VoidCallback onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onView;
  final VoidCallback? onHistory;
  final String rowKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final cert = tryParseCertificate(entry.certificate);
    final kindLabel = entry.kind == AuthKind.password
        ? l10n.r7NavKindPassword
        : cert != null
        ? l10n.r7NavKindKeyWithCertificate
        : l10n.r7NavKindPrivateKey;
    final referenced = entry.usedBy.isNotEmpty;
    final certInvalid = cert != null && !cert.isValidAt(DateTime.now());
    final usageText = referenced
        ? l10n.r7NavUsedBy(entry.usedBy.length, entry.usedBy.take(2).join(', '))
        : l10n.r7NavNotUsed;

    final subtitleParts = <String>[
      if (entry.username.isNotEmpty) entry.username,
      kindLabel,
      usageText,
    ];

    final iconData = entry.kind == AuthKind.password
        ? Icons.password_rounded
        : cert != null
        ? Icons.workspace_premium_rounded
        : IosIcons.keychain;

    Widget buildRow({required bool inPreview}) => IosListRow(
      key: inPreview ? null : ValueKey('$rowKeyPrefix${entry.id}'),
      minHeight: IosMetrics.hostRowHeight,
      leading: IosIconTile(
        icon: iconData,
        color: c.yellow,
        glyphColor: const Color(0xFF1C1C1E),
      ),
      title: Text(entry.name),
      titleTrailing: certInvalid
          ? IosStatusDot(color: c.warning, size: 8)
          : null,
      subtitle: Text(
        subtitleParts.join(' · '),
        key: inPreview ? null : ValueKey('keychain_usage_${entry.id}'),
      ),
      accessory: IosRowAccessory.chevron,
      enabled: enabled || onView != null,
      onTap: inPreview
          ? null
          : enabled
          ? onEdit
          : onView,
    );

    final contextActions = <Widget>[
      if (onHistory != null)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            key: ValueKey('credential_history_${entry.id}'),
            trailingIcon: Icons.history_rounded,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              onHistory!();
            },
            child: Text(l10n.recordHistoryTitle),
          ),
        ),
      if (enabled) ...[
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            trailingIcon: IosIcons.edit,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              onEdit();
            },
            child: Text(l10n.editCredential),
          ),
        ),
        if (onDelete != null)
          Builder(
            builder: (menuCtx) => CupertinoContextMenuAction(
              isDestructiveAction: true,
              trailingIcon: IosIcons.delete,
              onPressed: () {
                Navigator.of(menuCtx).pop();
                onDelete!();
              },
              child: Text(l10n.deleteCredential),
            ),
          ),
      ],
    ];

    final Widget withContextMenu = contextActions.isEmpty
        ? buildRow(inPreview: false)
        : CupertinoContextMenu.builder(
            actions: contextActions,
            builder: (ctx, animation) {
              if (animation.value < CupertinoContextMenu.animationOpensAt) {
                return buildRow(inPreview: false);
              }
              final maxW = (MediaQuery.sizeOf(ctx).width - 40).clamp(
                240.0,
                360.0,
              );
              // A Center that fills the height would leave the menu none.
              return Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxW),
                  child: ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(IosMetrics.groupRadius),
                    child: Material(
                      color: c.cell,
                      child: SingleChildScrollView(
                        physics: const NeverScrollableScrollPhysics(),
                        child: buildRow(inPreview: true),
                      ),
                    ),
                  ),
                ),
              );
            },
          );

    return IosSwipeActionCell(
      enabled: enabled,
      trailing: [
        if (onDelete != null)
          IosSwipeAction(
            key: ValueKey('ios_keychain_swipe_delete_${entry.id}'),
            label: l10n.delete,
            icon: IosIcons.delete,
            color: c.destructive,
            destructive: true,
            onTap: onDelete!,
          ),
        IosSwipeAction(
          key: ValueKey('ios_keychain_swipe_edit_${entry.id}'),
          label: l10n.edit,
          icon: IosIcons.edit,
          color: c.gray,
          onTap: onEdit,
        ),
      ],
      child: withContextMenu,
    );
  }
}
