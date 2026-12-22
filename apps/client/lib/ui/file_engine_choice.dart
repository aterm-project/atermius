import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../ssh/scp_transfer_types.dart';
import 'app_motion.dart';
import 'ios_native/ios_mode.dart';

/// Asks which engine opens [host]'s files: SFTP (the default) or SCP. Null
/// when the user cancels.
///
/// Home "Files" uses it for every shell. The dialog covers the frame
/// [context] is in; an iPhone gets an action sheet instead.
Future<SshTransferProtocol?> chooseFileEngine(
  BuildContext context,
  HostRecord host,
) {
  final l10n = context.l10n;
  if (isIosPhone(context)) {
    return showCupertinoModalPopup<SshTransferProtocol>(
      context: context,
      builder: (sheetContext) => CupertinoActionSheet(
        title: Text(l10n.fileEngineChoiceTitle(host.name)),
        actions: [
          CupertinoActionSheetAction(
            key: const ValueKey('files-open-sftp'),
            isDefaultAction: true,
            onPressed: () =>
                Navigator.of(sheetContext).pop(SshTransferProtocol.sftp),
            child: const Text('SFTP'),
          ),
          CupertinoActionSheetAction(
            key: const ValueKey('files-open-scp'),
            onPressed: () =>
                Navigator.of(sheetContext).pop(SshTransferProtocol.scp),
            child: const Text('SCP'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          key: const ValueKey('files-open-cancel'),
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: Text(l10n.cancel),
        ),
      ),
    );
  }
  return showAppDialog<SshTransferProtocol>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.fileEngineChoiceTitle(host.name)),
      actions: [
        TextButton(
          key: const ValueKey('files-open-cancel'),
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(l10n.cancel),
        ),
        TextButton(
          key: const ValueKey('files-open-scp'),
          onPressed: () =>
              Navigator.pop(dialogContext, SshTransferProtocol.scp),
          child: const Text('SCP'),
        ),
        FilledButton(
          key: const ValueKey('files-open-sftp'),
          onPressed: () =>
              Navigator.pop(dialogContext, SshTransferProtocol.sftp),
          child: const Text('SFTP'),
        ),
      ],
    ),
  );
}
