import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'desktop_devices.dart';
import 'desktop_devices_dialog.dart' show desktopUsbBlockReason;
import 'rdp_settings.dart';
import 'rdp_usb.dart';

/// The Host editor's choice of USB devices: the ones plugged in now, and the
/// saved ones that are not, so they can still be removed. Disks are not
/// offered here; "Map local disks" shares them.
class RdpUsbDeviceList extends StatefulWidget {
  const RdpUsbDeviceList({
    super.key,
    required this.selected,
    required this.onChanged,
    required this.source,
    this.changes,
    this.unavailable,
    this.keyPrefix = 'host',
  });

  /// Saved `vvvv:pppp` ids.
  final List<String> selected;
  final ValueChanged<List<String>> onChanged;

  /// Null where this device cannot redirect USB devices.
  final RdpUsbSource? source;

  /// Plug events; without them the list is compared every few seconds.
  final Stream<void>? changes;

  /// Why nothing can be added here, in one line.
  final String? unavailable;
  final String keyPrefix;

  @override
  State<RdpUsbDeviceList> createState() => _RdpUsbDeviceListState();
}

class _RdpUsbDeviceListState extends State<RdpUsbDeviceList> {
  List<DesktopUsbDevice> _present = const [];
  StreamSubscription<void>? _changes;
  Timer? _timer;
  bool _reading = false;

  bool get _usable => widget.unavailable == null && widget.source != null;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void didUpdateWidget(RdpUsbDeviceList old) {
    super.didUpdateWidget(old);
    if (old.source != widget.source ||
        old.unavailable != widget.unavailable) {
      _watch();
    }
  }

  void _watch() {
    _timer?.cancel();
    _changes?.cancel();
    _timer = null;
    _changes = null;
    if (!_usable) return;
    final changes = widget.changes;
    if (changes != null) {
      _changes = changes.listen((_) => unawaited(_read()));
    } else {
      _timer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => unawaited(_read()),
      );
    }
    unawaited(_read());
  }

  Future<void> _read() async {
    if (_reading) return;
    _reading = true;
    try {
      final list = await widget.source!.list();
      if (mounted) setState(() => _present = list);
    } on Object {
      // Kept as it was; the next change or tick reads again.
    } finally {
      _reading = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _changes?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final selected = widget.selected;
    final present = _usable ? _present : const <DesktopUsbDevice>[];
    final ids = {for (final device in present) device.id};
    final shown = [
      for (final device in present)
        if (selected.contains(device.id) ||
            (device.block != DesktopUsbBlock.hub &&
                device.block != DesktopUsbBlock.storage))
          device,
      for (final id in selected)
        if (!ids.contains(id))
          DesktopUsbDevice(
            id: id,
            block: _usable ? DesktopUsbBlock.absent : DesktopUsbBlock.none,
          ),
    ];
    final full = selected.length >= RdpSettings.maxUsbDevices;
    return Column(
      key: ValueKey('${widget.keyPrefix}_rdp_usb'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l10n.desktopDevicesUsb),
        if (widget.unavailable case final reason?)
          Text(reason, style: theme.textTheme.bodySmall)
        else if (shown.isEmpty)
          Text(l10n.desktopDevicesNoUsb, style: theme.textTheme.bodySmall),
        for (final device in shown)
          CheckboxListTile(
            key: ValueKey('${widget.keyPrefix}_rdp_usb_${device.id}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(device.label),
            subtitle: Text(
              [
                if (device.label != device.id) device.id,
                if (device.block != DesktopUsbBlock.none)
                  desktopUsbBlockReason(l10n, device.block),
              ].join(' · '),
            ),
            value: selected.contains(device.id),
            // A saved one can always be removed.
            onChanged: selected.contains(device.id)
                ? (_) => widget.onChanged([
                    for (final id in selected)
                      if (id != device.id) id,
                  ])
                : device.block == DesktopUsbBlock.none && !full
                ? (_) => widget.onChanged([...selected, device.id])
                : null,
          ),
      ],
    );
  }
}
