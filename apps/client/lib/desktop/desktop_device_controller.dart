import 'dart:async';

import 'package:flutter/foundation.dart';

import 'desktop_devices.dart';
import 'direct/connection.dart';
import 'rdp_local_drives.dart';
import 'rdp_settings.dart';
import 'rdp_storage.dart';
import 'rdp_usb.dart';

/// Keeps the disks and USB devices of one connected RDP session in step with
/// what is plugged into this device, and carries out the user's changes.
class DesktopDeviceController implements DesktopDeviceHandler {
  DesktopDeviceController({
    required this.devices,
    required this.connection,
    this.volumes,
    this.automatic = _never,
    this.folders = const [],
    this.connected = const [],
    this.switchChanges,
    this.usb,
    this.savedUsb = const [],
    this.askPermission = true,
  });

  static bool _never() => false;

  final DesktopDevices devices;
  final DesktopDeviceConnection connection;

  /// Null where disks cannot be changed in the session.
  final RdpLocalVolumeSource? volumes;

  /// The "Map local disks" switch of this Host on this device, read again
  /// whenever [switchChanges] fires.
  final bool Function() automatic;

  /// Host folders this connection was made with.
  final List<RdpDriveRedirect> folders;

  /// Local volumes this connection was made with.
  final List<RdpDriveRedirect> connected;
  final Listenable? switchChanges;

  /// Null where USB redirection is not possible.
  final RdpUsbSource? usb;

  /// `vvvv:pppp` saved on the Host: handed over whenever plugged in.
  final List<String> savedUsb;

  /// False for a session nobody started by hand: no permission dialog opens.
  final bool askPermission;

  /// How often plugged devices are compared where the system reports nothing.
  static const pollInterval = Duration(seconds: 3);

  /// Path to the entry shown, in the order shown.
  final _drives = <String, DesktopDrive>{};

  /// The user's choice for one disk; without one the switch decides.
  final _driveChoice = <String, bool>{};
  final _driveFailed = <String>{};
  final _notReady = <String, int>{};
  bool _automatic = false;

  final _usb = <String, DesktopUsbDevice>{};
  final _usbChoice = <String, bool>{};
  final _usbBlocked = <String, DesktopUsbBlock>{};

  Future<void> _driveWork = Future.value(), _usbWork = Future.value();
  StreamSubscription<void>? _changes;
  Timer? _timer;
  bool _disposed = false;

  Future<void> start({Stream<void>? changes, bool poll = false}) {
    _automatic = automatic();
    for (final (list, folder) in [(folders, true), (connected, false)]) {
      for (final drive in list) {
        _drives[drive.path] = DesktopDrive(
          path: drive.path,
          name: drive.name,
          mapped: true,
          folder: folder,
        );
      }
    }
    devices.handler = this;
    switchChanges?.addListener(_switched);
    _changes = changes?.listen((_) => unawaited(refresh()));
    if (poll) {
      _timer = Timer.periodic(pollInterval, (_) {
        // Without the switch or a redirected disk there is nothing to watch.
        if (_automatic || _drives.values.any((d) => d.mapped && !d.folder)) {
          unawaited(_refreshDrives());
        }
        unawaited(_refreshUsb());
      });
    }
    _publish();
    return refresh();
  }

  @override
  Future<void> refresh() => Future.wait([_refreshDrives(), _refreshUsb()]);

  void _switched() {
    final value = automatic();
    if (value == _automatic) return;
    _automatic = value;
    _driveChoice.removeWhere((path, _) => _drives[path]?.folder != true);
    _driveFailed.clear();
    unawaited(_refreshDrives());
  }

