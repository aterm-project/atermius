// The "Credentials to replace" panel with a fake list.
import 'package:aterm_client/api/api_client.dart' show VaultDescriptor;
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/credential_replacement.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/replacement_ticks_store.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/dialog_frames.dart';
import 'package:aterm_client/ui/cloud_access/credential_replacement_view.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _person = '22222222-2222-4222-8222-222222222222';
const _vault = '44444444-4444-4444-8444-444444444444';

ReplacementRow _row(String name, {int? lostAt = 2, bool changed = false}) =>
    ReplacementRow(
      vaultId: _vault,
      recordId: name,
      name: name,
      kind: AuthKind.password,
      hosts: [(name: 'web', address: 'web.example.test:22')],
      lostAt: lostAt,
      changed: changed,
    );

class _EditingApp extends AppController {
  _EditingApp({required super.sodium, required super.database})
    : super(secureStore: ClientSecureStore());

  final events = <String>[];

  @override
  List<VaultDescriptor> get vaults => const [
    VaultDescriptor(
      id: _vault,
      role: 'editor',
      activeKeyEpoch: '1',
      membershipVersion: '2',
    ),
  ];

  @override
  Future<Object?> selectVaultForOperation(String vaultId) async {
    events.add('select $vaultId');
    activeVault = vaults.singleWhere((vault) => vault.id == vaultId);
    return vaultSelectionToken;
  }

  @override
  Future<SyncNowResult> syncNow() async {
    events.add('sync');
    return const SyncNowResult(SyncNowOutcome.completed);
  }

  void lockForTest() {
    workspaceLocked = true;
    notifyListeners();
  }
}

class _Frames extends StatefulWidget {
  const _Frames(this.child);
  final Widget child;

  @override
  State<_Frames> createState() => _FramesState();
}

class _FramesState extends State<_Frames> with DialogFrameOwner<_Frames> {
  @override
  final dialogFrames = DialogFrameController(currentFrame: () => 'other');

  @override
  Widget build(BuildContext context) => DialogFrameLayer(
    controller: dialogFrames,
    child: Row(
      children: [
        Expanded(
          child: DialogFrame(id: 'members', child: widget.child),
        ),
        const Expanded(
          child: DialogFrame(id: 'other', child: SizedBox.expand()),
        ),
      ],
    ),
  );

  @override
  void dispose() {
    dialogFrames.dispose();
    super.dispose();
  }
}

void main() {
  late SodiumSumo sodium;

  setUpAll(() async => sodium = await SodiumSumoInit.init());

  testWidgets('edit stays in the detail frame and refreshes after sync', (
    tester,
  ) async {
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final app = _EditingApp(sodium: sodium, database: database);
    addTearDown(app.dispose);
    final row = _row('alpha');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(locale: const Locale('en')),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: _Frames(
            CredentialReplacementPanel(
              app: app,
              userId: _person,
              vaultName: app.vaultNameFor,
              store: MemoryReplacementTicksStore(),
              load: () async {
                app.events.add('load');
                return ReplacementList(rows: [row]);
              },
              onEdit: (context, selected) async {
                app.events.add('edit ${selected.recordId}');
                await showAppDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('Editor'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Finish'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('alpha'));
    await tester.pumpAndSettle();
    expect(app.events, ['load']);
    await tester.tap(find.byKey(const ValueKey('cred_replace_edit')));
    await tester.pumpAndSettle();
    expect(app.events, ['load', 'select $_vault', 'edit alpha']);
    expect(
      DialogFrames.frameIdOf(tester.element(find.text('Editor'))),
      'members',
    );
    await tester.tap(find.text('Finish'));
    await tester.pumpAndSettle();
    expect(app.events, [
      'load',
      'select $_vault',
      'edit alpha',
      'sync',
      'load',
    ]);

    await tester.tap(find.byKey(const ValueKey('cred_replace_edit')));
    await tester.pumpAndSettle();
    expect(find.text('Editor'), findsOneWidget);
    app.lockForTest();
    await tester.pumpAndSettle();
    expect(find.text('Editor'), findsNothing);
    expect(find.byKey(const ValueKey('cred_replace_edit')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('filters, ticks and copies without secrets', (tester) async {
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final app = AppController(
      sodium: sodium,
      database: database,
      secureStore: ClientSecureStore(),
    );
    addTearDown(app.dispose);
    final store = MemoryReplacementTicksStore();
    var rows = [
      _row('alpha'),
      _row('beta', changed: true),
      _row('gamma', lostAt: null),
    ];
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildAppTheme(locale: const Locale('en')),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CredentialReplacementPanel(
              app: app,
              userId: _person,
              vaultName: app.vaultNameFor,
              onEdit: (_, _) async => fail('No writable Vault'),
              store: store,
              load: () async => ReplacementList(rows: rows, unopenedVaults: 2),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(CredentialReplacementPanel)),
    );
    expect(find.text(l10n.credReplaceOpen('2')), findsOneWidget);
    expect(find.text(l10n.credReplaceDone('1')), findsOneWidget);
    expect(find.text(l10n.credReplaceUnopened('2')), findsOneWidget);
    expect(find.text('beta'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('cred_replace_copy')));
    await tester.pump();
    expect(copied, contains('alpha ['));
    expect(copied, contains('web  web.example.test:22'));
    expect(copied, isNot(contains('beta')));
    await tester.pump(const Duration(seconds: 30));

    // No tick while the person can still read the new secret.
    await tester.tap(find.text('gamma'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cred_replace_tick')), findsNothing);
    expect(find.byKey(const ValueKey('cred_replace_edit')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('cred_replace_detail_close')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('alpha'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cred_replace_tick')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.credReplaceMarkOpen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cred_replace_detail_close')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.credReplaceDone('2')), findsOneWidget);

    // Kept on this device.
    await open();
    expect(find.text(l10n.credReplaceDone('2')), findsOneWidget);

    // A later removal of the same person starts over.
    rows = [_row('alpha', lostAt: 5)];
    await open();
    expect(find.text(l10n.credReplaceDone('0')), findsOneWidget);
  });
}
