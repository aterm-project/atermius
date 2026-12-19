import 'package:aterm_client/domain/host_endpoint_json.dart';
import 'package:aterm_client/domain/host_security_conflict_merge.dart';
import 'package:aterm_client/domain/latest_wins_merge.dart';
import 'package:aterm_client/domain/merge.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

const _id = '11111111-1111-4111-8111-111111111111';

HostLogin _password(String value) =>
    HostLogin(kind: AuthKind.password, password: value);

/// An SSH Host (the base of every scenario).
HostRecord _ssh({String password = 'ssh-old'}) => HostRecord(
  id: _id,
  name: 'Workstation',
  address: '10.0.0.5',
  username: 'root',
  login: _password(password),
  authKind: AuthKind.password,
);

HostEndpoint _rdp({String password = 'rdp-old', int port = 3389}) =>
    HostEndpoint(
      protocol: HostProtocol.rdp,
      port: port,
      username: 'Administrator',
      login: _password(password),
    );

Map<String, Object?> _json(HostRecord host) => host.toJson();

HostRecord _read(Map<String, Object?> json) {
  final host = HostRecord.fromJson(Map<String, dynamic>.from(json));
  expect(host.validate(), isNull, reason: '$json');
  return host;
}

Map<String, Object?> _latestWins(
  HostRecord base,
  HostRecord local,
  HostRecord remote,
) => mergeLatestWinsFields(
  base: _json(base),
  local: _json(local),
  remote: _json(remote),
)!;

