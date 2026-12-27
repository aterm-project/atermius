import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/quick_connect.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ssh/openssh_certificate.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/host_editor_panel.dart';
import 'package:aterm_client/ui/ios_native/ios_sheet.dart';
import 'package:aterm_client/ui/openssh_config_import_dialog.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(
  id: 'original',
  name: 'Test',
  address: 'example.test',
  username: 'ops',
);

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _open(WidgetTester tester, ValueChanged<BuildContext> show) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(platform: TargetPlatform.iOS),
      locale: const Locale('en'),
      supportedLocales: AppLocalizationSetup.locales,
      localizationsDelegates: AppLocalizationSetup.delegates,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => show(context),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final target = _key(key);
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      220,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'new hosts and quick connect opt out, old records keep their flag',
    (tester) async {
      final quick = QuickConnectRequest.parse('ssh ops@example.test')!
          .draft('draft');
      expect(quick.legacySshEnabled, isFalse);
      for (final existing in [
        null,
        _host,
        _host.copyWithLegacySsh(false),
        _host.copyWithLegacySsh(true, explicit: true),
      ]) {
        HostRecord? saved;
        var connect = false;
        await _open(tester, (context) async {
          saved = await showHostEditorPanel(
            context,
            existing: existing,
            groups: const [],
            hosts: const [],
            onSaveAndConnect: () => connect = true,
          );
        });
        if (existing == null) {
          await tester.enterText(_key('host_editor_name'), _host.name);
          await tester.enterText(_key('host_editor_address'), _host.address);
          await tester.enterText(_key('host_editor_username'), _host.username);
          await tester.pumpAndSettle();
        }
        if (_key('host_editor_legacy_ssh').evaluate().isEmpty) {
          await _tap(tester, 'host_editor_ios_advanced_toggle');
        }
        expect(
          tester.widget<CupertinoSwitch>(_key('host_editor_legacy_ssh')).value,
          existing?.legacySshEnabled ?? false,
        );
        await _tap(tester, 'host_editor_save');
        expect(connect, isFalse);
        expect(saved, isNotNull);
        expect(
          saved!.manifest,
          existing == null
              ? {'ssh_legacy_algorithms': false}
              : existing.manifest,
        );
      }
    },
  );

  testWidgets('save and connect runs only after validation, once', (
    tester,
  ) async {
    HostRecord? saved;
    var requests = 0;
    await _open(tester, (context) async {
      saved = await showHostEditorPanel(
        context,
        initialDraft: _host.copyWith(port: 0),
        groups: const [],
        hosts: const [],
        onSaveAndConnect: () => requests++,
      );
    });
    await _tap(tester, 'host_editor_save_and_connect');
    expect(saved, isNull);
    expect(requests, 0);
    expect(find.text(currentL10n.portMustBeBetween1And), findsOneWidget);
    await tester.enterText(_key('host_editor_port'), '2222');
    await _tap(tester, 'host_editor_save_and_connect');
    expect(saved?.port, 2222);
    expect(saved?.legacySshEnabled, isFalse);
    expect(requests, 1);
    expect(find.byType(IosSheetScaffold), findsNothing);
  });

  testWidgets(
    'inline SSH key import stays masked and checks the user certificate',
    (tester) async {
      final fixture = (await tester.runAsync(_createKeys))!;
      try {
        final original = FilePicker.platform;
        addTearDown(() => FilePicker.platform = original);
      } on Error {
        // A standalone widget test has no registered platform picker.
      }
      final picker = _KeyPicker();
      FilePicker.platform = picker;
      HostRecord? saved;
      await _open(tester, (context) async {
        saved = await showHostEditorPanel(
          context,
          existing: _host.copyWith(authKind: AuthKind.privateKey),
          groups: const [],
          hosts: const [],
        );
      });
      picker.bytes = utf8.encode(fixture.key);
      await _tap(tester, 'keychain_private_key_import');
      expect(picker.bytes.every((value) => value == 0), isTrue);
      expect(_key('host_editor_private_key'), findsNothing);
      await tester.enterText(_key('keychain_certificate'), fixture.mismatch);
      await _tap(tester, 'host_editor_save');
      expect(saved, isNull);
      expect(find.text(currentL10n.r7NavCertKeyMismatch), findsOneWidget);
      picker.bytes = utf8.encode(fixture.certificate);
      await _tap(tester, 'keychain_certificate_import');
      await _tap(tester, 'host_editor_save');
      expect(saved, isNotNull);
      final loaded = HostRecord.fromJson(saved!.toJson());
      expect(loaded.login, saved?.login);
      final credential = loaded.login!.forHost(loaded);
      expect(credential.privateKey == fixture.key, isTrue);
      expect(
        credential.certificate,
        OpenSshCertificate.parse(fixture.certificate).canonicalLine,
      );
      expect(loaded.credentialId, isNull);
    },
  );

  test('password sign-in cannot contain a certificate', () {
    expect(
      () => HostLogin.fromJson({
        'kind': 'password',
        'password': 'pw',
        'certificate': 'cert',
      }),
      throwsFormatException,
    );
  });

  for (final switchProfile in [false, true]) {
    testWidgets(
      'profile importer keeps ProxyJump ids and stops on profile switch ($switchProfile)',
      (tester) async {
        final saved = <HostRecord>[];
        var current = true;
        final target = OpenSshImportTarget(
          hosts: () => [_host],
          canWrite: () => true,
          isCurrent: () => current,
          createHost: (host) async {
            saved.add(host);
            if (switchProfile) current = false;
          },
        );
        const config =
            'Host Test\n User other\nHost target\n User ops\n ProxyJump gateway\nHost gateway\n User gateway\n';
        await _open(
          tester,
          (context) => showAppDialog<int>(
            context: context,
            motion: AppDialogMotion.sideSheet,
            builder: (_) => OpenSshConfigImportDialog(
              target: target,
              pickBytesForTesting: () async => utf8.encode(config),
            ),
          ),
        );
        await _tap(tester, 'openssh_config_pick_file');
        await _tap(tester, 'openssh_config_import');
        expect(saved, isEmpty);
        await _tap(tester, 'openssh_config_confirm_accept');
        expect(saved.first.name, 'gateway');
        expect(saved.first.legacySshEnabled, isFalse);
        if (switchProfile) {
          expect(saved, hasLength(1));
          expect(_key('openssh_config_error'), findsOneWidget);
        } else {
          expect(saved, hasLength(2));
          expect(saved.last.name, 'target');
          expect(saved.last.jumpHostId, saved.first.id);
          expect(find.byType(IosSheetScaffold), findsNothing);
        }
      },
    );
  }
}

class _KeyPicker extends FilePicker {
  late Uint8List bytes;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(name: 'test', size: bytes.length, bytes: bytes),
  ]);
}

// Generate throwaway user certificates locally without starting an SSH server.
Future<({String key, String certificate, String mismatch})>
_createKeys() async {
  final dir = await Directory.systemTemp.createTemp('host-sign-in-');
  Future<void> keygen(List<String> args) async {
    final result = await Process.run('ssh-keygen', [
      '-q',
      ...args,
    ], workingDirectory: dir.path);
    expect(result.exitCode, 0);
  }

  try {
    for (final name in ['ca', 'user', 'other']) {
      await keygen(['-t', 'ed25519', '-N', '', '-f', name]);
    }
    await keygen([
      '-s',
      'ca',
      '-I',
      'fixture',
      '-n',
      'ops',
      'user.pub',
      'other.pub',
    ]);
    return (
      key: await File('${dir.path}/user').readAsString(),
      certificate: await File('${dir.path}/user-cert.pub').readAsString(),
      mismatch: await File('${dir.path}/other-cert.pub').readAsString(),
    );
  } finally {
    await dir.delete(recursive: true);
  }
}
