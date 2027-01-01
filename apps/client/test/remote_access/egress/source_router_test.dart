// Connection Source routing table (design §13.3, I27, I28, I30, I35).
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/egress_fakes.dart';

const _self = '11111111-1111-4111-8111-111111111111';
const _office = '22222222-2222-4222-8222-222222222222';

HostRecord _host(
  HostProtocol protocol, {
  HostConnectionSource? source,
  String? jumpHostId,
}) {
  final host = HostRecord(
    id: 'h-${protocol.name}',
    name: 'Box',
    address: 'box.lan',
    protocol: protocol,
    jumpHostId: jumpHostId,
  );
  return source == null ? host : HostConnectionSource.write(host, source);
}

RemoteSourceContext _context({
  bool web = false,
  Set<String> capabilities = const {
    'relay',
    'cloud_ssh',
    RemoteAccessProtocol.capability,
    RemoteAccessProtocol.serverDesktopGatewayCapability,
    RemoteAccessProtocol.serverDesktopCapability,
  },
  bool cloudSshStartable = true,
  String? requesterUnavailable,
  Map<String, RemoteDeviceView> devices = const {},
  bool allowServerSync = true,
}) => RemoteSourceContext(
  web: web,
  selfDeviceId: _self,
  serverCapabilities: capabilities,
  cloudSshStartable: cloudSshStartable,
  requesterUnavailable: requesterUnavailable,
  device: (id) => devices[id],
  allowServerSync: allowServerSync,
);

final _officeSource = HostConnectionSource.device(_office);

