// Screenshots of the shared link guest page, the local profile import card, the
// password confirmation and the credential visibility notices; see support.dart.
import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/cloud_access_api.dart';
import 'package:aterm_client/cloud/cloud_access_crypto.dart';
import 'package:aterm_client/credential_visibility/credential_visibility_service.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/local_vault_import.dart';
import 'package:aterm_client/ui/admin_reauth.dart';
import 'package:aterm_client/ui/cloud_access/guest_app.dart';
import 'package:aterm_client/ui/credential_visibility/credential_visibility_widgets.dart';
import 'package:aterm_client/ui/credential_visibility/database_encryption_status.dart';
import 'package:aterm_client/ui/local_vault_import_card.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support.dart';

const _linkId = '20000000-0000-4000-8000-000000000001';
late SodiumSumo _sodium;

const _small = [
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
];

class _App extends AppController {
  _App({required super.sodium, required super.database})
    : super(secureStore: ClientSecureStore());

  @override
  bool get instanceRolesAvailable => true;
}

class _Destination implements LocalImportDestination {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      switch (invocation.memberName) {
        #ready => false,
        #vaultName => 'Imported local profiles',
        _ => 'x',
      };

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

class _Import extends LocalVaultImport {
  _Import()
    : super(
        destination: _Destination(),
        crypto: VaultCrypto(_sodium),
        openStorage: () async => null,
        quarantine: DatabaseQuarantineRegistry(),
        autoResume: false,
      );

  List<LocalImportProfile> stubProfiles = const [];
  LocalImportProgress? stubProgress;
  final stubResults = <String, LocalImportResult>{};

  @override
  Future<void> refresh() async {}
  @override
  bool get loaded => true;
  @override
  List<LocalImportProfile> get profiles => stubProfiles;
  @override
  String? get selectedProfileId => stubProfiles.firstOrNull?.profileId;
  @override
  LocalImportProfile? get selectedProfile => stubProfiles.firstOrNull;
  @override
  LocalImportProgress? get progress => stubProgress;
  @override
  LocalImportResult? resultFor(String profileId) => stubResults[profileId];
  @override
  bool get busy => stubProgress != null;
  @override
  String? takeNotice() => null;
  @override
  Future<LocalImportAccess> importProfile(
    String profileId, {
    String? password,
  }) async => LocalImportAccess.passwordRequired;
}

LocalImportProfile _profile(String id, {bool interrupted = false}) =>
    LocalImportProfile(
      profileId: id,
      createdAt: DateTime.utc(2026, 11, 1, 12),
      keyStored: false,
      journals: interrupted
          ? const [
              LocalMigrationJournalSummary(
                migrationId: 'm1',
                targetInstanceId: 'x',
                targetVaultId: 'v',
                sourceFingerprint: 'f',
                state: 'frozen',
                itemCount: 462,
                stagedItemCount: 120,
                createdAtMs: 1,
                updatedAtMs: 1,
                finishedAtMs: null,
              ),
            ]
          : null,
    );

Map<String, Object?> _guestView(String envelope) => {
  'slug': 'demo-room',
  'link_id': _linkId,
  'secret_version': 1,
  'display_envelope': envelope,
  'valid_from': '2026-11-08T00:00:00Z',
  'expires_at': '2026-11-09T00:00:00Z',
  'session_expires_at': '2026-11-08T02:00:00Z',
  'idle_timeout_seconds': 900,
  'permissions': {
    'clipboard_to_remote': false,
    'clipboard_from_remote': false,
    'view_only': true,
  },
  'max_concurrent': 1,
  'targets': [
    for (var i = 1; i <= 4; i++)
      {
        'target_id': 't$i',
        'protocol': i.isEven ? 'rdp' : 'ssh',
        'available': i != 3,
      },
  ],
};

Future<void> _guest(
  WidgetTester tester,
  String name,
  UiVariant variant, {
  bool continueLink = false,
  int status = 200,
}) async {
  late ShareLinkSecret secret;
  late String envelope;
  await tester.runAsync(() async {
    secret = ShareLinkSecret.random(_sodium);
    final key = await ShareLinkSecret.fromFragment(
      secret.fragment,
    )!.displayKey(_linkId, 1);
    envelope = sealShareDisplay(
      _sodium,
      key,
      _linkId,
      1,
      const ShareDisplay(
        title: 'Rescue access to the European customer databases',
        targets: {
          't1': 'Primary database',
          't2': 'build-windows-runner.operations.internal.example',
          't3': 'Replica',
          't4': 'Console',
        },
      ),
    );
  });
  final api = GuestApi(
    origin: Uri.parse('https://share.example.test/s/demo-room'),
    client: MockClient(
      (request) async => status == 200
          ? http.Response(
              jsonEncode(_guestView(envelope)),
              200,
              headers: {'content-type': 'application/json'},
            )
          : http.Response(
              '{"error":{"code":"SHARE_LINK_UNAVAILABLE","message":"x"}}',
              status,
            ),
    ),
  );
  final found = await reviewUi(
    tester,
    name: name,
    variant: variant,
    home: () => GuestPage(
      slug: 'demo-room',
      secret: secret,
      api: api,
      sodium: () async => _sodium,
    ),
    act: !continueLink
        ? null
        : () async {
            final go = find.byKey(
              const ValueKey('cloud-access-guest-continue'),
            );
            await tester.ensureVisible(go);
            await tester.tap(go);
            for (var i = 0; i < 10; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 40)),
              );
              await tester.pump(const Duration(milliseconds: 60));
            }
          },
  );
  expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
}

