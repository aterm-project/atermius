import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/auth/password_reset.dart';
import 'package:aterm_client/auth/sign_in_attempt.dart';
import 'package:aterm_client/crypto/jcs.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

const _account = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _code = 'abcdefghijklmnopqrstuvwxyz123456';
const _password = 'new master password';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SodiumSumo sodium;
  late ClientSecureStore store;
  late ApiClient client;
  late VaultCrypto crypto;
  late List<http.Request> calls;

  setUpAll(() async => sodium = await SodiumSumoInit.init());
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    store = ClientSecureStore();
    crypto = VaultCrypto(sodium);
    calls = [];
    client = ApiClient(
      baseUrl: 'https://reset.example.test',
      client: MockClient((request) async {
        calls.add(request);
        return http.Response(
          jsonEncode({'account_id': _account, 'status': 'reset'}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    )..accessToken = 'unused';
    addTearDown(client.close);
  });

  Future<void> reset() => resetPasswordOnDevice(
    client: client,
    crypto: crypto,
    store: store,
    username: 'alice',
    code: _code,
    password: _password,
    isCurrent: () => true,
  );

  test('never enrolls a missing device or signs for another account', () async {
    await expectLater(reset(), throwsA(isA<ResetDeviceRequired>()));
    expect(calls, isEmpty);
    final device = DeviceIdentity.create(sodium);
    addTearDown(device.dispose);
    await store.saveDevice(client.baseUrl, device);
    await store.saveDeviceAccountId(client.baseUrl, 'someone-else');
    await expectLater(reset(), throwsA(isA<ResetDeviceRequired>()));
    expect(calls.single.url.path, '/api/v1/auth/prelogin');
  });

  test(
    'a mismatched local decryption key blocks the reset before sending',
    () async {
      final original = DeviceIdentity.create(sodium);
      final other = DeviceIdentity.create(sodium);
      addTearDown(original.dispose);
      addTearDown(other.dispose);
      final damaged = DeviceIdentity.fromStorage(sodium, {
        ...original.toStorageJson(),
        'encryption_secret': other.toStorageJson()['encryption_secret'],
      });
      addTearDown(damaged.dispose);
      await store.saveDevice(client.baseUrl, damaged);
      await expectLater(reset(), throwsA(isA<ResetDeviceRequired>()));
      expect(calls, isEmpty);
    },
  );

  test(
    'signs all reset fields and wraps a fresh key under the new password',
    () async {
      final device = DeviceIdentity.create(sodium);
      addTearDown(device.dispose);
      await store.saveDevice(client.baseUrl, device);
      await store.saveDeviceAccountId(client.baseUrl, _account);
      await reset();
      final request = calls.last;
      expect(request.url.path, '/api/v1/auth/password-reset');
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(request.body, isNot(contains(_password)));
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final resetBody = body['reset'] as Map<String, dynamic>;
      expect(resetBody['device_id'], device.deviceId);
      expect(resetBody['encryption_public_key'], device.encryptionPublicKey);
      expect(resetBody['reset_code'], _code);
      final payload = canonicalJson({
        'protocol': 'admin_password_reset_v1',
        'reset': resetBody,
      });
      expect(
        sodium.crypto.sign.verifyDetached(
          message: Uint8List.fromList(utf8.encode(payload)),
          signature: decodeBase64Url(body['signature'] as String),
          publicKey: device.signing.publicKey,
        ),
        isTrue,
      );
      final params = KdfParameters.fromJson(
        resetBody['new_kdf'] as Map<String, dynamic>,
      );
      expect(
        resetBody['new_login_verifier'],
        encodeBase64Url(await crypto.deriveLoginVerifier(_password, params)),
      );
      final key = await crypto.unwrapAccountKey(
        password: _password,
        params: params,
        envelope: resetBody['account_key_envelope'] as Map<String, dynamic>,
      );
      expect(key, hasLength(32));
      expect(request.body, isNot(contains(encodeBase64Url(key))));
    },
  );

  test(
    'an enrolled device signs a login proof bound to this account and password',
    () async {
      final device = DeviceIdentity.create(sodium);
      addTearDown(device.dispose);
      await store.saveDevice(client.baseUrl, device);
      await store.saveDeviceAccountId(client.baseUrl, _account);
      final signed = ApiClient(
        baseUrl: client.baseUrl,
        client: MockClient((request) async {
          final prelogin = request.url.path.endsWith('/prelogin');
          if (!prelogin) calls.add(request);
          return http.Response(
            jsonEncode({
              'account_id': _account,
              if (prelogin)
                'kdf': KdfParameters.defaults(sodium).toJson()
              else ...{
                'device_id': device.deviceId,
                'access_token': 'test access',
                'refresh_token': 'test refresh',
                'expires_in': 600,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(signed.close);
      final attempt = SignInAttempt(signed, crypto, store);
      addTearDown(attempt.dispose);
      await attempt.password(
        username: 'alice',
        password: _password,
        supportsEnrollment: () => true,
        signDeviceLogin: true,
      );
      final body = jsonDecode(calls.single.body) as Map<String, dynamic>;
      expect(calls.single.url.path, '/api/v1/auth/login');
      expect(calls.single.body, isNot(contains(_password)));
      final payload = canonicalJson({
        'protocol': 'atermius-device-login-v1',
        'account_id': _account,
        'device_id': device.deviceId,
        'login_verifier': body['login_verifier'],
      });
      expect(
        sodium.crypto.sign.verifyDetached(
          message: Uint8List.fromList(utf8.encode(payload)),
          signature: decodeBase64Url(body['device_signature'] as String),
          publicKey: device.signing.publicKey,
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'sign-in checks the reset code and both password fields locally',
    (tester) async {
      final database = ClientDatabase.forTesting(NativeDatabase.memory());
      final app =
          AppController(sodium: sodium, database: database, secureStore: store)
            ..api = client
            ..instance = const InstanceInfo(
              instanceId: 'i',
              serverSpaceId: 's',
              generation: '1',
              protocolVersion: 1,
              setupRequired: false,
              capabilities: [passwordResetCapability],
            )
            ..stage = ClientStage.login;
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        app.dispose();
        await database.close();
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: buildAppTheme(),
          home: AuthFlow(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      Finder key(String id) => find.byKey(ValueKey(id));
      Future<void> tap(String id) async {
        await tester.ensureVisible(key(id));
        await tester.tap(key(id));
        await tester.pumpAndSettle();
      }

      await tap('password_reset_open');
      await tester.enterText(key('reset_username'), 'alice');
      await tap('reset_submit');
      expect(find.text(l10n.resetInvalid), findsOneWidget);
      await tester.enterText(key('reset_code'), _code);
      await tap('reset_submit');
      expect(find.text(l10n.theMasterPasswordMustBeAt2), findsOneWidget);
      await tester.enterText(key('reset_new_password'), _password);
      await tap('reset_submit');
      expect(find.text(l10n.theNewMasterPasswordsDoNot), findsOneWidget);
      await tester.enterText(key('reset_confirmation'), _password);
      await tap('reset_submit');
      expect(find.text(l10n.resetDeviceRequired), findsOneWidget);
      expect(calls, isEmpty);
    },
  );
}
