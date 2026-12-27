import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../cloud/cloud_access_service.dart';
import '../../cloud/team_key_monitor.dart';
import '../../l10n/l10n.dart';
import '../app_notice.dart';
import 'team_vaults.dart';

/// The monitor of one window, with its notices.
class TeamKeyNotices {
  TeamKeyNotices(AppController app, {required this.context})
    : service = CloudAccessService(app);

  final CloudAccessService<AppController> service;

  /// The window's context, or null once it is gone.
  final BuildContext? Function() context;

  late final _monitor = TeamKeyMonitor(
    backend: AppTeamKeyBackend(service),
    changes: service.app,
    onReceived: _received,
    onWaiting: _waiting,
  );
  AppLifecycleListener? _lifecycle;

  void start() {
    _lifecycle = AppLifecycleListener(onResume: _monitor.resumed);
    _monitor.start();
  }

  void dispose() {
    _lifecycle?.dispose();
    _monitor.dispose();
  }

  void _received(int count) {
    final target = context();
    if (target == null) return;
    AppNotices.maybeOf(
      target,
    )?.show(target.l10n.teamVaultReceived('$count'), icon: Icons.key_outlined);
  }

  bool _waiting(String vaultId, int count) {
    final target = context();
    if (target == null) return false;
    final notices = AppNotices.maybeOf(target);
    if (notices == null) return false;
    notices.show(
      target.l10n.teamKeyWaiting(service.app.vaultNameFor(vaultId), '$count'),
      key: ValueKey('team-key-waiting-$vaultId'),
      icon: Icons.group_outlined,
      duration: const Duration(seconds: 8),
      action: AppNoticeAction(
        label: target.l10n.teamKeyReview,
        onPressed: () {
          final current = context();
          if (current == null || service.app.api == null) return;
          unawaited(
            showVaultAccessDialog(current, service: service, vaultId: vaultId),
          );
        },
      ),
    );
    return true;
  }
}
