import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../import/termius_keychain_bridge.dart';
import '../import/termius_transfer_target.dart';
import '../l10n/l10n.dart';
import 'termius_transfer_dialog.dart';
import 'workspace_widgets.dart';

Future<void> runCloudOneClickTermiusImport(
  BuildContext context,
  AppController app,
) async {
  final outcome = await runOneClickTermiusImport(
    context,
    target: CloudTermiusTransferTarget(app),
    certificates: const KeychainTermiusCertificateBridge(),
  );
  if (!context.mounted || outcome == null || outcome.importedHosts == 0) {
    return;
  }
  showWorkspaceNotice(
    context,
    currentL10n.r7ImportDone(outcome.importedHosts, outcome.createdGroups),
  );
}

Future<void> openCloudTermiusTransfer(
  BuildContext context,
  AppController app, {
  bool allowLocalAppImport = false,
}) async {
  final outcome = await showTermiusTransferDialog(
    context,
    target: CloudTermiusTransferTarget(app),
    certificates: const KeychainTermiusCertificateBridge(),
    allowLocalAppImport: allowLocalAppImport,
  );
  if (!context.mounted || outcome == null) return;
  showWorkspaceNotice(
    context,
    outcome.exported
        ? context.l10n.r7ImportExported
        : context.l10n.r7ImportDone(
            outcome.importedHosts,
            outcome.createdGroups,
          ),
  );
}
