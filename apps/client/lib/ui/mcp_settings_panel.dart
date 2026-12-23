import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../credential_visibility/sensitive_clipboard.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../mcp/mcp_call_summary.dart' show mcpToolTitle;
import '../mcp/mcp_listener.dart'
    show McpBind, McpBindMode, normalizeMcpAddress;
import '../mcp/mcp_listener_lifecycle.dart';
import '../mcp/mcp_service.dart';
import '../mcp/mcp_ui.dart';
import '../platform/app_background.dart';
import '../remote_access/contracts.dart' show AppBackgroundSettingsApi;
import 'app_density.dart';
import 'app_motion.dart';
import 'mcp_ui_protected.dart';
import 'app_theme.dart';
import 'apple_hig.dart';
import 'ios_native/ios_native.dart';
import 'mcp_activity_panel.dart';
import 'responsive_layout.dart';
import 'settings_scaffold.dart';
import 'surfaces.dart';
import 'whole_words.dart';

/// Localized name of an MCP access level, shared by every MCP surface.
String mcpAccessModeLabel(AppLocalizations l10n, McpAccessMode mode) =>
    switch (mode) {
      McpAccessMode.denied => l10n.mcpAccessModeDenied,
      McpAccessMode.readOnly => l10n.mcpAccessModeReadOnly,
      McpAccessMode.readWrite => l10n.mcpAccessModeReadWrite,
    };

IconData mcpAccessModeIcon(McpAccessMode mode) => switch (mode) {
  McpAccessMode.denied => Icons.block_outlined,
  McpAccessMode.readOnly => Icons.visibility_outlined,
  McpAccessMode.readWrite => Icons.edit_outlined,
};

IconData _iosMcpAccessModeIcon(McpAccessMode mode) => switch (mode) {
  McpAccessMode.denied => Icons.block_rounded,
  McpAccessMode.readOnly => Icons.visibility_rounded,
  McpAccessMode.readWrite => Icons.edit_rounded,
};

/// The per-machine choice: inherit the default, or one explicit level.
enum _HostChoice {
  inherit(null),
  denied(McpAccessMode.denied),
  readOnly(McpAccessMode.readOnly),
  readWrite(McpAccessMode.readWrite);

  const _HostChoice(this.mode);
  final McpAccessMode? mode;

  static _HostChoice of(McpAccessMode? mode) =>
      values.firstWhere((choice) => choice.mode == mode);
}

/// Settings › AI / MCP. The same panel is used by the Windows, Linux, macOS
/// and Android clients; only the arrangement adapts to the available width.
class McpSettingsPanel extends StatefulWidget {
  const McpSettingsPanel({this.service, this.background, super.key});
  final McpService? service;

  /// Background Service of the app, shown as a status row that leads to
  /// Settings › Remote Access & Security (where it is changed).
  final AppBackgroundSettingsApi? background;

  /// Machines rendered before "Show more"; keeps huge inventories responsive.
  static const machinePageSize = 50;

  @override
  State<McpSettingsPanel> createState() => _McpSettingsPanelState();
}

class _McpSettingsPanelState extends State<McpSettingsPanel> {
  final _port = TextEditingController(text: '8765');
  final _address = TextEditingController();
  McpBindMode _bindMode = McpBindMode.loopback;
  final _query = TextEditingController();
  McpService get service => widget.service ?? McpService.instance;
  AppBackgroundSettingsApi get background =>
      widget.background ?? AppBackgroundController.instance;
  String? _error;
  String? _copyError;
  String? _accessError;
  String? _tokenError;
  bool _copied = false;
  bool _copying = false;
  bool? _explanationCopied;
  bool _tokenCopied = false;
  bool _resettingToken = false;
  bool _defaultPending = false;
  bool _passwordExportPending = false;
  bool _applying = false;
  final _pendingHosts = <String>{};

  /// The listening address the port and scope fields were last filled from.
  /// They follow the listener when its address changes, never while the
  /// user is editing them.
  ({int port, McpBind bind})? _shownListening;

  /// The fields were filled once from the settings saved on this device.
  bool _savedShown = false;

  /// Bumped when a save fails so every choice field is rebuilt from the
  /// value the policy actually holds instead of the rejected selection.
  int _resetEpoch = 0;
  int _visibleMachines = McpSettingsPanel.machinePageSize;

  @override
  void initState() {
    super.initState();
    service.addListener(_syncListenFields);
    background.addListener(_backgroundChanged);
    _syncListenFields();
  }

  void _backgroundChanged() {
    if (mounted) setState(() {});
  }

  /// Background Service and Auto Start are changed in Remote Access &
  /// Security; this page only says where things stand.
  void _openBackgroundSettings() {
    if (!SettingsScaffold.selectSection(context, _remoteAccessSection)) {
      SettingsScaffold.requestSection(_remoteAccessSection);
    }
  }

  static const _remoteAccessSection = 'remote-access';

  /// A running service shows what it is actually bound to; otherwise the
  /// last port and bind address used on this device, once they are read.
  void _syncListenFields() {
    if (_applying) return;
    final endpoint = service.endpoint;
    if (endpoint != null) {
      final listening = (port: endpoint.port, bind: service.bind);
      if (listening == _shownListening) return;
      _shownListening = listening;
      // From here on the fields are the user's: stopping MCP must not put
      // the saved choice back over an edit.
      _savedShown = true;
      _showListen(listening.port, listening.bind);
      return;
    }
    _shownListening = null;
    if (_savedShown || service.starting || !service.settingsLoaded) return;
    _savedShown = true;
    final saved = service.listenSettings;
    _showListen(saved.port, saved.bind);
  }

  void _showListen(int port, McpBind bind) {
    if (_port.text != '$port') _port.text = '$port';
    _bindMode = bind.mode;
    if (bind.address case final address? when address != _address.text) {
      _address.text = address;
    }
    if (mounted) setState(() {});
  }

  /// The bind the fields describe, or null when the address is not usable.
  McpBind? get _chosenBind {
    switch (_bindMode) {
      case McpBindMode.loopback:
        return const McpBind.loopback();
      case McpBindMode.lan:
        return const McpBind.lan();
      case McpBindMode.custom:
        final address = normalizeMcpAddress(_address.text);
        return address == null ? null : McpBind.custom(address);
    }
  }

  /// The fields differ from where MCP listens right now.
  bool get _listenChanged {
    final endpoint = service.endpoint;
    if (endpoint == null || service.starting) return false;
    return int.tryParse(_port.text.trim()) != endpoint.port ||
        _chosenBind != service.bind;
  }

  Map<McpBindMode, String> _bindLabels(AppLocalizations l10n) => {
    McpBindMode.loopback: l10n.mcpListenLoopback,
    McpBindMode.lan: l10n.mcpListenLan,
    McpBindMode.custom: l10n.mcpListenCustom,
  };

  void _selectBindMode(McpBindMode mode) => setState(() {
    _bindMode = mode;
    _error = null;
  });

  @override
  void didUpdateWidget(McpSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.service ?? McpService.instance;
    if (!identical(previous, service)) {
      previous.removeListener(_syncListenFields);
      service.addListener(_syncListenFields);
      _shownListening = null;
      _savedShown = false;
      _syncListenFields();
    }
    final previousBackground =
        oldWidget.background ?? AppBackgroundController.instance;
    if (!identical(previousBackground, background)) {
      previousBackground.removeListener(_backgroundChanged);
      background.addListener(_backgroundChanged);
    }
  }

  @override
  void dispose() {
    service.removeListener(_syncListenFields);
    background.removeListener(_backgroundChanged);
    _port.dispose();
    _address.dispose();
    _query.dispose();
    super.dispose();
  }

