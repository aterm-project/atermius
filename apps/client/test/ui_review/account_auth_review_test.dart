// Screenshots of choosing a server, signing in, registering, the locked
// workspace and their dialogs; see support.dart.
import 'dart:async';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:aterm_client/ui/locked_workspace_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support.dart';

const _longOrigin =
    'https://vault.operations-and-platform-engineering.internal.example-company.com:8443';

class _Auth extends AppController {
  _Auth({required super.sodium, required super.database})
    : super(secureStore: ClientSecureStore());

  @override
  Future<MfaLoginChallenge?> login({
    required String username,
    required String password,
  }) async => MfaLoginChallenge(
    challengeId: 'c',
    expiresAt: DateTime.utc(2026, 10, 2, 15, 5),
    methods: {'totp', 'recovery_code'},
  );

  @override
  Future<AccountRecoveryPreparation> prepareFullAccountRecovery({
    required String username,
    required String recoveryCode,
    required String newPassword,
    required String confirmationPassword,
    required String deviceName,
  }) async => const AccountRecoveryPreparation(
    recoveryCode: 'abcdefghijklmnopqrstuvwxyz0123456789_-ABCDE',
    recoveredContexts: 2,
  );
}

Future<void> _case(
  WidgetTester tester,
  String name,
  UiVariant variant, {
  required ClientStage stage,
  void Function(_Auth app)? setup,
  Future<void> Function(_Auth app)? act,
  bool locked = false,
  double keyboard = 0,
}) async {
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final app = _Auth(sodium: await SodiumSumoInit.init(), database: database)
    ..stage = stage;
  setup?.call(app);
  if (keyboard > 0 && variant.platform == TargetPlatform.android) {
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  }
  final found = await reviewUi(
    tester,
    name: name,
    variant: variant,
    home: () => AnimatedBuilder(
      animation: app,
      builder: (context, _) => locked
          ? LockedWorkspaceScreen(controller: app)
          : AuthFlow(controller: app),
    ),
    act: act == null ? null : () => act(app),
  );
  tester.view.resetViewInsets();
  app.dispose();
  await database.close();
  expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.first);
  await settleUi(tester);
  await tester.tap(finder.first);
  await settleUi(tester);
}

