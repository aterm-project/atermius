import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../domain/models.dart';
import '../import/termius_export_file.dart';
import '../l10n/l10n.dart';
import '../mcp/mcp_ui.dart';
import '../mcp/mcp_workspace.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'mcp_ui_protected.dart';

bool _exportPending = false;

/// Lets MCP request a local save; the request never resolves a password on
/// the MCP side, receives a destination, or approves its own dialog.
McpPasswordExport? mcpPasswordExport(
  BuildContext Function() windowContext, {
  required HostRecord? Function(String id) currentHost,
  required FutureOr<CredentialRecord?> Function(HostRecord) credentialFor,
}) {
  if (!supportsProtectedExport) return null;

  return (host, call, {protocol}) async {
    call.check();
    // The protocol whose login is exported: each protocol of a
    // multi-protocol Host has its own. [host] stays the record the host
    // list holds, so a change to it while the user decides is detected.
    final view = host.tryForProtocol(protocol ?? host.defaultProtocol);
    if (view == null) {
      throw const McpToolException(
        'password_unavailable',
        'The selected host does not offer this protocol.',
      );
    }
    if (_exportPending) {
      throw const McpToolException(
        'busy',
        'A password export already awaits the local user.',
      );
    }
    final context = windowContext();
    if (!context.mounted) return false;

    Future<void> verifyHost() async {
      await call.checkFresh();
      if (!context.mounted || !identical(host, currentHost(host.id))) {
        throw const McpToolException(
          'host_changed',
          'The host changed during the request. Ask the local user to review it again.',
        );
      }
    }

    _exportPending = true;
    try {
      Route<dynamic>? route;
      void dismiss() {
        final current = route;
        if (current != null && current.isActive) {
          current.navigator?.removeRoute(current);
        }
      }

      call.onCancel(dismiss);
      final approved = await showAppDialog<bool>(
        context: context,
        useRootNavigator: true,
        builder: (dialog) {
          route = ModalRoute.of(dialog);
          if (call.cancelled) {
            WidgetsBinding.instance.addPostFrameCallback((_) => dismiss());
          }
          final l10n = dialog.l10n;
          final colors = Theme.of(dialog).colorScheme;
          return McpUiProtected(
            child: AlertDialog(
              key: const ValueKey('mcp_password_export_request'),
              scrollable: true,
              icon: Icon(Icons.warning_amber_rounded, color: colors.error),
              title: Text(l10n.mcpPasswordExportRequestTitle),
              content: Text(
                l10n.mcpPasswordExportRequestBody(
                  host.name,
                  // Which protocol's login, when the host has several.
                  host.isMultiProtocol
                      ? '${view.protocol.label} ${view.endpoint}'
                      : view.endpoint,
                ),
              ),
              actions: [
                TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  key: const ValueKey('mcp_password_export_request_accept'),
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  ),
                  onPressed: () {
                    if (McpUiGuard.active || call.cancelled) return;
                    Navigator.pop(dialog, true);
                  },
                  child: Text(l10n.mcpPasswordExportChooseFile),
                ),
              ],
            ),
          );
        },
      );
      if (approved != true) return false;
      try {
        await verifyHost();
        return await _save(view, verifyHost, credentialFor);
      } on Object {
        // The person agreed and may have chosen a file. When the request
        // is no longer valid by then (it timed out or was revoked while the
        // system's file dialog was open, the host changed, it has no saved
        // password), nothing is written: say so here, the dialog is gone.
        if (context.mounted) {
          AppNotices.maybeOf(context)?.show(
            context.l10n.mcpPasswordExportNotSaved,
            tone: AppNoticeTone.warning,
            duration: const Duration(seconds: 8),
          );
        }
        rethrow;
      }
    } finally {
      _exportPending = false;
    }
  };
}

/// Saves the password of [host], a view for the protocol being exported.
Future<bool> _save(
  HostRecord host,
  Future<void> Function() verifyHost,
  FutureOr<CredentialRecord?> Function(HostRecord) credentialFor,
) => saveProtectedExport(
  fileName: 'atermius-password.json',
  check: verifyHost,
  loadBytes: () async {
    await verifyHost();
    final credential = host.protocol == HostProtocol.telnet
        ? null
        : await credentialFor(host);
    await verifyHost();
    final password = credential?.secret;
    if (credential?.kind != AuthKind.password ||
        password == null ||
        password.isEmpty) {
      throw const McpToolException(
        'password_unavailable',
        'The selected host has no saved password available to export.',
      );
    }
    final username = credential!.username;
    return Uint8List.fromList(
      utf8.encode(
        const JsonEncoder.withIndent('  ').convert({
          'host': host.address,
          'protocol': host.protocol.name,
          'port': host.port,
          'username': username.isEmpty ? host.username : username,
          'password': password,
        }),
      ),
    );
  },
);