  Future<void> _refreshDrives() => _driveWork = _driveWork.then((_) async {
    final source = volumes;
    if (source == null || _disposed) return;
    final List<RdpLocalVolume> present;
    try {
      // A list that cannot be read changes nothing.
      if (source.os == RdpAutoDriveOs.android && !await source.hasAccess()) {
        present = const [];
      } else {
        present = await source.volumes().timeout(const Duration(seconds: 10));
      }
    } on Object {
      return;
    }
    // The same naming and path rules as at connect time.
    final expansion = await expandRdpDrives(
      explicit: folders,
      automatic: true,
      source: _ListedVolumes(source, present),
    );
    if (_disposed) return;
    final paths = {for (final volume in present) volume.path};
    final usable = {
      for (final drive in expansion.drives.skip(
        expansion.drives.length - expansion.mapped.length,
      ))
        drive.path: drive,
    };
    for (final drive in [..._drives.values]) {
      if (drive.folder || usable.containsKey(drive.path)) {
        _notReady.remove(drive.path);
        continue;
      }
      // A busy disk can miss one readiness probe; a pulled one is gone from
      // the list and goes at once.
      if (paths.contains(drive.path) &&
          (_notReady[drive.path] = (_notReady[drive.path] ?? 0) + 1) < 2) {
        continue;
      }
      if (drive.mapped) await connection.removeDrive(drive.name);
      if (_disposed) return;
      _drives.remove(drive.path);
      _driveChoice.remove(drive.path);
      _driveFailed.remove(drive.path);
      _notReady.remove(drive.path);
    }
    for (final volume in usable.values) {
      var entry = _drives[volume.path];
      if (entry == null) {
        final taken = {
          for (final drive in _drives.values) drive.name.toLowerCase(),
        };
        var name = volume.name;
        for (var i = 2; taken.contains(name.toLowerCase()); i++) {
          name = '${volume.name} $i';
        }
        entry = _drives[volume.path] = DesktopDrive(
          path: volume.path,
          name: name,
        );
      }
      final wanted = _driveChoice[volume.path] ?? _automatic;
      if (wanted == entry.mapped) continue;
      if (wanted && _driveFailed.contains(volume.path)) continue;
      await _applyDrive(entry, wanted);
      if (_disposed) return;
    }
    _publish();
  }).catchError((Object _) {});

  Future<bool> _applyDrive(DesktopDrive drive, bool mapped) async {
    if (mapped &&
        _drives.values.where((d) => d.mapped).length >=
            RdpSettings.maxConnectionDrives) {
      return false;
    }
    final done = mapped
        ? await connection.addDrive(drive.name, drive.path)
        : await connection.removeDrive(drive.name);
    if (_disposed) return done;
    if (done) {
      _drives[drive.path] = drive.copyWith(mapped: mapped);
      _driveFailed.remove(drive.path);
    } else if (mapped) {
      _driveFailed.add(drive.path);
    }
    return done;
  }

  @override
  Future<bool> setDrive(DesktopDrive drive, bool mapped) {
    final result = Completer<bool>();
    _driveWork = _driveWork.then((_) async {
      final entry = _drives[drive.path];
      var done = false;
      if (entry != null && !_disposed) {
        _driveChoice[drive.path] = mapped;
        done = entry.mapped == mapped || await _applyDrive(entry, mapped);
        _publish();
      }
      result.complete(done);
    }).catchError((Object _) {
      if (!result.isCompleted) result.complete(false);
    });
    return result.future;
  }

  bool _wanted(String id) => _usbChoice[id] ?? savedUsb.contains(id);