void main() {
  group('latest-wins merge of multi-protocol Hosts', () {
    test('one device adds RDP while another changes the SSH password', () {
      final base = _ssh();
      final addsRdp = base.withEndpoint(_rdp());
      final newPassword = _ssh(password: 'ssh-new');

      for (final (local, remote) in [
        (newPassword, addsRdp),
        (addsRdp, newPassword),
      ]) {
        final merged = _read(_latestWins(base, local, remote));
        expect(merged.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
        expect(merged.defaultProtocol, HostProtocol.ssh);
        expect(merged.login, _password('ssh-new'));
        final rdp = merged.forProtocol(HostProtocol.rdp);
        expect(rdp.login, _password('rdp-old'));
        expect(rdp.username, 'Administrator');
      }
    });

    test(
      'one device changes the default while another edits the RDP login',
      () {
        final base = _ssh().withEndpoint(_rdp());
        final rdpDefault = base.withDefaultProtocol(HostProtocol.rdp);
        final rdpLogin = base.withEndpoint(_rdp(password: 'rdp-new'));

        for (final (local, remote) in [
          (rdpDefault, rdpLogin),
          (rdpLogin, rdpDefault),
        ]) {
          final json = _latestWins(base, local, remote);
          final merged = _read(json);
          expect(merged.defaultProtocol, HostProtocol.rdp);
          expect(merged.protocol, HostProtocol.rdp);
          expect(merged.login, _password('rdp-new'));
          expect(merged.username, 'Administrator');
          expect(
            merged.forProtocol(HostProtocol.ssh).login,
            _password('ssh-old'),
          );
          // Stored canonically: RDP at the top level, SSH in endpoints.
          expect(json['protocol'], 'rdp');
          expect(json['port'], 3389);
          expect(
            (json['endpoints']! as List).single,
            containsPair('protocol', 'ssh'),
          );
        }
      },
    );

    test('a protocol switch never carries the other protocol\'s login', () {
      final base = _ssh();
      // The local device turned the SSH Host into an RDP Host.
      final switched = HostRecord(
        id: _id,
        name: 'Workstation',
        address: '10.0.0.5',
        port: 3389,
        protocol: HostProtocol.rdp,
        username: 'Administrator',
        login: _password('rdp-only'),
      );
      final remote = _ssh(password: 'ssh-new');
      final result = mergeLatestWinsFields(
        base: _json(base),
        local: _json(switched),
        remote: _json(remote),
      );
      expect(
        result,
        isNull,
        reason: 'conflicting legacy replacements keep the whole local record',
      );
      final merged = _read(result ?? _json(switched));
      expect(merged.protocols, [HostProtocol.rdp]);
      expect(merged.login, _password('rdp-only'));
      expect(merged.username, 'Administrator');
    });

    test(
      'a legacy protocol replacement cannot take a concurrent SSH rotation',
      () {
        final base = _ssh();
        final switched = base.copyWith(protocol: HostProtocol.rdp, port: 3389);
        final result = mergeLatestWinsFields(
          base: _json(base),
          local: _json(switched),
          remote: _json(_ssh(password: 'ssh-new')),
        );
        expect(result, isNull);
        final merged = _read(result ?? _json(switched));
        expect(merged.protocols, [HostProtocol.rdp]);
        expect(merged.login, base.login);
      },
    );

    test('a local address change keeps every target and pin local', () {
      final base = _ssh().withEndpoint(_rdp());
      final moved = base.copyWith(address: '10.0.0.9');
      final pinned = base.withEndpoint(
        _rdp().copyWith(rdpCertificateSha256: 'a' * 64),
      );
      final merged = _read(_latestWins(base, moved, pinned));
      expect(merged.address, '10.0.0.9');
      expect(merged.forProtocol(HostProtocol.rdp).rdpCertificateSha256, isNull);

      // The other way round the pin wins with its own address.
      final kept = _read(_latestWins(base, pinned, moved));
      expect(kept.address, '10.0.0.5');
      expect(kept.forProtocol(HostProtocol.rdp).rdpCertificateSha256, 'a' * 64);
    });

    test('edits of different protocols on both sides are all kept', () {
      final base = _ssh().withEndpoint(_rdp());
      final vnc = base.withEndpoint(
        const HostEndpoint(protocol: HostProtocol.vnc, port: 5901),
      );
      final rdpPort = base.withEndpoint(_rdp(port: 3390));
      final merged = _read(_latestWins(base, vnc, rdpPort));
      expect(merged.protocols, [
        HostProtocol.ssh,
        HostProtocol.rdp,
        HostProtocol.vnc,
      ]);
      expect(merged.forProtocol(HostProtocol.rdp).port, 3390);
      expect(merged.forProtocol(HostProtocol.vnc).port, 5901);
    });

    test('a protocol one side removed and the other edited stays when the '
        'local edit touched it', () {
      final base = _ssh().withEndpoint(_rdp());
      final removed = base.withoutProtocol(HostProtocol.rdp);
      final edited = base.withEndpoint(_rdp(password: 'rdp-new'));
      final keptByLocal = _read(_latestWins(base, edited, removed));
      expect(keptByLocal.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
      expect(
        keptByLocal.forProtocol(HostProtocol.rdp).login,
        _password('rdp-new'),
      );
      final removedByLocal = _read(_latestWins(base, removed, edited));
      expect(removedByLocal.protocols, [HostProtocol.ssh]);
    });

    test('a default the remote removed falls back to the whole local unit', () {
      final base = _ssh().withEndpoint(_rdp());
      final localDefault = base.withDefaultProtocol(HostProtocol.rdp);
      final remoteRemoved = base
          .withoutProtocol(HostProtocol.rdp)
          .copyWith(name: 'Renamed');
      final json = _latestWins(base, localDefault, remoteRemoved);
      final merged = _read(json);
      expect(merged.name, 'Renamed');
      expect(merged.defaultProtocol, HostProtocol.rdp);
      expect(merged.protocols, [HostProtocol.rdp, HostProtocol.ssh]);
    });

    test('both sides removing the last two protocols keeps the local unit', () {
      final base = _ssh().withEndpoint(_rdp());
      final noRdp = base.withoutProtocol(HostProtocol.rdp);
      final noSsh = base.withoutProtocol(HostProtocol.ssh);
      final merged = _read(_latestWins(base, noRdp, noSsh));
      expect(merged.protocols, [HostProtocol.ssh]);
    });

    test('the result never repeats a protocol or loses parseability', () {
      final base = _ssh().withEndpoint(_rdp());
      final variants = <HostRecord>[
        base,
        base.withDefaultProtocol(HostProtocol.rdp),
        base.withEndpoint(_rdp(password: 'x')),
        base.withoutProtocol(HostProtocol.rdp),
        base.withEndpoint(
          const HostEndpoint(protocol: HostProtocol.vnc, port: 5900),
        ),
        base
            .withEndpoint(
              const HostEndpoint(protocol: HostProtocol.telnet, port: 23),
            )
            .withDefaultProtocol(HostProtocol.telnet),
        base.copyWith(address: '10.0.0.7'),
        _ssh(password: 'other'),
      ];
      for (final local in variants) {
        for (final remote in variants) {
          final json = _latestWins(base, local, remote);
          final parsed = HostEndpointsJson.tryParse(json);
          expect(parsed, isNotNull);
          final merged = _read(json);
          expect(merged.protocols.toSet().length, merged.protocols.length);
        }
      }
    });

    test('single-protocol Hosts keep the classic unit shapes', () {
      const host = <String, Object?>{
        'id': _id,
        'type': 'host',
        'name': 'Desktop',
        'address': 'desk.example',
        'port': 3389,
        'protocol': 'rdp',
        'username': 'ops',
        'group_id': null,
        'credential_id': null,
        'jump_host_id': null,
        'auth_kind': 'password',
        'color': 0,
        'tags': <String>[],
        'is_favorite': false,
      };
      final merged = mergeLatestWinsFields(
        base: host,
        local: {...host, 'port': 3390},
        remote: {
          ...host,
          'login': {'kind': 'password', 'password': 'p'},
        },
      );
      expect(merged, {
        ...host,
        'port': 3390,
        'login': {'kind': 'password', 'password': 'p'},
      });
    });
  });

  group('review merges', () {
    test('endpoints is a credential and a connection-security field', () {
      expect(conflictKindFor('endpoints'), ConflictKind.credential);
      expect(isCredentialMergeField('endpoints'), isTrue);
      expect(isConnectionSecurityMergeField('endpoints'), isTrue);
      expect(hostSecurityMergeKeys, contains('endpoints'));
    });

    test('three-way merge keeps the endpoint keys of one side together', () {
      final base = _ssh().withEndpoint(_rdp());
      final local = _json(base.withDefaultProtocol(HostProtocol.rdp));
      final remote = _json(base.withEndpoint(_rdp(password: 'rdp-new')));
      final merged = mergeRecord(
        base: _json(base),
        local: local,
        remote: remote,
      );
      expect(merged.clean, isFalse);
      expect(merged.conflicts.keys, containsAll(['protocol', 'endpoints']));
      // The candidate is the remote unit whole: parseable, no repeats.
      final candidate = _read(merged.value);
      expect(candidate.defaultProtocol, HostProtocol.ssh);
      expect(
        candidate.forProtocol(HostProtocol.rdp).login,
        _password('rdp-new'),
      );
      expect(
        isAutomaticMergeSafe(
          base: _json(base),
          local: _json(base),
          remote: remote,
          result: mergeRecord(
            base: _json(base),
            local: _json(base),
            remote: remote,
          ),
        ),
        isFalse,
      );
    });

    test('a one-sided endpoint change merges cleanly as a unit', () {
      final base = _ssh().withEndpoint(_rdp());
      final remote = _json(base.withDefaultProtocol(HostProtocol.rdp));
      final local = _json(base.copyWith(name: 'Renamed'));
      final merged = mergeRecord(
        base: _json(base),
        local: local,
        remote: remote,
      );
      expect(merged.clean, isTrue);
      final host = _read(merged.value);
      expect(host.name, 'Renamed');
      expect(host.defaultProtocol, HostProtocol.rdp);
    });

    test(
      'security review lists endpoints per protocol and keeps one branch',
      () {
        final base = _ssh().withEndpoint(_rdp());
        final conflict = base.withEndpoint(_rdp(port: 3390, password: 'c'));
        final current = base
            .withDefaultProtocol(HostProtocol.rdp)
            .withEndpoint(_rdp(password: 'h'));
        final preview = previewHostSecurityConflict(
          conflictId: _id,
          recordId: _id,
          baseRevisionId: _id,
          branchRevisionId: _id,
          currentHeadRevisionId: _id,
          base: _json(base),
          conflict: _json(conflict),
          current: _json(current),
        );
        expect(preview, isNotNull);
        final rows = {for (final row in preview!.fields) row.label: row};
        expect(rows['Protocols']?.base, 'SSH, RDP');
        expect(rows['Default protocol']?.conflict, 'SSH');
        expect(rows['Default protocol']?.current, 'RDP');
        expect(rows['RDP · Port']?.conflict, '3390');
        expect(rows['RDP · Port']?.current, '3389');
        expect(rows['SSH · Port']?.current, '22');
        expect(rows.containsKey('Port'), isFalse);
        final shown = preview.fields
            .expand((row) => [row.base, row.conflict, row.current])
            .join(' ');
        expect(shown, isNot(contains('ssh-old')));
        expect(shown, isNot(contains('rdp-old')));

        for (final choice in HostSecurityMergeBranch.values) {
          final merged = mergeHostSecurityConflictRecord(
            recordId: _id,
            base: _json(base),
            conflict: _json(conflict),
            current: _json(current),
            choice: choice,
          );
          expect(merged, isNotNull);
          final host = _read(merged!);
          final chosen = choice == HostSecurityMergeBranch.conflict
              ? conflict
              : current;
          expect(host.toJson(), chosen.toJson());
        }
      },
    );
  });
}
