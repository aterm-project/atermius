import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../platform/server_hosted.dart';
import '../storage/workspace_mode.dart';
import 'app_notice.dart';
import 'ios_native/ios_native.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';

class WorkspaceModeScope extends InheritedWidget {
  const WorkspaceModeScope({
    required this.mode,
    required this.onSwitch,
    required this.busy,
    required super.child,
    this.onSelectMode,
    super.key,
  });

  final WorkspaceMode mode;
  final Future<void> Function() onSwitch;
  final Future<void> Function(WorkspaceMode target)? onSelectMode;
  final bool busy;

  static WorkspaceModeScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WorkspaceModeScope>();

  @override
  bool updateShouldNotify(WorkspaceModeScope oldWidget) =>
      mode != oldWidget.mode ||
      busy != oldWidget.busy ||
      (onSelectMode == null) != (oldWidget.onSelectMode == null);
}

class ScopedWorkspaceModeSettings extends StatefulWidget {
  const ScopedWorkspaceModeSettings({this.onSwitch, super.key});
  final FutureOr<void> Function()? onSwitch;

  @override
  State<ScopedWorkspaceModeSettings> createState() =>
      _ScopedWorkspaceModeSettingsState();
}

class _ScopedWorkspaceModeSettingsState
    extends State<ScopedWorkspaceModeSettings> {
  bool _switching = false;

  Future<void> _runSwitch(FutureOr<void> Function() action) async {
    final scope = WorkspaceModeScope.of(context);
    if (_switching || (scope?.busy ?? false)) return;
    final route = ModalRoute.of(context);
    setState(() => _switching = true);
    try {
      await action();
      if (mounted &&
          route?.isCurrent == true &&
          (route is DialogRoute || route is CupertinoSheetRoute)) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        final message = context.l10n.couldntSwitchTheWorkspaceModeCheck;
        if (isIosPhone(context)) {
          IosToast.show(context, message, kind: IosToastKind.error);
        } else {
          AppNotices.maybeOf(context)?.show(message);
        }
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = WorkspaceModeScope.of(context);
    // The browser build has one mode only (see [serverHostedClient]).
    if (scope == null || serverHostedClient) return const SizedBox.shrink();
    final selectMode = scope.onSelectMode;
    return WorkspaceModeSettings(
      mode: scope.mode,
      onSwitch: () => _runSwitch(widget.onSwitch ?? scope.onSwitch),
      onSelectMode: selectMode == null
          ? null
          : (target) => _runSwitch(() => selectMode(target)),
      busy: scope.busy || _switching,
    );
  }
}

class WorkspaceModeSettings extends StatelessWidget {
  const WorkspaceModeSettings({
    required this.mode,
    required this.onSwitch,
    this.onSelectMode,
    this.busy = false,
    super.key,
  });

  final WorkspaceMode mode;
  final FutureOr<void> Function() onSwitch;
  final FutureOr<void> Function(WorkspaceMode target)? onSelectMode;
  final bool busy;

  String _currentModeLabel(BuildContext context) {
    final l10n = context.l10n;
    return switch (mode) {
      WorkspaceMode.local => l10n.localMode,
      WorkspaceMode.icloud => l10n.icloudMode,
      WorkspaceMode.server => l10n.cloudSyncMode,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final showICloudOption =
        onSelectMode != null &&
        (icloudWorkspaceAvailable || mode == WorkspaceMode.icloud);

    final primarySwitchLabel = mode == WorkspaceMode.server
        ? l10n.switchToLocalMode
        : l10n.switchToCloudMode;

    FutureOr<void> triggerPrimarySwitch() {
      if (mode == WorkspaceMode.icloud && onSelectMode != null) {
        return onSelectMode!(WorkspaceMode.server);
      }
      return onSwitch();
    }

    if (isIosPhone(context)) {
      final colors = IosColors.of(context);
      final hairline = IosMetrics.hairline(context);
      return SettingsCard(
        iosPadding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            IosListRow(
              leading: IosIconTile(
                icon: mode == WorkspaceMode.icloud
                    ? Icons.cloud_done_rounded
                    : Icons.layers_rounded,
                color: colors.indigo,
                size: 28,
              ),
              title: Text(l10n.workspaceMode),
              value: _currentModeLabel(context),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                IosMetrics.rowPaddingH,
                0,
                IosMetrics.rowPaddingH,
                12,
              ),
              child: Text(
                mode == WorkspaceMode.icloud
                    ? l10n.icloudWorkspaceDescription
                    : l10n.theAppOpensInTheCurrent,
                style: IosType.footnote.copyWith(color: colors.secondaryLabel),
              ),
            ),
            if (showICloudOption && mode != WorkspaceMode.icloud) ...[
              SizedBox(
                height: hairline,
                child: ColoredBox(color: colors.separator),
              ),
              IosListRow(
                key: const ValueKey('workspace_mode_switch_icloud'),
                tinted: true,
                enabled: !busy,
                leading: Icon(
                  Icons.cloud_outlined,
                  size: 22,
                  color: colors.tint,
                ),
                title: Text(l10n.switchToICloudMode),
                trailing: busy
                    ? const CupertinoActivityIndicator(radius: 9)
                    : null,
                onTap: busy
                    ? null
                    : () => onSelectMode!(WorkspaceMode.icloud),
              ),
            ],
            if (showICloudOption && mode == WorkspaceMode.icloud) ...[
              SizedBox(
                height: hairline,
                child: ColoredBox(color: colors.separator),
              ),
              IosListRow(
                key: const ValueKey('workspace_mode_switch_local'),
                tinted: true,
                enabled: !busy,
                leading: Icon(
                  Icons.lock_outline,
                  size: 22,
                  color: colors.tint,
                ),
                title: Text(l10n.switchToLocalMode),
                trailing: busy
                    ? const CupertinoActivityIndicator(radius: 9)
                    : null,
                onTap: busy
                    ? null
                    : () => onSelectMode!(WorkspaceMode.local),
              ),
            ],
            SizedBox(
              height: hairline,
              child: ColoredBox(color: colors.separator),
            ),
            IosListRow(
              key: const ValueKey('workspace_mode_switch'),
              tinted: true,
              enabled: !busy,
              leading: Icon(
                Icons.swap_horiz_rounded,
                size: 22,
                color: colors.tint,
              ),
              title: Text(primarySwitchLabel),
              trailing: busy
                  ? const CupertinoActivityIndicator(radius: 9)
                  : null,
              onTap: busy ? null : triggerPrimarySwitch,
            ),
          ],
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.workspaceMode,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(_currentModeLabel(context)),
            const SizedBox(height: 4),
            Text(
              mode == WorkspaceMode.icloud
                  ? l10n.icloudWorkspaceDescription
                  : l10n.theAppOpensInTheCurrent,
            ),
            const SizedBox(height: 12),
            SettingsActions(
              children: [
                if (showICloudOption && mode != WorkspaceMode.icloud)
                  OutlinedButton.icon(
                    key: const ValueKey('workspace_mode_switch_icloud'),
                    onPressed: busy
                        ? null
                        : () => onSelectMode!(WorkspaceMode.icloud),
                    icon: const Icon(Icons.cloud_outlined),
                    label: Text(l10n.switchToICloudMode),
                  ),
                if (showICloudOption && mode == WorkspaceMode.icloud)
                  OutlinedButton.icon(
                    key: const ValueKey('workspace_mode_switch_local'),
                    onPressed: busy
                        ? null
                        : () => onSelectMode!(WorkspaceMode.local),
                    icon: const Icon(Icons.lock_outline),
                    label: Text(l10n.switchToLocalMode),
                  ),
                OutlinedButton.icon(
                  key: const ValueKey('workspace_mode_switch'),
                  onPressed: busy ? null : triggerPrimarySwitch,
                  icon: const Icon(Icons.swap_horiz),
                  label: Text(primarySwitchLabel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
