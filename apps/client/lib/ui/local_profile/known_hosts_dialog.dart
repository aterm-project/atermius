import 'package:flutter/material.dart';

import '../../domain/known_host.dart';
import '../../l10n/l10n.dart';
import '../../storage/local_host_repository.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../ios_native/ios_host_key_review.dart';
import '../ios_native/ios_mode.dart';

/// Used both inside the connecting tab and in the cross-window dialog.
Widget buildLocalHostKeyReview(
  BuildContext context,
  LocalKnownHostApprovalRequest request,
  ValueChanged<bool> answer,
) {
  final l10n = context.l10n;
  final title = request.changed
      ? l10n.sshHostKeyChanged
      : request.previouslyRevoked
      ? l10n.thisHostKeyWasRevokedBefore
      : l10n.firstConnectionUnknownSshHostKey;
  final approveLabel = request.changed
      ? l10n.trustNewFingerprint
      : l10n.verifyAndTrustThisKey;
  final message = [
    if (request.changed) ...[
      l10n.sshHostKeyChangedFor(
        endpointKey(host: request.host, port: request.port),
      ),
      for (final saved in request.savedKeys)
        '${l10n.savedSshHostKey(saved.algorithm)}\n${saved.fingerprint}',
      '${l10n.newSshHostKey(request.algorithm)}\n${request.fingerprint}',
      if (request.previouslyRevoked) l10n.thisKeyWasRevokedBeforeOnly,
    ] else
      l10n.targetHostPortAlgorithmAlgorithmFingerprint(
        request.host,
        request.port,
        request.algorithm,
        request.fingerprint,
        request.previouslyRevoked
            ? l10n.thisKeyWasRevokedBeforeOnly
            : l10n.verifyThisFingerprintOverATrusted,
      ),
    if (request.legacyAlgorithms.isNotEmpty)
      l10n.sshLegacyAlgorithmsNegotiated(request.legacyAlgorithms.join(', ')),
  ].join('\n\n');
  if (isIosPhone(context)) {
    return IosHostKeyReview(
      title: title,
      message: message,
      rejectLabel: l10n.reject,
      approveLabel: approveLabel,
      destructive: request.changed || request.previouslyRevoked,
      rejectKey: const ValueKey('local_ssh_host_key_reject'),
      approveKey: const ValueKey('local_ssh_host_key_approve'),
      onAnswer: answer,
    );
  }
  return AlertDialog(
    title: Text(title),
    scrollable: true,
    content: SelectableText(message),
    actions: [
      TextButton(
        key: const ValueKey('local_ssh_host_key_reject'),
        onPressed: () => answer(false),
        child: Text(l10n.reject),
      ),
      FilledButton(
        key: const ValueKey('local_ssh_host_key_approve'),
        onPressed: () => answer(true),
        child: Text(approveLabel),
      ),
    ],
  );
}

typedef LocalKnownHosts = ({
  List<KnownHostRecord> records,
  List<LocalKnownHostArchiveCandidate> candidates,
});

class LocalKnownHostsDialog extends StatefulWidget {
  const LocalKnownHostsDialog({
    super.key,
    required this.initial,
    required this.onApprove,
    required this.onRevoke,
  });

  final LocalKnownHosts initial;
  final Future<LocalKnownHosts> Function(String candidateId) onApprove;
  final Future<List<KnownHostRecord>> Function(String recordId) onRevoke;

  @override
  State<LocalKnownHostsDialog> createState() => _LocalKnownHostsDialogState();
}

class _LocalKnownHostsDialogState extends State<LocalKnownHostsDialog> {
  late List<KnownHostRecord> _records = widget.initial.records;
  late List<LocalKnownHostArchiveCandidate> _candidates =
      widget.initial.candidates;
  String? _error;

  Future<bool> _confirm({
    required String title,
    required Widget content,
    required String action,
    Key? actionKey,
  }) async =>
      await showAppDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: content,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              key: actionKey,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _review(KnownHostRecord record) async {
    final l10n = context.l10n;
    final approved = await _confirm(
      title: l10n.reviewSshHostKeysFromThe,
      content: SelectableText(
        l10n.onlyContinueAfterVerifyingTheFingerprint(
          record.host,
          record.port,
          record.algorithm,
          record.fingerprint,
        ),
      ),
      action: l10n.confirmTrustingThisKey,
      actionKey: ValueKey('local-known-host-confirm-${record.id}'),
    );
    if (!approved || !mounted) return;
    try {
      final updated = await widget.onApprove(record.id);
      if (!mounted) return;
      setState(() {
        _records = updated.records;
        _candidates = updated.candidates;
        _error = null;
      });
    } on Object {
      if (mounted) {
        setState(() => _error = l10n.trustReviewFailedTheExistingSsh);
      }
    }
  }

  Future<void> _revoke(KnownHostRecord record) async {
    final l10n = context.l10n;
    final approved = await _confirm(
      title: l10n.revokeSshHostKeyTrust,
      content: Text(l10n.afterRevokingThisKeyForHost(record.host, record.port)),
      action: l10n.revokeTrust,
    );
    if (!approved || !mounted) return;
    try {
      final records = await widget.onRevoke(record.id);
      if (!mounted) return;
      setState(() {
        _records = records;
        _error = null;
      });
    } on Object {
      if (mounted) setState(() => _error = l10n.revokingFailedTheTrustStateIs);
    }
  }

  Widget _candidateTile(KnownHostRecord record) => ListTile(
    key: ValueKey('local-known-host-import-${record.id}'),
    leading: const Icon(Icons.rate_review_outlined),
    title: Text(context.l10n.hostPortPendingReview(record.host, record.port)),
    subtitle: SelectableText(
      context.l10n.algorithmFingerprintOriginallyApprovedInArchive(
        record.algorithm,
        record.fingerprint,
        record.approvedAt.toLocal(),
      ),
    ),
    trailing: TextButton(
      key: ValueKey('local-known-host-review-${record.id}'),
      onPressed: () => _review(record),
      child: Text(context.l10n.reviewAndTrust),
    ),
  );

  Widget _recordTile(KnownHostRecord record) {
    final trusted = record.state == KnownHostState.trusted;
    return ListTile(
      title: Text(record.endpoint),
      subtitle: SelectableText(
        '${record.algorithm}\n${record.fingerprint}\n${trusted ? context.l10n.trusted : context.l10n.revoked}',
      ),
      trailing: trusted
          ? IconButton(
              tooltip: context.l10n.revokeTrustForThisKey,
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: () => _revoke(record),
            )
          : const Icon(Icons.block_outlined),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.localvaultHostKeyTrust),
    content: SizedBox(
      width: appDialogWidth(context, 560),
      height: 360,
      child: Column(
        children: [
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(error, style: TextStyle(color: context.palette.red)),
            ),
          Expanded(
            child: _records.isEmpty && _candidates.isEmpty
                ? Center(child: Text(context.l10n.thisLocalvaultHasNoSshHost))
                : ListView.separated(
                    itemCount: _candidates.length + _records.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, index) => index < _candidates.length
                        ? _candidateTile(_candidates[index].record)
                        : _recordTile(_records[index - _candidates.length]),
                  ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.done),
      ),
    ],
  );
}
