import 'dart:async';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/main.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/storage/workspace_mode.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:aterm_client/ui/ios_native/ios_native.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/l10n_fixture.dart';

class _ModeStore implements WorkspaceModeStore {
  WorkspaceMode saved = WorkspaceMode.server;

  @override
  Future<WorkspaceMode> read() async => saved;

  @override
  Future<void> write(WorkspaceMode mode) async => saved = mode;
}

class _Controller extends AppController {
  _Controller({required super.sodium, required super.database})
    : super(secureStore: ClientSecureStore());

  @override
  Future<void> restoreLastServer() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  final server = find.byKey(const ValueKey('server_mode_start'));
  final local = find.byKey(const ValueKey('local_mode_start'));
  final icloud = find.byKey(const ValueKey('icloud_mode_start'));
  final language = find.byKey(const ValueKey('app_language_menu'));

  late SodiumSumo sodium;
  setUpAll(() async => sodium = await SodiumSumoInit.init());

  void setViewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets(
    'iPhone chooser uses tappable rows, preserves language and storage recovery',
    (tester) async {
      setViewport(tester, const Size(320, 568));
      await tester.pumpWidget(
        AtermiusApp(
          enableProfileModeSelection: true,
          crypto: VaultCrypto(sodium),
          serverInitializer: () async => throw StateError('unselected'),
          localProfileCatalogInitializer: () async =>
              throw const DatabaseRecoveryRequiredException(),
          icloudProfileCatalogInitializer: () async =>
              throw StateError('/private/auth.db'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Card), findsNothing);
      expect(find.byType(CupertinoPageScaffold), findsOneWidget);
      expect(find.byType(IosListSection), findsOneWidget);
      for (final row in [server, icloud, local]) {
        expect(tester.widget<IosListRow>(row).onTap, isNotNull);
      }

      await tester.tap(language);
      await tester.pumpAndSettle();
      await tester.tap(find.text('简体中文'));
      await tester.pumpAndSettle();
      expect(find.text('选择工作区'), findsOneWidget);

      tester.view.physicalSize = const Size(568, 320);
      await tester.pumpAndSettle();
      await tester.ensureVisible(icloud);
      await tester.tap(icloud);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('icloud_catalog_open_error')),
        findsOneWidget,
      );
      expect(find.textContaining('/private/auth.db'), findsNothing);

      await tester.ensureVisible(local);
      await tester.tap(local);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('local_catalog_open_error')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('local_catalog_reload')),
        findsOneWidget,
      );
      expect(tester.widget<IosListRow>(local).onTap, isNull);
      expect(tester.widget<IosListRow>(server).onTap, isNotNull);
      expect(tester.takeException(), isNull);
    },
    variant: ios,
  );

  testWidgets(
    'iPhone chooser blocks concurrent launches and allows a redacted retry',
    (tester) async {
      setViewport(tester, const Size(390, 844));
      final opening = Completer<AppController>();
      await tester.pumpWidget(
        AtermiusApp(
          enableProfileModeSelection: true,
          serverInitializer: () => opening.future,
          crypto: VaultCrypto(sodium),
          localProfileCatalogInitializer: () async =>
              throw StateError('unselected'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(server);
      await tester.pump();
      expect(find.byType(CupertinoActivityIndicator), findsOneWidget);
      for (final row in [server, icloud, local]) {
        expect(tester.widget<IosListRow>(row).onTap, isNull);
      }
      opening.completeError(StateError('/private/auth.db'));
      await tester.pumpAndSettle();
      expect(find.textContaining('/private/auth.db'), findsNothing);
      expect(
        find.text(currentL10n.couldntOpenTheCloudWorkspaceOr),
        findsOneWidget,
      );
      expect(tester.widget<IosListRow>(server).onTap, isNotNull);
      expect(tester.takeException(), isNull);
    },
    variant: ios,
  );

  testWidgets(
    'remembered cloud mode has one toolbar and closes the sheet on switch',
    (tester) async {
      setViewport(tester, const Size(390, 844));
      final store = _ModeStore();
      final database = ClientDatabase.forTesting(NativeDatabase.memory());
      final controller = _Controller(sodium: sodium, database: database);
      addTearDown(database.close);
      await tester.pumpWidget(
        AtermiusApp(
          enableProfileModeSelection: true,
          modeStore: store,
          controller: controller,
          crypto: VaultCrypto(sodium),
          localProfileCatalogInitializer: () async =>
              LocalProfileCatalog.forTesting(NativeDatabase.memory()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AuthFlow), findsOneWidget);
      expect(language, findsOneWidget);
      expect(find.byType(WorkspaceOverflowMenu), findsNothing);
      final state = tester.state(find.byType(AuthFlow));
      await tester.enterText(
        find.byKey(const ValueKey('auth_server_url')),
        'https://example.invalid',
      );
      for (final viewport in const [Size(820, 1180), Size(390, 844)]) {
        tester.view.physicalSize = viewport;
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(AuthFlow)), same(state));
        expect(find.text('https://example.invalid'), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('workspace_settings')));
      await tester.pumpAndSettle();
      expect(find.byType(IosSheetScaffold), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(
        find.byKey(const ValueKey('app_language_settings')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('app_language_zh')));
      await tester.pumpAndSettle();
      expect(find.text('工作模式设置'), findsOneWidget);
      expect(find.text('切换到本地模式'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('workspace_mode_switch')));
      // Native first-start coordination runs outside the widget test clock.
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (!tester.binding.hasScheduledFrame) break;
      }
      await tester.pumpAndSettle();
      expect(store.saved, WorkspaceMode.local);
      expect(find.byType(IosSheetScaffold), findsNothing);
      expect(
        find.byKey(const ValueKey('workspace_flow_local')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
    variant: ios,
  );

  testWidgets(
    'secure startup retry is reachable in landscape at large text sizes',
    (tester) async {
      setViewport(tester, const Size(568, 320));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var first = true;
      await tester.pumpWidget(
        AtermiusStartup(
          initialize: () async {
            if (!first) return const SizedBox(key: ValueKey('started'));
            first = false;
            throw StateError('/private/auth.db');
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('/private/auth.db'), findsNothing);
      final retry = find.byKey(const ValueKey('startup_retry'));
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('started')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: ios,
  );

  testWidgets('iPad width retains the standard chooser', (tester) async {
    setViewport(tester, const Size(820, 1180));
    await tester.pumpWidget(
      AtermiusApp(
        enableProfileModeSelection: true,
        serverInitializer: () async => throw StateError('unselected'),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(server).onPressed, isNotNull);
    expect(find.byType(IosListSection), findsNothing);
    expect(icloud, findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: ios);
}
