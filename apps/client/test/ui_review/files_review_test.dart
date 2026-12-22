// Screenshots and automatic findings of the file manager and its dialogs; see
// support.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/sftp/external_edit_platform.dart';
import 'package:aterm_client/sftp/external_edit_policy.dart';
import 'package:aterm_client/sftp/remote_file_operations.dart';
import 'package:aterm_client/sftp/sftp_text_editor_service.dart';
import 'package:aterm_client/ssh/file_workspace_controller.dart';
import 'package:aterm_client/ssh/local_profile_sftp_controller.dart';
import 'package:aterm_client/ssh/scp_transfer_types.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:aterm_client/ui/file_copy_route_dialog.dart';
import 'package:aterm_client/ui/file_engine_choice.dart';
import 'package:aterm_client/ui/remote_file_workspace.dart';
import 'package:aterm_client/ui/sftp_text_editor_dialog.dart';
import 'package:aterm_client/ui/transfer_dialog.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/external_edit_fakes.dart';
import '../support/memory_remote_fs.dart';
import 'support.dart';

class _Client extends Fake implements SSHClient {}

class _Session extends Fake implements SSHSession {}

class _Transport extends Fake
    implements
        LocalProfileSftpTransport,
        RemoteFileSystemOperations,
        RemoteFilePermissions {
  _Transport(this.fs, this.mode);
  final MemoryRemoteFs fs;
  final String mode;
  @override
  Future<List<SftpName>> listDirectory(String path) {
    if (mode == 'loading') return Completer<List<SftpName>>().future;
    if (mode == 'denied') {
      throw SftpStatusError(SftpStatusCode.permissionDenied, 'Permission denied');
    }
    return fs.listDirectory(path);
  }

  @override
  Future<SftpFileAttrs?> lstat(String path) => fs.lstat(path);
  @override
  Stream<List<SftpName>> readDirectory(String path) => fs.readDirectory(path);
  @override
  Future<void> createDirectory(String path) => fs.createDirectory(path);
  @override
  Future<void> renameNoReplace(String from, String to) =>
      fs.renameNoReplace(from, to);
  @override
  Future<void> removeFile(String path) => fs.removeFile(path);
  @override
  Future<void> removeDirectory(String path) => fs.removeDirectory(path);
  @override
  Future<int> permissions(String path) async => fs.nodes[path]!.mode;
  @override
  Future<void> setPermissions(String path, int permissions) async {}
  @override
  Future<void> close() async {}
}

const _long =
    'quarterly-financial-report-with-a-very-long-descriptive-name-that-never-ends-v12-final-final.xlsx';
const _deep =
    '/srv/customers/european-region/production-environment/releases/2026-12-22/artifacts';
Completer<void> _transferDone = Completer<void>();
const _host = HostRecord(id: 'h1', name: 'db-primary', address: '10.0.1.21');

MemoryRemoteFs _fs({bool many = true}) {
  final fs = MemoryRemoteFs();
  var path = '';
  for (final part in _deep.substring(1).split('/')) {
    path = '$path/$part';
    fs.addDirectory(path);
  }
  fs
    ..addDirectory('/empty')
    ..addDirectory('$_deep/www')
    ..addDirectory('$_deep/备份')
    ..addDirectory('$_deep/logs')
    ..addFile('$_deep/$_long', 'x' * 9000000)
    ..addFile('$_deep/docker-compose.yml', 'x' * 812)
    ..addFile('$_deep/README.md', 'x' * 2200)
    ..addFile('$_deep/release-2026-12-01.tar.gz', 'x' * 90000)
    ..addLink('$_deep/current', 'www');
  if (many) {
    for (var i = 0; i < 300; i++) {
      fs.addFile('$_deep/trace-${'$i'.padLeft(4, '0')}.log', 'x' * (i + 1));
    }
  }
  return fs;
}

