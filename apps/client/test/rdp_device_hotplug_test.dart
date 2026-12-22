import 'dart:async';

import 'package:aterm_client/desktop/desktop_device_controller.dart';
import 'package:aterm_client/desktop/desktop_devices.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/desktop/rdp_features.dart';
import 'package:aterm_client/desktop/rdp_permissions.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/desktop/rdp_storage.dart';
import 'package:aterm_client/desktop/rdp_usb.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';
import 'support/rdp_local_volumes_fake.dart';

class _Devices implements DesktopDeviceConnection {
  final calls = <String>[];
  bool ok = true;

  Future<bool> _call(String call) async {
    calls.add(call);
    return ok;
  }

  @override
  Future<bool> addDrive(String name, String path) => _call('+$name|$path');
  @override
  Future<bool> removeDrive(String name) => _call('-$name');
  @override
  Future<bool> addUsb(int vendor, int product, int fd) =>
      _call('+usb $vendor:$product fd$fd');
  @override
  Future<bool> removeUsb(int vendor, int product) =>
      _call('-usb $vendor:$product');
}

class _Usb implements RdpUsbSource {
  List<DesktopUsbDevice> present = [];
  bool refuse = false;
  final opened = <String>[], closed = <String>[];
  bool? asked;

  @override
  Future<List<DesktopUsbDevice>> list() async => present;
  @override
  Future<int> open(String id, {required bool ask}) async {
    asked = ask;
    if (refuse) throw RdpUsbRefused();
    opened.add(id);
    return 7;
  }

  @override
  Future<void> close(String id) async => closed.add(id);
}

const _dongle = DesktopUsbDevice(id: '0001:0002', name: 'Dongle');