void main() {
  test('restricted PostgreSQL Relay remains usable without cloud SSH', () {
    const caps = {'postgres_sync_core_restricted', 'relay'};
    for (final protocol in HostProtocol.values) {
      final transport = SourceRouter.serverTransport(
        protocol,
        caps,
        allowCloudSsh: true,
      );
      expect(
        transport,
        protocol.isTerminal || protocol == HostProtocol.adb
            ? ServerTransport.relay
            : null,
      );
      final plan = SourceRouter.plan(
        _host(protocol, source: HostConnectionSource.server),
        _context(capabilities: caps),
      );
      expect(plan.available, transport != null);
      expect(plan.serverSync, isFalse);
      expect(plan.route, RemoteSourceRoute.server);
      expect(plan.requiresServerAck, isTrue);
    }
  });

  test('refused or unavailable devices never trigger an egress retry', () {
    for (final code in [
      RemoteErrorCode.deviceLocked,
      RemoteErrorCode.targetOffline,
      RemoteErrorCode.deviceNotFound,
      RemoteErrorCode.remoteAccessOff,
      'UNRECOGNIZED',
    ]) {
      expect(SourceRouter.spawnRefusalFallback(code), isNull);
    }
  });

  group('Local / unset', () {
    test('native connects itself for every protocol', () {
      for (final protocol in HostProtocol.values) {
        for (final source in [null, HostConnectionSource.local]) {
          final plan = SourceRouter.plan(
            _host(protocol, source: source),
            _context(),
          );
          expect(plan.route, RemoteSourceRoute.local);
          expect(plan.serverSync, isFalse);
          expect(plan.requiresServerAck, isFalse);
          expect(plan.available, isTrue);
        }
      }
    });

    test('browser Local SSH keeps today\'s Server Sync rule', () {
      final ssh = _host(HostProtocol.ssh);
      expect(SourceRouter.plan(ssh, _context(web: true)).serverSync, isTrue);
      expect(
        SourceRouter.plan(
          ssh,
          _context(web: true, cloudSshStartable: false),
        ).serverSync,
        isFalse,
      );
      expect(
        SourceRouter.plan(
          ssh,
          _context(web: true, allowServerSync: false),
        ).serverSync,
        isFalse,
      );
      expect(
        SourceRouter.plan(
          _host(HostProtocol.telnet),
          _context(web: true),
        ).serverSync,
        isFalse,
      );
    });

    test('device:self is the identity case (I28)', () {
      final host = _host(
        HostProtocol.rdp,
        source: HostConnectionSource.device(_self),
      );
      final plan = SourceRouter.plan(host, _context(capabilities: const {}));
      expect(plan.route, RemoteSourceRoute.local);
      expect(plan.source, HostConnectionSource.local);
      expect(plan.available, isTrue);
    });
  });

  group('Server', () {
    test('SSH: Server Sync on native and Web when cloud_ssh is there', () {
      final ssh = _host(HostProtocol.ssh, source: HostConnectionSource.server);
      for (final web in [false, true]) {
        final plan = SourceRouter.plan(ssh, _context(web: web));
        expect(plan.route, RemoteSourceRoute.server);
        expect(plan.serverSync, isTrue);
        expect(plan.requiresServerAck, isTrue);
      }
    });

    test('SSH without Server Sync: relay, or unavailable without it', () {
      final ssh = _host(HostProtocol.ssh, source: HostConnectionSource.server);
      final relay = SourceRouter.plan(ssh, _context(cloudSshStartable: false));
      expect(relay.serverSync, isFalse);
      expect(relay.available, isTrue);
      final none = SourceRouter.plan(
        ssh,
        _context(cloudSshStartable: false, capabilities: const {'cloud_ssh'}),
      );
      expect(none.errorCode, RemoteSourceError.serverUnavailable);
    });

    test('Telnet uses the relay; desktops need server_desktop', () {
      final telnet = _host(
        HostProtocol.telnet,
        source: HostConnectionSource.server,
      );
      expect(SourceRouter.plan(telnet, _context()).available, isTrue);
      expect(
        SourceRouter.plan(telnet, _context(capabilities: const {})).errorCode,
        RemoteSourceError.serverUnavailable,
      );
      for (final protocol in [HostProtocol.rdp, HostProtocol.vnc]) {
        final desktop = _host(protocol, source: HostConnectionSource.server);
        expect(SourceRouter.plan(desktop, _context()).available, isTrue);
        expect(
          SourceRouter.plan(
            desktop,
            _context(capabilities: const {'relay'}),
          ).errorCode,
          RemoteSourceError.serverUnavailable,
          reason: 'no fallback to the device (I27)',
        );
      }
    });
  });

  group('Remote Client', () {
    test('available device: egress for every protocol, never Server Sync', () {
      for (final web in [false, true]) {
        for (final protocol in [
          HostProtocol.ssh,
          HostProtocol.telnet,
          HostProtocol.rdp,
          HostProtocol.vnc,
          HostProtocol.adb,
        ]) {
          final plan = SourceRouter.plan(
            _host(protocol, source: _officeSource),
            _context(
              web: web,
              devices: {
                _office: deviceView(
                  _office,
                  features: const {
                    RemoteFeature.egress,
                    RemoteFeature.serverDesktop,
                  },
                ),
              },
            ),
          );
          expect(plan.route, RemoteSourceRoute.device, reason: '$protocol');
          expect(plan.deviceId, _office);
          expect(plan.deviceName, 'Office PC');
          expect(plan.serverSync, isFalse);
          expect(plan.requiresServerAck, isFalse);
          expect(plan.available, isTrue);
          expect(
            plan.desktopBridge,
            web &&
                (protocol == HostProtocol.rdp || protocol == HostProtocol.vnc),
          );
        }
      }
    });

    final table = <String, (RemoteSourceContext, String)>{
      'offline': (
        _context(devices: {_office: deviceView(_office, online: false)}),
        RemoteErrorCode.targetOffline,
      ),
      'remote access off': (
        _context(
          devices: {_office: deviceView(_office, remoteAccessEnabled: false)},
        ),
        RemoteErrorCode.remoteAccessOff,
      ),
      'locked': (
        _context(devices: {_office: deviceView(_office, locked: true)}),
        RemoteErrorCode.deviceLocked,
      ),
      'unknown device': (_context(), RemoteErrorCode.deviceNotFound),
      'no egress feature': (
        _context(devices: {_office: deviceView(_office, features: const {})}),
        RemoteErrorCode.featureUnavailable,
      ),
      'server without remote_access': (
        _context(
          capabilities: const {'relay', 'cloud_ssh'},
          devices: {_office: deviceView(_office)},
        ),
        RemoteErrorCode.disabled,
      ),
      'requester side unavailable here': (
        _context(
          requesterUnavailable: RemoteErrorCode.platformUnsupported,
          devices: {_office: deviceView(_office)},
        ),
        RemoteErrorCode.platformUnsupported,
      ),
    };
    for (final MapEntry(key: name, value: (context, code)) in table.entries) {
      test('$name → $code, no fallback', () {
        for (final protocol in HostProtocol.values) {
          final plan = SourceRouter.plan(
            _host(protocol, source: _officeSource),
            context,
          );
          expect(plan.route, RemoteSourceRoute.device);
          expect(plan.errorCode, code, reason: '$protocol');
          expect(plan.serverSync, isFalse);
        }
      });
    }

    test('a PIN lock in the advert dials anyway: it may be a temporary '
        'lockout and a resumable grant still connects; the handshake says '
        'which', () {
      for (final protocol in HostProtocol.values) {
        final plan = SourceRouter.plan(
          _host(protocol, source: _officeSource),
          _context(devices: {_office: deviceView(_office, pinLocked: true)}),
        );
        expect(plan.route, RemoteSourceRoute.device);
        expect(plan.errorCode, isNull, reason: '$protocol');
        expect(plan.deviceId, _office);
      }
    });

    test('browser ADB uses egress without a server desktop grant', () {
      final context = _context(
        web: true,
        capabilities: const {RemoteAccessProtocol.capability},
        devices: {
          _office: deviceView(_office, features: const {RemoteFeature.egress}),
        },
      );
      final host = _host(HostProtocol.adb, source: _officeSource);
      final plan = SourceRouter.plan(host, context);
      expect(plan.available, isTrue);
      expect(plan.route, RemoteSourceRoute.device);
      expect(plan.desktopBridge, isFalse);
      expect(
        SourceRouter.plan(host.copyWith(jumpHostId: 'jump'), context).available,
        isFalse,
      );
    });

    test('browser desktops need the bridge on both sides', () {
      final rdp = _host(HostProtocol.rdp, source: _officeSource);
      expect(
        SourceRouter.plan(
          rdp,
          _context(web: true, devices: {_office: deviceView(_office)}),
        ).errorCode,
        RemoteSourceError.desktopBridgeUnavailable,
        reason: 'the device does not advertise server_desktop',
      );
      expect(
        SourceRouter.plan(
          rdp,
          _context(
            web: true,
            capabilities: const {RemoteAccessProtocol.capability},
            devices: {
              _office: deviceView(
                _office,
                features: const {
                  RemoteFeature.egress,
                  RemoteFeature.serverDesktop,
                },
              ),
            },
          ),
        ).errorCode,
        RemoteSourceError.desktopBridgeUnavailable,
        reason: 'the server has no bridge',
      );
      expect(
        SourceRouter.plan(
          _host(HostProtocol.vnc, source: _officeSource, jumpHostId: 'j'),
          _context(
            web: true,
            devices: {
              _office: deviceView(
                _office,
                features: const {
                  RemoteFeature.egress,
                  RemoteFeature.serverDesktop,
                },
              ),
            },
          ),
        ).errorCode,
        RemoteSourceError.desktopJumpInBrowser,
      );
    });

    test('an override wins over the stored source', () {
      final plan = SourceRouter.plan(
        _host(HostProtocol.ssh, source: HostConnectionSource.server),
        _context(devices: {_office: deviceView(_office)}),
        override: _officeSource,
      );
      expect(plan.route, RemoteSourceRoute.device);
      expect(plan.requiresServerAck, isFalse);
    });
  });

  test('error text names the device and the host', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      remoteSourceErrorText(
        RemoteErrorCode.remoteAccessOff,
        deviceName: 'Office PC',
        l10n: l10n,
      ),
      contains('Office PC'),
    );
    expect(
      remoteSourceErrorText(
        RemoteErrorCode.serverSourceUnconfirmed,
        hostName: 'db',
        l10n: l10n,
      ),
      contains('db'),
    );
    expect(
      remoteSourceErrorText(RemoteSourceError.serverUnavailable, l10n: l10n),
      l10n.remoteEgressServerUnavailable,
    );
    expect(
      remoteSourceErrorText(
        const RemoteAccessException(RemoteErrorCode.targetOffline),
        deviceName: 'Office PC',
        l10n: l10n,
      ),
      isNotEmpty,
    );
  });
}