  /// The port and bind address in the fields; null (with the reason shown)
  /// when they cannot be used.
  ({int port, McpBind bind})? _validListen() {
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1024 || port > 65535) {
      setState(() => _error = context.l10n.portMustBe102465535);
      return null;
    }
    final bind = _chosenBind;
    if (bind == null) {
      setState(() => _error = context.l10n.mcpListenAddressInvalid);
      return null;
    }
    return (port: port, bind: bind);
  }

  Future<void> _start() async {
    final listen = _validListen();
    if (listen == null) return;
    setState(() {
      _error = null;
      _copied = false;
    });
    try {
      // Also remembered on this device: MCP starts again by itself after a
      // lock or restart until it is turned off here.
      await service.enable(port: listen.port, bind: listen.bind);
    } catch (_) {
      if (mounted) {
        setState(() => _error = context.l10n.couldntStartMcpMakeSureThe);
      }
    }
  }

  Future<void> _stop() async {
    setState(() => _error = null);
    await service.disable();
  }

  void _toggle(bool on) => on ? _start() : _stop();

  /// The main switch: MCP is on for this device, listening or not.
  bool get _on => service.enabled || service.running || service.starting;

  /// Off cannot be turned on without an unlocked workspace; on can always
  /// be turned off.
  bool get _canToggle => !service.starting && (_on || service.workspaceReady);

  /// MCP is on but nothing listens (its own start failed, or it stopped).
  bool get _canRetry =>
      !service.running &&
      !service.starting &&
      service.workspaceReady &&
      (service.enabled || service.autoStartFailed);

  /// Moves a running listener to the port and scope in the fields.
  Future<void> _applyListen() async {
    if (_applying) return;
    final listen = _validListen();
    if (listen == null) return;
    setState(() {
      _error = null;
      _copied = false;
      _applying = true;
    });
    var failed = false;
    try {
      await service.reconfigure(port: listen.port, bind: listen.bind);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _applying = false;
      if (failed) _error = context.l10n.couldntStartMcpMakeSureThe;
    });
    if (failed) {
      // MCP is back where it was; the fields keep what the user asked for.
      final endpoint = service.endpoint;
      _shownListening = endpoint == null
          ? null
          : (port: endpoint.port, bind: service.bind);
    } else {
      _syncListenFields();
    }
  }

  Future<void> _copyConfiguration() async {
    if (_copying) return;
    setState(() {
      _copying = true;
      // The instruction to paste into any AI only applies to the explainer.
      _explanationCopied = null;
      _copyError = null;
    });
    var copied = false;
    try {
      // Carries the MCP bearer token.
      final configuration = service.connectionConfiguration();
      SensitiveClipboard.markSecret(configuration);
      await Clipboard.setData(ClipboardData(text: configuration));
      copied = true;
    } catch (_) {
      // Report a failed configuration or clipboard write next to the controls.
    }
    if (!mounted) return;
    setState(() {
      _copying = false;
      _copied = copied;
      if (!copied) {
        _copyError = context.l10n.couldntCopyTheConfigurationCheckClipboard;
      }
    });
  }

  Future<void> _copyExplanation() async {
    if (_copying) return;
    setState(() {
      _copying = true;
      _explanationCopied = null;
    });
    final l10n = context.l10n;
    var copied = false;
    try {
      // Use public copy only. Connection configuration carries a bearer token.
      await Clipboard.setData(ClipboardData(text: l10n.mcpExplanationPrompt));
      copied = true;
    } on Object {
      // Web browsers and native platforms can reject clipboard writes.
    }
    if (!mounted) return;
    setState(() {
      _copying = false;
      _explanationCopied = copied;
      if (copied) {
        _copied = false;
        _tokenCopied = false;
      }
    });
  }

  Widget _explanationFeedback(BuildContext context, bool copied) {
    final l10n = context.l10n;
    final TextStyle style;
    if (isIosPhone(context)) {
      final colors = IosColors.of(context);
      style = IosType.footnote.copyWith(
        color: copied ? colors.secondaryLabel : colors.destructive,
      );
    } else {
      final palette = context.palette;
      style = TextStyle(
        fontSize: 12,
        color: copied ? palette.muted : palette.red,
      );
    }
    return Semantics(
      liveRegion: true,
      child: Text(
        copied ? l10n.mcpExplanationCopied : l10n.mcpExplanationCopyFailed,
        style: style,
      ),
    );
  }

  /// The bearer token itself, for clients configured field by field.
  Future<void> _copyToken() async {
    final token = service.token;
    if (_copying || token == null) return;
    setState(() {
      _copying = true;
      _explanationCopied = null;
      _copyError = null;
    });
    var copied = false;
    try {
      SensitiveClipboard.markSecret(token);
      await Clipboard.setData(ClipboardData(text: token));
      copied = true;
    } catch (_) {
      // Report a clipboard failure next to the controls.
    }
    if (!mounted) return;
    setState(() {
      _copying = false;
      _tokenCopied = copied;
      if (!copied) {
        _copyError = context.l10n.couldntCopyTheConfigurationCheckClipboard;
      }
    });
  }

  Future<bool> _confirmResetToken() async {
    final l10n = context.l10n;
    if (isIosPhone(context)) {
      final confirmed = await showCupertinoDialog<bool>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          key: const ValueKey('mcp_confirm_reset_token'),
          title: Text(l10n.mcpResetTokenTitle),
          content: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(l10n.mcpResetTokenBody),
          ),
          actions: [
            CupertinoDialogAction(
              key: const ValueKey('mcp_confirm_reset_token_cancel'),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.cancel),
            ),
            CupertinoDialogAction(
              key: const ValueKey('mcp_confirm_reset_token_accept'),
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.mcpResetToken),
            ),
          ],
        ),
      );
      return confirmed == true;
    }
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('mcp_confirm_reset_token'),
        title: Text(l10n.mcpResetTokenTitle),
        content: Text(l10n.mcpResetTokenBody),
        actions: [
          TextButton(
            key: const ValueKey('mcp_confirm_reset_token_cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('mcp_confirm_reset_token_accept'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.mcpResetToken),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _resetToken() async {
    if (_resettingToken) return;
    if (!await _confirmResetToken() || !mounted) return;
    setState(() {
      _resettingToken = true;
      _tokenError = null;
      _tokenCopied = false;
      _copied = false;
    });
    try {
      await service.resetToken();
    } catch (_) {
      if (mounted) {
        setState(() => _tokenError = context.l10n.mcpResetTokenFailed);
      }
    } finally {
      if (mounted) setState(() => _resettingToken = false);
    }
  }

  bool get _canResetToken => !_resettingToken && !service.starting;

  Future<bool> _confirmReadWriteDefault() async {
    final l10n = context.l10n;
    if (isIosPhone(context)) {
      final confirmed = await showCupertinoDialog<bool>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          key: const ValueKey('mcp_confirm_read_write_default'),
          title: Text(l10n.mcpConfirmReadWriteDefaultTitle),
          content: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(l10n.mcpConfirmReadWriteDefaultBody),
          ),
          actions: [
            CupertinoDialogAction(
              key: const ValueKey('mcp_confirm_read_write_cancel'),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.cancel),
            ),
            CupertinoDialogAction(
              key: const ValueKey('mcp_confirm_read_write_accept'),
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.mcpConfirmReadWriteDefaultConfirm),
            ),
          ],
        ),
      );
      return confirmed == true;
    }

    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('mcp_confirm_read_write_default'),
        title: Text(l10n.mcpConfirmReadWriteDefaultTitle),
        content: Text(l10n.mcpConfirmReadWriteDefaultBody),
        actions: [
          TextButton(
            key: const ValueKey('mcp_confirm_read_write_cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('mcp_confirm_read_write_accept'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.mcpConfirmReadWriteDefaultConfirm),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<bool> _warnBeforePasswordExport() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialog) {
        final l10n = dialog.l10n;
        final colors = Theme.of(dialog).colorScheme;
        return McpUiProtected(
          child: AlertDialog(
            key: const ValueKey('mcp_password_export_warning'),
            icon: Icon(Icons.warning_amber_rounded, color: colors.error),
            title: Text(l10n.mcpPasswordExportWarningTitle),
            content: Text(l10n.mcpPasswordExportWarningBody),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                key: const ValueKey('mcp_password_export_enable'),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.error,
                  foregroundColor: colors.onError,
                ),
                onPressed: () {
                  if (!McpUiGuard.active) Navigator.pop(dialog, true);
                },
                child: Text(l10n.mcpPasswordExportEnable),
              ),
            ],
          ),
        );
      },
    );
    return confirmed == true && mounted;
  }

  Future<void> _setPasswordExport(bool enabled) async {
    // Only turning it on is kept from an AI's ui_* action; turning it off
    // must never be swallowed by the guard that follows such an action.
    if (_passwordExportPending || (enabled && McpUiGuard.active)) return;
    setState(() {
      _passwordExportPending = true;
      _accessError = null;
    });
    try {
      await service.setPasswordExport(enabled, confirm: _warnBeforePasswordExport);
    } catch (_) {
      if (mounted) {
        setState(() => _accessError = context.l10n.mcpAccessSaveFailed);
      }
    } finally {
      if (mounted) setState(() => _passwordExportPending = false);
    }
  }

  Future<void> _setDefault(McpAccessMode mode) async {
    if (_defaultPending || mode == service.defaultAccess) return;
    // Widening every machine (including future ones) to read & write is the
    // one choice that deserves an explicit confirmation.
    if (mode == McpAccessMode.readWrite && !await _confirmReadWriteDefault()) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _defaultPending = true;
      _accessError = null;
    });
    try {
      await service.setDefaultAccess(mode);
    } catch (_) {
      if (mounted) {
        setState(() => _accessError = context.l10n.mcpAccessSaveFailed);
      }
    } finally {
      if (mounted) setState(() => _defaultPending = false);
    }
  }

  Future<void> _setHost(String hostId, McpAccessMode? mode) async {
    if (_pendingHosts.contains(hostId)) return;
    if (service.accessOverrideForHost(hostId) == mode) return;
    setState(() {
      _pendingHosts.add(hostId);
      _accessError = null;
    });
    try {
      await service.setHostAccess(hostId, mode);
    } catch (_) {
      if (mounted) {
        setState(() {
          _accessError = context.l10n.mcpAccessSaveFailed;
          _resetEpoch++;
        });
      }
    } finally {
      if (mounted) setState(() => _pendingHosts.remove(hostId));
    }
  }

  /// One line of state under the title.
  String _statusText(AppLocalizations l10n, McpAccessMode defaultMode) =>
      service.starting
      ? l10n.starting
      : service.running
      ? l10n.mcpRunningDefaultAccess(mcpAccessModeLabel(l10n, defaultMode))
      : _on
      ? l10n.mcpNotRunning
      : l10n.off;

  @override
  Widget build(BuildContext context) {
    final lifecycle = McpListenerLifecycle.installed;
    return ListenableBuilder(
      listenable: Listenable.merge([service, ?lifecycle]),
      builder: (context, _) {
        if (isIosPhone(context)) {
          return SettingsCards(
            children: [
              _iosServiceCard(context),
              if (service.supported) _iosMachineAccessCard(context),
              if (service.audit.isNotEmpty) _iosAuditCard(context),
            ],
          );
        }
        return SettingsCards(
          children: [
            _serviceCard(context),
            if (service.supported) _machineAccessCard(context),
            if (service.audit.isNotEmpty) _auditCard(context),
          ],
        );
      },
    );
  }

  Widget _iosServiceCard(BuildContext context) {
    final l10n = context.l10n;
    final colors = IosColors.of(context);
    final hairline = IosMetrics.hairline(context);
    final ready = service.permissionsReady && !service.permissionsLoading;
    final defaultMode = ready ? service.defaultAccess : McpAccessMode.denied;
    final canConfigure = !service.running && !service.starting;

    final explanationAction = IosListActionRow(
      key: const ValueKey('mcp_copy_explanation'),
      label: l10n.mcpCopyExplanation,
      icon: IosIcons.copy,
      onTap: _copying ? null : _copyExplanation,
    );

    Widget separator([double start = IosMetrics.rowPaddingH]) => Padding(
      padding: EdgeInsetsDirectional.only(start: start),
      child: SizedBox(
        height: hairline,
        child: ColoredBox(color: colors.separator),
      ),
    );

    if (!service.supported) {
      return SettingsCard(
        semanticContainer: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IosIconTile(
                  icon: Icons.hub_rounded,
                  color: colors.purple,
                  size: 28,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    l10n.externalAiAccess,
                    style: IosType.headline.copyWith(color: colors.label),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              l10n.theBrowserAndMobileAppsDont,
              key: const ValueKey('mcp_platform_unavailable'),
              style: IosType.subheadline.copyWith(color: colors.secondaryLabel),
            ),
            explanationAction,
            if (_explanationCopied case final copied?)
              _explanationFeedback(context, copied),
          ],
        ),
      );
    }

    return SettingsCard(
      semanticContainer: false,
      iosPadding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IosListRow(
            leading: IosIconTile(
              icon: Icons.hub_rounded,
              color: colors.purple,
              size: 28,
            ),
            title: Text(l10n.externalAiAccess),
            subtitle: Text(
              _statusText(l10n, defaultMode),
              key: const ValueKey('mcp_status'),
              style: IosType.footnote.copyWith(
                color: service.running ? colors.online : colors.secondaryLabel,
              ),
            ),
            minHeight: 56,
            trailing: CupertinoSwitch(
              key: const ValueKey('mcp_toggle'),
              // On for this device, also while iOS pauses the listener.
              value: _on,
              activeTrackColor: colors.tint,
              onChanged: _canToggle ? _toggle : null,
            ),
          ),
          separator(),
          explanationAction,
          if (_explanationCopied case final copied?)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                IosMetrics.rowPaddingH,
                0,
                IosMetrics.rowPaddingH,
                10,
              ),
              child: _explanationFeedback(context, copied),
            ),
          separator(),
          IosPickerRow<McpBindMode>(
            rowKey: const ValueKey('mcp_bind'),
            label: l10n.mcpListenScope,
            options: [
              for (final label in _bindLabels(l10n).entries)
                IosPickerOption(value: label.key, label: label.value),
            ],
            value: _bindMode,
            enabled: canConfigure,
            onChanged: _selectBindMode,
          ),
          if (_bindMode == McpBindMode.custom) ...[
            separator(),
            IosTextFieldRow(
              fieldKey: const ValueKey('mcp_bind_address'),
              label: l10n.mcpListenAddress,
              placeholder: '192.168.1.20',
              controller: _address,
              enabled: canConfigure,
              keyboardType: TextInputType.visiblePassword,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F:.]')),
                LengthLimitingTextInputFormatter(45),
              ],
              textInputAction: TextInputAction.next,
            ),
          ],
          separator(),
          IosTextFieldRow(
            fieldKey: const ValueKey('mcp_port'),
            label: l10n.localListeningPort,
            labelWidth: 132,
            controller: _port,
            enabled: canConfigure,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textInputAction: TextInputAction.done,
          ),
          for (final (index, url) in service.endpoints.indexed) ...[
            separator(),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: IosMetrics.rowPaddingH,
                vertical: 10,
              ),
              child: SelectableText(
                url.toString(),
                key: index == 0
                    ? const ValueKey('mcp_endpoint')
                    : ValueKey('mcp_endpoint_$index'),
                style: IosType.mono.copyWith(color: colors.label),
              ),
            ),
          ],
          if (service.token case final token?) ...[
            separator(),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: IosMetrics.rowPaddingH,
                vertical: 10,
              ),
              child: Column(
                key: const ValueKey('mcp_token_section'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.mcpAccessToken,
                    style: IosType.footnote.copyWith(
                      color: colors.secondaryLabel,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    token,
                    key: const ValueKey('mcp_token'),
                    style: IosType.mono.copyWith(color: colors.label),
                  ),
                  if (!service.tokenSaved) ...[
                    const SizedBox(height: 4),
                    Text(
                      l10n.mcpAccessTokenNotSaved,
                      key: const ValueKey('mcp_token_hint'),
                      style: IosType.footnote.copyWith(
                        color: colors.destructive,
                      ),
                    ),
                  ],
                  if (_tokenError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _tokenError!,
                        key: const ValueKey('mcp_token_error'),
                        style: IosType.footnote.copyWith(
                          color: colors.destructive,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            separator(),
            IosListActionRow(
              key: const ValueKey('mcp_copy_token'),
              label: _tokenCopied ? l10n.mcpTokenCopied : l10n.copyToken,
              icon: IosIcons.copy,
              onTap: _copying ? null : _copyToken,
            ),
            separator(),
            IosListActionRow(
              key: const ValueKey('mcp_reset_token'),
              label: l10n.mcpResetToken,
              icon: Icons.refresh_rounded,
              destructive: true,
              onTap: _canResetToken ? _resetToken : null,
            ),
          ],
          if (service.running) ...[
            separator(),
            IosListActionRow(
              key: const ValueKey('mcp_copy_configuration'),
              label: _copied ? l10n.copied : l10n.mcpCopyConfig,
              icon: IosIcons.copy,
              onTap: _copying ? null : _copyConfiguration,
            ),
          ],
          separator(0),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.rowPaddingH,
              10,
              IosMetrics.rowPaddingH,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if ((service.running ? service.bind : _chosenBind)?.exposed ??
                    _bindMode != McpBindMode.loopback) ...[
                  Text(
                    l10n.mcpListenExposedWarning,
                    key: const ValueKey('mcp_bind_warning'),
                    style: IosType.footnote.copyWith(color: colors.warning),
                  ),
                  const SizedBox(height: 6),
                ],
                if (service.running)
                  Text(
                    l10n.mcpAndroidForegroundOnly,
                    style: IosType.footnote.copyWith(color: colors.secondaryLabel),
                  ),
                if (service.autoStartFailed && !service.running) ...[
                  const SizedBox(height: 8),
                  Text(
                    l10n.mcpAutoStartFailed,
                    key: const ValueKey('mcp_auto_start_failed'),
                    style: IosType.footnote.copyWith(color: colors.destructive),
                  ),
                ],
                if (_error ?? _copyError case final error?) ...[
                  const SizedBox(height: 8),
                  Text(
                    error,
                    key: const ValueKey('mcp_error'),
                    style: IosType.footnote.copyWith(color: colors.destructive),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _iosMachineAccessCard(BuildContext context) {
    final l10n = context.l10n;
    final colors = IosColors.of(context);
    final hairline = IosMetrics.hairline(context);
    final loading = service.permissionsLoading;
    final ready = service.permissionsReady && !loading;
    final defaultMode = service.defaultAccess;
    final hosts = ready ? service.permissionHosts : const <HostRecord>[];
    final localDevice = ready && service.localDeviceAccessApplicable;
    final customized =
        (localDevice &&
                service.accessOverrideForHost(mcpLocalDeviceHostId) != null
            ? 1
            : 0) +
        hosts.where((h) => service.accessOverrideForHost(h.id) != null).length;
    final query = _query.text.trim().toLowerCase();
    final matching = query.isEmpty
        ? hosts
        : hosts.where((h) => _hostMatches(h, query)).toList();
    final shown = matching.take(_visibleMachines).toList();
    final hidden = matching.length - shown.length;

    Widget separator([double start = IosMetrics.rowPaddingH]) => Padding(
      padding: EdgeInsetsDirectional.only(start: start),
      child: SizedBox(
        height: hairline,
        child: ColoredBox(color: colors.separator),
      ),
    );

    return SettingsCard(
      key: const ValueKey('mcp_machine_access'),
      semanticContainer: false,
      iosPadding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.rowPaddingH,
              14,
              IosMetrics.rowPaddingH,
              10,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.mcpMachineAccessTitle,
                  style: IosType.headline.copyWith(color: colors.label),
                ),
                if (loading)
                  Padding(
                    key: const ValueKey('mcp_access_loading'),
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      children: [
                        const CupertinoActivityIndicator(radius: 8),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.mcpAccessLoading,
                            style: IosType.footnote.copyWith(
                              color: colors.secondaryLabel,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else if (!ready)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _Notice(
                      key: const ValueKey('mcp_access_unavailable'),
                      icon: Icons.lock_rounded,
                      color: colors.warning,
                      text: l10n.mcpAccessUnavailable,
                    ),
                  ),
                if (_accessError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _Notice(
                      key: const ValueKey('mcp_access_error'),
                      icon: IosIcons.warning,
                      color: colors.destructive,
                      text: _accessError!,
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  l10n.mcpDefaultAccessTitle,
                  style: IosType.subheadline.copyWith(
                    color: colors.label,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          separator(0),
          for (var i = 0; i < McpAccessMode.values.length; i++) ...[
            if (i > 0) separator(),
            Builder(
              builder: (context) {
                final mode = McpAccessMode.values[i];
                final selected = ready && mode == defaultMode;
                final enabled = ready && !_defaultPending;
                return Semantics(
                  inMutuallyExclusiveGroup: true,
                  checked: selected,
                  child: IosListRow(
                    key: ValueKey('mcp_default_access_${mode.name}'),
                    enabled: enabled,
                    leading: Icon(
                      _iosMcpAccessModeIcon(mode),
                      size: 20,
                      color: selected ? colors.tint : colors.secondaryLabel,
                    ),
                    title: Text(mcpAccessModeLabel(l10n, mode)),
                    accessory: selected
                        ? IosRowAccessory.checkmark
                        : IosRowAccessory.none,
                    onTap: enabled
                        ? () {
                            AppleHaptics.selection(context);
                            _setDefault(mode);
                          }
                        : null,
                  ),
                );
              },
            ),
          ],
          if (ready) ...[
            separator(0),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                IosMetrics.rowPaddingH,
                14,
                IosMetrics.rowPaddingH,
                8,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.mcpPerMachineTitle,
                    style: IosType.subheadline.copyWith(
                      color: colors.label,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.mcpCustomizedCount(customized),
                    key: const ValueKey('mcp_customized_count'),
                    style: IosType.footnote.copyWith(
                      color: colors.secondaryLabel,
                    ),
                  ),
                  if (hosts.length > 6) ...[
                    const SizedBox(height: 10),
                    IosSearchField(
                      fieldKey: const ValueKey('mcp_machine_search'),
                      controller: _query,
                      placeholder: l10n.mcpSearchMachines,
                      onChanged: (_) => setState(
                        () =>
                            _visibleMachines = McpSettingsPanel.machinePageSize,
                      ),
                      onSuffixTap: () => setState(
                        () =>
                            _visibleMachines = McpSettingsPanel.machinePageSize,
                      ),
                    ),
                  ],
                  if (hosts.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        l10n.mcpNoSavedMachines,
                        style: IosType.footnote.copyWith(
                          color: colors.secondaryLabel,
                        ),
                      ),
                    )
                  else if (matching.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        l10n.mcpNoMachinesMatch(_query.text.trim()),
                        key: const ValueKey('mcp_machine_no_match'),
                        style: IosType.footnote.copyWith(
                          color: colors.secondaryLabel,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (localDevice) ...[
              separator(0),
              _iosMachineRow(
                context,
                id: mcpLocalDeviceHostId,
                name: l10n.mcpLocalDeviceName,
                icon: Icons.phone_iphone_rounded,
              ),
            ],
            for (var i = 0; i < shown.length; i++) ...[
              separator(i == 0 && !localDevice ? 0 : IosMetrics.rowPaddingH),
              _iosMachineRow(
                context,
                id: shown[i].id,
                name: shown[i].name.isEmpty ? shown[i].address : shown[i].name,
                detail: _hostDetail(shown[i]),
                icon: Icons.dns_rounded,
              ),
            ],
            if (hidden > 0) ...[
              separator(),
              IosListActionRow(
                key: const ValueKey('mcp_machine_show_more'),
                label: l10n.mcpShowMoreMachines(hidden),
                icon: Icons.expand_more_rounded,
                onTap: () => setState(
                  () => _visibleMachines += McpSettingsPanel.machinePageSize,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _iosMachineRow(
    BuildContext context, {
    required String id,
    required String name,
    String? detail,
    required IconData icon,
  }) {
    final l10n = context.l10n;
    final colors = IosColors.of(context);
    final override = service.accessOverrideForHost(id);
    final pending = _pendingHosts.contains(id);
    final defaultLabel = mcpAccessModeLabel(l10n, service.defaultAccess);
    String choiceLabel(_HostChoice choice) => choice.mode == null
        ? l10n.mcpHostUseDefault(defaultLabel)
        : mcpAccessModeLabel(l10n, choice.mode!);

    return Padding(
      key: ValueKey('mcp_host_row_$id'),
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.rowPaddingH,
              10,
              IosMetrics.rowPaddingH,
              0,
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: colors.secondaryLabel),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: IosType.body.copyWith(
                      color: colors.label,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (override != null) ...[
                  const SizedBox(width: 6),
                  _Tag(
                    key: ValueKey('mcp_host_custom_$id'),
                    text: l10n.mcpHostCustom,
                  ),
                ],
              ],
            ),
          ),
          if (detail != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                IosMetrics.rowPaddingH + 26,
                2,
                IosMetrics.rowPaddingH,
                0,
              ),
              child: Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: IosType.mono.copyWith(
                  fontSize: 12,
                  color: colors.secondaryLabel,
                ),
              ),
            ),
          KeyedSubtree(
            key: ValueKey(
              'mcp_host_choice_${id}_${override?.name}_$_resetEpoch',
            ),
            child: Semantics(
              label: l10n.mcpHostAccessFor(name),
              child: IosPickerRow<_HostChoice>(
                rowKey: ValueKey('mcp_host_access_$id'),
                label: l10n.mcpMachineAccessTitle,
                enabled: !pending,
                value: _HostChoice.of(override),
                options: [
                  for (final choice in _HostChoice.values)
                    IosPickerOption(
                      value: choice,
                      label: choiceLabel(choice),
                      icon: choice.mode == null
                          ? null
                          : _iosMcpAccessModeIcon(choice.mode!),
                    ),
                ],
                onChanged: pending
                    ? null
                    : (choice) => _setHost(id, choice.mode),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _iosAuditCard(BuildContext context) {
    final colors = IosColors.of(context);
    final hairline = IosMetrics.hairline(context);
    final entries = service.audit.take(10).toList(growable: false);
    return SettingsCard(
      iosPadding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.rowPaddingH,
              14,
              IosMetrics.rowPaddingH,
              10,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.recentCalls,
                  style: IosType.headline.copyWith(color: colors.label),
                ),
                if (entries.isEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    context.l10n.noCallsYet,
                    style: IosType.subheadline.copyWith(
                      color: colors.secondaryLabel,
                    ),
                  ),
                ],
              ],
            ),
          ),
          for (var i = 0; i < entries.length; i++) ...[
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: i == 0 ? 0 : IosMetrics.rowPaddingH,
              ),
              child: SizedBox(
                height: hairline,
                child: ColoredBox(color: colors.separator),
              ),
            ),
            _iosAuditRow(context, entries[i]),
          ],
        ],
      ),
    );
  }

  Widget _iosAuditRow(BuildContext context, McpAuditEntry entry) {
    final colors = IosColors.of(context);
    final l10n = context.l10n;
    final failed = !entry.running && !entry.success;
    final meta = [
      mcpClockTime(entry.at),
      if (!entry.running)
        if (entry.duration case final duration?)
          mcpCallDuration(l10n, duration),
      if (failed) l10n.mcpActivityFailed(entry.error ?? '?') else ?entry.result,
      if (entry.source != mcpExternalCaller) l10n.mcpActivityVia(entry.source),
    ].join(' · ');
    return IosListRow(
      key: ValueKey('mcp_audit_${entry.id}'),
      leading: entry.running
          ? const CupertinoActivityIndicator(radius: 9)
          : Icon(
              entry.success ? IosIcons.success : IosIcons.warning,
              size: 20,
              color: entry.success ? colors.online : colors.warning,
            ),
      title: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: mcpToolTitle(entry.tool)),
            if (entry.target case final target?)
              TextSpan(
                text: ' · $target',
                style: TextStyle(color: colors.secondaryLabel),
              ),
          ],
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (entry.summary.isNotEmpty)
            Text(
              entry.summary,
              key: ValueKey('mcp_call_summary_${entry.id}'),
              maxLines: 2,
            ),
          Text(
            meta,
            maxLines: 1,
            style: IosType.footnote.copyWith(color: colors.secondaryLabel),
          ),
        ],
      ),
      monoSubtitle: true,
      value: entry.running
          ? l10n.mcpActivityInProgress
          : entry.success
          ? l10n.done
          : l10n.failed,
    );
  }

  /// Width of the control column of a card [width] wide. Below
  /// [AppBreakpoints.stackedRow] rows stack and a control spans the card.
  static double _controlWidth(double width) => width < AppBreakpoints.stackedRow
      ? width
      : (width * .6).clamp(312.0, 480.0);

  /// Horizontal padding of [_actionStyle].
  static const _actionPadding = 10.0;

  /// Compact icon + text action under a value; full size for a finger.
  ButtonStyle get _actionStyle => ButtonStyle(
    visualDensity: AppDensity.of(context).isCompact
        ? VisualDensity.compact
        : null,
    iconSize: const WidgetStatePropertyAll(16),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: _actionPadding),
    ),
  );

  Widget _serviceCard(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final density = AppDensity.of(context);
    const titleStyle = TextStyle(fontWeight: FontWeight.w600, fontSize: 16);
    final explanation = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A text button has no fill: shifted by its padding, its icon starts
        // at the card's content edge like every label above it.
        Transform.translate(
          offset: Offset(
            Directionality.of(context) == TextDirection.rtl
                ? _actionPadding
                : -_actionPadding,
            0,
          ),
          child: TextButton.icon(
            key: const ValueKey('mcp_copy_explanation'),
            style: _actionStyle,
            onPressed: _copying ? null : _copyExplanation,
            icon: const Icon(Icons.copy_outlined),
            label: Text(l10n.mcpCopyExplanation),
          ),
        ),
        if (_explanationCopied case final copied?)
          _explanationFeedback(context, copied),
      ],
    );
    if (!service.supported) {
      return SettingsCard(
        // Holds a button: keep each control its own a11y node.
        semanticContainer: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.externalAiAccess, style: titleStyle),
            SizedBox(height: density.space4),
            Text(
              l10n.theBrowserAndMobileAppsDont,
              key: const ValueKey('mcp_platform_unavailable'),
            ),
            SizedBox(height: density.space4),
            explanation,
          ],
        ),
      );
    }

    final ready = service.permissionsReady && !service.permissionsLoading;
    final defaultMode = ready ? service.defaultAccess : McpAccessMode.denied;
    final endpoints = service.endpoints;
    final token = service.token;
    final platform = Theme.of(context).platform;
    final startFailed = service.autoStartFailed && !service.running;
    final listenLocked = service.starting || _applying;
    final gap = SizedBox(height: density.space5);
    final sectionGap = SizedBox(height: density.space7);
    Widget problem(String text, String key, {Color? color}) => Padding(
      padding: EdgeInsets.only(top: density.space3),
      child: Text(
        text,
        key: ValueKey(key),
        style: TextStyle(color: color ?? palette.red, height: 1.4),
      ),
    );

    return SettingsCard(
      // Holds fields and buttons: keep each control its own a11y node.
      semanticContainer: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final controlWidth = _controlWidth(constraints.maxWidth);
          Widget row(
            String label,
            Widget control, {
            bool top = false,
            bool namedControl = false,
          }) => _LabeledRow(
            label: label,
            control: control,
            controlWidth: controlWidth,
            top: top,
            namedControl: namedControl,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MergeSemantics(
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l10n.externalAiAccess, style: titleStyle),
                          const SizedBox(height: 2),
                          Text(
                            _statusText(l10n, defaultMode),
                            key: const ValueKey('mcp_status'),
                            style: TextStyle(
                              color: service.running
                                  ? palette.lime
                                  : palette.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    _EdgeSwitch(
                      switchKey: const ValueKey('mcp_toggle'),
                      value: _on,
                      onChanged: _canToggle ? _toggle : null,
                    ),
                  ],
                ),
              ),
              if (startFailed || _canRetry)
                Padding(
                  padding: EdgeInsets.only(top: density.space3),
                  child: Row(
                    children: [
                      if (startFailed)
                        Expanded(
                          child: Text(
                            l10n.mcpAutoStartFailed,
                            key: const ValueKey('mcp_auto_start_failed'),
                            style: TextStyle(color: palette.red, height: 1.4),
                          ),
                        ),
                      if (startFailed && _canRetry) const SizedBox(width: 12),
                      if (_canRetry)
                        OutlinedButton.icon(
                          key: const ValueKey('mcp_retry'),
                          style: _actionStyle,
                          onPressed: _start,
                          icon: const Icon(Icons.refresh),
                          label: Text(l10n.retry),
                        ),
                    ],
                  ),
                ),
              // Only the Android states that differ from "keeps running in
              // the background" are worth a line.
              if (McpListenerLifecycle.installed case final lifecycle?
                  when service.running &&
                      identical(service, McpService.instance) &&
                      platform == TargetPlatform.android)
                if (switch (lifecycle.mode) {
                      McpBackgroundMode.protected
                          when !lifecycle.notificationsVisible =>
                        l10n.mcpAndroidProtectedNoNotification,
                      McpBackgroundMode.foregroundOnly =>
                        l10n.mcpAndroidForegroundOnly,
                      _ => null,
                    }
                    case final status?)
                  problem(
                    status,
                    'mcp_android_lifecycle_status',
                    color: palette.orange,
                  ),
              if (platform == TargetPlatform.iOS)
                problem(
                  l10n.mcpAndroidForegroundOnly,
                  'mcp_ios_foreground_only',
                  color: palette.muted,
                ),
              sectionGap,
              // Desktops: whether MCP outlives the closed window depends on
              // the app's Background Service, changed elsewhere.
              if (background.backgroundSupported &&
                  platform != TargetPlatform.android &&
                  platform != TargetPlatform.iOS) ...[
                _StatusRow(
                  rowKey: const ValueKey('mcp_background_status'),
                  label: l10n.appBackgroundStatusLabel,
                  value: background.background
                      ? l10n.appBackgroundStatusOn
                      : l10n.appBackgroundStatusOff,
                  onTap: _openBackgroundSettings,
                ),
                gap,
              ],
              row(
                l10n.mcpListenScope,
                KeyedSubtree(
                  key: const ValueKey('mcp_bind'),
                  child: _Segments<McpBindMode>(
                    value: _bindMode,
                    enabled: !listenLocked,
                    onChanged: _selectBindMode,
                    options: [
                      for (final MapEntry(key: mode, value: label)
                          in _bindLabels(l10n).entries)
                        (
                          value: mode,
                          key: ValueKey('mcp_bind_${mode.code}'),
                          label: label,
                          icon: null,
                        ),
                    ],
                  ),
                ),
              ),
              if (_bindMode == McpBindMode.custom) ...[
                gap,
                row(
                  l10n.mcpListenAddress,
                  Semantics(
                    label: l10n.mcpListenAddress,
                    child: TextField(
                      key: const ValueKey('mcp_bind_address'),
                      controller: _address,
                      enabled: !listenLocked,
                      keyboardType: TextInputType.visiblePassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp('[0-9a-fA-F:.]'),
                        ),
                        LengthLimitingTextInputFormatter(45),
                      ],
                      textInputAction: TextInputAction.next,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '192.168.1.20',
                      ),
                    ),
                  ),
                  namedControl: true,
                ),
              ],
              gap,
              row(
                l10n.localListeningPort,
                Semantics(
                  label: l10n.localListeningPort,
                  child: TextField(
                    key: const ValueKey('mcp_port'),
                    controller: _port,
                    enabled: !listenLocked,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textInputAction: TextInputAction.done,
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                namedControl: true,
              ),
              if (_chosenBind?.exposed ??
                  _bindMode != McpBindMode.loopback) ...[
                gap,
                _Notice(
                  key: const ValueKey('mcp_bind_warning'),
                  icon: Icons.warning_amber_rounded,
                  color: palette.orange,
                  text: l10n.mcpListenExposedWarning,
                ),
              ],
              if (_error case final error?) problem(error, 'mcp_error'),
              if (_listenChanged) ...[
                gap,
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton(
                    key: const ValueKey('mcp_apply_listen'),
                    onPressed: _applying ? null : _applyListen,
                    child: Text(l10n.apply),
                  ),
                ),
              ],
              if (endpoints.isNotEmpty) ...[
                sectionGap,
                row(
                  l10n.address,
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, url) in endpoints.indexed)
                        Padding(
                          padding: EdgeInsets.only(
                            top: index == 0 ? 0 : density.space3,
                          ),
                          child: _CodeWell(
                            child: SelectableText(
                              url.toString(),
                              key: index == 0
                                  ? const ValueKey('mcp_endpoint')
                                  : ValueKey('mcp_endpoint_$index'),
                              style: _codeStyle(context),
                            ),
                          ),
                        ),
                    ],
                  ),
                  top: true,
                ),
                if (platform == TargetPlatform.android &&
                    service.bind.mode == McpBindMode.loopback)
                  _AndroidForwardingHint(port: endpoints.first.port),
              ],
              if (token != null || service.running) ...[
                endpoints.isEmpty ? sectionGap : gap,
                row(
                  l10n.mcpAccessToken,
                  Column(
                    key: const ValueKey('mcp_token_section'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (token != null) ...[
                        _CodeWell(
                          child: SelectableText(
                            token,
                            key: const ValueKey('mcp_token'),
                            style: _codeStyle(context),
                          ),
                        ),
                        SizedBox(height: density.space4),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (service.running)
                            OutlinedButton.icon(
                              key: const ValueKey('mcp_copy_configuration'),
                              style: _actionStyle,
                              onPressed: _copying ? null : _copyConfiguration,
                              icon: const Icon(Icons.copy),
                              label: Text(
                                _copied ? l10n.copied : l10n.mcpCopyConfig,
                              ),
                            ),
                          if (token != null) ...[
                            OutlinedButton.icon(
                              key: const ValueKey('mcp_copy_token'),
                              style: _actionStyle,
                              onPressed: _copying ? null : _copyToken,
                              icon: const Icon(Icons.copy),
                              label: Text(
                                _tokenCopied
                                    ? l10n.mcpTokenCopied
                                    : l10n.copyToken,
                              ),
                            ),
                            OutlinedButton.icon(
                              key: const ValueKey('mcp_reset_token'),
                              style: _actionStyle,
                              onPressed: _canResetToken ? _resetToken : null,
                              icon: const Icon(Icons.refresh),
                              label: Text(l10n.mcpResetToken),
                            ),
                          ],
                        ],
                      ),
                      if (token != null && !service.tokenSaved)
                        problem(
                          l10n.mcpAccessTokenNotSaved,
                          'mcp_token_hint',
                          color: palette.orange,
                        ),
                      if (_tokenError case final error?)
                        problem(error, 'mcp_token_error'),
                      if (_copyError case final error?)
                        problem(error, 'mcp_copy_error'),
                    ],
                  ),
                  top: true,
                ),
              ],
              gap,
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: explanation,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _machineAccessCard(BuildContext context) {
    final l10n = context.l10n;
    final loading = service.permissionsLoading;
    final ready = service.permissionsReady && !loading;
    final defaultMode = service.defaultAccess;
    final hosts = ready ? service.permissionHosts : const <HostRecord>[];
    // Only offered where hostless local console sessions can exist.
    final localDevice = ready && service.localDeviceAccessApplicable;
    final customized =
        (localDevice &&
                service.accessOverrideForHost(mcpLocalDeviceHostId) != null
            ? 1
            : 0) +
        hosts.where((h) => service.accessOverrideForHost(h.id) != null).length;
    final query = _query.text.trim().toLowerCase();
    final matching = query.isEmpty
        ? hosts
        : hosts.where((h) => _hostMatches(h, query)).toList();
    final shown = matching.take(_visibleMachines).toList();
    final hidden = matching.length - shown.length;
    final muted = TextStyle(
      color: context.palette.muted,
      fontSize: 12,
      height: 1.5,
    );

    return SettingsCard(
      key: const ValueKey('mcp_machine_access'),
      // Holds fields and buttons: keep each control its own a11y node.
      semanticContainer: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.mcpMachineAccessTitle,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
          ),
          if (loading)
            Padding(
              key: const ValueKey('mcp_access_loading'),
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(l10n.mcpAccessLoading)),
                ],
              ),
            )
          else if (!ready)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: _Notice(
                key: const ValueKey('mcp_access_unavailable'),
                icon: Icons.lock_outline,
                color: context.palette.orange,
                text: l10n.mcpAccessUnavailable,
              ),
            ),
          if (_accessError != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: _Notice(
                key: const ValueKey('mcp_access_error'),
                icon: Icons.error_outline,
                color: context.palette.red,
                text: _accessError!,
              ),
            ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) => _LabeledRow(
              label: l10n.mcpDefaultAccessTitle,
              controlWidth: _controlWidth(constraints.maxWidth),
              control: _Segments<McpAccessMode>(
                // Nothing is chosen until the policy is known.
                value: ready ? defaultMode : null,
                enabled: ready && !_defaultPending,
                onChanged: (mode) {
                  if (ready && !_defaultPending) _setDefault(mode);
                },
                options: [
                  for (final mode in McpAccessMode.values)
                    (
                      value: mode,
                      key: ValueKey('mcp_default_access_${mode.name}'),
                      label: mcpAccessModeLabel(l10n, mode),
                      icon: mcpAccessModeIcon(mode),
                    ),
                ],
              ),
            ),
          ),
          if (service.passwordExportSupported)
            appSwitchListTile(
              context,
              key: const ValueKey('mcp_password_export_toggle'),
              contentPadding: EdgeInsets.zero,
              secondary: Icon(
                service.passwordExportEnabled
                    ? Icons.warning_amber_rounded
                    : Icons.password_outlined,
                color: service.passwordExportEnabled ? context.palette.red : null,
              ),
              title: Text(l10n.mcpPasswordExportTitle),
              subtitle: Text(
                service.passwordExportEnabled
                    ? l10n.mcpPasswordExportOn
                    : l10n.mcpPasswordExportOff,
                style: service.passwordExportEnabled
                    ? muted.copyWith(color: context.palette.red)
                    : muted,
              ),
              value: service.passwordExportEnabled,
              onChanged: ready && !_passwordExportPending
                  ? _setPasswordExport
                  : null,
            ),
          if (ready) ...[
            // A gap, not a rule, opens the per-machine section.
            const SizedBox(height: 28),
            Text(
              l10n.mcpPerMachineTitle,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              l10n.mcpCustomizedCount(customized),
              key: const ValueKey('mcp_customized_count'),
              style: muted,
            ),
            const SizedBox(height: 12),
            if (localDevice)
              _machineRow(
                context,
                id: mcpLocalDeviceHostId,
                name: l10n.mcpLocalDeviceName,
                icon: switch (Theme.of(context).platform) {
                  TargetPlatform.android => Icons.phone_android_outlined,
                  TargetPlatform.iOS => Icons.phone_iphone_outlined,
                  _ => Icons.computer_outlined,
                },
              ),
            if (hosts.length > 6) ...[
              const SizedBox(height: 12),
              TextField(
                textAlignVertical: TextAlignVertical.center,
                key: const ValueKey('mcp_machine_search'),
                controller: _query,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: l10n.mcpSearchMachines,
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (_) => setState(
                  () => _visibleMachines = McpSettingsPanel.machinePageSize,
                ),
              ),
            ],
            if (hosts.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(l10n.mcpNoSavedMachines, style: muted),
              )
            else if (matching.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  l10n.mcpNoMachinesMatch(_query.text.trim()),
                  key: const ValueKey('mcp_machine_no_match'),
                  style: muted,
                ),
              ),
            for (final host in shown)
              _machineRow(
                context,
                id: host.id,
                name: host.name.isEmpty ? host.address : host.name,
                detail: _hostDetail(host),
                icon: Icons.dns_outlined,
              ),
            if (hidden > 0)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('mcp_machine_show_more'),
                  onPressed: () => setState(
                    () => _visibleMachines += McpSettingsPanel.machinePageSize,
                  ),
                  icon: const Icon(Icons.expand_more),
                  label: Text(l10n.mcpShowMoreMachines(hidden)),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// Whether [host] matches the search [query]: its name, address or the
  /// username of any of its protocols.
  static bool _hostMatches(HostRecord host, String query) =>
      host.name.toLowerCase().contains(query) ||
      host.address.toLowerCase().contains(query) ||
      host.endpoints.any(
        (endpoint) => endpoint.username.toLowerCase().contains(query),
      );

  /// One row per Host, whatever it offers: a multi-protocol Host lists its
  /// protocols (default first) with its address, since one access setting
  /// covers them all.
  static String _hostDetail(HostRecord host) {
    if (host.isMultiProtocol) {
      final protocols = host.protocols
          .map((protocol) => protocol.name.toUpperCase())
          .join(' / ');
      return '$protocols · ${host.address}';
    }
    final user = host.username.isEmpty ? '' : '${host.username}@';
    return '${host.protocol.name.toUpperCase()} · $user${host.endpoint}';
  }

  Widget _machineRow(
    BuildContext context, {
    required String id,
    required String name,
    String? detail,
    required IconData icon,
  }) {
    final l10n = context.l10n;
    final override = service.accessOverrideForHost(id);
    final effective = service.effectiveAccessForHost(id);
    final pending = _pendingHosts.contains(id);
    final defaultLabel = mcpAccessModeLabel(l10n, service.defaultAccess);
    String choiceLabel(_HostChoice choice) => choice.mode == null
        ? l10n.mcpHostUseDefault(defaultLabel)
        : mcpAccessModeLabel(l10n, choice.mode!);

    final dropdown = Semantics(
      label: l10n.mcpHostAccessFor(name),
      child: DropdownButtonFormField<_HostChoice>(
        borderRadius: dropdownRadius(context),
        key: ValueKey('mcp_host_access_$id'),
        initialValue: _HostChoice.of(override),
        isExpanded: true,
        isDense: true,
        decoration: InputDecoration(
          prefixIcon: Icon(mcpAccessModeIcon(effective), size: 18),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 36,
            minHeight: 36,
          ),
        ),
        items: [
          for (final choice in _HostChoice.values)
            DropdownMenuItem(
              value: choice,
              child: Text(
                choiceLabel(choice),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: pending
            ? null
            : (choice) {
                if (choice != null) _setHost(id, choice.mode);
              },
      ),
    );

    return Padding(
      key: ValueKey('mcp_host_row_$id'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ResponsiveControlRow(
        leading: Icon(icon, size: 20, color: context.palette.muted),
        label: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
                if (override != null) ...[
                  const SizedBox(width: 6),
                  _Tag(
                    key: ValueKey('mcp_host_custom_$id'),
                    text: l10n.mcpHostCustom,
                  ),
                ],
              ],
            ),
            if (detail != null)
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.palette.muted, fontSize: 12),
              ),
          ],
        ),
        // Keyed by the stored override (and failed-save epoch) so an
        // external change or a rejected save resets the field to the value
        // actually in effect.
        control: KeyedSubtree(
          key: ValueKey('mcp_host_choice_${id}_${override?.name}_$_resetEpoch'),
          child: dropdown,
        ),
      ),
    );
  }

  Widget _auditCard(BuildContext context) => SettingsCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.recentCalls,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (service.audit.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(context.l10n.noCallsYet),
          ),
        if (service.audit.isNotEmpty) const SizedBox(height: 6),
        for (final entry in service.audit.take(10))
          McpCallTile(
            key: ValueKey('mcp_audit_${entry.id}'),
            entry: entry,
            padding: const EdgeInsets.symmetric(vertical: 8),
          ),
      ],
    ),
  );
}

