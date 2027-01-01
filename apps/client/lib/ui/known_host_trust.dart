import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../domain/known_host.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'workspace_widgets.dart';

class KnownHostTrustPanel extends StatelessWidget {
  const KnownHostTrustPanel({super.key, required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final records = app.knownHosts;
    final trustedByEndpoint = <String, KnownHostRecord>{};
    final conflictEndpoints = <String>{};
    for (final record in records) {
      if (record.state != KnownHostState.trusted ||
          app.pendingKnownHostRecordIds.contains(record.id)) {
        continue;
      }
      final other = trustedByEndpoint.putIfAbsent(
        record.endpoint,
        () => record,
      );
      // Two devices may have approved the same key: that is no conflict.
      if (!other.matchesKey(
        algorithm: record.algorithm,
        fingerprint: record.fingerprint,
      )) {
        conflictEndpoints.add(record.endpoint);
      }
    }
    final canRevoke =
        app.activeVault?.canWrite == true &&
        !app.vaultMembershipBusy &&
        !app.vaultLifecycleBusy;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.sshHostKeyTrust,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            if (conflictEndpoints.isNotEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: context.palette.tinted(
                    context.palette.orange,
                    base: workspaceBlockFill(context),
                  ),
                  borderRadius: BorderRadius.circular(
                    AppDensity.of(context).radiusMd,
                  ),
                ),
                child: Text(
                  context.l10n.conflictingSshKeysAreSavedFor(
                    conflictEndpoints.join(', '),
                  ),
                  style: const TextStyle(fontSize: 12, height: 1.45),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (records.isEmpty)
              Text(
                context.l10n.noHostKeysHaveBeenApproved,
                style: TextStyle(color: context.palette.muted, fontSize: 12),
              )
            else
              ...records.map((record) {
                final revoked = record.state == KnownHostState.revoked;
                final pending = app.pendingKnownHostRecordIds.contains(
                  record.id,
                );
                final conflicted =
                    !revoked &&
                    !pending &&
                    conflictEndpoints.contains(record.endpoint);
                final trustStatus = revoked
                    ? context.l10n.knownHostRevoked
                    : pending
                    ? context.l10n.queuedNotTrusted
                    : conflicted
                    ? context.l10n.conflictAsksWhenConnecting
                    : context.l10n.knownHostTrusted;
                final revokedAt = record.revokedAt?.toLocal();
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
                  decoration: BoxDecoration(
                    color: context.palette.fill,
                    borderRadius: BorderRadius.circular(
                      AppDensity.of(context).radiusMd,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 11),
                        child: Icon(
                          revoked
                              ? Icons.key_off_outlined
                              : pending
                              ? Icons.sync_outlined
                              : Icons.verified_user_outlined,
                          color: revoked
                              ? context.palette.muted
                              : pending
                              ? context.palette.orange
                              : context.palette.teal,
                          size: 18,
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                record.endpoint,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Semantics(
                                key: ValueKey<String>(
                                  'known-host-status-${record.id}-$trustStatus',
                                ),
                                container: true,
                                excludeSemantics: true,
                                label: '${record.algorithm} · $trustStatus',
                                child: Text(
                                  '${record.algorithm} · $trustStatus',
                                  style: TextStyle(
                                    color: conflicted
                                        ? context.palette.orange
                                        : context.palette.muted,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              SelectableText(
                                record.fingerprint,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                ),
                              ),
                              if (revoked && revokedAt != null)
                                Text(
                                  context.l10n.revokedFormat(
                                    DateFormat.yMMMd(currentL10n.localeName)
                                        .add_Hm()
                                        .format(revokedAt),
                                  ),
                                  style: TextStyle(
                                    color: context.palette.muted,
                                    fontSize: 10,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: context.l10n.revokeSshHostKeyTrustFor(
                          record.endpoint,
                          record.fingerprint,
                        ),
                        onPressed: canRevoke && !revoked && !pending
                            ? () => unawaited(
                                _revokeKnownHostTrust(context, app, record),
                              )
                            : null,
                        icon: const Icon(Icons.remove_circle_outline_rounded),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

Future<void> _revokeKnownHostTrust(
  BuildContext context,
  AppController app,
  KnownHostRecord record,
) async {
  var revocationStarted = false;
  await showAppDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: Icon(Icons.key_off_outlined, color: context.palette.orange),
      title: Text(context.l10n.revokeSshHostKeyTrust2),
      content: Text(
        context.l10n.connectionsToEndpointUsingAlgorithmWill(
          record.endpoint,
          record.algorithm,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: context.palette.red),
          onPressed: () {
            if (revocationStarted) return;
            revocationStarted = true;
            Navigator.pop(dialogContext);
            unawaited(_applyKnownHostRevocation(context, app, record));
          },
          child: Text(context.l10n.revokeTrust2),
        ),
      ],
    ),
  );
}

Future<void> _applyKnownHostRevocation(
  BuildContext context,
  AppController app,
  KnownHostRecord record,
) async {
  try {
    await app.revokeKnownHost(record.id);
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}