  Future<void> _refreshUsb() => _usbWork = _usbWork.then((_) async {
    final source = usb;
    if (source == null || _disposed) return;
    final List<DesktopUsbDevice> present;
    try {
      present = await source.list();
    } on Object {
      return;
    }
    if (_disposed) return;
    final ids = {for (final device in present) device.id};
    for (final device in [..._usb.values]) {
      if (ids.contains(device.id) || device.block == DesktopUsbBlock.absent) {
        continue;
      }
      if (device.redirected) await _release(device.id);
      if (_disposed) return;
      _usb.remove(device.id);
      _usbBlocked.remove(device.id);
    }
    for (final found in present) {
      final old = _usb[found.id];
      _usb[found.id] = found.copyWith(
        redirected: old?.redirected ?? false,
        block: _usbBlocked[found.id] ?? found.block,
      );
      final entry = _usb[found.id]!;
      if (!entry.redirected &&
          entry.block == DesktopUsbBlock.none &&
          _wanted(found.id)) {
        await _redirect(entry, ask: askPermission);
        if (_disposed) return;
      }
    }
    for (final id in savedUsb) {
      if (!ids.contains(id)) {
        _usb[id] = DesktopUsbDevice(id: id, block: DesktopUsbBlock.absent);
      }
    }
    _publish();
  }).catchError((Object _) {});

  static (int, int) _ids(String id) => (
    int.parse(id.substring(0, 4), radix: 16),
    int.parse(id.substring(5), radix: 16),
  );

  Future<bool> _redirect(DesktopUsbDevice device, {required bool ask}) async {
    final (vendor, product) = _ids(device.id);
    DesktopUsbBlock problem;
    try {
      final fd = await usb!.open(device.id, ask: ask);
      if (_disposed) {
        await usb!.close(device.id);
        return false;
      }
      if (await connection.addUsb(vendor, product, fd)) {
        _usb[device.id] = device.copyWith(
          redirected: true,
          block: DesktopUsbBlock.none,
        );
        _usbBlocked.remove(device.id);
        return true;
      }
      await usb!.close(device.id);
      problem = DesktopUsbBlock.failed;
    } on RdpUsbRefused {
      problem = DesktopUsbBlock.permission;
    } on Object {
      problem = DesktopUsbBlock.failed;
    }
    if (_disposed) return false;
    // Not tried again until it is unplugged or switched on by hand.
    _usbBlocked[device.id] = problem;
    _usb[device.id] = device.copyWith(block: problem);
    return false;
  }

  Future<void> _release(String id) async {
    final (vendor, product) = _ids(id);
    await connection.removeUsb(vendor, product);
    await usb?.close(id);
  }

  @override
  Future<bool> setUsb(DesktopUsbDevice device, bool redirected) {
    final result = Completer<bool>();
    _usbWork = _usbWork.then((_) async {
      final entry = _usb[device.id];
      var done = false;
      if (entry != null && !_disposed) {
        _usbChoice[device.id] = redirected;
        if (entry.redirected == redirected) {
          done = true;
        } else if (redirected) {
          _usbBlocked.remove(device.id);
          done = await _redirect(
            entry.copyWith(block: DesktopUsbBlock.none),
            ask: true,
          );
        } else {
          await _release(device.id);
          _usb[device.id] = entry.copyWith(redirected: false);
          done = true;
        }
        _publish();
      }
      result.complete(done);
    }).catchError((Object _) {
      if (!result.isCompleted) result.complete(false);
    });
    return result.future;
  }

  void _publish() {
    if (_disposed) return;
    devices.publish(
      drives: [..._drives.values],
      usb: [
        for (final device in _usb.values)
          if (device.block != DesktopUsbBlock.hub) device,
      ],
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    unawaited(_changes?.cancel());
    switchChanges?.removeListener(_switched);
    for (final device in _usb.values) {
      // The connection ends; only the local descriptor is left to close.
      if (device.redirected) unawaited(usb?.close(device.id));
    }
    if (identical(devices.handler, this)) devices.handler = null;
  }
}

class _ListedVolumes implements RdpLocalVolumeSource {
  _ListedVolumes(this.source, this.listed);
  final RdpLocalVolumeSource source;
  final List<RdpLocalVolume> listed;
  @override
  RdpAutoDriveOs? get os => source.os;
  @override
  bool get windowsPaths => source.windowsPaths;
  @override
  Future<bool> hasAccess() => source.hasAccess();
  @override
  Future<bool> requestAccess() async => false;
  @override
  Future<List<RdpLocalVolume>> volumes() async => listed;
}