const _small = ['desktop_dark_zh', 'desktop_light_en', 'phone_light_zh', 'phone_narrow_ru_large'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  final dialogs = uiVariants.where((v) => _small.contains(v.name));

  for (final v in uiVariants) {
    testWidgets('server ${v.name}', (tester) async {
      await _case(tester, 'server', v, stage: ClientStage.server);
    });
    testWidgets('login ${v.name}', (tester) async {
      await _case(tester, 'login', v, stage: ClientStage.login);
    });
    testWidgets('register ${v.name}', (tester) async {
      await _case(tester, 'register', v, stage: ClientStage.register);
    });
    testWidgets('locked ${v.name}', (tester) async {
      await _case(
        tester,
        'locked',
        v,
        stage: ClientStage.workspace,
        locked: true,
        setup: (app) => app.syncStatus = 'locked_ready',
      );
    });
  }

  for (final v in dialogs) {
    testWidgets('server error ${v.name}', (tester) async {
      await _case(
        tester,
        'server_error',
        v,
        stage: ClientStage.server,
        setup: (app) => app
          ..busy = true
          ..errorMessage = 'x',
        act: (app) async {
          app
            ..busy = false
            ..errorMessage =
                'The server did not answer. Check the address and your network, then try again.'
            ..notifyListeners();
          await tester.enterText(find.byType(TextField).first, _longOrigin);
        },
      );
    });
    testWidgets('login busy keyboard ${v.name}', (tester) async {
      await _case(
        tester,
        'login_keyboard',
        v,
        stage: ClientStage.login,
        keyboard: 300,
        act: (app) async {
          await tester.ensureVisible(find.byType(TextField).at(1));
          await tester.tap(find.byType(TextField).at(1));
          await settleUi(tester);
        },
      );
    });
    testWidgets('login insecure error ${v.name}', (tester) async {
      await _case(
        tester,
        'login_error',
        v,
        stage: ClientStage.login,
        setup: (app) => app
          ..busy = true
          ..errorMessage =
              'Wrong account name or password. Check them and try again.'
          ..noticeMessage = 'Signed out.',
      );
    });
    testWidgets('mfa ${v.name}', (tester) async {
      await _case(
        tester,
        'mfa',
        v,
        stage: ClientStage.login,
        keyboard: 300,
        act: (app) async {
          await tester.enterText(find.byType(TextField).at(0), 'alice@example.test');
          await tester.enterText(find.byType(TextField).at(1), 'correct horse');
          await _tap(tester, find.byIcon(Icons.lock_open_rounded));
        },
      );
    });
    testWidgets('mfa recovery ${v.name}', (tester) async {
      await _case(
        tester,
        'mfa_recovery',
        v,
        stage: ClientStage.login,
        act: (app) async {
          await tester.enterText(find.byType(TextField).at(0), 'alice@example.test');
          await _tap(tester, find.byIcon(Icons.lock_open_rounded));
          await _tap(tester, find.byKey(const ValueKey('mfa_use_recovery_code')));
        },
      );
    });
    testWidgets('recover dialog ${v.name}', (tester) async {
      await _case(
        tester,
        'recover_dialog',
        v,
        stage: ClientStage.login,
        act: (app) async {
          await _tap(tester, find.byKey(const ValueKey('account_recovery_open')));
        },
      );
    });
    testWidgets('recover dialog keyboard ${v.name}', (tester) async {
      await _case(
        tester,
        'recover_dialog_keyboard',
        v,
        stage: ClientStage.login,
        keyboard: 300,
        act: (app) async {
          await _tap(tester, find.byKey(const ValueKey('account_recovery_open')));
          await _tap(tester, find.byKey(const ValueKey('account_recovery_new_password')));
        },
      );
    });
    testWidgets('new recovery code ${v.name}', (tester) async {
      await _case(
        tester,
        'new_code',
        v,
        stage: ClientStage.login,
        act: (app) async {
          await tester.enterText(find.byType(TextField).at(0), 'alice@example.test');
          await _tap(tester, find.byKey(const ValueKey('account_recovery_open')));
          for (final (key, value) in [
            ('account_recovery_code', 'abcdefgh'),
            ('account_recovery_new_password', 'correct horse battery'),
            ('account_recovery_confirm_password', 'correct horse battery'),
          ]) {
            await tester.enterText(find.byKey(ValueKey(key)), value);
          }
          await _tap(
            tester,
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(FilledButton),
            ),
          );
        },
      );
    });
    testWidgets('request device ${v.name}', (tester) async {
      await _case(
        tester,
        'request_device',
        v,
        stage: ClientStage.login,
        keyboard: 300,
        setup: (app) => app.instance = const InstanceInfo(
          instanceId: 'legacy',
          serverSpaceId: 'space',
          generation: '1',
          protocolVersion: 1,
          setupRequired: false,
          capabilities: [],
        ),
        act: (app) async {
          await _tap(tester, find.byKey(const ValueKey('auth_login_options')));
          await _tap(tester, find.byIcon(Icons.add_to_home_screen_rounded));
        },
      );
    });
    testWidgets('import approval ${v.name}', (tester) async {
      await _case(
        tester,
        'import_approval',
        v,
        stage: ClientStage.login,
        keyboard: 300,
        setup: (app) => app.instance = const InstanceInfo(
          instanceId: 'legacy',
          serverSpaceId: 'space',
          generation: '1',
          protocolVersion: 1,
          setupRequired: false,
          capabilities: [],
        ),
        act: (app) async {
          await _tap(tester, find.byKey(const ValueKey('auth_login_options')));
          await _tap(tester, find.byIcon(Icons.qr_code_2_rounded));
        },
      );
    });
    testWidgets('insecure confirm ${v.name}', (tester) async {
      await _case(
        tester,
        'insecure_confirm',
        v,
        stage: ClientStage.server,
        act: (app) async {
          await tester.enterText(find.byType(TextField).first, _longOrigin);
          await _tap(tester, find.byKey(const ValueKey('allow_insecure_server')));
        },
      );
    });
    testWidgets('locked error ${v.name}', (tester) async {
      await _case(
        tester,
        'locked_error',
        v,
        stage: ClientStage.workspace,
        locked: true,
        keyboard: 300,
        setup: (app) => app
          ..syncStatus = 'locked_receiving'
          ..errorMessage = 'Wrong password. Try again.',
        act: (app) async {
          await tester.ensureVisible(find.byType(TextField).first);
          await tester.tap(find.byType(TextField).first);
        },
      );
    });
  }
}
