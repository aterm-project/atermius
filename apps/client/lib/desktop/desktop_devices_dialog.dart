import 'dart:async';

import 'package:flutter/material.dart';

import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../ui/app_density.dart';
import '../ui/app_notice.dart';
import '../ui/app_motion.dart';
import 'desktop_devices.dart';
import 'desktop_session.dart';
import 'rdp_features.dart';
import 'rdp_settings.dart';

/// Whether this session can share devices at all: an RDP connection of this
/// device's own engine, or one that lists devices itself (a moved tab).
bool desktopDevicesShown(DesktopSession session) =>
    session.devices.live ||
    session.protocol == HostProtocol.rdp &&
        session.isDirect &&
        !session.devices.unsupported;

String desktopUsbBlockReason(AppLocalizations l10n, DesktopUsbBlock block) =>
    switch (block) {
      DesktopUsbBlock.none => '',
      DesktopUsbBlock.systemDriver => l10n.desktopUsbSystemDriver,
      DesktopUsbBlock.input => l10n.desktopUsbInput,
      DesktopUsbBlock.hub => l10n.desktopUsbHub,
      DesktopUsbBlock.storage => l10n.desktopUsbStorage,
      DesktopUsbBlock.permission => l10n.desktopUsbPermission,
      DesktopUsbBlock.failed => l10n.desktopUsbFailed,
      DesktopUsbBlock.absent => l10n.desktopUsbAbsent,
    };

/// What this session shares with the remote computer. Disks and USB devices
/// the connection can change are changed at once; the rest is saved to the
/// Host and applies after a reconnect.
Future<void> showDesktopDevicesDialog(
  BuildContext context,
  DesktopSession session,
) async {
  unawaited(session.devices.refresh());
  if (session.canChangeRdpDevices) {
    unawaited(session.localDrivesController.refresh());
  }
  await showAppDialog<void>(
    context: context,
    builder: (_) => _DesktopDevicesDialog(session),
  );
}

class _DesktopDevicesDialog extends StatefulWidget {
  const _DesktopDevicesDialog(this.session);
  final DesktopSession session;

  @override
  State<_DesktopDevicesDialog> createState() => _DesktopDevicesDialogState();
}

class _DesktopDevicesDialogState extends State<_DesktopDevicesDialog> {
  /// Entries a change is running for.
  final _busy = <String>{};

  DesktopSession get session => widget.session;

  // Made once: listening anew to a session disposed meanwhile would assert.
  late final _changes = Listenable.merge([
    session,
    session.devices,
    session.localDrivesController,
  ]);

  /// Runs [change]; a refusal is told as a notice, the session goes on.
  Future<void> _apply(
    String key,
    Future<bool> Function() change,
    String failure,
  ) async {
    if (!_busy.add(key)) return;
    setState(() {});
    final notices = AppNotices.of(context);
    var done = false;
    try {
      done = await change();
    } catch (_) {}
    if (!done) notices.show(failure);
    _busy.remove(key);
    if (mounted) setState(() {});
  }

  Widget _switch({
    required String id,
    required IconData icon,
    required String title,
    required bool value,
    required ValueChanged<bool>? onChanged,
    String? subtitle,
  }) => SwitchListTile(
    key: ValueKey('desktop_device_$id'),
    contentPadding: EdgeInsets.zero,
    secondary: _narrow ? null : Icon(icon),
    // Names and reasons wrap in full; the dialog scrolls.
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    value: value,
    onChanged: _busy.contains(id) ? null : onChanged,
  );

