// Screenshots of account settings, account security, two-step sign-in, device
// code approval, the device list and their dialogs; see support.dart.
import 'dart:async';
import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/settings_navigation.dart';
import 'support.dart';

const _account = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _device = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _longServer =
    'https://vault.operations-and-platform-engineering.internal.example-company.com:8443';

class _App extends AppController {
  _App({required super.sodium, required super.database})
    : super(secureStore: ClientSecureStore());

  String? fail;

  @override
  Future<AccountMfaStatus> refreshAccountMfaStatus() async {
    accountMfaEnabled ??= false;
    accountMfaRecoveryCodesRemaining ??= 0;
    notifyListeners();
    return AccountMfaStatus(
      enabled: accountMfaEnabled!,
      recoveryCodesRemaining: accountMfaRecoveryCodesRemaining!,
    );
  }

  @override
  Future<MfaTotpSetup> beginMfaTotpSetup({required String currentPassword}) async {
    if (fail != null) throw StateError(fail!);
    return MfaTotpSetup(
      secret: 'JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP',
      provisioningUri:
          'otpauth://totp/Atermius:alice@example.test?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Atermius',
      expiresAt: DateTime.utc(2026, 10, 2, 15),
    );
  }

  @override
  Future<MfaRecoveryCodes> confirmMfaTotp({
    required String currentPassword,
    required String totpCode,
  }) async {
    accountMfaEnabled = true;
    accountMfaRecoveryCodesRemaining = 10;
    notifyListeners();
    return MfaRecoveryCodes([
      for (var i = 0; i < 10; i++) 'ABCD-EFGH-JKLM-NPQ$i',
    ]);
  }

  @override
  Future<AccountRecoverySetupResult> configureAccountRecovery({
    required String currentPassword,
  }) async => const AccountRecoverySetupResult(
    recoveryCode: 'abcdefghijklmnopqrstuvwxyz0123456789_-ABCDE',
    status: 'current',
    coveredContexts: 3,
    requiredContexts: 3,
  );
}

Map<String, dynamic> _row(
  String id,
  String name,
  String status, {
  String platform = 'linux',
  bool signedIn = true,
}) => {
  'device_id': id,
  'name': name,
  'status': status,
  'signing_public_key': 'c2lnbmluZy1rZXktcHVibGljc2lnbmluZy1rZXktcHU',
  'created_at': '2026-09-01T12:34:00Z',
  if (status == 'active') 'last_active_at': '2026-09-20T09:15:00Z',
  if (status == 'revoked') 'revoked_at': '2026-09-04T08:00:00Z',
  'signed_in': signedIn,
  'activity': {
    'platform': platform,
    if (platform == 'web') ...{
      'user_agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0 Safari/537.36',
      'last_ip': '198.51.100.10',
      'ip_history': ['198.51.100.9', '2001:db8::1'],
    },
  },
};

Future<void> _case(
  WidgetTester tester,
  String name,
  UiVariant variant, {
  required WorkspacePage page,
  String? section,
  void Function(_App app)? setup,
  Future<void> Function(_App app)? act,
  double keyboard = 0,
}) async {
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final app = _App(sodium: await SodiumSumoInit.init(), database: database)
    ..stage = ClientStage.workspace
    ..page = page
    ..authenticatedUsernameForTesting = 'alice.operations@example-company.test'
    ..account = const AccountProfile(
      accountId: _account,
      deviceId: _device,
      accountKeyEnvelopeVersion: 1,
      accountKeyEnvelope: {},
    )
    ..session = const AuthSession(
      accountId: _account,
      accessToken: 't',
      expiresIn: 900,
      refreshToken: 'r',
      deviceId: _device,
      vaults: [],
    )
    ..api = ApiClient(
      baseUrl: _longServer,
      client: MockClient((request) async {
        final body = switch (request.url.pathSegments.last) {
          'sessions' => {
            'sessions': [
              {
                'login_id': 'l1',
                'device_name':
                    'build-runner-with-a-rather-long-hostname.internal.example',
                'expires_at': 1900000000,
              },
              {'login_id': 'l2', 'device_name': 'laptop', 'expires_at': 1900000000},
            ],
          },
          'inspect' => {'login_id': 'l3', 'device_name': 'ci-terminal'},
          _ => <String, Object?>{},
        };
        return http.Response(jsonEncode(body), 200);
      }),
    );
  setup?.call(app);
  if (keyboard > 0 && variant.platform == TargetPlatform.android) {
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  }
  final found = await reviewUi(
    tester,
    name: name,
    variant: variant,
    home: () => AppShell(controller: app),
    act: () async {
      if (section != null) {
        await openSettingsCategory(tester, section, ifAvailable: true);
        await settleUi(tester);
      }
      await act?.call(app);
    },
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

Future<void> _key(WidgetTester tester, String key) =>
    _tap(tester, find.byKey(ValueKey(key)));

Future<void> _scroll(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.first);
  await settleUi(tester);
}

Future<void> _dialogFilled(WidgetTester tester) => _tap(
  tester,
  find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(FilledButton),
  ),
);

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await settleUi(tester);
}

