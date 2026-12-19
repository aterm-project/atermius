import 'dart:convert';

import 'package:aterm_client/domain/host_login_export.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/record_history_dialog.dart';
import 'package:aterm_client/ui/record_version_compare.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _sshLogin = HostLogin(kind: AuthKind.password, password: 'ssh-secret');
const _rdpLogin = HostLogin(kind: AuthKind.password, password: 'rdp-secret');

HostRecord _machine() =>
    const HostRecord(
          id: 'h1',
          name: 'Workstation',
          address: '10.0.0.5',
          username: 'root',
          login: _sshLogin,
          jumpHostId: 'bastion',
        )
        .withEndpoint(
          const HostEndpoint(
            protocol: HostProtocol.rdp,
            username: 'Administrator',
            login: _rdpLogin,
          ),
        )
        .withEndpoint(
          const HostEndpoint(protocol: HostProtocol.vnc, port: 5901),
        );

Map<String, dynamic> _json(HostRecord host) =>
    Map<String, dynamic>.from(host.toJson());

void main() {
  late AppLocalizations l10n;
  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  group('version history', () {
    test('a changed default is reported as the default, nothing else', () {
      final older = _machine();
      final newer = older.withDefaultProtocol(HostProtocol.rdp);
      expect(
        recordHistoryChangedFields(newer: _json(newer), older: _json(older)),
        ['default_protocol'],
      );
      expect(
        recordHistoryFieldLabel(l10n, 'host', 'default_protocol'),
        'Default protocol',
      );
    });

    test('endpoint changes are named per protocol', () {
      final older = _machine();
      final newer = older
          .withEndpoint(
            const HostEndpoint(
              protocol: HostProtocol.rdp,
              port: 3390,
              username: 'Administrator',
              login: HostLogin(kind: AuthKind.password, password: 'changed'),
            ),
          )
          .withoutProtocol(HostProtocol.vnc);
      final fields = recordHistoryChangedFields(
        newer: _json(newer),
        older: _json(older),
      );
      expect(fields, containsAll(['protocols', 'rdp.port', 'rdp.login']));
      expect(fields, isNot(contains('endpoints')));
      expect(fields, isNot(contains('port')));
      expect(recordHistoryFieldLabel(l10n, 'host', 'rdp.port'), 'RDP · Port');
      expect(
        recordHistoryFieldLabel(l10n, 'host', 'rdp.login'),
        'RDP · Sign-in',
      );
      expect(recordHistoryFieldLabel(l10n, 'host', 'protocols'), 'Protocols');
    });

    test('adding a protocol to a single-protocol Host is reported as such', () {
      const older = HostRecord(
        id: 'h1',
        name: 'Box',
        address: '10.0.0.5',
        username: 'root',
      );
      final newer = older.withEndpoint(
        const HostEndpoint(protocol: HostProtocol.rdp, username: 'admin'),
      );
      final fields = recordHistoryChangedFields(
        newer: _json(newer),
        older: _json(older),
      );
      expect(fields, containsAll(['protocols', 'rdp.port', 'rdp.username']));
      expect(fields, isNot(contains('username')));
    });

    test('single-protocol Hosts keep their plain field names', () {
      const older = HostRecord(
        id: 'h1',
        name: 'Box',
        address: '10.0.0.5',
        username: 'root',
      );
      expect(
        recordHistoryChangedFields(
          newer: _json(older.copyWith(port: 2222)),
          older: _json(older),
        ),
        ['port'],
      );
    });

    test('the compare rows show every protocol, hide secrets, and the '
        'restored version keeps its endpoints', () {
      final version = _machine();
      final current = version
          .withoutProtocol(HostProtocol.rdp)
          .withEndpoint(
            const HostEndpoint(protocol: HostProtocol.vnc, port: 5902),
          );
      final rows = recordVersionCompareRows(
        l10n: l10n,
        current: _json(current),
        version: _json(version),
      );
      final byField = {for (final row in rows) row.field: row};
      expect(byField['protocols']!.current, 'SSH, VNC');
      expect(byField['protocols']!.version, 'SSH, RDP, VNC');
      expect(byField['protocols']!.changed, isTrue);
      expect(byField['rdp.port']!.version, '3389');
      expect(byField['rdp.port']!.current, '—');
      expect(byField['rdp.port']!.label, 'RDP · Port');
      expect(byField['rdp.login']!.version, isNot(contains('rdp-secret')));
      expect(byField['vnc.port']!.current, '5902');
      expect(byField['vnc.port']!.version, '5901');
      expect(byField['ssh.username']!.changed, isFalse);
      final shown = rows.expand((r) => [r.current, r.version]).join(' ');
      expect(shown, isNot(contains('ssh-secret')));
      expect(shown, isNot(contains('rdp-secret')));
      // Order: protocols and default first, then SSH, RDP, VNC fields.
      final order = rows.map((r) => r.field).toList();
      expect(order.indexOf('protocols'), lessThan(order.indexOf('ssh.port')));
      expect(order.indexOf('ssh.port'), lessThan(order.indexOf('rdp.port')));
      expect(order.indexOf('rdp.port'), lessThan(order.indexOf('vnc.port')));

      // What a restore reads back from the version's plaintext.
      final restored = HostRecord.fromJson(_json(version));
      expect(restored.protocols, version.protocols);
      expect(restored.forProtocol(HostProtocol.rdp).login, _rdpLogin);
      expect(restored.toJson(), version.toJson());
    });
  });

  group('login export', () {
    Future<(Map<String, dynamic>, HostLoginExport)> export(
      HostRecord host, {
      Map<String, CredentialRecord> credentials = const {},
      List<HostRecord> others = const [],
    }) async {
      final result = await exportHostLogin(
        host: host,
        credentialFor: (view) {
          final login = view.login;
          if (login != null) {
            return CredentialRecord(
              id: 'inline-${view.protocol.name}',
              name: view.name,
              username: view.username,
              kind: login.kind,
              secret: login.password,
              privateKey: login.privateKey,
            );
          }
          return credentials['${view.id}/${view.protocol.name}'];
        },
        hostById: (id) => others.where((h) => h.id == id).firstOrNull,
      );
      return (jsonDecode(result.json) as Map<String, dynamic>, result);
    }

    test('every protocol is exported with its own login', () async {
      final bastion =
          const HostRecord(
                id: 'bastion',
                name: 'bastion',
                address: '10.0.0.1',
                port: 3389,
                protocol: HostProtocol.rdp,
              )
              .withEndpoint(
                const HostEndpoint(
                  protocol: HostProtocol.ssh,
                  port: 2200,
                  username: 'relay',
                  login: HostLogin(
                    kind: AuthKind.password,
                    password: 'relay-secret',
                  ),
                ),
              );
      final (json, result) = await export(_machine(), others: [bastion]);
      expect(json['protocol'], 'ssh');
      expect(json['password'], 'ssh-secret');
      expect(json['endpoints'], [
        {
          'protocol': 'rdp',
          'port': 3389,
          'username': 'Administrator',
          'password': 'rdp-secret',
        },
        {'protocol': 'vnc', 'port': 5901},
      ]);
      // The Jump Host is reached through its SSH endpoint.
      expect(json['jump_hosts'], [
        {
          'name': 'bastion',
          'protocol': 'ssh',
          'host': '10.0.0.1',
          'port': 2200,
          'username': 'relay',
          'password': 'relay-secret',
        },
      ]);
      expect(result.hasSecret, isTrue);
    });

    test('a protocol view exports its own login at the top level', () async {
      final (json, _) = await export(_machine().forProtocol(HostProtocol.rdp));
      expect(json['protocol'], 'rdp');
      expect(json['username'], 'Administrator');
      expect(json['password'], 'rdp-secret');
      expect(json.containsKey('jump_hosts'), isFalse);
      final endpoints = (json['endpoints'] as List).cast<Map>();
      expect(endpoints.map((e) => e['protocol']), ['ssh', 'vnc']);
      expect(endpoints.first['password'], 'ssh-secret');
    });

    test('a secret saved only for another protocol still counts', () async {
      final host = const HostRecord(
        id: 'h2',
        name: 'Desk',
        address: '10.0.0.9',
        port: 5900,
        protocol: HostProtocol.vnc,
      ).withEndpoint(
        const HostEndpoint(
          protocol: HostProtocol.rdp,
          username: 'admin',
          login: _rdpLogin,
        ),
      );
      final (json, result) = await export(host);
      expect(json.containsKey('password'), isFalse);
      expect((json['endpoints'] as List).single['password'], 'rdp-secret');
      expect(result.hasSecret, isTrue);
    });
  });
}
