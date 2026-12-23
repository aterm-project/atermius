// Settings › Remote Access & Security (design §12): four plain cards —
// Remote access, PIN, Sessions, Startup — with status lines and one-line
// warnings only. The controller re-checks every dependency rule, so MCP or
// scripts cannot bypass them; this page only mirrors them.
import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../l10n/l10n.dart';
import '../platform/app_background.dart';
import '../remote_access/contracts.dart';
import '../remote_access/core/remote_access_controller.dart'
    show sanitizeRemoteDeviceName;
import '../remote_access/core/remote_access_l10n.dart';
import 'app_density.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'remote_access_pin_dialogs.dart';
import 'remote_access_sessions_view.dart';
import 'settings_scaffold.dart';

/// Section id of Settings › Remote Access & Security. The MCP page's
/// Background row opens it.
const remoteAccessSettingsSectionId = 'remote-access';

/// The iPhone settings list value: On/Off from Remote Access.
String remoteAccessSettingsSummary(
  AppLocalizations l10n,
  RemoteAccessSettingsApi api,
) => api.available && api.remoteAccessEnabled
    ? l10n.remoteAccessSettingsSummaryOn
    : l10n.remoteAccessSettingsSummaryOff;

/// The account workspace's section body. The shell wraps it in
/// `McpUiProtected`.
class RemoteAccessSettingsPanel extends StatelessWidget {
  const RemoteAccessSettingsPanel({
    required this.app,
    this.background,
    super.key,
  });

  final AppController app;

  /// Defaults to [AppBackgroundController.instance].
  final AppBackgroundSettingsApi? background;

  @override
  Widget build(BuildContext context) => RemoteAccessSettingsView(
    remoteAccess: app.remoteAccess,
    background: background,
  );
}

/// The cards of the section. Without [remoteAccess] (a local profile) only
/// the Startup card is shown.
class RemoteAccessSettingsView extends StatefulWidget {
  const RemoteAccessSettingsView({
    this.remoteAccess,
    this.background,
    super.key,
  });

  final RemoteAccessSettingsApi? remoteAccess;

  /// Defaults to [AppBackgroundController.instance].
  final AppBackgroundSettingsApi? background;

  @override
  State<RemoteAccessSettingsView> createState() =>
      _RemoteAccessSettingsViewState();
}

class _RemoteAccessSettingsViewState extends State<RemoteAccessSettingsView> {
  final _deviceName = TextEditingController();
  String? _shownName;
  String? _nameError;
  bool _busy = false;
  bool _startupBusy = false;
  Timer? _lockRefresh;

  RemoteAccessSettingsApi? get _api => widget.remoteAccess;

  AppBackgroundSettingsApi get _background =>
      widget.background ?? AppBackgroundController.instance;

  @override
  void initState() {
    super.initState();
    _api?.addListener(_onApiChanged);
    _syncName();
  }

