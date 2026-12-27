import 'dart:io';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/storage/workspace_mode.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/ios_native/ios_native.dart';
import 'package:aterm_client/ui/local_profile_flow.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../local_profile_resume_test.dart' show MemoryResumeStore;
import '../support/l10n_fixture.dart';
import '../support/settings_navigation.dart';

void main() {
  useAppLocaleFixture('zh');
  late VaultCrypto crypto;
  late LocalProfileCatalog catalog;
  late Directory directory;
  late LocalProfileService service;
  late Map<String, MemoryResumeStore> keys;
  const password = 'my test profile password';
  Finder key(String id) => find.byKey(ValueKey(id));

  setUpAll(() async {
    crypto = VaultCrypto(await SodiumSumoInit.init());
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ios-local-forms-');
    catalog = LocalProfileCatalog.forTesting(NativeDatabase.memory());
    keys = {};
    service = LocalProfileService(
      catalog: catalog,
      crypto: crypto,
      resumeStore: MemoryResumeStore(),
      deviceKeyStore: MemoryResumeStore(),
      iosDeviceKeyStoreFor: (id) => keys.putIfAbsent(id, MemoryResumeStore.new),
    );
  });
  tearDown(() async {
    await catalog.close();
    await directory.delete(recursive: true);
  });

  Future<void> waitFor(WidgetTester tester, Finder visible) async {
    for (var i = 0; i < 160; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      if (visible.evaluate().isNotEmpty) {
        await tester.pumpAndSettle();
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(visible, findsWidgets);
  }

  Future<void> start(WidgetTester tester, WorkspaceMode mode) async {
    final prefix = mode == WorkspaceMode.icloud
        ? icloudVaultDatabaseNamePrefix
        : localVaultDatabaseNamePrefix;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme(
          platform: TargetPlatform.iOS,
          brightness: Brightness.light,
        ),
        home: LocalProfileFlow(
          workspaceMode: mode,
          catalog: catalog,
          service: service,
          crypto: crypto,
          onExit: () {},
          databaseFactory: (profile, {required mode}) =>
              LocalVaultDatabase.openForTesting(
                executor: NativeDatabase(
                  File(
                    '${directory.path}/$prefix${profile.record.profileId}.sqlite',
                  ),
                ),
                profileId: profile.record.profileId,
                localDataDomainId: profile.record.localDataDomainId,
                localVaultId: profile.record.localVaultId,
                mode: mode,
              ),
        ),
      ),
    );
    await waitFor(tester, key('local_profile_create_keychain'));
    expect(
      tester.getSize(key('local_profile_create_keychain')).height,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(key('local_profile_create_keychain'));
    await waitFor(tester, key('ios_tab_settings'));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(seconds: 5));
  }

  Future<void> tap(WidgetTester tester, String id) async {
    await tester.ensureVisible(key(id));
    await tester.pumpAndSettle();
    await tester.tap(key(id));
    await tester.pumpAndSettle();
  }

  testWidgets('iCloud uses the device profile sheet and confirms removal', (
    tester,
  ) async {
    await start(tester, WorkspaceMode.icloud);
    final id = keys.keys.single;
    expect(keys[id]!.value, isNotNull);
    await tap(tester, 'ios_tab_settings');
    await openSettingsCategory(tester, 'security');
    await tap(tester, 'local_profile_change_password');
    expect(find.byType(IosSheetScaffold), findsOneWidget);
    expect(key('local_profile_current_password'), findsNothing);
    await tester.enterText(key('local_profile_new_password'), password);
    await tester.enterText(key('local_profile_confirm_password'), password);
    await tester.tap(key('local_profile_save_password'));
    await waitFor(tester, find.text('修改本地配置密码'));
    expect(keys[id]!.value, isNull);
    await tap(tester, 'local_profile_change_password');
    await tester.enterText(key('local_profile_current_password'), password);
    await tap(tester, 'local_profile_remove_password');
    expect(key('local_profile_new_password'), findsNothing);
    await tap(tester, 'local_profile_save_password');
    expect(keys[id]!.value, isNull);
    await tester.tap(key('local_profile_remove_confirm'));
    await waitFor(tester, find.text('设置本地配置密码'));
    expect(keys[id]!.value, isNotNull);
    await openSettingsCategory(tester, 'lock-profile');
    await waitFor(tester, key('local_profile_delete'));
    expect(key('local_profile_unlock_password'), findsNothing);
    expect(
      tester.getSize(key('local_profile_delete')).height,
      greaterThanOrEqualTo(44),
    );
    await tap(tester, 'local_profile_delete');
    expect(find.textContaining('iCloud 中的数据会保留'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(keys[id]!.value, isNotNull);
    expect(key('local_profile_unlock_button'), findsOneWidget);
    await tap(tester, 'local_profile_delete');
    // Only the vault file removal needs Documents. Exposing an application
    // support directory also starts the desktop tab listener on macOS.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => call.method == 'getApplicationDocumentsDirectory'
          ? directory.path
          : null,
    );
    await tester.tap(key('local_profile_delete_confirm'));
    await waitFor(tester, key('local_profile_create_keychain'));
    expect(keys[id]!.value, isNull);
    expect(await tester.runAsync(catalog.list), isEmpty);
    expect(directory.listSync().where((f) => f.path.contains(id)), isEmpty);
    await close(tester);
  });

  testWidgets(
    'local structured editor adds, renames, removes and quotes arguments for copy without SSH',
    (tester) async {
      await start(tester, WorkspaceMode.local);
      await tap(tester, 'ios_tab_snippets');
      await tap(tester, 'local_snippet_add');
      await tester.enterText(key('local_snippet_title'), 'Print value');
      await tester.tap(find.text('结构化 Bash 命令'));
      await tester.pumpAndSettle();
      await tester.enterText(key('local_snippet_program'), 'printf');
      expect(find.textContaining('JSON'), findsNothing);
      await tap(tester, 'local_snippet_add_parameter');
      await tester.enterText(key('local_snippet_parameter_name_0'), 'initial');
      await tap(tester, 'local_snippet_add_argument');
      await tap(tester, 'local_snippet_argument_kind_0');
      await tester.tap(find.text('initial').last);
      await tester.pumpAndSettle();
      expect(key('local_snippet_literal_0'), findsNothing);
      await tester.ensureVisible(key('local_snippet_parameter_name_0'));
      await tester.enterText(key('local_snippet_parameter_name_0'), 'renamed');
      await tap(tester, 'local_snippet_add_argument');
      await tap(tester, 'local_snippet_remove_argument_1');
      await tap(tester, 'local_snippet_add_parameter');
      await tap(tester, 'local_snippet_remove_parameter_1');
      await tester.tap(key('local_snippet_save'));
      await waitFor(tester, find.text('Print value'));
      expect(find.textContaining('需要切换到服务器同步模式'), findsNothing);
      await tester.tap(find.text('Print value'));
      await waitFor(tester, key('ios_snippet_value_renamed'));
      expect(
        tester.widget<IosListActionRow>(key('ios_snippet_send')).onTap,
        isNull,
      );
      expect(
        tester.widget<IosListActionRow>(key('ios_snippet_copy_command')).onTap,
        isNull,
      );
      await tester.enterText(key('ios_snippet_value_renamed'), "a'b");
      await tester.pumpAndSettle();
      const expected = r"'printf' 'a'\''b'";
      expect(find.text(expected), findsOneWidget);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        },
      );
      await tap(tester, 'ios_snippet_copy_command');
      expect(copied, expected);
      await close(tester);
    },
  );
}