class _AndroidForwardingHint extends StatelessWidget {
  const _AndroidForwardingHint({required this.port});
  final int port;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.mcpAndroidForwardingHint,
          style: TextStyle(
            color: context.palette.muted,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: context.palette.codeBackground,
            borderRadius: BorderRadius.circular(_wellRadius(context)),
          ),
          child: SelectableText(
            'adb forward tcp:$port tcp:$port',
            key: const ValueKey('mcp_android_forward_command'),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: context.palette.codeText,
            ),
          ),
        ),
      ],
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.color,
    required this.text,
    super.key,
  });
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 18, color: color),
      const SizedBox(width: 8),
      Expanded(
        child: Text(text, style: TextStyle(color: color, height: 1.4)),
      ),
    ],
  );
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text, super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    if (isIosPhone(context)) {
      final colors = IosColors.of(context);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(
          color: colors.tint.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          text,
          style: IosType.caption1.copyWith(
            fontSize: 11,
            color: colors.tint,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: context.palette.accentText.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusSm),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, color: context.palette.accentText),
      ),
    );
  }
}

/// A label on the left and its control in a column of [controlWidth] at the
/// right edge, so the controls of one card line up; stacked, with the
/// control spanning the card, where the card is narrow.
class _LabeledRow extends StatelessWidget {
  const _LabeledRow({
    required this.label,
    required this.control,
    required this.controlWidth,
    this.top = false,
    this.namedControl = false,
  });

