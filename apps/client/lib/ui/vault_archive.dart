import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../archive/portable_vault_archive.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'password_field.dart';

class VaultArchivePanel extends StatefulWidget {
  const VaultArchivePanel({
    super.key,
    required this.app,
    this.onExportStarting,
    this.onExported,
  });
  final AppController app;
  final Future<void> Function()? onExportStarting;
  final VoidCallback? onExported;

  @override
  State<VaultArchivePanel> createState() => _VaultArchivePanelState();
}

class _ArchivePasswordDialog extends StatefulWidget {
  const _ArchivePasswordDialog({required this.confirmation});

  final bool confirmation;

  @override
  State<_ArchivePasswordDialog> createState() => _ArchivePasswordDialogState();
}

class _ArchivePasswordDialogState extends State<_ArchivePasswordDialog> {
  final _password = TextEditingController();
  final _repeated = TextEditingController();

  /// Set by the first attempt to continue: from then on the fields say what
  /// is still wrong.
  bool _submitted = false;

  @override
  void dispose() {
    _password.dispose();
    _repeated.dispose();
    super.dispose();
  }

  bool get _tooShort => _password.text.length < 12;
  bool get _mismatch => widget.confirmation && _password.text != _repeated.text;

  void _submit() {
    if (_tooShort || _mismatch) {
      setState(() => _submitted = true);
      return;
    }
    Navigator.pop(context, _password.text);
  }

  void _changed(String _) {
    if (_submitted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final confirmation = widget.confirmation;
    return AlertDialog(
      scrollable: true,
      title: Text(
        confirmation
            ? context.l10n.encryptVaultArchive
            : context.l10n.unlockArchive,
      ),
      content: SizedBox(
        width: appDialogWidth(context, 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PasswordField(
              fieldKey: const ValueKey('vault_archive_password'),
              controller: _password,
              autofocus: true,
              onChanged: _changed,
              onSubmitted: confirmation ? null : (_) => _submit(),
              decoration: InputDecoration(
                labelText: confirmation
                    ? context.l10n.newArchivePassword
                    : context.l10n.archivePassword,
                helperText: confirmation
                    ? context.l10n.atLeast12CharactersIndependentFrom
                    : null,
                helperMaxLines: 3,
                errorText: _submitted && _tooShort
                    ? context.l10n.atLeast12CharactersIndependentFrom
                    : null,
                errorMaxLines: 3,
              ),
            ),
            if (confirmation) ...[
              const SizedBox(height: 12),
              PasswordField(
                fieldKey: const ValueKey('vault_archive_password_confirm'),
                controller: _repeated,
                onChanged: _changed,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: context.l10n.confirmArchivePassword,
                  errorText: _submitted && !_tooShort && _mismatch
                      ? context.l10n.archivePasswordsDontMatch
                      : null,
                  errorMaxLines: 3,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () {
            final value = _password.text;
            if (value.length < 12 ||
                (confirmation && value != _repeated.text)) {
              return;
            }
            Navigator.pop(context, value);
          },
          child: Text(
            confirmation
                ? context.l10n.continueLabel
                : context.l10n.verifyArchive,
          ),
        ),
      ],
    );
  }
}

class _VaultArchivePanelState extends State<VaultArchivePanel> {
  AppController get app => widget.app;
  bool _busy = false;

  Future<String?> _passwordDialog({required bool confirmation}) =>
      showAppDialog<String>(
        context: context,
        builder: (_) => _ArchivePasswordDialog(confirmation: confirmation),
      );

  Future<void> _export() async {
    final password = await _passwordDialog(confirmation: true);
    if (password == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.onExportStarting?.call();
      final saved = await app.exportPortableVaultArchive(password);
      if (mounted) {
        _showArchiveNotice(
          context,
          saved
              ? context.l10n.encryptedVaultArchiveSaved
              : context.l10n.archiveSaveWasCanceled,
        );
        if (saved) widget.onExported?.call();
      }
    } catch (error) {
      if (mounted) {
        _showArchiveNotice(context, app.friendlyError(error), error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['atvlt'],
      allowMultiple: false,
      withData: true,
    );
    final file = picked?.files.single;
    if (file == null || file.bytes == null || !mounted) return;
    final password = await _passwordDialog(confirmation: false);
    if (password == null || !mounted) return;
    final bytes = Uint8List.fromList(file.bytes!);
    late final StagedVaultArchive staged;
    setState(() => _busy = true);
    try {
      staged = await app.stagePortableVaultArchive(
        container: bytes,
        exportPassword: password,
      );
    } catch (error) {
      if (mounted) {
        _showArchiveNotice(context, app.friendlyError(error), error: true);
      }
      return;
    } finally {
      bytes.fillRange(0, bytes.length, 0);
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) {
      staged.dispose();
      return;
    }
    final apply = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.importVerifiedVaultArchive),
        content: SizedBox(
          width: appDialogWidth(context, 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.l10n.vaultVaultid2(staged.vaultId)),
              Text(context.l10n.serverSpaceServerspaceid(staged.serverSpaceId)),
              const SizedBox(height: 10),
              Text(
                context.l10n.verifiedRevisionsRecordcount(staged.recordCount),
              ),
              Text(
                context.l10n.serverLocalConflictBranchesConflictcount(
                  staged.conflictCount,
                ),
              ),
              Text(
                context.l10n.uncommittedOperationsCount(
                  staged.operations.length,
                ),
              ),
              Text(
                context.l10n.encryptedObjectBlocksCount(staged.objects.length),
              ),
              Text(
                context.l10n.epochKeyVersionsCount(
                  staged.epochKeysByVersion.length,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                context.l10n.theArchiveHasPassedSignatureMembership,
                style: const TextStyle(height: 1.45),
              ),
              const SizedBox(height: 8),
              Text(
                context.l10n.recordsAndConflictsRemainEncryptedExisting,
                style: const TextStyle(
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.importToThisVault),
          ),
        ],
      ),
    );
    if (apply != true || !mounted) {
      staged.dispose();
      return;
    }
    setState(() => _busy = true);
    try {
      await app.applyPortableVaultArchive(staged);
      if (mounted) {
        _showArchiveNotice(
          context,
          context.l10n.vaultArchiveImportedAndLocalState,
        );
      }
    } catch (error) {
      if (mounted) {
        _showArchiveNotice(context, app.friendlyError(error), error: true);
      }
    } finally {
      staged.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showArchiveNotice(
    BuildContext context,
    String message, {
    bool error = false,
  }) {
    AppNotices.of(
      context,
    ).show(message, tone: error ? AppNoticeTone.warning : AppNoticeTone.plain);
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.portableEncryptedVaultArchive,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (_busy || app.archiveBusy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            if (app.archiveProgress != null) ...[
              const SizedBox(height: 6),
              Text(app.archiveProgress!, style: const TextStyle(fontSize: 12)),
            ],
          ],
          if (!_busy &&
              !app.archiveBusy &&
              app.archiveFailurePhase != null) ...[
            const SizedBox(height: 10),
            Text(
              context.l10n.lastArchiveVerificationFailedAtArchivefailurephase(
                '${app.archiveFailurePhase}',
              ),
              style: TextStyle(color: context.palette.orange, fontSize: 12),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy || app.archiveBusy ? null : _export,
                icon: const Icon(Icons.download_outlined),
                label: Text(context.l10n.exportArchive),
              ),
              OutlinedButton.icon(
                onPressed: _busy || app.archiveBusy ? null : _import,
                icon: const Icon(Icons.upload_file_outlined),
                label: Text(context.l10n.importArchive),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
