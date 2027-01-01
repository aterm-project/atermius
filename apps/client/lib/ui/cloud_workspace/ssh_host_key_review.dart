import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../ssh/ssh_host_key.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../connect_progress_view.dart';
import '../ios_native/ios_host_key_review.dart';
import '../ios_native/ios_mode.dart';

Future<bool> confirmSshHostKey(
  BuildContext context,
  KnownHostApprovalRequest request,
) async {
  // Window-level like every dialog: the current pane or Home if one is on
  // screen, else the whole window.
  final result = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => sshHostKeyReview(
      context,
      request,
      (approved) => Navigator.pop(dialogContext, approved),
    ),
  );
  return result == true;
}

/// The SSH host key review, shown in the pane of the tab that asks
/// ([ConnectProgressView.questionBuilder]) or, for a tab in another window,
/// as a dialog ([confirmSshHostKey]).
Widget sshHostKeyReview(
  BuildContext context,
  KnownHostApprovalRequest request,
  ValueChanged<bool> answer,
) {
  final l10n = context.l10n;
  final palette = context.palette;
  final changed = request.changed;
  final caption = TextStyle(fontSize: 12, color: palette.muted);
  final title = changed ? l10n.sshHostKeyChanged : l10n.verifySshHostKey;
  final message = changed
      ? l10n.sshHostKeyChangedFor(request.endpoint)
      : l10n.thisSshKeyIsNotTrusted(request.endpoint);
  final approveLabel = changed
      ? l10n.trustNewFingerprint
      : l10n.trustAfterVerification;
  final details = <Widget>[
    for (final saved in request.savedKeys) ...[
      Text(l10n.savedSshHostKey(saved.algorithm), style: caption),
      SelectableText(
        saved.fingerprint,
        style: TextStyle(fontFamily: 'monospace', color: palette.muted),
      ),
      const SizedBox(height: 10),
    ],
    if (changed) Text(l10n.newSshHostKey(request.algorithm), style: caption),
    Semantics(
      key: const ValueKey('ssh-host-key-fingerprint'),
      container: true,
      label: l10n.sshHostKeyFingerprintFingerprint(request.fingerprint),
      child: SelectableText(
        request.fingerprint,
        style: TextStyle(
          fontFamily: 'monospace',
          color: changed ? palette.orange : palette.lime,
        ),
      ),
    ),
    if (request.legacyAlgorithms.isNotEmpty) ...[
      const SizedBox(height: 12),
      Text(
        l10n.sshLegacyAlgorithmsNegotiated(request.legacyAlgorithms.join(', ')),
      ),
    ],
    if (request.previouslyRevoked) ...[
      const SizedBox(height: 12),
      Text(
        l10n.thisExactFingerprintWasRevokedBefore,
        style: TextStyle(fontSize: 12, color: palette.red),
      ),
    ],
  ];
  if (isIosPhone(context)) {
    return IosHostKeyReview(
      title: title,
      message: [
        message,
        if (!changed) l10n.algorithmAlgorithm(request.algorithm),
      ].join('\n'),
      details: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: details),
      ),
      rejectKey: const ValueKey('ssh-host-key-reject'),
      approveKey: const ValueKey('ssh-host-key-trust'),
      rejectLabel: l10n.reject2,
      approveLabel: approveLabel,
      destructive: changed || request.previouslyRevoked,
      onAnswer: answer,
    );
  }
  return AlertDialog(
    scrollable: true,
    // On a narrow phone the icon would push the end of the fingerprint
    // below the fold, under buttons that stay on screen.
    icon: MediaQuery.sizeOf(context).width < 360
        ? null
        : Icon(Icons.gpp_maybe_outlined, color: palette.orange),
    title: Text(title),
    content: SizedBox(
      width: appDialogWidth(context, 440),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message),
          if (!changed) ...[
            const SizedBox(height: 8),
            Text(l10n.algorithmAlgorithm(request.algorithm), style: caption),
          ],
          const SizedBox(height: 14),
          ...details,
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const ValueKey('ssh-host-key-reject'),
        onPressed: () => answer(false),
        child: Text(l10n.reject2),
      ),
      FilledButton(
        key: const ValueKey('ssh-host-key-trust'),
        onPressed: () => answer(true),
        child: Text(approveLabel),
      ),
    ],
  );
}