void main() {
  useAppLocaleFixture('en');

  (DesktopDevices, _Devices) start({
    FakeLocalVolumes? volumes,
    bool Function()? automatic,
    List<RdpDriveRedirect> connected = const [],
    List<RdpDriveRedirect> folders = const [],
    ChangeNotifier? switchChanges,
    _Usb? usb,
    List<String> saved = const [],
    void Function(DesktopDeviceController)? created,
  }) {
    final devices = DesktopDevices();
    final connection = _Devices();
    final controller = DesktopDeviceController(
      devices: devices,
      connection: connection,
      volumes: volumes,
      automatic: automatic ?? () => true,
      connected: connected,
      folders: folders,
      switchChanges: switchChanges,
      usb: usb,
      savedUsb: saved,
    );
    addTearDown(controller.dispose);
    unawaited(controller.start());
    created?.call(controller);
    return (devices, connection);
  }

  Future<void> settle() => pumpEventQueue();

  test('a plugged volume appears and a pulled one disappears', () async {
    final volumes = FakeLocalVolumes(volumes: const [windowsC]);
    final (devices, connection) = start(
      volumes: volumes,
      connected: const [RdpDriveRedirect(name: 'C', path: r'C:\')],
    );
    await settle();
    expect(connection.calls, isEmpty, reason: 'mapped at connect already');

    volumes.list = const [windowsC, windowsE];
    await devices.refresh();
    expect(connection.calls, [r'+E|E:\']);
    expect(devices.drives.map((d) => (d.name, d.mapped)), [
      ('C', true),
      ('E', true),
    ]);

    volumes.list = const [windowsC];
    await devices.refresh();
    expect(connection.calls.last, '-E');
    expect(devices.drives.map((d) => d.name), ['C']);
  });

  test('a list that cannot be read changes nothing', () async {
    final volumes = FakeLocalVolumes(volumes: const [windowsE]);
    final (devices, connection) = start(volumes: volumes);
    await settle();
    volumes.error = StateError('busy');
    await devices.refresh();
    expect(connection.calls, [r'+E|E:\']);
    expect(devices.drives.single.mapped, isTrue);
  });

  test('a card pulled from its reader goes after two checks', () async {
    final volumes = FakeLocalVolumes(volumes: const [windowsE]);
    final (devices, connection) = start(volumes: volumes);
    await settle();
    volumes.list = const [
      RdpLocalVolume(name: 'E', path: r'E:\', ready: false),
    ];
    await devices.refresh();
    expect(devices.drives, hasLength(1));
    await devices.refresh();
    expect(devices.drives, isEmpty);
    expect(connection.calls.last, '-E');
  });

  test('switch off maps nothing until a disk is switched on', () async {
    final volumes = FakeLocalVolumes(volumes: const [windowsE]);
    final (devices, connection) = start(
      volumes: volumes,
      automatic: () => false,
    );
    await settle();
    expect(connection.calls, isEmpty);
    expect(devices.drives.single.mapped, isFalse);
    expect(await devices.setDrive(devices.drives.single, true), isTrue);
    expect(devices.drives.single.mapped, isTrue);
  });

  test('turning the switch off takes the disks back, folders stay', () async {
    var on = true;
    final changes = ValueNotifier(0);
    final (devices, connection) = start(
      volumes: FakeLocalVolumes(volumes: const [windowsE]),
      automatic: () => on,
      folders: const [RdpDriveRedirect(name: 'Work', path: r'D:\Work')],
      switchChanges: changes,
    );
    await settle();
    on = false;
    changes.value++;
    await settle();
    expect(connection.calls, [r'+E|E:\', '-E']);
    expect(devices.drives.map((d) => (d.name, d.mapped, d.folder)), [
      ('Work', true, true),
      ('E', false, false),
    ]);
  });

  test('a disk the user removed stays removed until plugged again', () async {
    final volumes = FakeLocalVolumes(volumes: const [windowsE]);
    final (devices, connection) = start(volumes: volumes);
    await settle();
    await devices.setDrive(devices.drives.single, false);
    await devices.refresh();
    expect(connection.calls, [r'+E|E:\', '-E']);
    volumes.list = const [];
    await devices.refresh();
    volumes.list = const [windowsE];
    await devices.refresh();
    expect(connection.calls.last, r'+E|E:\');
  });

  test('a failed disk is not retried on every check', () async {
    final volumes = FakeLocalVolumes();
    final (devices, connection) = start(volumes: volumes);
    await settle();
    connection.ok = false;
    volumes.list = const [windowsE];
    await devices.refresh();
    await devices.refresh();
    expect(connection.calls, [r'+E|E:\']);
    expect(devices.drives.single.mapped, isFalse);
  });

  test('Android without All files access maps no storage', () async {
    final (devices, connection) = start(
      volumes: FakeLocalVolumes(
        os: RdpAutoDriveOs.android,
        access: false,
        volumes: const [
          RdpLocalVolume(name: 'Storage AB', path: '/storage/AB'),
        ],
      ),
    );
    await settle();
    expect(connection.calls, isEmpty);
    expect(devices.drives, isEmpty);
  });

  test('a name taken by a Host folder and an unsafe path', () async {
    final (devices, connection) = start(
      volumes: FakeLocalVolumes(
        volumes: const [
          windowsE,
          RdpLocalVolume(name: 'X', path: 'relative'),
        ],
      ),
      folders: const [RdpDriveRedirect(name: 'E', path: r'D:\Work')],
    );
    await settle();
    expect(connection.calls, [r'+E 2|E:\']);
    expect(devices.drives, hasLength(2));
  });

  test('a saved USB device is handed over when plugged in', () async {
    final usb = _Usb();
    final (devices, connection) = start(usb: usb, saved: ['0001:0002']);
    await settle();
    expect(devices.usb.single.block, DesktopUsbBlock.absent);

    usb.present = [_dongle];
    await devices.refresh();
    expect(connection.calls, ['+usb 1:2 fd7']);
    expect(devices.usb.single.redirected, isTrue);

    usb.present = [];
    await devices.refresh();
    expect(connection.calls.last, '-usb 1:2');
    expect(usb.closed, ['0001:0002']);
    expect(devices.usb.single.block, DesktopUsbBlock.absent);
  });

  test('other devices wait for the user; refused and blocked ones', () async {
    final usb = _Usb()
      ..present = [
        _dongle,
        const DesktopUsbDevice(id: '0001:0003', block: DesktopUsbBlock.input),
        const DesktopUsbDevice(id: '0001:0004', block: DesktopUsbBlock.hub),
      ];
    final (devices, connection) = start(usb: usb);
    await settle();
    expect(connection.calls, isEmpty);
    expect(devices.usb.map((d) => d.id), ['0001:0002', '0001:0003']);

    usb.refuse = true;
    expect(await devices.setUsb(devices.usb.first, true), isFalse);
    expect(devices.usb.first.block, DesktopUsbBlock.permission);
    await devices.refresh();
    usb.refuse = false;
    expect(usb.opened, isEmpty, reason: 'not asked again by itself');
    expect(await devices.setUsb(devices.usb.first, true), isTrue);
    expect(await devices.setUsb(devices.usb.first, false), isTrue);
    expect(connection.calls, ['+usb 1:2 fd7', '-usb 1:2']);
  });

  test('the engine list and config lines', () {
    final list = parseRdpUsbList(
      '0001:0002\t0\tMaker\tThing\n0001:0003\t4\t\t\nbad\t0\t\t\n',
    );
    expect(list.map((d) => (d.id, d.label, d.block)), [
      ('0001:0002', 'Maker Thing', DesktopUsbBlock.none),
      ('0001:0003', '0001:0003', DesktopUsbBlock.storage),
    ]);
    const settings = RdpSettings(usbDevices: ['0001:0002']);
    const features = RdpFeatures(RdpFeatures.configV1 | RdpFeatures.usb);
    String config({bool hotplug = false}) => settings
        .toNativeConfig(
          features: features,
          initialWidth: 800,
          initialHeight: 600,
          driveHotplug: hotplug,
          usbHotplug: hotplug,
        )
        .text;
    expect(config(), contains('usb=0001:0002'));
    expect(config(), isNot(contains('hotplug')));
    expect(config(hotplug: true), isNot(contains('usb=')));
    expect(config(hotplug: true), contains('usb_hotplug=1'));
  });

  test('an engine without hot-plug gets no new keys', () async {
    final session = DesktopSession(
      localDrives: await fakeLocalDrives(
        FakeLocalVolumes(volumes: const [windowsE]),
      ),
      permissions: RdpConnectPermissions(),
      permissionViewWait: Duration.zero,
      directConnectionForTesting: (_) => _Desktop(),
    )..rdpFeaturesForTesting = const RdpFeatures(
      RdpFeatures.configV1 | RdpFeatures.drive,
    );
    addTearDown(() async {
      await session.close();
      session.dispose();
    });
    await session.connectLocal(
      const HostRecord(
        id: 'win',
        name: 'Win',
        address: 'win.example',
        protocol: HostProtocol.rdp,
      ),
    );
    expect(session.rdpConfig!.text, contains('drive=E|'));
    expect(session.rdpConfig!.text, isNot(contains('hotplug')));
    expect(session.devices.live, isFalse);
  });
}

class _Desktop implements DirectDesktopConnection {
  final controller = StreamController<DesktopEvent>();
  @override
  Stream<DesktopEvent> get events => controller.stream;
  @override
  Future<void> close() async {
    if (!controller.isClosed) await controller.close();
  }

  @override
  void send(List<Object> command) {}
  @override
  void paste(String text) {}
}