FileWorkspaceController _model(
  MemoryRemoteFs fs, {
  String mode = 'ok',
  String path = _deep,
  ExternalEditPlatform? platform,
  MemorySftpBytesFs? bytes,
}) => FileWorkspaceController(
  connection: SshConnection(client: _Client(), session: _Session()),
  protocol: SshTransferProtocol.sftp,
  initialPath: path,
  host: _host,
  transportFactory: (_) async => _Transport(fs, mode),
  externalEditPlatform: platform,
  externalEditFileSystem: bytes == null ? null : () async => bytes,
);

const _dialogVariants = [
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
];

Future<void> _openMenu(WidgetTester tester, String name) async {
  final row = find.byKey(ValueKey('remote_file_row_$name'));
  await tester.tapAt(
    tester.getCenter(row),
    buttons: kSecondaryMouseButton,
    kind: PointerDeviceKind.mouse,
  );
  await settleUi(tester);
}

Future<void> _item(WidgetTester tester, String action) async {
  await tester.tap(find.byKey(ValueKey('file_menu_$action')));
  await settleUi(tester);
}

/// One file manager state: [mode] for the listing, [act] to bring it on.
void _state(
  String name, {
  String mode = 'ok',
  String path = _deep,
  bool many = true,
  bool dialog = false,
  bool panes = false,
  Future<void> Function(WidgetTester, FileWorkspaceController, UiVariant)? act,
}) {
  for (final variant in uiVariants) {
    if (dialog && !_dialogVariants.contains(variant.name)) continue;
    testWidgets('$name ${variant.name}', (tester) async {
      final fs = _fs(many: many);
      final model = _model(fs, mode: mode, path: path);
      final other = panes ? _model(fs, path: '/empty') : null;
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => Scaffold(
          body: SafeArea(
            child: other != null && variant.size.width > 700
                ? Row(
                    children: [
                      Expanded(child: RemoteFileWorkspace(controller: model)),
                      const SizedBox(width: 8),
                      Expanded(child: RemoteFileWorkspace(controller: other)),
                    ],
                  )
                : RemoteFileWorkspace(controller: model),
          ),
        ),
        act: act == null ? null : () => act(tester, model, variant),
      );
      if (!_transferDone.isCompleted) _transferDone.complete();
      await tester.pump();
      // Not awaited: closing waits for jobs on the fake clock.
      unawaited(model.close());
      unawaited(other?.close());
      await tester.pump(const Duration(seconds: 30));
      _transferDone = Completer<void>();
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  _state(
    'fm_list',
    act: (tester, model, _) async {
      await tester.tap(find.text('README.md'));
    },
  );
  _state('fm_two_panes', panes: true, many: false);
  _state('fm_empty', path: '/empty');
  _state('fm_denied', mode: 'denied');
  _state('fm_loading', mode: 'loading');
  _state(
    'fm_nomatch',
    act: (tester, model, _) async {
      await tester.tap(find.byKey(const ValueKey('remote_file_search')));
      await settleUi(tester);
      await tester.enterText(
        find.byKey(const ValueKey('remote_file_search_input')),
        'zzzz',
      );
    },
  );
  _state(
    'fm_path_edit',
    many: false,
    act: (tester, model, _) async {
      await tester.tap(find.byKey(const ValueKey('remote_file_path_display')));
    },
  );
  _state(
    'fm_busy',
    many: false,
    act: (tester, model, _) async {
      model.copyToClipboard(
        model.entries.firstWhere((e) => e.filename == _long),
      );
      unawaited(
        model.runTransfer(
          SshTransferTask(
            path: '$_deep/$_long',
            upload: false,
            cancellation: SshTransferCancellation(),
            abort: () async {},
            run: (progress) async {
              progress(
                const SshTransferProgress(
                  3 << 20,
                  9 << 20,
                  SshTransferPhase.transferring,
                ),
              );
              await _transferDone.future;
            },
          ),
        ),
      );
    },
  );
  _state(
    'fm_menu_entry',
    dialog: true,
    many: false,
    act: (tester, model, _) async => _openMenu(tester, 'README.md'),
  );
  _state(
    'fm_menu_actions',
    dialog: true,
    many: false,
    act: (tester, model, _) async {
      await tester.tap(find.byType(PopupMenuButton<String>));
    },
  );
  _state(
    'fm_delete',
    dialog: true,
    many: false,
    act: (tester, model, _) async {
      await _openMenu(tester, _long);
      await _item(tester, 'delete');
    },
  );
  _state(
    'fm_rename_invalid',
    dialog: true,
    many: false,
    act: (tester, model, _) async {
      await _openMenu(tester, _long);
      await _item(tester, 'rename');
      await tester.enterText(
        find.byKey(const ValueKey('file_manager_name_input')),
        'a/b',
      );
    },
  );
  _state(
    'fm_permissions',
    dialog: true,
    many: false,
    act: (tester, model, _) async {
      await _openMenu(tester, _long);
      await _item(tester, 'permissions');
    },
  );
  _state(
    'fm_conflict',
    dialog: true,
    many: false,
    act: (tester, model, _) async {
      await _openMenu(tester, 'README.md');
      await _item(tester, 'copy');
      await _openMenu(tester, 'README.md');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleUi(tester);
      await tester.tap(find.byType(PopupMenuButton<String>));
      await settleUi(tester);
      await tester.tap(find.byType(PopupMenuItem<String>).last);
    },
  );

  for (final variant in uiVariants) {
    if (!_dialogVariants.contains(variant.name)) continue;
    testWidgets('fm_external ${variant.name}', (tester) async {
      final fs = MemoryRemoteFs()
        ..addDirectory('/srv')
        ..addFile('/srv/a.txt', 'A')
        ..addFile('/srv/$_long', 'B');
      final bytes = MemorySftpBytesFs()
        ..files['/srv/a.txt'] = Uint8List.fromList('A'.codeUnits)
        ..files['/srv/$_long'] = Uint8List.fromList('B'.codeUnits);
      final platform = MemoryExternalEditPlatform(
        kind: ExternalEditPlatformKind.windows,
      );
      final model = _model(
        fs,
        path: '/srv',
        platform: platform,
        bytes: bytes,
      );
      await reviewUi(
        tester,
        name: 'fm_external',
        variant: variant,
        home: () => Scaffold(body: RemoteFileWorkspace(controller: model)),
        act: () async {
          for (final entry in model.entries.toList()) {
            await model.externalEdits.open(model.entryPath(entry));
          }
          for (final copy in platform.copies) {
            copy.save('changed'.codeUnits);
          }
          await tester.pump(const Duration(milliseconds: 600));
        },
      );
      await model.close();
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
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
  }

  overlay('fm_engine', (context) => chooseFileEngine(context, _host));
  overlay(
    'fm_copy_route',
    (context) => showAppDialog<void>(
      context: context,
      builder: (_) => const FileCopyRouteDialog(
        source: 'db-primary $_deep/$_long',
        destination: 'build-windows-runner /srv',
      ),
    ),
  );
  overlay(
    'fm_transfer_upload',
    (context) => showSshTransferDialog(
      context: context,
      client: _Client(),
      direction: SshTransferDirection.upload,
      remotePath: _deep,
      uploadIntoDirectory: true,
    ),
  );
  Future<SftpTextDocument> document() {
    final path = '$_deep/docker-compose.yml';
    final files = MemorySftpBytesFs()
      ..files[path] = Uint8List.fromList(
        utf8.encode(
          List.generate(
            60,
            (i) => '  service_$i: { image: registry.example.com/app:$i }',
          ).join('\n'),
        ),
      );
    return SftpTextEditorService(filesystem: files).open(path);
  }

  Future<void> editor(BuildContext context) async {
    final opened = await document();
    if (!context.mounted) return;
    await showAppDialog<void>(
      context: context,
      builder: (_) => SftpTextEditorDialog(
        document: opened,
        saveDocument: (d, t, {expectedRemoteBytes, saveAsName}) async =>
            SftpTextRemoteChanged(await document()),
        errorText: fileWorkspaceErrorText,
      ),
    );
  }

  overlay('fm_editor', editor);
  overlay(
    'fm_editor_conflict',
    editor,
    after: (tester) async {
      await tester.tap(find.byType(FilledButton).last);
    },
  );
}
