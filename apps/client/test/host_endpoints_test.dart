import 'package:aterm_client/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

const _sshLogin = HostLogin(kind: AuthKind.password, password: 'ssh-secret');
const _rdpLogin = HostLogin(kind: AuthKind.password, password: 'rdp-secret');

HostRecord _machine() => const HostRecord(
  id: 'h1',
  name: 'Workstation',
  address: '10.0.0.5',
  username: 'root',
  login: _sshLogin,
  tags: ['lab'],
  portForwardProfiles: [
    SshPortForwardProfile(
      id: 'f1',
      name: 'web',
      type: SshPortForwardType.local,
      bindAddress: '127.0.0.1',
      bindPort: 8080,
      destinationAddress: '127.0.0.1',
      destinationPort: 80,
    ),
  ],
).withEndpoint(
  const HostEndpoint(
    protocol: HostProtocol.rdp,
    username: 'Administrator',
    login: _rdpLogin,
  ),
).withEndpoint(const HostEndpoint(protocol: HostProtocol.vnc, port: 5901));

void main() {
  test('a single-protocol host stores exactly the old JSON', () {
    const host = HostRecord(
      id: 'h0',
      name: 'Old',
      address: 'old.example',
      username: 'u',
    );
    expect(host.isMultiProtocol, isFalse);
    expect(host.protocols, [HostProtocol.ssh]);
    expect(host.toJson().containsKey('endpoints'), isFalse);
    expect(HostRecord.fromJson(host.toJson()).toJson(), host.toJson());
  });

  test('endpoints keep their own port and login, shared fields stay', () {
    final host = _machine();
    expect(host.protocols, [
      HostProtocol.ssh,
      HostProtocol.rdp,
      HostProtocol.vnc,
    ]);
    expect(host.defaultProtocol, HostProtocol.ssh);
    final rdp = host.forProtocol(HostProtocol.rdp);
    expect(rdp.id, 'h1');
    expect(rdp.protocol, HostProtocol.rdp);
    expect(rdp.port, 3389);
    expect(rdp.username, 'Administrator');
    expect(rdp.login, _rdpLogin);
    expect(rdp.portForwardProfiles, isEmpty);
    expect(rdp.tags, ['lab']);
    expect(rdp.defaultProtocol, HostProtocol.ssh);
    expect(rdp.isProtocolView, isTrue);
    expect(rdp.validate(), isNull);
    expect(host.forProtocol(HostProtocol.vnc).port, 5901);
    expect(rdp.forProtocol(HostProtocol.ssh).portForwardProfiles, hasLength(1));
    expect(host.validate(), isNull);
  });

  test('a view stores the same canonical JSON as its record', () {
    final host = _machine();
    final json = host.toJson();
    expect(json['protocol'], isNull); // ssh default, as before
    expect(json['port'], 22);
    expect((json['endpoints'] as List).map((e) => (e as Map)['protocol']), [
      'rdp',
      'vnc',
    ]);
    expect(host.forProtocol(HostProtocol.vnc).toJson(), json);
    final back = HostRecord.fromJson(json);
    expect(back.toJson(), json);
    expect(back.forProtocol(HostProtocol.rdp).login, _rdpLogin);
  });

  test('saving a changed view folds the change into the right endpoint', () {
    final rdp = _machine().forProtocol(HostProtocol.rdp);
    final saved = HostRecord.fromJson(
      rdp.copyWith(rdpCertificateSha256: 'a' * 64).toJson(),
    );
    expect(saved.protocol, HostProtocol.ssh);
    expect(saved.rdpCertificateSha256, isNull);
    expect(
      saved.endpointFor(HostProtocol.rdp)!.rdpCertificateSha256,
      'a' * 64,
    );
  });

  test('default protocol can change and protocols can be removed', () {
    final host = _machine().withDefaultProtocol(HostProtocol.rdp);
    expect(host.protocol, HostProtocol.rdp);
    expect(host.defaultProtocol, HostProtocol.rdp);
    expect(host.isProtocolView, isFalse);
    expect(host.toJson()['protocol'], 'rdp');
    expect(host.protocols.first, HostProtocol.rdp);
    final noRdp = host.withoutProtocol(HostProtocol.rdp);
    expect(noRdp.protocols, [HostProtocol.ssh, HostProtocol.vnc]);
    expect(noRdp.protocol, HostProtocol.ssh);
    final noVnc = _machine()
        .forProtocol(HostProtocol.rdp)
        .withoutProtocol(HostProtocol.vnc);
    expect(noVnc.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
    expect(noVnc.defaultProtocol, HostProtocol.ssh);
    expect(
      () => const HostRecord(
        id: 'x',
        name: 'x',
        address: 'x',
        username: 'u',
      ).withoutProtocol(HostProtocol.ssh),
      throwsStateError,
    );
  });

  test('copyWith keeps the other endpoints and the default', () {
    final rdp = _machine().forProtocol(HostProtocol.rdp);
    final renamed = rdp.copyWith(name: 'Renamed');
    expect(renamed.otherEndpoints, rdp.otherEndpoints);
    expect(renamed.defaultProtocol, HostProtocol.ssh);
    expect(HostRecord.fromJson(renamed.toJson()).name, 'Renamed');
  });

  test('unknown or repeated endpoints are rejected', () {
    final json = _machine().toJson();
    expect(
      () => HostRecord.fromJson({
        ...json,
        'endpoints': [
          {'protocol': 'ssh'},
        ],
      }),
      throwsFormatException,
    );
    expect(
      () => HostRecord.fromJson({
        ...json,
        'endpoints': [
          {'protocol': 'rdp', 'surprise': 1},
        ],
      }),
      throwsFormatException,
    );
  });

  test('SSH-only manifest settings survive on a host whose default is RDP', () {
    final host = _machine()
        .withDefaultProtocol(HostProtocol.rdp)
        .copyWithLegacySsh(false);
    expect(host.legacySshEnabled, isFalse);
    expect(host.forProtocol(HostProtocol.ssh).legacySshEnabled, isFalse);
  });

  test('a shown IPv6 endpoint has one pair of brackets', () {
    String shown(String address) => HostRecord(
      id: 'h',
      name: 'h',
      address: address,
      username: 'u',
      port: 22,
    ).endpoint;
    expect(shown('fe80::1'), '[fe80::1]:22');
    expect(shown('[fe80::1]'), '[fe80::1]:22');
    expect(shown('192.0.2.7'), '192.0.2.7:22');
  });

  test('address identity ignores port, case and brackets', () {
    expect(hostAddressIdentity(' Box.Example. '), 'box.example');
    expect(hostAddressIdentity('[FE80::1]'), 'fe80::1');
    final a = _machine();
    final b = const HostRecord(
      id: 'h2',
      name: 'Other',
      address: '10.0.0.5',
      protocol: HostProtocol.rdp,
      port: 3390,
    );
    expect(a.sameAddressAs(b), isTrue);
  });
}
