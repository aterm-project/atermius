@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Check the direction of direct dependencies, including exports. The public
/// controller can re-export types for compatibility without those libraries
/// importing the controller to get them back.
final _directive = RegExp(
  r'''^\s*(?:import|export|part\s+of)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

Iterable<String> _dependencies(File source) sync* {
  for (final match in _directive.allMatches(source.readAsStringSync())) {
    final uri = source.absolute.uri.resolve(match[1]!);
    if (uri.scheme == 'package' && uri.path.startsWith('aterm_client/')) {
      yield uri.path.substring('aterm_client/'.length);
    } else if (uri.isScheme('file') && uri.path.startsWith(_lib.path)) {
      yield uri.path.substring(_lib.path.length);
    }
  }
}

final _lib = Directory('lib').absolute.uri;

Iterable<File> _files(String path) sync* {
  final source = File.fromUri(_lib.resolve(path));
  if (path.endsWith('.dart')) {
    yield source;
  } else {
    yield* Directory(source.path)
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));
  }
}

void main() {
  test(
    'workspace services have no direct dependency on AppController or UI',
    () {
      final sources = [
        'admin',
        'auth',
        'domain',
        'mobile_push',
        'cloud/host_editor_merge.dart',
        'cloud/host_writeback.dart',
        'cloud/vault_reference_catalog.dart',
        'desktop/desktop_tab_sessions.dart',
        'desktop/desktop_tunnels.dart',
        'desktop/rdp_certificate_persistence.dart',
        'records',
        'sftp',
        'ssh',
        'terminal',
        'vault',
        'workspace',
        'remote_access/attach/host_requester.dart',
        'remote_access/attach/opened_hosts.dart',
        'remote_access/attach/session_preview.dart',
        'remote_access/attach/session_viewer.dart',
        'sync/automatic_sync_preference.dart',
        'sync/locked_receive_coordinator.dart',
        'sync/sync_hint_dispatcher.dart',
        'sync/sync_now.dart',
        'sync/sync_pass_scheduler.dart',
      ];
      for (final file in sources.expand(_files)) {
        for (final path in _dependencies(file)) {
          expect(
            path != 'app_controller.dart' && !path.startsWith('ui/'),
            isTrue,
            reason: '${file.path} depends on $path',
          );
        }
      }
    },
  );

  test('extracted workspace widgets do not import their containing shells', () {
    for (final file in [
      'ui/cloud_workspace',
      'ui/local_profile',
    ].expand(_files)) {
      expect(
        _dependencies(file),
        isNot(contains('ui/app_shell.dart')),
        reason: file.path,
      );
      expect(
        _dependencies(file),
        isNot(contains('ui/local_profile_flow.dart')),
        reason: file.path,
      );
    }
  });
}
