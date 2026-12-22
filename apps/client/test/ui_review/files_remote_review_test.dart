// Screenshots and automatic findings of other devices: the Remote devices
// sheet, Settings › Remote Access and its dialogs; see support.dart.
import 'dart:async';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/attach/remote_tab_binding.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/ui/app_density.dart';
import 'package:aterm_client/ui/remote_access_pin_dialogs.dart';
import 'package:aterm_client/ui/remote_access_settings.dart';
import 'package:aterm_client/ui/remote_devices_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/remote_access_settings_fake.dart';
import 'support.dart';

RemoteSessionInfo _session(
  String id, {
  RemoteSessionProtocol protocol = RemoteSessionProtocol.ssh,
  RemoteSessionVia via = RemoteSessionVia.local,
  String? hostId,
  String? label,
  bool controlled = false,
  int viewers = 0,
}) => RemoteSessionInfo(
  sessionId: id,
  protocol: protocol,
  kind: RemoteSessionKind.host,
  state: RemoteSessionState.connected,
  attachable: true,
  via: via,
  startedAt: DateTime.utc(2026, 12, 4),
  instanceId: 'instance-$id',
  vaultId: null,
  hostId: hostId,
  label: label,
  remoteController: controlled,
  viewers: viewers,
);

RemoteDeviceView _device(
  String id,
  String name, {
  bool online = true,
  bool enabled = true,
  bool sync = true,
  String platform = 'linux',
  List<RemoteSessionInfo> sessions = const [],
}) => RemoteDeviceView(
  deviceId: id,
  name: name,
  platform: platform,
  online: online,
  remoteAccessEnabled: enabled,
  locked: false,
  sessionSync: sync,
  pinRequired: false,
  pinLocked: false,
  features: const {
    RemoteFeature.egress,
    RemoteFeature.console,
    RemoteFeature.serial,
    RemoteFeature.attachTerminal,
    RemoteFeature.attachDesktop,
  },
  sessions: sessions,
  isSelf: false,
  keyFingerprint: 'SHA256:q3Jx9uKf0mYt2aVbLw8cRz1pNs5dHe7g$id',
);

class _Directory extends ChangeNotifier implements RemoteDirectory {
  _Directory(this.devices, {this.serverSupported = true});
  @override
  final List<RemoteDeviceView> devices;
  @override
  final bool serverSupported;
  @override
  DateTime? fetchedAt = DateTime.now();
  @override
  RemoteDeviceView? device(String deviceId) =>
      devices.where((d) => d.deviceId == deviceId).firstOrNull;
  @override
  Future<void> refresh() async {}
  @override
  RemoteDirectorySubscription subscribe() => _Subscription();
}

class _Subscription implements RemoteDirectorySubscription {
  @override
  void cancel() {}
}

const _host = HostRecord(
  id: 'h1',
  name: 'a-very-long-host-name-that-people-really-type.internal.example',
  address: 'build.example.test',
);

class _Devices extends Fake implements RemoteDevicesHost {
  _Devices(this.directory);
  @override
  final _Directory directory;
  @override
  String? get selfDeviceId => 'self';
  @override
  String get selfKeyFingerprint =>
      'SHA256:8fKd92LmQpXr4TzWbNc6VyHs1aJe3UgEo7Ii0Pn5Rk';
  @override
  bool get desktopAttachAvailable => true;
  @override
  HostRecord? hostOf(RemoteSessionInfo session) =>
      session.hostId == 'h1' ? _host : null;
  @override
  Future<List<RemoteSerialPort>> listSerialPorts(String deviceId) async => [
    const RemoteSerialPort('/dev/ttyUSB0', 'FTDI FT232R USB UART'),
    const RemoteSerialPort('/dev/ttyS0', 'COM1', busy: true),
    const RemoteSerialPort('/dev/ttyACM0', 'Modem', available: false),
  ];
}

_Directory _account() => _Directory([
  _device(
    'office',
    'Office workstation on the third floor next to the window',
    platform: 'windows',
    sessions: [
      _session('s1', hostId: 'h1', viewers: 2),
      _session('s2', label: 'root@10.0.0.9', controlled: true),
      _session('s3', via: RemoteSessionVia.server, label: 'Synced'),
      _session('s4', protocol: RemoteSessionProtocol.rdp, label: 'Win'),
    ],
  ),
  _device('laptop', 'Laptop', online: false, platform: 'macos'),
  _device('old', 'Old PC', enabled: false, platform: 'windows'),
  _device('phone', 'Phone', sync: false, platform: 'android'),
]);

FakeRemoteAccessSettings _settings() => FakeRemoteAccessSettings(
  pinStatus: const RemotePinStatus(state: RemotePinState.on),
  sessionSyncEnabled: true,
  deviceName: 'A rather long device name for a workstation in the lab',
  inboundLinks: [
    for (var i = 0; i < 2; i++)
      fakeInboundLink(
        linkId: 'link-$i',
        deviceId: 'device-$i',
        name: 'Requester device with a long name number $i',
        platform: i == 1 ? 'web' : 'windows',
        serverTerminated: i == 1,
        channels: [
          RemoteInboundChannelView(
            channelId: 1,
            kind: RemoteChannelKind.egressTcp,
            openedAt: DateTime.now(),
            protocol: 'ssh',
            hostLabel: 'very-long-hostname.internal.example.com:22',
          ),
        ],
      ),
  ],
  requesters: [
    for (var i = 0; i < 3; i++)
      RemoteRequesterView(
        deviceId: 'device-$i',
        name: 'Requester device $i',
        platform: i == 1 ? 'web' : 'android',
        keyFingerprint: 'SHA256:Key$i${'x' * 40}',
        state: RemoteRequesterState.values[i],
      ),
  ],
);

