/// Tells every member, once, that a manager took over a Vault from its owner.
/// The clients can verify who signed it, not that the owner's account was
/// disabled, so a person should see that it happened.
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
      final date = await _date(vaultId);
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
      await app.secureStore.saveSeenVaultSuccession(
        api.baseUrl,
        accountId,
        vaultId,
        succession.membershipVersion,
      );
    } catch (_) {
      // Shown again next time the app starts.
    }
  }

  /// When the Vault log records it, for those who may read the log. The log
  /// is read oldest first, so only its first pages are searched.
  Future<DateTime?> _date(String vaultId) async {
    DateTime? found;
    try {
      String? cursor;
      for (var page = 0; page < 10; page++) {
        final result = await app.api!.audit(cursor: cursor, limit: 200);
        for (final event in result.events) {
          if (event.vaultId == vaultId && event.action == 'vault.succession') {
            found = event.occurredAt;
          }
        }
        if (!result.hasMore) return found;
        cursor = result.nextCursor;
      }
    } catch (_) {
      return null;
    }
    // A later succession may be further on: better no date than a wrong one.
    return null;
  }
}
