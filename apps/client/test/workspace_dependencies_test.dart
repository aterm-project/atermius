@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Check the direction of direct dependencies, including exports. The public
/// controller can re-export types for compatibility without those libraries
/// importing the controller to get them back.
final _directive = RegExp(
  r'''^[ \t]*(?:import|export|part(?:\s+of)?)\s+(['"][^;]+);''',
  multiLine: true,
);
final _quotedUri = RegExp(r'''['"]([^'"]+)['"]''');

Iterable<String> _dependencies(File source) sync* {
  for (final clause in _directive.allMatches(source.readAsStringSync())) {
    // Conditional imports have a separate URI for each supported platform.
    for (final match in _quotedUri.allMatches(clause[1]!)) {
      final uri = source.absolute.uri.resolve(match[1]!);
      if (uri.scheme == 'package' && uri.path.startsWith('aterm_client/')) {
        yield uri.path.substring('aterm_client/'.length);
      } else if (uri.isScheme('file') && uri.path.startsWith(_lib.path)) {
        yield uri.path.substring(_lib.path.length);
      }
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
        'controller',
        'src/controller',
        'devices',
        'cloud/cloud_access_service.dart',
        'cloud/team_key_monitor.dart',
        'cloud/offline_workspace.dart',
        'credential_visibility',
        'import/termius_transfer_target.dart',
        'mcp/app_mcp_workspace.dart',
        'web/page_address.dart',
        'remote_access/attach/app_adapters.dart',
        'remote_access/egress/source_dispatch.dart',
        'remote_access/egress/source_dispatch_transport.dart',
        'sync/local_vault_import.dart',
        'sync/sync_cycle.dart',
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

  test('the facade owns assembly and is the only entry into private features', () {
    const root = 'app_controller.dart';
    const features = 'src/controller/';
    final imports = <String, Set<String>>{};
    for (final file in _files('')) {
      final name = file.absolute.uri.path.substring(_lib.path.length);
      final targets = imports[name] = _dependencies(file).toSet();
      if (name != root && !name.startsWith(features)) {
        expect(
          targets.where((item) => item.startsWith(features)),
          isEmpty,
          reason: '$name reaches into a private controller',
        );
      }
      if (name != 'main.dart' && !name.startsWith('ui/')) {
        expect(
          targets,
          isNot(contains(root)),
          reason: '$name needs a workspace contract',
        );
      }
      if (name == root || name.startsWith(features)) {
        final lines = file.readAsLinesSync();
        expect(
          lines.any((line) => line.trimLeft().startsWith('part ')),
          isFalse,
          reason: '$name must remain an independent Dart library',
        );
        expect(
          lines.length,
          lessThanOrEqualTo(name == root ? 500 : 650),
          reason:
              'Keep the entry point focused on wiring and each feature on one responsibility: $name',
        );
      }
    }
    // A service must never reach back into the UI via another import, even
    // through a platform barrel. Report the actual path when it happens.
    final seen = <String>{};
    final visiting = <String>{};
    void visit(String name, List<String> path) {
      if (name.startsWith('ui/')) {
        fail('UI dependency: ${[...path, name].join(' -> ')}');
      }
      if (!visiting.add(name)) {
        if (name == root || name.startsWith(features)) {
          fail('Workspace dependency cycle: ${[...path, name].join(' -> ')}');
        }
        return;
      }
      if (seen.add(name)) {
        for (final next in imports[name] ?? const <String>{}) {
          visit(next, [...path, name]);
        }
      }
      visiting.remove(name);
    }

    visit(root, []);
    expect(
      imports.keys.where((f) => f.startsWith(features) && !seen.contains(f)),
      isEmpty,
      reason:
          'Remove unused controller modules or wire them into the workspace',
    );
  });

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
