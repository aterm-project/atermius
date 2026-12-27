import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/auth/password_reset.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:aterm_client/ui/ios_native/ios_native.dart';
import 'package:aterm_client/ui/mcp_ui_protected.dart';
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _instance = InstanceInfo(
  instanceId: 'instance',
  serverSpaceId: 'space',
  generation: '1',
  protocolVersion: 1,
  setupRequired: false,
  capabilities: ['password_device_enrollment', passwordResetCapability],
);

class _AuthController extends AppController {
  _AuthController({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });

  bool recovered = false;
  String? verifiedCode;
  bool? usedRecovery;

  @override
  Future<AccountRecoveryPreparation> prepareFullAccountRecovery({
    required String username,
    required String recoveryCode,
    required String newPassword,
    required String confirmationPassword,
    required String deviceName,
  }) async => const AccountRecoveryPreparation(
    recoveryCode: 'new-test-recovery-code',
    recoveredContexts: 1,
  );

  @override
  Future<void> completePreparedAccountRecovery() async {
    recovered = true;
  }

  @override
  Future<MfaLoginChallenge?> login({
    required String username,
    required String password,
  }) async => MfaLoginChallenge(
    challengeId: 'test',
    expiresAt: DateTime.utc(2030),
    methods: const {'totp', 'recovery_code'},
  );

  @override
  Future<void> completeMfaLogin({
    required String username,
    required String password,
    required MfaLoginChallenge challenge,
    required String code,
    required bool useRecoveryCode,
  }) async {
    verifiedCode = code;
    usedRecovery = useRecoveryCode;
  }
}

