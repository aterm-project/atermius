import 'package:aterm_client/crypto/jcs.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:aterm_client/workspace/workspace_ssh_binding.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/l10n_fixture.dart';

void main() {
  useAppLocaleFixture('en');
  const target = HostRecord(
    id: 'target',
    name: 'target',
    address: 'example.invalid',
  );
  const hop = HostRecord(id: 'jump', name: 'jump', address: 'jump.invalid');
  late TerminalTabSession tab;
  late WorkspaceSshBinding binding;
  late Map<String, CredentialRecord> credentials;
  late bool changeTarget;

  setUp(() {
    changeTarget = false;
    tab = TerminalTabSession(id: 'tab', host: target)
      ..temporaryJumpHostId = hop.id;
    credentials = {};
    for (final host in [target, hop]) {
      tab.connectionHostSnapshots[host.id] = canonicalJson(host.toJson());
      tab.connectionCredentialFingerprints[host.id] = host.id;
      credentials[host.id] = CredentialRecord(
        id: host.id,
        name: host.name,
        username: 'test',
      );
    }
    binding = WorkspaceSshBinding(
      sshHost: (id) => id == target.id ? target : hop,
      jumpHostIds: (host, temporaryId) => [temporaryId!],
      credentialFor: (host) => credentials[host.id],
      fingerprint: (credential) async {
        if (changeTarget && credential.id == hop.id) {
          credentials.remove(target.id);
        }
        return credential.id;
      },
    );
  });

  test(
    'tmux requires the original SSH target and temporary jump credential',
    () async {
      await binding.validate(tab, target);
      tab.connectionCredentialFingerprints[hop.id] = 'different';
      await expectLater(binding.validate(tab, target), throwsStateError);
      tab.connectionCredentialFingerprints.remove(hop.id);
      await expectLater(binding.validate(tab, target), throwsStateError);
    },
  );

  test(
    'a changed target during jump fingerprinting invalidates the route',
    () async {
      changeTarget = true;
      await expectLater(binding.validate(tab, target), throwsStateError);
    },
  );
}
