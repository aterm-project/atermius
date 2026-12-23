import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/membership_rules.dart';
import 'package:aterm_client/domain/vault_managers.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/cloud_access/vault_managers_dialog.dart';
import 'package:aterm_client/ui/vault_succession_notice.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _vaultId = '55555555-5555-4555-8555-555555555555';
const _me = '11111111-1111-4111-8111-111111111111';
const _former = '22222222-2222-4222-8222-222222222222';
const _device = '33333333-3333-4333-8333-333333333333';

class _Api extends ApiClient {
  _Api() : super(baseUrl: 'https://successions.test');

  @override
  Future<List<Map<String, dynamic>>> vaultMembers(String vaultId) async => [
    {'user_id': _me, 'username': 'new@example.test'},
    {'user_id': _former, 'username': 'old@example.test'},
  ];

  DateTime deviceAdded = DateTime.utc(2026, 1);

  @override
  Future<Map<String, dynamic>> membership(
    String vaultId, {
    int from = 0,
  }) async => {
    'manifests': [
      {'membership_version': 4, 'created_at': '2026-03-05T10:00:00+00:00'},
    ],
  };

  @override
  Future<List<Map<String, dynamic>>> devices() async => [
    {'device_id': _device, 'created_at': deviceAdded.toIso8601String()},
  ];
}

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });

  bool capability = true;
  String status = 'active';
  final revoked = <String>[];

  @override
  Future<void> revokeDevice(String deviceId) async => revoked.add(deviceId);

  @override
  AuthSession? get session => const AuthSession(
    accountId: _me,
    deviceId: _device,
    accessToken: 'a',
    refreshToken: 'r',
    expiresIn: 900,
    vaults: [],
  );

  @override
  bool get vaultManagersAvailable => capability;
  @override
  bool get authenticated => true;
  @override
  String? get currentAccountId => _me;
  @override
  List<VaultDescriptor> get vaults => [
    VaultDescriptor(
      id: _vaultId,
      role: 'owner',
      activeKeyEpoch: '2',
      membershipVersion: '4',
      status: status,
    ),
  ];
  @override
  String vaultNameFor(String vaultId) => 'Operations';
  @override
  List<MembershipSuccession> vaultSuccessions(String vaultId) => const [
    MembershipSuccession(
      membershipVersion: 4,
      fromUserId: _former,
      toUserId: _me,
    ),
  ];
}

Widget _app(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a succession is told once, and not without the capability', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final controller = _Controller(
      sodium: sodium,
      database: database,
      secureStore: ClientSecureStore(),
    )..api = _Api();
    late BuildContext context;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (value) {
            context = value;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    Future<VaultSuccessionNotices> watch() async {
      final notices = VaultSuccessionNotices(controller, context: () => context)
        ..start();
      await tester.pumpAndSettle();
      return notices;
    }

    final notice = find.byKey(const ValueKey('vault-succession-notice'));
    controller.capability = false;
    (await watch()).dispose();
    expect(notice, findsNothing);

    controller.capability = true;
    final first = await watch();
    expect(notice, findsOneWidget);
    expect(
      find.text(
        'new@example.test took over from old@example.test on Mar 5, 2026',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    first.dispose();

    // Another window, or the next start: already told.
    (await watch()).dispose();
    expect(notice, findsNothing);
    controller.dispose();
    await database.close();
  });

  testWidgets('a new device or a deleted Vault is not told', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final api = _Api()..deviceAdded = DateTime.utc(2026, 6);
    final controller = _Controller(
      sodium: sodium,
      database: database,
      secureStore: ClientSecureStore(),
    )..api = api;
    late BuildContext context;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (value) {
            context = value;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    Future<void> watch() async {
      final notices = VaultSuccessionNotices(controller, context: () => context)
        ..start();
      await tester.pumpAndSettle();
      notices.dispose();
    }

    final notice = find.byKey(const ValueKey('vault-succession-notice'));
    await watch();
    expect(notice, findsNothing);
    // It happened after this device was added, but the Vault is going away.
    FlutterSecureStorage.setMockInitialValues({});
    api.deviceAdded = DateTime.utc(2026, 1);
    controller.status = 'deleting';
    await watch();
    expect(notice, findsNothing);
    controller.dispose();
    await database.close();
  });

  testWidgets('taking over needs the Vault name typed', (tester) async {
    bool? confirmed;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                confirmed = await confirmVaultTakeOver(context, 'Operations'),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('vault-takeover-confirm'));
    final field = find.byKey(const ValueKey('vault-takeover-name'));
    await tester.enterText(field, 'Operation');
    await tester.pump();
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.enterText(field, 'Operations');
    await tester.pump();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
  });

  testWidgets('devices to update are listed by owner', (tester) async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showVaultUnreadyDevicesDialog(context, const [
              VaultUnreadyDevice(
                username: 'e@example.test',
                deviceName: 'Old phone',
              ),
            ]),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Devices to update first'), findsOneWidget);
    expect(find.text('Old phone'), findsOneWidget);
    expect(find.text('e@example.test'), findsOneWidget);
  });

  testWidgets('only one\'s own device can be removed from that list', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final app = _Controller(
      sodium: await SodiumSumoInit.init(),
      database: database,
      secureStore: ClientSecureStore(),
    );
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showVaultUnreadyDevicesDialog(
              context,
              const [
                VaultUnreadyDevice(
                  username: 'e@example.test',
                  deviceName: 'Their phone',
                ),
                VaultUnreadyDevice(
                  username: 'me@example.test',
                  deviceName: 'My old phone',
                  deviceId: 'old-device',
                ),
              ],
              app: app,
              vaultId: _vaultId,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Revoke device'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('vault-manager-revoke-old-device')),
    );
    await tester.pumpAndSettle();
    // Asked first; nothing is removed by the first press.
    expect(app.revoked, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'Revoke device'));
    await tester.pumpAndSettle();
    expect(app.revoked, ['old-device']);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    await database.close();
  });
}