Future<_AuthController> _pump(
  WidgetTester tester,
  ClientStage stage, {
  Size size = const Size(390, 844),
  Locale locale = const Locale('en'),
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final db = ClientDatabase.forTesting(NativeDatabase.memory());
  final app =
      _AuthController(
          sodium: await SodiumSumoInit.init(),
          database: db,
          secureStore: ClientSecureStore(),
        )
        ..stage = stage
        ..instance = _instance;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    await db.close();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(platform: TargetPlatform.iOS),
      locale: locale,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      localizationsDelegates: AppLocalizationSetup.delegates,
      supportedLocales: AppLocalizationSetup.locales,
      home: AuthFlow(controller: app),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(CupertinoPageScaffold), findsOneWidget);
  expect(find.byType(IosListSection), findsWidgets);
  expect(find.byType(Card), findsNothing);
  expect(find.byType(TextField), findsNothing);
  return app;
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(_key(key));
  await tester.pumpAndSettle();
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

CupertinoTextField _field(WidgetTester tester, String key) =>
    tester.widget<CupertinoTextField>(_key(key));

void main() {
  testWidgets('the iPhone server switch confirms just the selected origin', (
    tester,
  ) async {
    await _pump(tester, ClientStage.server);
    expect(_field(tester, 'auth_server_url').keyboardType, TextInputType.url);
    expect(_key('app_language_menu'), findsOneWidget);
    await tester.enterText(_key('auth_server_url'), 'http://one.example.test');
    await _tap(tester, 'allow_insecure_server');
    expect(find.byType(CupertinoAlertDialog), findsOneWidget);
    expect(find.textContaining('http://one.example.test'), findsWidgets);
    await _tap(tester, 'allow_insecure_server_confirm');
    bool allowed() =>
        tester.widget<CupertinoSwitch>(_key('allow_insecure_server')).value;
    expect(allowed(), isTrue);
    await tester.enterText(_key('auth_server_url'), 'http://two.example.test');
    await tester.pumpAndSettle();
    expect(allowed(), isFalse);
  });

  testWidgets('owner registration with large Russian text on a compact phone', (
    tester,
  ) async {
    final app = await _pump(
      tester,
      ClientStage.login,
      size: const Size(320, 568),
      locale: const Locale('ru'),
      textScale: 1.6,
    );
    app.instance = const InstanceInfo(
      instanceId: 'instance',
      serverSpaceId: 'space',
      generation: '1',
      protocolVersion: 1,
      setupRequired: true,
      capabilities: [],
    );
    app.setStage(ClientStage.register);
    await tester.pumpAndSettle();
    final l10n = tester.element(_key('auth_register')).l10n;
    expect(find.text(l10n.oneTimeBootstrapToken), findsOneWidget);
    expect(find.text(l10n.createOwnerAccount), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(IosBackChevron));
    await tester.pumpAndSettle();
    expect(app.stage, ClientStage.server);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'login and invitation registration on a narrow phone, landscape and iPad',
    (tester) async {
      final app = await _pump(
        tester,
        ClientStage.login,
        size: const Size(320, 568),
      );
      await tester.enterText(_key('auth_username'), 'alice');
      await tester.enterText(_key('auth_master_password'), 'test-only');
      await _tap(tester, 'auth_master_password_reveal');
      expect(_field(tester, 'auth_master_password').obscureText, isFalse);
      await _tap(tester, 'auth_register_open');
      expect(app.stage, ClientStage.register);
      expect(_field(tester, 'auth_username').controller!.text, 'alice');
      expect(
        _field(tester, 'auth_new_master_password').controller!.text,
        isEmpty,
      );
      expect(_field(tester, 'auth_new_master_password').obscureText, isTrue);
      expect(_field(tester, 'auth_registration_token').obscureText, isTrue);
      expect(
        _field(tester, 'auth_device_name').controller!.text,
        'Atermius iPhone',
      );
      await tester.enterText(_key('auth_device_name'), 'My device');
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(_field(tester, 'auth_device_name').controller!.text, 'My device');
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(820, 1024);
      await tester.pumpAndSettle();
      expect(find.byType(Card), findsOneWidget);
      expect(find.text('My device'), findsOneWidget);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(IosBackChevron));
      await tester.pumpAndSettle();
      expect(app.stage, ClientStage.login);
      await _tap(tester, 'auth_login_options');
      expect(find.text(currentL10n.changeServer), findsOneWidget);
      expect(find.text(currentL10n.addThisDevice), findsNothing);
    },
  );

  testWidgets(
    'the verification page filters codes and clears each method on switch or cancel',
    (tester) async {
      final app = await _pump(tester, ClientStage.login);
      await tester.enterText(_key('auth_master_password'), 'test-only');
      await _tap(tester, 'auth_sign_in');
      expect(find.text(currentL10n.verifyYourIdentity), findsOneWidget);
      expect(_field(tester, 'mfa_totp_code').autofillHints, [
        AutofillHints.oneTimeCode,
      ]);
      await tester.enterText(_key('mfa_totp_code'), 'abc123456789');
      expect(_field(tester, 'mfa_totp_code').controller!.text, '123456');
      await _tap(tester, 'mfa_use_recovery_code');
      expect(_field(tester, 'mfa_recovery_code').controller!.text, isEmpty);
      expect(_field(tester, 'mfa_recovery_code').obscureText, isTrue);
      await tester.enterText(_key('mfa_recovery_code'), 'abcd-1234');
      await _tap(tester, 'mfa_login_continue');
      expect(app.verifiedCode, 'ABCD-1234');
      expect(app.usedRecovery, isTrue);
      expect(_field(tester, 'auth_master_password').controller!.text, isEmpty);
      await tester.enterText(_key('auth_master_password'), 'test-only');
      await _tap(tester, 'auth_sign_in');
      await _tap(tester, 'mfa_login_cancel');
      expect(_field(tester, 'auth_master_password').controller!.text, isEmpty);
    },
  );

  testWidgets(
    'reset and account recovery use native sheets and protected password rows',
    (tester) async {
      final app = await _pump(tester, ClientStage.login);
      await _tap(tester, 'password_reset_open');
      expect(find.byType(McpUiProtected), findsOneWidget);
      expect(find.byType(IosSheetScaffold), findsOneWidget);
      expect(_field(tester, 'reset_code').obscureText, isTrue);
      expect(_field(tester, 'reset_new_password').obscureText, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _tap(tester, 'account_recovery_open');
      expect(find.byType(IosSheetScaffold), findsOneWidget);
      expect(_field(tester, 'account_recovery_code').obscureText, isTrue);
      expect(
        _field(tester, 'account_recovery_confirm_password').obscureText,
        isTrue,
      );
      expect(find.byType(AlertDialog), findsNothing);
      await tester.enterText(_key('account_recovery_username'), 'alice');
      await tester.enterText(_key('account_recovery_code'), 'old-test-code');
      for (final id in [
        'account_recovery_new_password',
        'account_recovery_confirm_password',
      ]) {
        await tester.enterText(_key(id), 'test-only-password');
      }
      await tester.ensureVisible(find.text(currentL10n.verifyRecoveryCode));
      await tester.tap(find.text(currentL10n.verifyRecoveryCode));
      await tester.pumpAndSettle();
      expect(find.text('new-test-recovery-code'), findsOneWidget);
      expect(
        tester.getSemantics(_key('full_recovery_new_code_semantics')).label,
        contains('new-test-recovery-code'),
      );
      await tester.tap(find.text(currentL10n.commitRecovery));
      await tester.pumpAndSettle();
      expect(app.recovered, isFalse);
      await tester.tap(find.text(currentL10n.iStoredThisCodeSecurely));
      await tester.pumpAndSettle();
      await tester.tap(find.text(currentL10n.commitRecovery));
      await tester.pumpAndSettle();
      expect(app.recovered, isTrue);
      expect(find.text('new-test-recovery-code'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'the server identity sheet includes both fingerprints and cancels safely',
    (tester) async {
      final app = await _pump(tester, ClientStage.server);
      app.pendingInstanceIdentityRecovery =
          const PendingInstanceIdentityRecovery(
            baseUrl: 'https://one.example.test',
            pinnedIdentity: ServerIdentityPin(
              instanceId: 'instance',
              serverSpaceId: 'space',
              signingPublicKey: 'previous',
            ),
            candidate: _instance,
            insecureServerOrigin: 'https://one.example.test',
            pinnedFingerprint: 'old-fingerprint',
            candidateFingerprint: 'new-fingerprint',
          );
      app.setStage(ClientStage.server);
      await tester.pumpAndSettle();
      expect(find.byType(IosSheetScaffold), findsOneWidget);
      expect(find.text('old-fingerprint'), findsOneWidget);
      expect(find.text('new-fingerprint'), findsOneWidget);
      await _tap(tester, 'insecure_server_recovery_indicator');
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);
      expect(_key('insecure_server_details_origin'), findsOneWidget);
      await _tap(tester, 'insecure_server_details_close');
      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(_key('confirm_instance_identity_recovery'), findsOneWidget);
      await tester.tap(find.text(currentL10n.cancel2));
      await tester.pumpAndSettle();
      expect(app.pendingInstanceIdentityRecovery, isNull);
      expect(app.stage, ClientStage.server);
    },
  );
}