const _dialogVariants = [
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  for (final variant in uiVariants) {
    for (final (name, make) in [
      ('dev_list', _account),
      ('dev_empty', () => _Directory([])),
      ('dev_unsupported', () => _Directory([], serverSupported: false)),
    ]) {
      if (name != 'dev_list' && !_dialogVariants.contains(variant.name)) {
        continue;
      }
      testWidgets('$name ${variant.name}', (tester) async {
        late BuildContext context;
        final found = await reviewUi(
          tester,
          name: name,
          variant: variant,
          home: () => Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox.expand();
              },
            ),
          ),
          act: () async {
            unawaited(showRemoteDevicesPage(context, _Devices(make())));
          },
        );
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
    testWidgets('ra_settings ${variant.name}', (tester) async {
      await reviewUi(
        tester,
        name: 'ra_settings',
        variant: UiVariant(
          variant.name,
          Size(variant.size.width, 2200),
          variant.platform,
          brightness: variant.brightness,
          language: variant.language,
          textScale: variant.textScale,
        ),
        home: () => Scaffold(
          body: Builder(
            builder: (context) => SingleChildScrollView(
              padding: AppDensity.of(context).pagePadding,
              child: RemoteAccessSettingsView(
                remoteAccess: _settings(),
                background: FakeAppBackground(
                  background: true,
                  platformNote: 'android_notification_required',
                ),
              ),
            ),
          ),
        ),
      );
    });
  }

  for (final variant in uiVariants) {
    if (!_dialogVariants.contains(variant.name)) continue;
    testWidgets('ra_revoke_all ${variant.name}', (tester) async {
      await reviewUi(
        tester,
        name: 'ra_revoke_all',
        variant: variant,
        home: () => Scaffold(
          body: SingleChildScrollView(
            child: RemoteAccessSettingsView(remoteAccess: _settings()),
          ),
        ),
        act: () async {
          final button = find.byKey(
            const ValueKey('remote_access_revoke_all'),
          );
          await tester.ensureVisible(button);
          await settleUi(tester);
          await tester.tap(button);
        },
      );
    });
  }

  Future<void> overlay(
    String name,
    Future<void> Function(BuildContext) open, {
    Future<void> Function(WidgetTester)? after,
  }) async {
    for (final variant in uiVariants) {
      if (!_dialogVariants.contains(variant.name)) continue;
      testWidgets('$name ${variant.name}', (tester) async {
        late BuildContext context;
        final found = await reviewUi(
          tester,
          name: name,
          variant: variant,
          home: () => Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox.expand();
              },
            ),
          ),
          act: () async {
            unawaited(open(context));
            await settleUi(tester);
            await after?.call(tester);
          },
        );
        // Lets the prompts' own timeouts end.
        await tester.pump(const Duration(minutes: 3));
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
  }

  overlay(
    'dev_serial',
    (context) => showRemoteDevicesPage(context, _Devices(_account())),
    after: (tester) async {
      final button = find.byKey(
        const ValueKey('remote_device_serial_office'),
      );
      await tester.ensureVisible(button);
      await settleUi(tester);
      await tester.tap(button);
    },
  );
  overlay(
    'pin_set_mismatch',
    (context) => showRemotePinSetDialog(context, _settings()),
    after: (tester) async {
      await tester.enterText(
        find.byKey(const ValueKey('remote_pin_new')),
        '123789',
      );
      await tester.enterText(
        find.byKey(const ValueKey('remote_pin_repeat')),
        '123780',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('remote_pin_submit')));
    },
  );
  overlay(
    'pin_change_locked',
    (context) => showRemotePinChangeDialog(
      context,
      _settings()
        ..pinStatus = const RemotePinStatus(state: RemotePinState.hardLocked),
    ),
  );
  overlay(
    'pin_disable',
    (context) => showRemotePinDisableDialog(context, _settings()),
  );
  overlay(
    'pin_reset',
    (context) => showRemotePinResetDialog(context, _settings()),
  );
  for (final kind in RemotePromptKind.values) {
    overlay(
      'prompt_${kind.name}',
      (context) => showRemotePinPrompt(
        context,
        RemotePinRequest(
          kind: kind,
          deviceId: 'a',
          deviceName: 'Office workstation on the third floor',
          keyFingerprint: 'SHA256:q3Jx9uKf0mYt2aVbLw8cRz1pNs5dHe7gAbCdEf',
          lastError: kind == RemotePromptKind.pin
              ? RemoteErrorCode.pinInvalid
              : null,
          attemptsLeft: 3,
        ),
        selfFingerprint: 'SHA256:8fKd92LmQpXr4TzWbNc6VyHs1aJe3UgEo7Ii0Pn5Rk',
      ),
    );
  }
  overlay(
    'prompt_allow',
    (context) => showRemoteAllowPrompt(
      context,
      const RemoteAllowRequest(
        deviceId: 'b',
        deviceName: 'Laptop of the night shift',
        platform: 'web',
        keyFingerprint: 'SHA256:q3Jx9uKf0mYt2aVbLw8cRz1pNs5dHe7gAbCdEf',
      ),
    ),
  );
}