  /// Too narrow for an icon beside a name and a switch.
  bool get _narrow => MediaQuery.sizeOf(context).width < 360;

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Text(text, style: Theme.of(context).textTheme.labelLarge),
  );

  /// A group that cannot be used, with why.
  Widget _unavailable(IconData icon, String title, String reason) => ListTile(
    contentPadding: EdgeInsets.zero,
    enabled: false,
    leading: _narrow ? null : Icon(icon),
    title: Text(title),
    subtitle: Text(reason),
  );

  List<Widget> _disks(AppLocalizations l10n, RdpFeatures? engine) {
    final devices = session.devices;
    if (devices.live && devices.drives.isNotEmpty) {
      return [
        _heading(l10n.desktopDevicesDisks),
        for (final drive in devices.drives)
          _switch(
            id: 'drive_${drive.path}',
            icon: drive.folder ? Icons.folder_outlined : Icons.storage_outlined,
            title: drive.name,
            subtitle: drive.path,
            value: drive.mapped,
            onChanged: (on) => _apply(
              'drive_${drive.path}',
              () => devices.setDrive(drive, on),
              l10n.desktopDevicesChangeFailed(drive.name),
            ),
          ),
      ];
    }
    // A mirrored window knows only what the session publishes.
    if (engine == null) return const [];
    if (!engine.has(RdpFeatures.drive)) {
      return [
        _unavailable(
          Icons.storage_outlined,
          l10n.desktopDevicesDisks,
          l10n.desktopRdpEngineFeatureUnavailable,
        ),
      ];
    }
    final local = session.localDrivesController;
    final host = session.savedHostId;
    final folders = session.rdpSettings.drives;
    final offered = local.offered && host != null;
    return [
      _heading(l10n.desktopDevicesDisks),
      if (offered)
        _switch(
          id: 'local_disks',
          icon: Icons.storage_outlined,
          title: l10n.rdpMapLocalDisks,
          value: local.enabled(host),
          onChanged: (on) => _apply(
            'local_disks',
            () async {
              await session.setMapLocalDisks(on);
              return true;
            },
            l10n.desktopDevicesChangeFailed(l10n.desktopDevicesDisks),
          ),
        ),
      for (final folder in folders)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder_outlined),
          title: Text(folder.name),
          subtitle: Text(folder.path),
        ),
      if (!offered && folders.isEmpty)
        _unavailable(
          Icons.storage_outlined,
          l10n.desktopDevicesDisks,
          l10n.desktopRdpEngineFeatureUnavailable,
        ),
    ];
  }

  List<Widget> _usb(AppLocalizations l10n, RdpFeatures? engine) {
    final devices = session.devices;
    if (engine != null && !engine.has(RdpFeatures.usb) && devices.usb.isEmpty) {
      return [
        _unavailable(
          Icons.usb,
          l10n.desktopDevicesUsb,
          l10n.desktopRdpEngineFeatureUnavailable,
        ),
      ];
    }
    return [
      _heading(l10n.desktopDevicesUsb),
      if (devices.usb.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            l10n.desktopDevicesNoUsb,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      for (final device in devices.usb)
        _switch(
          id: 'usb_${device.id}',
          icon: Icons.usb,
          title: device.label,
          subtitle: device.block == DesktopUsbBlock.none
              ? null
              : desktopUsbBlockReason(l10n, device.block),
          value: device.redirected,
          // One that failed or was refused may be tried again.
          onChanged:
              device.redirected ||
                  const {
                    DesktopUsbBlock.none,
                    DesktopUsbBlock.failed,
                    DesktopUsbBlock.permission,
                  }.contains(device.block)
              ? (on) => _apply(
                  'usb_${device.id}',
                  () => devices.setUsb(device, on),
                  l10n.desktopDevicesChangeFailed(device.label),
                )
              : null,
        ),
    ];
  }

  List<Widget> _shared(AppLocalizations l10n, RdpFeatures engine) {
    final settings = session.rdpSettings;
    final editable = session.canChangeRdpDevices;
    String? reason(int feature) => !engine.has(feature)
        ? l10n.desktopRdpEngineFeatureUnavailable
        : editable
        ? null
        : l10n.desktopDevicesReadOnly;
    Widget toggle(
      String id,
      IconData icon,
      String title,
      int feature,
      bool value,
      Future<bool> Function(bool) change,
    ) {
      final why = reason(feature);
      return _switch(
        id: id,
        icon: icon,
        title: title,
        subtitle: why,
        value: value && engine.has(feature),
        onChanged: why == null
            ? (on) =>
                  _apply(id, () => change(on), l10n.desktopDevicesSaveFailed)
            : null,
      );
    }

    final printing = reason(RdpFeatures.printer);
    return [
      const SizedBox(height: 12),
      toggle(
        'microphone',
        Icons.mic_none_outlined,
        l10n.desktopMicrophone,
        RdpFeatures.audioIn,
        settings.microphone,
        (on) => session.changeRdpDevices(microphone: on),
      ),
      toggle(
        'cameras',
        Icons.videocam_outlined,
        l10n.desktopCameras,
        RdpFeatures.camera,
        settings.cameras,
        (on) => session.changeRdpDevices(cameras: on),
      ),
      toggle(
        'smart_cards',
        Icons.credit_card_outlined,
        l10n.desktopSmartCards,
        RdpFeatures.smartcard,
        settings.smartCards,
        (on) => session.changeRdpDevices(smartCards: on),
      ),
      _heading(l10n.printers),
      const SizedBox(height: 4),
      DropdownButtonFormField<RdpPrinterMode>(
        borderRadius: dropdownRadius(context),
        key: ValueKey('desktop_device_printers_${settings.printers.name}'),
        isExpanded: true,
        initialValue: engine.has(RdpFeatures.printer)
            ? settings.printers
            : RdpPrinterMode.off,
        decoration: InputDecoration(
          prefixIcon: _narrow ? null : const Icon(Icons.print_outlined),
          prefixIconConstraints: dropdownIconConstraints(context),
          helperText: printing,
          helperMaxLines: 2,
        ),
        items: [
          for (final (mode, label) in [
            (RdpPrinterMode.off, l10n.off2),
            (RdpPrinterMode.defaultPrinter, l10n.defaultPrinter),
            (RdpPrinterMode.all, l10n.allPrinters),
          ])
            DropdownMenuItem(
              value: mode,
              child: Text(label, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: printing != null || _busy.contains('printers')
            ? null
            : (mode) => _apply(
                'printers',
                () => session.changeRdpDevices(printers: mode),
                l10n.desktopDevicesSaveFailed,
              ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _changes,
    builder: (context, _) {
      final l10n = context.l10n;
      // A moved tab has no Host: it shows what the session publishes.
      final engine = session.protocol == HostProtocol.rdp
          ? session.engineFeatures
          : null;
      final pending = session.devicesPendingReconnect;
      return AlertDialog(
        key: const ValueKey('desktop_devices_dialog'),
        title: Text(l10n.devices),
        content: SizedBox(
          width: appDialogWidth(context, 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ..._disks(l10n, engine),
                ..._usb(l10n, engine),
                if (engine != null) ..._shared(l10n, engine),
                if (pending) ...[
                  SizedBox(height: AppDensity.of(context).isCompact ? 8 : 12),
                  Row(
                    key: const ValueKey('desktop_devices_pending'),
                    children: [
                      const Icon(Icons.info_outline, size: 18),
                      const SizedBox(width: 8),
                      Expanded(child: Text(l10n.desktopDevicesAfterReconnect)),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.close),
          ),
          if (pending && session.canReconnect)
            FilledButton(
              key: const ValueKey('desktop_devices_reconnect'),
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(session.reconnectNow());
              },
              child: Text(l10n.desktopDevicesReconnect),
            ),
        ],
      );
    },
  );
}
