// Import and export dialogs, and the SFTP/SCP transfer dialog.
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/import/termius_transfer.dart';
import 'package:aterm_client/import/termius_transfer_target.dart';
import 'package:aterm_client/ui/ansible_inventory_import_dialog.dart';
import 'package:aterm_client/ui/openssh_config_import_dialog.dart';
import 'package:aterm_client/ui/termius_transfer_dialog.dart';
import 'package:aterm_client/ui/transfer_dialog.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'library_common.dart';
import 'support.dart';

const _csv =
    'Groups,Label,Tags,Hostname/IP,Protocol,Port,Username,Password\r\n'
    'Project/Dev,web,"a,b",w.example,ssh,22,alice,pw\r\n'
    ',a-very-long-host-label-that-somebody-typed-into-the-other-program,,'
    'database-primary.internal.a-very-long-domain.example,ssh,22022,,\r\n'
    ',db,,d.example,ssh,2200,bob,\r\n'
    ',bad,,d.example,telnet,23,bob,\r\n';

class _Target implements TermiusTransferTarget {
  _Target({this.canWrite = true, this.fail = false});

  @override
  final bool canWrite;
  final bool fail;

  @override
  String? get contextKey => 'fake';

  @override
  Future<TermiusCatalog> loadCatalog() async {
    if (fail) throw StateError('The vault could not be read.');
    return TermiusCatalog(
      hosts: const [
        HostRecord(id: 'h', name: 'db', address: 'd.example', username: 'bob'),
      ],
      groups: const [],
    );
  }

  @override
  Future<TermiusApplyReport> apply(TermiusImportPlan plan) async =>
      const TermiusApplyReport(createdHosts: 1, createdGroups: 0);
}

class _Client implements SSHClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A dialog opened the way the app opens it, over an empty page.
void _dialog(
  String name, {
  required Widget Function(AppController app) dialog,
  bool canWrite = true,
  List<UiVariant>? variants,
  Act? act,
}) {
  for (final variant in variants ?? dialogVariants) {
    testWidgets('$name ${variant.name}', (tester) async {
      final (app, database) = (await tester.runAsync(
        () => reviewController(canWrite: canWrite),
      ))!;
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey('open'),
                onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => dialog(app),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
        act: () async {
          await tester.tap(find.byKey(const ValueKey('open')));
          await settleUi(tester);
          if (act != null) await act(tester);
        },
      );
      app.dispose();
      await tester.runAsync(database.close);
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

Widget _termius({
  TermiusTransferMode mode = TermiusTransferMode.importData,
  bool canWrite = true,
  bool fail = false,
  Uint8List? bytes,
}) => TermiusTransferDialog(
  target: _Target(canWrite: canWrite, fail: fail),
  initialMode: mode,
  pickBytesForTesting: (_) async =>
      bytes == null ? null : (bytes: bytes, name: 'termius-export.csv'),
  saveForTesting:
      ({required fileName, required bytes, required containsSecrets}) async =>
          true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadLibraryFonts);

  _dialog('import', variants: uiVariants, dialog: (_) => _termius());
  _dialog(
    'import_preview',
    variants: uiVariants,
    dialog: (_) => _termius(bytes: Uint8List.fromList(utf8.encode(_csv))),
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('termius_import_pick_csv')),
      );
      final preview = find.byKey(const ValueKey('termius_import_preview'));
      if (preview.evaluate().isNotEmpty) {
        await tester.ensureVisible(preview);
        await settleUi(tester);
      }
    },
  );
  _dialog(
    'import_bad_file',
    dialog: (_) => _termius(bytes: Uint8List.fromList(utf8.encode('nonsense'))),
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('termius_import_pick_csv')),
      );
    },
  );
  _dialog('import_readonly', dialog: (_) => _termius(canWrite: false));
  _dialog(
    'export',
    variants: uiVariants,
    dialog: (_) => _termius(mode: TermiusTransferMode.exportData),
  );
  _dialog(
    'export_error',
    dialog: (_) => _termius(mode: TermiusTransferMode.exportData, fail: true),
  );
  _dialog(
    'export_secrets_confirm',
    dialog: (_) => _termius(mode: TermiusTransferMode.exportData),
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('termius_export_include_secrets')),
      );
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('termius_export_save')),
      );
    },
  );

  _dialog(
    'openssh',
    dialog: (app) => OpenSshConfigImportDialog(app: app),
  );
  _dialog(
    'openssh_preview',
    variants: uiVariants,
    dialog: (app) => OpenSshConfigImportDialog(
      app: app,
      pickBytesForTesting: () async => Uint8List.fromList(
        utf8.encode(
          'Include ignored.conf\n'
          'Host target\n  HostName target.example.test\n  User deploy\n'
          'Host a-very-long-alias-name-for-the-european-customer-database\n'
          '  HostName database-primary.internal.a-very-long-domain.example\n'
          '  User operations\n  ProxyJump missing\n'
          'Host db-primary\n  HostName 10.0.1.21\n  User root\n',
        ),
      ),
    ),
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('openssh_config_pick_file')),
      );
    },
  );

  _dialog('ansible', dialog: (app) => AnsibleInventoryImportDialog(app: app));
  _dialog(
    'ansible_preview',
    variants: uiVariants,
    dialog: (app) => AnsibleInventoryImportDialog(app: app),
    act: (tester) async {
      await tester.enterText(
        find.byKey(const ValueKey('ansible_inventory_source')),
        '[web]\nnode ansible_user=deploy ansible_connection=winrm\n'
        'database-primary.internal.a-very-long-domain.example ansible_user=ops\n'
        '[europe:children]\nweb\n',
      );
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('ansible_inventory_review')),
      );
    },
  );

  for (final direction in SshTransferDirection.values) {
    for (final variant in dialogVariants) {
      testWidgets('transfer_${direction.name} ${variant.name}', (tester) async {
        final found = await reviewUi(
          tester,
          name: 'transfer_${direction.name}',
          variant: variant,
          home: () => Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey('open'),
                  onPressed: () => showSshTransferDialog(
                    context: context,
                    client: _Client(),
                    direction: direction,
                    remotePath:
                        '/var/lib/a-very-long-directory-name/releases/2026/backup-of-the-primary-database.tar.gz',
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
          act: () async {
            await tester.tap(find.byKey(const ValueKey('open')));
            await settleUi(tester);
          },
        );
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
  }
}