  @override
  void didUpdateWidget(RemoteAccessSettingsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.remoteAccess, widget.remoteAccess)) {
      oldWidget.remoteAccess?.removeListener(_onApiChanged);
      widget.remoteAccess?.addListener(_onApiChanged);
      _shownName = null;
      _syncName();
    }
  }

  @override
  void dispose() {
    _api?.removeListener(_onApiChanged);
    _lockRefresh?.cancel();
    _deviceName.dispose();
    super.dispose();
  }

  void _onApiChanged() => _syncName();

  /// Shows the saved name, unless the user is editing the field.
  void _syncName() {
    final api = _api;
    if (api == null) return;
    final saved = api.deviceName;
    if (saved == _shownName) return;
    final editing = _shownName != null && _deviceName.text != _shownName;
    _shownName = saved;
    if (!editing) _deviceName.text = saved;
  }

  // -------------------------------------------------------------------------
  // Actions

  /// Runs [body] with this page busy; failures become an error notice.
  Future<void> _run(Future<void> Function() body) async {
    if (_busy) return;
    final notices = AppNotices.maybeOf(context);
    final l10n = context.l10n;
    setState(() => _busy = true);
    try {
      await body();
    } on Object catch (error) {
      notices?.show(
        remoteAccessErrorText(error, l10n: l10n),
        tone: AppNoticeTone.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setRemoteAccess(RemoteAccessSettingsApi api, bool on) async {
    await api.setRemoteAccessEnabled(on);
    // §7.2: turning it on with the PIN off offers to set one (skippable).
    if (on && mounted && api.remoteAccessEnabled && !api.pinStatus.enabled) {
      await showRemotePinSetDialog(context, api, skippable: true);
    }
  }

  Future<void> _togglePin(RemoteAccessSettingsApi api, bool on) async {
    final notices = AppNotices.maybeOf(context);
    final l10n = context.l10n;
    final done = on
        ? await showRemotePinSetDialog(context, api)
        : await showRemotePinDisableDialog(context, api);
    if (done) {
      notices?.show(on ? l10n.remotePinSetDone : l10n.remotePinDisabledDone);
    }
  }

  Future<void> _changePin(RemoteAccessSettingsApi api) async {
    final notices = AppNotices.maybeOf(context);
    final l10n = context.l10n;
    if (await showRemotePinChangeDialog(context, api)) {
      notices?.show(l10n.remotePinChangedDone);
    }
  }

  Future<void> _resetPin(RemoteAccessSettingsApi api) async {
    final notices = AppNotices.maybeOf(context);
    final l10n = context.l10n;
    if (await showRemotePinResetDialog(context, api)) {
      notices?.show(l10n.remotePinResetDone);
    }
  }

  bool _validName(String value) {
    final cleaned = sanitizeRemoteDeviceName(value);
    return cleaned != null && cleaned == value.trim();
  }

  Future<void> _saveName(RemoteAccessSettingsApi api) async {
    final value = _deviceName.text;
    final l10n = context.l10n;
    if (!_validName(value)) {
      setState(() => _nameError = l10n.remoteAccessSettingsDeviceNameInvalid);
      return;
    }
    final notices = AppNotices.maybeOf(context);
    await _run(() async {
      try {
        await api.setDeviceName(value.trim());
      } on FormatException {
        if (mounted) {
          setState(
            () => _nameError = l10n.remoteAccessSettingsDeviceNameInvalid,
          );
        }
        return;
      }
      _shownName = null;
      _syncName();
      notices?.show(l10n.remoteAccessSettingsDeviceNameSaved);
    });
  }

  Future<void> _setStartup(
    Future<bool> Function() change,
    String failed,
  ) async {
    if (_startupBusy) return;
    final notices = AppNotices.maybeOf(context);
    setState(() => _startupBusy = true);
    var ok = false;
    try {
      ok = await change();
    } on Object {
      ok = false;
    } finally {
      if (mounted) setState(() => _startupBusy = false);
    }
    if (!ok) notices?.show(failed, tone: AppNoticeTone.error);
  }

  // -------------------------------------------------------------------------
  // Build

  bool _foregroundOnly(RemoteAccessSettingsApi api) =>
      api.foregroundOnly ||
      (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          !_background.background);

  (String, Color) _status(BuildContext context, RemoteAccessSettingsApi api) {
    final l10n = context.l10n;
    final palette = context.palette;
    if (!api.available) {
      final text = switch (api.unavailableReason) {
        RemoteErrorCode.disabled => l10n.remoteAccessSettingsStatusNoServer,
        RemoteErrorCode.platformUnsupported =>
          l10n.remoteAccessSettingsStatusUnsupported,
        final String reason => remoteAccessErrorText(reason, l10n: l10n),
        null => l10n.remoteAccessSettingsStatusUnsupported,
      };
      return (text, palette.muted);
    }
    return switch (api.connectionState) {
      RemoteAccessConnectionState.off => (
        l10n.remoteAccessSettingsStatusOff,
        palette.muted,
      ),
      RemoteAccessConnectionState.unavailable => (
        l10n.remoteAccessSettingsStatusUnsupported,
        palette.muted,
      ),
      RemoteAccessConnectionState.locked => (
        l10n.remoteAccessSettingsStatusLocked,
        palette.orange,
      ),
      RemoteAccessConnectionState.connecting => (
        l10n.remoteAccessSettingsStatusConnecting,
        palette.muted,
      ),
      RemoteAccessConnectionState.online => (
        l10n.remoteAccessSettingsStatusOnline,
        palette.lime,
      ),
      RemoteAccessConnectionState.offline => (
        l10n.remoteAccessSettingsStatusOffline,
        palette.orange,
      ),
    };
  }

  Widget _line(
    BuildContext context,
    String text, {
    required Key key,
    Color? color,
    IconData? icon,
  }) {
    final tone = color ?? context.palette.muted;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        key: key,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: tone),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(text, style: TextStyle(color: tone, height: 1.4)),
          ),
        ],
      ),
    );
  }

  Widget _remoteCard(BuildContext context, RemoteAccessSettingsApi api) {
    final l10n = context.l10n;
    final palette = context.palette;
    final density = AppDensity.of(context);
    final available = api.available;
    final locked = api.connectionState == RemoteAccessConnectionState.locked;
    final on = available && api.remoteAccessEnabled;
    final (status, statusColor) = _status(context, api);
    final name = _deviceName.text;
    final canSave =
        available &&
        !_busy &&
        name.trim() != api.deviceName &&
        name.trim().isNotEmpty;
    return SettingsCard(
      // Holds a field and buttons: keep each control its own a11y node.
      semanticContainer: false,
      child: Column(
        key: const ValueKey('remote_access_card'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          appSwitchListTile(
            context,
            key: const ValueKey('remote_access_toggle'),
            contentPadding: EdgeInsets.zero,
            value: on,
            onChanged: available && !locked && !_busy
                ? (value) => unawaited(_run(() => _setRemoteAccess(api, value)))
                : null,
            title: Text(l10n.remoteAccessSettingsRemoteAccess),
            subtitle: Text(
              status,
              key: const ValueKey('remote_access_status'),
              style: TextStyle(color: statusColor),
            ),
          ),
          if (on && _foregroundOnly(api))
            _line(
              context,
              l10n.remoteAccessSettingsForegroundOnly,
              key: const ValueKey('remote_access_foreground_only'),
            ),
          if (on && !api.pinStatus.enabled)
            _line(
              context,
              l10n.remoteAccessSettingsPinOffWarning,
              key: const ValueKey('remote_access_pin_off_warning'),
              color: palette.orange,
              icon: Icons.warning_amber_rounded,
            ),
          if (available) ...[
            SizedBox(height: density.space3),
            appSwitchListTile(
              context,
              key: const ValueKey('remote_access_session_sync'),
              contentPadding: EdgeInsets.zero,
              // Remote Access off forces it off (I8).
              value: on && api.sessionSyncEnabled,
              onChanged: on && !locked && !_busy
                  ? (value) =>
                        unawaited(_run(() => api.setSessionSyncEnabled(value)))
                  : null,
              title: Text(l10n.remoteAccessSettingsSessionSync),
            ),
            SizedBox(height: density.space5),
            LayoutBuilder(
              builder: (context, constraints) {
                final field = TextField(
                  key: const ValueKey('remote_access_device_name'),
                  controller: _deviceName,
                  enabled: !_busy,
                  inputFormatters: [
                    FilteringTextInputFormatter.deny(
                      RegExp(r'[\u0000-\u001f\u007f-\u009f]'),
                    ),
                    LengthLimitingTextInputFormatter(64),
                  ],
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: l10n.remoteAccessSettingsDeviceName,
                    errorText: _nameError,
                  ),
                  onChanged: (_) => setState(() => _nameError = null),
                  onSubmitted: canSave ? (_) => _saveName(api) : null,
                );
                final save = OutlinedButton(
                  key: const ValueKey('remote_access_device_name_save'),
                  onPressed: canSave ? () => unawaited(_saveName(api)) : null,
                  child: Text(l10n.save),
                );
                if (constraints.maxWidth < 320) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [field, const SizedBox(height: 8), save],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: field),
                    const SizedBox(width: 12),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: save,
                    ),
                  ],
                );
              },
            ),
            if (api.keyFingerprint.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: SelectableText(
                  l10n.remoteAccessSettingsKeyFingerprint(api.keyFingerprint),
                  key: const ValueKey('remote_access_key_fingerprint'),
                  style: TextStyle(color: palette.muted, fontSize: 12.5),
                ),
              ),
          ],
        ],
      ),
    );
  }

  String _pinStatusText(
    BuildContext context,
    RemotePinStatus pin,
    DateTime now,
  ) {
    final l10n = context.l10n;
    switch (pin.state) {
      case RemotePinState.off:
        return l10n.remoteAccessSettingsPinStatusOff;
      case RemotePinState.on:
        return l10n.remoteAccessSettingsPinStatusOn;
      case RemotePinState.hardLocked:
        return l10n.remoteAccessSettingsPinStatusHardLocked;
      case RemotePinState.locked:
        final until = pin.lockedUntil;
        if (until == null || !until.isAfter(now)) {
          return l10n.remoteAccessSettingsPinStatusOn;
        }
        _scheduleLockRefresh(until.difference(now));
        final time = MaterialLocalizations.of(context).formatTimeOfDay(
          TimeOfDay.fromDateTime(until.toLocal()),
          alwaysUse24HourFormat:
              MediaQuery.maybeOf(context)?.alwaysUse24HourFormat ?? false,
        );
        return l10n.remoteAccessSettingsPinStatusLockedUntil(time);
    }
  }

  /// A lock ends by time alone: rebuild when it does.
  void _scheduleLockRefresh(Duration after) {
    if (_lockRefresh?.isActive ?? false) return;
    _lockRefresh = Timer(after + const Duration(milliseconds: 50), () {
      if (mounted) setState(() {});
    });
  }

  Widget _pinCard(BuildContext context, RemoteAccessSettingsApi api) {
    final l10n = context.l10n;
    final palette = context.palette;
    final density = AppDensity.of(context);
    final pin = api.pinStatus;
    final now = clock.now();
    final enabled = pin.enabled;
    return SettingsCard(
      semanticContainer: false,
      child: Column(
        key: const ValueKey('remote_pin_card'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          appSwitchListTile(
            context,
            key: const ValueKey('remote_pin_toggle'),
            contentPadding: EdgeInsets.zero,
            value: enabled,
            onChanged: _busy
                ? null
                : (value) => unawaited(_run(() => _togglePin(api, value))),
            title: Text(l10n.remoteAccessSettingsPinProtection),
            subtitle: Text(
              _pinStatusText(context, pin, now),
              key: const ValueKey('remote_pin_status'),
              style: TextStyle(
                color:
                    pin.state == RemotePinState.hardLocked ||
                        (pin.state == RemotePinState.locked &&
                            (pin.lockedUntil?.isAfter(now) ?? false))
                    ? palette.orange
                    : palette.muted,
              ),
            ),
          ),
          // I5: always shown while the PIN is on.
          if (enabled)
            _line(
              context,
              l10n.remoteAccessSettingsPinWebWarning,
              key: const ValueKey('remote_pin_web_warning'),
              color: palette.orange,
              icon: Icons.warning_amber_rounded,
            ),
          SizedBox(height: density.space4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                key: const ValueKey('remote_pin_change'),
                onPressed:
                    enabled && pin.state != RemotePinState.hardLocked && !_busy
                    ? () => unawaited(_run(() => _changePin(api)))
                    : null,
                child: Text(l10n.remoteAccessSettingsChangePin),
              ),
              OutlinedButton(
                key: const ValueKey('remote_pin_reset'),
                onPressed: enabled && !_busy
                    ? () => unawaited(_run(() => _resetPin(api)))
                    : null,
                child: Text(l10n.remoteAccessSettingsResetPin),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _startupCard(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final background = _background;
    final note = switch (background.platformNote) {
      'ios_foreground_only' => (
        l10n.remoteAccessSettingsForegroundOnly,
        palette.muted,
      ),
      'web_unsupported' => (
        l10n.remoteAccessSettingsBrowserUnsupported,
        palette.muted,
      ),
      'android_notification_required' => (
        l10n.remoteAccessSettingsAndroidNotifications,
        palette.orange,
      ),
      _ when !background.backgroundSupported => (
        l10n.remoteAccessSettingsStartupUnavailable,
        palette.muted,
      ),
      _ => null,
    };
    // Neither switch ever touches Remote Access (I7).
    return SettingsCard(
      semanticContainer: false,
      child: Column(
        key: const ValueKey('remote_access_startup_card'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.remoteAccessSettingsStartup,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
          ),
          appSwitchListTile(
            context,
            key: const ValueKey('remote_access_background'),
            contentPadding: EdgeInsets.zero,
            value: background.background,
            onChanged: background.backgroundSupported && !_startupBusy
                ? (value) => unawaited(
                    _setStartup(
                      () => background.setBackground(value),
                      l10n.remoteAccessSettingsBackgroundFailed,
                    ),
                  )
                : null,
            title: Text(l10n.remoteAccessSettingsBackground),
          ),
          appSwitchListTile(
            context,
            key: const ValueKey('remote_access_auto_start'),
            contentPadding: EdgeInsets.zero,
            // Auto Start needs Background Service (I7).
            value: background.background && background.autoStart,
            onChanged:
                background.background &&
                    background.autoStartSupported &&
                    !_startupBusy
                ? (value) => unawaited(
                    _setStartup(
                      () => background.setAutoStart(value),
                      l10n.remoteAccessSettingsAutoStartFailed,
                    ),
                  )
                : null,
            title: Text(l10n.remoteAccessSettingsAutoStart),
          ),
          if (note case (final text, final color))
            _line(
              context,
              text,
              key: const ValueKey('remote_access_startup_note'),
              color: color,
              icon: color == palette.orange
                  ? Icons.warning_amber_rounded
                  : null,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final api = _api;
    return ListenableBuilder(
      listenable: Listenable.merge([?api, _background]),
      builder: (context, _) {
        final on = api != null && api.available && api.remoteAccessEnabled;
        final locked =
            api?.connectionState == RemoteAccessConnectionState.locked;
        return SettingsCards(
          key: const ValueKey('remote_access_settings'),
          children: [
            if (api != null) _remoteCard(context, api),
            if (api != null && api.available) _pinCard(context, api),
            if (on) RemoteAccessSessionsView(api: api, enabled: !locked),
            // An iPhone or iPad app has no background service or start at
            // login: there is nothing to switch.
            if (kIsWeb || Theme.of(context).platform != TargetPlatform.iOS)
              _startupCard(context),
          ],
        );
      },
    );
  }
}
