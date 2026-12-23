/// Tells every member, once, that a manager took over a Vault from its owner.
/// The clients can verify who signed it, not that the owner's account was
/// disabled, so a person should see that it happened. A device is only told
/// about takeovers made since it was added to the account.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../crypto/membership_rules.dart';
import '../l10n/l10n.dart';
import 'app_motion.dart';
import 'app_theme.dart';

/// Watches one window's controller.
class VaultSuccessionNotices {
  VaultSuccessionNotices(this.app, {required this.context});

  final AppController app;

  /// The window's context, or null once it is gone.
  final BuildContext? Function() context;

  final Set<String> _handled = {};
  bool _busy = false;
  bool _disposed = false;

  void start() {
    app.addListener(_check);
    _check();
  }

  void dispose() {
    _disposed = true;
    app.removeListener(_check);
  }

  void _check() {
    if (_busy || !_ready) return;
    for (final vault in app.vaults) {
      // Nothing to say about a Vault that is being deleted.
      if (vault.status != 'active') continue;
      final latest = app.vaultSuccessions(vault.id).lastOrNull;
      if (latest == null ||
          !_handled.add('${vault.id}:${latest.membershipVersion}')) {
        continue;
      }
      _busy = true;
      unawaited(
        _tell(vault.id, latest).whenComplete(() {
          _busy = false;
          if (!_disposed) _check();
        }),
      );
      return;
    }
  }

  bool get _ready =>
      !_disposed &&
      app.vaultManagersAvailable &&
      app.authenticated &&
      !app.workspaceLocked &&
      app.api != null &&
      app.currentAccountId != null;

  Future<void> _tell(String vaultId, MembershipSuccession succession) async {
    // Let the notification that brought us here finish first.
    await Future<void>.delayed(Duration.zero);
    final key = '$vaultId:${succession.membershipVersion}';
    try {
      if (!_ready) {
        _handled.remove(key);
        return;
      }
      final api = app.api!;
      final accountId = app.currentAccountId!;
      final seen = await app.secureStore.seenVaultSuccession(
        api.baseUrl,
        accountId,
        vaultId,
      );
      if (succession.membershipVersion <= seen) return;
      Future<void> markSeen() => app.secureStore.saveSeenVaultSuccession(
        api.baseUrl,
        accountId,
        vaultId,
        succession.membershipVersion,
      );
      final date = await _date(vaultId, succession.membershipVersion);
      final added = await _deviceAdded();
      if (date != null && added != null && date.isBefore(added)) {
        await markSeen();
        return;
      }
      final names = <String, String>{};
      try {
        for (final member in await api.vaultMembers(vaultId)) {
          if (member['username'] case final String name) {
            names['${member['user_id']}'] = name;
          }
        }
      } catch (_) {
        // The account IDs are shown instead.
      }
      final target = context();
      if (target == null ||
          !target.mounted ||
          !_ready ||
          app.currentAccountId != accountId) {
        _handled.remove(key);
        return;
      }
      final successor = names[succession.toUserId] ?? succession.toUserId;
      final former = names[succession.fromUserId] ?? succession.fromUserId;
      await showAppDialog<void>(
        context: target,
        builder: (dialogContext) {
          final l10n = dialogContext.l10n;
          return AlertDialog(
            key: const ValueKey('vault-succession-notice'),
            icon: Icon(
              Icons.admin_panel_settings_outlined,
              color: dialogContext.palette.orange,
            ),
            title: Text(l10n.vaultManagerSuccessionTitle),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(app.vaultNameFor(vaultId)),
                const SizedBox(height: 6),
                Text(
                  date == null
                      ? l10n.vaultManagerSuccession(successor, former)
                      : l10n.vaultManagerSuccessionDated(
                          successor,
                          former,
                          DateFormat.yMMMd(currentL10n.localeName).format(date.toLocal()),
                        ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(l10n.close),
              ),
            ],
          );
        },
      );
      await markSeen();
    } catch (_) {
      // Shown again next time the app starts.
    }
  }

  /// When the server accepted this step of the Vault's membership chain,
  /// which every member may read. Without it the notice is shown undated.
  Future<DateTime?> _date(String vaultId, int membershipVersion) async {
    try {
      final chain = await app.api!.membership(
        vaultId,
        from: membershipVersion - 1,
      );
      for (final step in chain['manifests'] as List<dynamic>? ?? const []) {
        if (step case {
          'membership_version': final num version,
          'created_at': final String at,
        } when version == membershipVersion) {
          return DateTime.tryParse(at);
        }
      }
    } catch (_) {}
    return null;
  }

  /// When this device was added to the account.
  Future<DateTime?> _deviceAdded() async {
    final deviceId = app.session?.deviceId;
    if (deviceId == null) return null;
    try {
      for (final device in await app.api!.devices()) {
        if (device['device_id'] == deviceId) {
          return DateTime.tryParse('${device['created_at']}');
        }
      }
    } catch (_) {}
    return null;
  }
}