  final String label;
  final Widget control;
  final double controlWidth;

  /// The control is taller than a line (a value with actions under it): the
  /// label sits beside its first line instead of its middle.
  final bool top;

  /// The control carries [label] as its own accessible name, so the visible
  /// label is not announced a second time.
  final bool namedControl;

  @override
  Widget build(BuildContext context) {
    final Widget text = namedControl
        ? ExcludeSemantics(child: Text(label))
        : Text(label);
    if (!top) {
      return ResponsiveControlRow(
        label: text,
        control: control,
        controlWidth: controlWidth,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < AppBreakpoints.stackedRow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [text, const SizedBox(height: 8), control],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              // Level with the first line of text in a code well.
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: text,
              ),
            ),
            const SizedBox(width: 16),
            SizedBox(width: controlWidth, child: control),
          ],
        );
      },
    );
  }
}

/// A [Switch] whose track ends at the right edge of its box, level with the
/// fields and wells under it (the Material switch keeps 4 px around it).
class _EdgeSwitch extends StatelessWidget {
  const _EdgeSwitch({
    required this.switchKey,
    required this.value,
    required this.onChanged,
  });

  final Key switchKey;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: Offset(Directionality.of(context) == TextDirection.rtl ? -4 : 4, 0),
    child: Switch(key: switchKey, value: value, onChanged: onChanged),
  );
}

