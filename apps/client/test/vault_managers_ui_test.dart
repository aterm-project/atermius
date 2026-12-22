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

class _Api extends ApiClient {
  _Api() : super(baseUrl: 'https://successions.test');

  @override
  Future<List<Map<String, dynamic>>> vaultMembers(String vaultId) async => [
    {'user_id': _me, 'username': 'new@example.test'},
    {'user_id': _former, 'username': 'old@example.test'},
  ];

  @override
  Future<AuditPage> audit({String? cursor, int limit = 100}) async =>
      const AuditPage(events: [], nextCursor: null, hasMore: false);
}

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });

  bool capability = true;

  @override
  bool get vaultManagersAvailable => capability;
  @override
  bool get authenticated => true;
  @override
  String? get currentAccountId => _me;
  @override
  List<VaultDescriptor> get vaults => const [
    VaultDescriptor(
      id: _vaultId,
      role: 'owner',
      activeKeyEpoch: '2',
      membershipVersion: '4',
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
      find.text('new@example.test took over from old@example.test'),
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

  testWidgets('devices to update are a table of names', (tester) async {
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
}