Future<void> _page(
  WidgetTester tester,
  String name,
  UiVariant variant,
  Widget Function() body, {
  Future<void> Function()? act,
  double keyboard = 0,
}) async {
  if (keyboard > 0 && variant.platform == TargetPlatform.android) {
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  }
  final found = await reviewUi(
    tester,
    name: name,
    variant: variant,
    home: () => Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: body(),
      ),
    ),
    act: act,
  );
  tester.view.resetViewInsets();
  expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder.first);
  await tester.tap(finder.first);
  await settleUi(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadUiFonts();
    _sodium = await SodiumSumoInit.init();
  });

  for (final v in uiVariants) {
    testWidgets('guest landing ${v.name}', (tester) async {
      await _guest(tester, 'guest_landing', v);
    });
    testWidgets('guest ready ${v.name}', (tester) async {
      await _guest(tester, 'guest_ready', v, continueLink: true);
    });
    testWidgets('guest unavailable ${v.name}', (tester) async {
      await _guest(
        tester,
        'guest_unavailable',
        v,
        continueLink: true,
        status: 404,
      );
    });
    testWidgets('import card ${v.name}', (tester) async {
      final import = _Import()
        ..stubProfiles = [
          _profile('11111111-aaaa', interrupted: true),
          _profile('22222222-bbbb'),
        ];
      addTearDown(import.dispose);
      await _page(
        tester,
        'import_card',
        v,
        () => LocalVaultImportCard(import: import),
      );
    });
  }

  for (final v in uiVariants.where((v) => _small.contains(v.name))) {
    testWidgets('import password ${v.name}', (tester) async {
      final import = _Import()..stubProfiles = [_profile('11111111-aaaa')];
      addTearDown(import.dispose);
      await _page(
        tester,
        'import_password',
        v,
        () => LocalVaultImportCard(import: import),
        keyboard: 300,
        act: () => _tap(tester, 'local_to_sync_migration_open'),
      );
    });
    testWidgets('admin password ${v.name}', (tester) async {
      final database = ClientDatabase.forTesting(NativeDatabase.memory());
      final app = _App(sodium: _sodium, database: database)
        ..api = ApiClient(
          baseUrl: 'https://vault.example.test',
          client: MockClient((_) async => http.Response('{}', 500)),
        );
      final reauth = AdminReauth(app);
      await _page(
        tester,
        'admin_password',
        v,
        () => Builder(
          builder: (context) => TextButton(
            key: const ValueKey('open'),
            onPressed: () => reauth.run(context, (_) async {}),
            child: const Text('open'),
          ),
        ),
        keyboard: 300,
        act: () async {
          await _tap(tester, 'open');
          await tester.enterText(
            find.byKey(const ValueKey('admin_password_username')),
            'alice',
          );
          await tester.enterText(
            find.byKey(const ValueKey('admin_password_field')),
            'correct horse battery',
          );
          await _tap(tester, 'admin_password_confirm');
        },
      );
      await tester.runAsync(database.close);
    });
    testWidgets('visibility notice ${v.name}', (tester) async {
      await _page(
        tester,
        'visibility_notice',
        v,
        () => const SizedBox(
          height: 560,
          child: CredentialVisibilityNoticeDialog(
            notice: CredentialVisibilityNotice.adminVisible,
          ),
        ),
      );
    });
    testWidgets('database encryption ${v.name}', (tester) async {
      await _page(
        tester,
        'database_encryption',
        v,
        () => const Column(
          children: [
            DatabaseEncryptionStatus(databaseEncryption: 'disabled'),
            DatabaseEncryptionStatus(databaseEncryption: 'enabled'),
          ],
        ),
      );
    });
  }
}