const _small = [
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  for (final v in uiVariants) {
    testWidgets('account ${v.name}', (tester) async {
      await _case(
        tester,
        'account',
        v,
        page: WorkspacePage.settings,
        section: 'account',
      );
    });
    testWidgets('security ${v.name}', (tester) async {
      await _case(
        tester,
        'security',
        v,
        page: WorkspacePage.settings,
        section: 'security',
      );
    });
    testWidgets('security on ${v.name}', (tester) async {
      await _case(
        tester,
        'security_on',
        v,
        page: WorkspacePage.settings,
        section: 'security',
        setup: (app) => app
          ..accountMfaEnabled = true
          ..accountMfaRecoveryCodesRemaining = 7
          ..accountRecoveryStatus = 'current',
        act: (app) async => _scroll(
          tester,
          find.byKey(const ValueKey('account_recovery_refresh')),
        ),
      );
    });
    testWidgets('device code ${v.name}', (tester) async {
      await _case(
        tester,
        'device_code',
        v,
        page: WorkspacePage.settings,
        section: 'device-login',
      );
    });
    testWidgets('devices ${v.name}', (tester) async {
      await _case(
        tester,
        'devices',
        v,
        page: WorkspacePage.devices,
        setup: (app) => app.devices = [
          _row(_device, 'This computer', 'active', platform: 'windows'),
          _row(
            'c',
            'Operations laptop in the second floor server room',
            'active',
          ),
          _row('d', 'Browser', 'active', platform: 'web'),
          _row('e', 'Old tablet', 'revoked', platform: 'android', signedIn: false),
        ],
      );
    });
    testWidgets('device details ${v.name}', (tester) async {
      await _case(
        tester,
        'device_details',
        v,
        page: WorkspacePage.devices,
        setup: (app) => app.devices = [
          _row('d', 'Browser', 'active', platform: 'web'),
        ],
        act: (app) => _key(tester, 'device_details_d'),
      );
    });
    testWidgets('devices removed ${v.name}', (tester) async {
      await _case(
        tester,
        'devices_removed',
        v,
        page: WorkspacePage.devices,
        setup: (app) => app.devices = [
          _row(_device, 'This computer', 'active', platform: 'windows'),
          for (var i = 0; i < 12; i++)
            _row('r$i', 'Old phone $i', 'revoked', platform: 'android'),
        ],
        act: (app) => _key(tester, 'devices_revoked_toggle'),
      );
    });
    testWidgets('devices empty ${v.name}', (tester) async {
      await _case(tester, 'devices_empty', v, page: WorkspacePage.devices);
    });
  }

  for (final v in uiVariants.where((v) => _small.contains(v.name))) {
    Future<void> security(
      WidgetTester tester,
      String name,
      Future<void> Function(_App app) act, {
      void Function(_App app)? setup,
      double keyboard = 0,
    }) => _case(
      tester,
      name,
      v,
      page: WorkspacePage.settings,
      section: 'security',
      setup: setup,
      act: act,
      keyboard: keyboard,
    );
    testWidgets('sign out ${v.name}', (tester) async {
      await _case(
        tester,
        'sign_out',
        v,
        page: WorkspacePage.settings,
        section: 'account',
        act: (app) => _key(tester, 'account_settings_sign_out'),
      );
    });
    testWidgets('password errors ${v.name}', (tester) async {
      await security(tester, 'password_error', (app) async {
        await _type(tester, 'account_password_current', 'short');
        await _tap(tester, find.byIcon(Icons.password_rounded));
      }, keyboard: 300);
    });
    testWidgets('mfa password ${v.name}', (tester) async {
      await security(tester, 'mfa_password', (app) => _key(tester, 'mfa_enable'),
          keyboard: 300);
    });
    testWidgets('mfa setup ${v.name}', (tester) async {
      await security(tester, 'mfa_setup', (app) async {
        await _key(tester, 'mfa_enable');
        await _type(tester, 'mfa_current_password', 'correct horse battery');
        await _dialogFilled(tester);
      }, keyboard: 300);
    });
    testWidgets('mfa codes ${v.name}', (tester) async {
      await security(tester, 'mfa_codes', (app) async {
        await _key(tester, 'mfa_enable');
        await _type(tester, 'mfa_current_password', 'correct horse battery');
        await _dialogFilled(tester);
        await _type(tester, 'mfa_totp_code', '123456');
        await _dialogFilled(tester);
      });
    });
    testWidgets('mfa failed ${v.name}', (tester) async {
      await security(tester, 'mfa_failed', (app) async {
        app.fail = 'offline';
        await _key(tester, 'mfa_enable');
        await _type(tester, 'mfa_current_password', 'correct horse battery');
        await _dialogFilled(tester);
        await _scroll(tester, find.byKey(const ValueKey('mfa_refresh')));
      });
    });
    testWidgets('mfa rotate ${v.name}', (tester) async {
      await security(
        tester,
        'mfa_rotate',
        (app) => _key(tester, 'mfa_rotate_recovery_codes'),
        setup: (app) => app
          ..accountMfaEnabled = true
          ..accountMfaRecoveryCodesRemaining = 3,
        keyboard: 300,
      );
    });
    testWidgets('mfa off ${v.name}', (tester) async {
      await security(
        tester,
        'mfa_off',
        (app) => _key(tester, 'mfa_disable'),
        setup: (app) => app.accountMfaEnabled = true,
      );
    });
    testWidgets('recovery password ${v.name}', (tester) async {
      await security(
        tester,
        'recovery_password',
        (app) => _key(tester, 'account_recovery_configure'),
        keyboard: 300,
      );
    });
    testWidgets('recovery code ${v.name}', (tester) async {
      await security(tester, 'recovery_code', (app) async {
        await _key(tester, 'account_recovery_configure');
        await _type(
          tester,
          'account_recovery_current_password',
          'correct horse battery',
        );
        await _dialogFilled(tester);
      });
    });
    testWidgets('recovery off ${v.name}', (tester) async {
      await security(
        tester,
        'recovery_off',
        (app) => _key(tester, 'account_recovery_disable'),
        setup: (app) => app.accountRecoveryStatus = 'current',
      );
    });
    testWidgets('delete account ${v.name}', (tester) async {
      await security(
        tester,
        'delete_review',
        (app) => _tap(tester, find.byIcon(Icons.person_remove_outlined)),
      );
    });
    testWidgets('delete account confirm ${v.name}', (tester) async {
      await security(tester, 'delete_confirm', (app) async {
        await _tap(tester, find.byIcon(Icons.person_remove_outlined));
        await _tap(tester, find.byIcon(Icons.arrow_forward_rounded));
      }, keyboard: 300);
    });
    testWidgets('device code review ${v.name}', (tester) async {
      await _case(
        tester,
        'device_code_review',
        v,
        page: WorkspacePage.settings,
        section: 'device-login',
        keyboard: 300,
        act: (app) async {
          await tester.enterText(find.byType(TextField).first, 'ABCDE346');
          await tester.testTextInput.receiveAction(TextInputAction.go);
          await settleUi(tester);
        },
      );
    });
    testWidgets('revoke device ${v.name}', (tester) async {
      await _case(
        tester,
        'revoke',
        v,
        page: WorkspacePage.devices,
        setup: (app) => app.devices = [
          _row('c', 'Operations laptop in the second floor server room', 'active'),
        ],
        act: (app) => _tap(tester, find.byIcon(Icons.block_rounded)),
      );
    });
    testWidgets('approve device ${v.name}', (tester) async {
      await _case(
        tester,
        'approve',
        v,
        page: WorkspacePage.devices,
        keyboard: 300,
        act: (app) => _tap(tester, find.byIcon(Icons.person_add_alt_1_outlined)),
      );
    });
  }
}