/// One on/off setting: its name, and a switch at the right edge.
/// A label, its current value and a chevron: opens where the value is
/// changed.
class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.rowKey,
    required this.label,
    required this.value,
    required this.onTap,
  });

  final Key rowKey;
  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: InkWell(
          key: rowKey,
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: AppDensity.of(context).controlHeight + 8,
            ),
            child: Row(
              children: [
                Expanded(child: Text(label)),
                const SizedBox(width: 12),
                Text(value, style: TextStyle(color: palette.muted)),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 20, color: palette.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A sliding segmented control on the app's surfaces: one filled track, the
/// chosen segment an accent block that slides to the next choice. No lines
/// between segments, corners concentric with the track, and labels may wrap
/// to a second line where a phone leaves a segment little room.
class _Segments<T extends Object> extends StatelessWidget {
  const _Segments({
    required this.value,
    required this.options,
    required this.onChanged,
    this.enabled = true,
  });

  /// The chosen option; null shows none.
  final T? value;
  final List<({T value, Key key, String label, IconData? icon})> options;
  final ValueChanged<T> onChanged;
  final bool enabled;

  /// Space between the track's edge and the block inside it.
  static const _inset = 3.0;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    final style = Theme.of(context).textTheme.labelLarge;
    final radius = density.radiusMd;
    final blockRadius = BorderRadius.circular(concentricRadius(radius, _inset));
    final chosen = options.indexWhere((option) => option.value == value);
    return LayoutBuilder(
      builder: (context, constraints) {
        // An icon only where the label still fits beside it.
        final icons = constraints.maxWidth / options.length >= 112;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: palette.fill,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Padding(
            padding: const EdgeInsets.all(_inset),
            child: Stack(
              children: [
                if (chosen >= 0)
                  Positioned.fill(
                    child: AnimatedAlign(
                      duration: AppMotion.duration(
                        context,
                        MotionDurations.standard,
                      ),
                      curve: MotionCurves.move,
                      alignment: AlignmentDirectional(
                        options.length < 2
                            ? 0
                            : 2 * chosen / (options.length - 1) - 1,
                        0,
                      ),
                      child: FractionallySizedBox(
                        widthFactor: 1 / options.length,
                        heightFactor: 1,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: enabled
                                ? palette.accentContainer
                                : palette.fill,
                            borderRadius: blockRadius,
                          ),
                        ),
                      ),
                    ),
                  ),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final option in options)
                        Expanded(
                          child: _segment(
                            option,
                            style,
                            radius: blockRadius,
                            minHeight: density.isCompact
                                ? density.controlHeight - 2 * _inset
                                : 48,
                            icons: icons,
                            color: !enabled
                                ? palette.muted.withValues(alpha: .5)
                                : option.value == value
                                ? palette.onAccentContainer
                                : palette.text,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _segment(
    ({T value, Key key, String label, IconData? icon}) option,
    TextStyle? style, {
    required BorderRadius radius,
    required double minHeight,
    required bool icons,
    required Color color,
  }) {
    final selected = option.value == value;
    return Semantics(
      key: option.key,
      button: true,
      enabled: enabled,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        borderRadius: radius,
        onTap: enabled
            ? () {
                if (!selected) onChanged(option.value);
              }
            : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icons)
                  if (option.icon case final icon?) ...[
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 6),
                  ],
                Flexible(
                  child: WholeWords(
                    child: Text(
                      option.label,
                      textAlign: TextAlign.center,
                      style: style?.copyWith(
                        color: color,
                        height: 1.2,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A value to read or copy (an address, the token) in a monospace well.
class _CodeWell extends StatelessWidget {
  const _CodeWell({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: context.palette.codeBackground,
      borderRadius: BorderRadius.circular(_wellRadius(context)),
    ),
    child: child,
  );
}

TextStyle _codeStyle(BuildContext context) => TextStyle(
  fontFamily: 'monospace',
  fontSize: 13,
  color: context.palette.codeText,
);

/// Corner radius of a code well inside a settings card: concentric with the
/// card, never below the control radius.
double _wellRadius(BuildContext context) {
  final density = AppDensity.of(context);
  return SurfaceScope.concentric(
    context,
    fallback: density.radiusMd,
    floor: density.radiusMd,
  );
}
