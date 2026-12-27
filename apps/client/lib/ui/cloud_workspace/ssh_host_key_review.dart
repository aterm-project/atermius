import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../connect_progress_view.dart';
import '../ios_native/ios_host_key_review.dart';
import '../ios_native/ios_mode.dart';

Future<bool> confirmSshHostKey(
  BuildContext context, {
  required String endpoint,
  required String fingerprint,
  String? algorithm,
  List<String> legacyAlgorithms = const [],
  bool previouslyRevoked = false,
  bool offlineTransportUnavailable = false,
}) async {
  // Window-level like every dialog: the current pane or Home if one is on
  // screen, else the whole window.
  final result = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => sshHostKeyReview(
      context,
      endpoint: endpoint,
      fingerprint: fingerprint,
      algorithm: algorithm,
      legacyAlgorithms: legacyAlgorithms,
      previouslyRevoked: previouslyRevoked,
      offlineTransportUnavailable: offlineTransportUnavailable,
      answer: (approved) => Navigator.pop(dialogContext, approved),
    ),
  );
  return result == true;
}

/// The SSH host key review, shown in the pane of the tab that asks
/// ([ConnectProgressView.questionBuilder]) or, for a tab in another window,
/// as a dialog ([confirmSshHostKey]).
Widget sshHostKeyReview(
  BuildContext context, {
  required String endpoint,
  required String fingerprint,
  required ValueChanged<bool> answer,
  String? algorithm,
  List<String> legacyAlgorithms = const [],
  bool previouslyRevoked = false,
  bool offlineTransportUnavailable = false,
}) {
  final details = <Widget>[
    Semantics(
      key: const ValueKey('ssh-host-key-fingerprint'),
      container: true,
      label: context.l10n.sshHostKeyFingerprintFingerprint(fingerprint),
      child: SelectableText(
        fingerprint,
        style: TextStyle(fontFamily: 'monospace', color: context.palette.lime),
      ),
    ),
    if (legacyAlgorithms.isNotEmpty) ...[
      const SizedBox(height: 12),
      Text(
        context.l10n.sshLegacyAlgorithmsNegotiated(legacyAlgorithms.join(', ')),
      ),
    ],
    if (previouslyRevoked) ...[
      const SizedBox(height: 12),
      Text(
        context.l10n.thisExactFingerprintWasRevokedBefore,
        style: TextStyle(fontSize: 12, color: context.palette.red),
      ),
    ],
  ];
  if (isIosPhone(context)) {
    return IosHostKeyReview(
      title: context.l10n.verifySshHostKey,
      message: [
        context.l10n.thisSshKeyIsNotTrusted(endpoint),
        if (algorithm != null) context.l10n.algorithmAlgorithm(algorithm),
      ].join('\n'),
      details: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: details),
      ),
      rejectKey: const ValueKey('ssh-host-key-reject'),
      approveKey: const ValueKey('ssh-host-key-trust'),
      rejectLabel: context.l10n.reject2,
      approveLabel: context.l10n.trustAfterVerification,
      destructive: previouslyRevoked,
      onAnswer: answer,
    );
  }
  return AlertDialog(
    scrollable: true,
    // On a narrow phone the icon would push the end of the fingerprint
    // below the fold, under buttons that stay on screen.
    icon: MediaQuery.sizeOf(context).width < 360
        ? null
        : Icon(Icons.gpp_maybe_outlined, color: context.palette.orange),
    title: Text(context.l10n.verifySshHostKey),
    content: SizedBox(
      width: appDialogWidth(context, 440),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.l10n.thisSshKeyIsNotTrusted(endpoint)),
          if (algorithm != null) ...[
            const SizedBox(height: 8),
            Text(
              context.l10n.algorithmAlgorithm(algorithm),
              style: TextStyle(fontSize: 12, color: context.palette.muted),
            ),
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
        child: Text(context.l10n.reject2),
      ),
      FilledButton(
        key: const ValueKey('ssh-host-key-trust'),
        onPressed: () => answer(true),
        child: Text(context.l10n.trustAfterVerification),
      ),
    ],
  );
}
