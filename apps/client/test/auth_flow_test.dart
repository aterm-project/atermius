import 'dart:async';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/auth/session_credentials.dart';
import 'package:aterm_client/storage/app_theme_store.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/app_theme_mode.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('login theme toggle keeps the form and persists the choice', (
    tester,
  ) async {
    final store = MemoryAppThemeStore('dark:violet');
    final themes = AppThemeController();
    await themes.load(store);
    AppThemeController.debugInstance = themes;
    addTearDown(() {
      AppThemeController.debugInstance = null;
      themes.dispose();
    });
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final app = AppController(
      sodium: await SodiumSumoInit.init(),
      database: database,
      secureStore: ClientSecureStore(),
    )..stage = ClientStage.login;
    addTearDown(app.dispose);
    addTearDown(database.close);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      AppThemeModeBuilder(
        builder: (context, mode) => MaterialApp(
          theme: buildAppTheme(
            brightness: Brightness.light,
            accent: themes.accent,
          ),
          darkTheme: buildAppTheme(accent: themes.accent),
          themeMode: mode,
          home: AuthFlow(controller: app),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('auth_theme_toggle'));
    final language = find.byKey(const ValueKey('app_language_menu'));
    final state = tester.state(find.byType(AuthFlow));
    await tester.enterText(find.byType(EditableText).first, 'alex');
    for (final width in [1280.0, 360.0]) {
      await tester.binding.setSurfaceSize(Size(width, 900));
      await tester.pumpAndSettle();
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      final button = tester.getRect(toggle);
      final menu = tester.getRect(language);
      expect(button.center.dy, closeTo(menu.center.dy, 1));
      expect(button.right, closeTo(menu.left, 1));
      final dark = themes.themeMode == ThemeMode.dark;
      expect(
        find.byIcon(
          dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        ),
        findsOneWidget,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(toggle)).brightness,
        dark ? Brightness.light : Brightness.dark,
      );
      expect(store.value, dark ? 'light:violet' : 'dark:violet');
      expect(tester.state(find.byType(AuthFlow)), same(state));
      expect(find.text('alex'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('native login has one centered card and no legacy enrollment actions', (
    tester,
  ) async {
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final app = AppController(
      sodium: await SodiumSumoInit.init(),
      database: database,
      secureStore: ClientSecureStore(),
    )
      ..stage = ClientStage.login
      ..instance = const InstanceInfo(
        instanceId: 'server',
        serverSpaceId: 'space',
        generation: '1',
        protocolVersion: 1,
        setupRequired: false,
        capabilities: ['password_device_enrollment'],
      );
    addTearDown(database.close);
    addTearDown(app.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final size in const [Size(1472, 800), Size(390, 844)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(),
        home: AuthFlow(controller: app),
      ));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('auth_form_card'));
      expect(find.byType(Card), findsOneWidget);
      expect(tester.getCenter(card).dx, closeTo(size.width / 2, 1));
      expect(find.textContaining('Your servers.'), findsNothing);
      expect(find.text('Add this device'), findsNothing);
      expect(find.text('Import approval'), findsNothing);
      expect(find.text('Change server'), findsNothing);
      expect(find.text('Cancel scheduled account deletion'), findsNothing);
      expect(find.byKey(const ValueKey('account_recovery_open')), findsOneWidget);
      final menu = find.byKey(const ValueKey('auth_login_options'));
      await tester.ensureVisible(menu);
      await tester.pumpAndSettle();
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('Change server'), findsOneWidget);
      expect(find.text('Cancel scheduled account deletion'), findsOneWidget);
      expect(find.text('Add this device'), findsNothing);
      expect(find.text('Import approval'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('server onboarding presents the secure endpoint form', (
    tester,
  ) async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final controller = AppController(
      sodium: sodium,
      database: database,
      secureStore: ClientSecureStore(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: AuthFlow(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Connect to your server'), findsOneWidget);
    expect(find.text('Server URL'), findsOneWidget);
    expect(find.text('Connect securely'), findsOneWidget);

    controller.dispose();
    await database.close();
  });

  testWidgets('remote HTTP server URL fails with an actionable error', (
    tester,
  ) async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final controller = AppController(
      sodium: sodium,
      database: database,
      secureStore: ClientSecureStore(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: AuthFlow(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField).first,
      'http://192.168.1.20:8080',
    );
    final connect = find.widgetWithText(FilledButton, 'Connect securely');
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Remote server URLs must use HTTPS'),
      findsWidgets,
    );
    expect(controller.api, isNull);
    expect(controller.stage, ClientStage.server);

    controller.dispose();
    await database.close();
  });

  testWidgets('every sign-in control is a screen-reader node of its own size', (
    tester,
  ) async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final controller = AppController(
      sodium: sodium,
      database: database,
      secureStore: ClientSecureStore(),
    )..stage = ClientStage.login;
    final semantics = tester.ensureSemantics();
    for (final size in const [Size(1200, 900), Size(390, 844)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: AuthFlow(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      for (final (finder, label) in [
        (find.byType(EditableText).first, 'Email or username'),
        (find.byType(EditableText).at(1), 'Master password'),
        (find.byType(FilledButton), 'Sign in and unlock'),
        (
          find.byKey(const ValueKey('account_recovery_open')),
          'Recover account with recovery code',
        ),
      ]) {
        final node = tester.getSemantics(finder);
        expect(node.label, label, reason: '$size');
        expect(node.rect.height, lessThan(70), reason: '$label at $size');
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
    semantics.dispose();
    controller.dispose();
    await database.close();
  });

  test(
    'early login update signal cannot clear a new in-memory session',
    () async {
      final sodium = await SodiumSumoInit.init();
      final database = ClientDatabase.forTesting(NativeDatabase.memory());
      final notifier = _RecordingSessionNotifier();
      final api = ApiClient(baseUrl: 'https://sync.example.test');
      final controller = AppController(
        sodium: sodium,
        database: database,
        secureStore: ClientSecureStore(),
        sessionUpdateNotifierForTesting: notifier,
      )..api = api;
      const loggedIn = AuthSession(
        accountId: 'account-1',
        accessToken: 'access-1',
        expiresIn: 900,
        refreshToken: 'refresh-1',
        deviceId: 'device-1',
        vaults: [],
      );
      // This models the short login/register interval after the API returned and
      // set session, before authenticatedUsername is assigned. The old native
      // notifier echoed its own signal in this window; a missing storage read
      // must never interpret that as logout.
      controller
        ..session = loggedIn
        ..stage = ClientStage.workspace;

      notifier.signal(
        const SessionUpdateEvent(
          scope: SessionScope(
            serverNamespace: 'https://sync.example.test',
            accountId: 'account-1',
            deviceId: 'device-1',
          ),
          kind: SessionUpdateKind.updated,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.session, same(loggedIn));
      expect(controller.stage, ClientStage.workspace);

      controller.dispose();
      api.close();
      await database.close();
    },
  );

  test(
    'old logout cannot broadcast removal after a newer snapshot wins',
    () async {
      final sodium = await SodiumSumoInit.init();
      final database = ClientDatabase.forTesting(NativeDatabase.memory());
      final notifier = _RecordingSessionNotifier();
      final api = _NoopLogoutApi();
      final controller =
          AppController(
              sodium: sodium,
              database: database,
              secureStore: _LogoutSnapshotStore(result: false),
              sessionUpdateNotifierForTesting: notifier,
            )
            ..api = api
            ..session = const AuthSession(
              accountId: 'account-1',
              accessToken: 'old-access',
              expiresIn: 900,
              refreshToken: 'old-refresh',
              deviceId: 'device-1',
              vaults: [],
            )
            ..authenticatedUsernameForTesting = 'alice'
            ..stage = ClientStage.workspace;

      await controller.logout();

      expect(controller.session, isNull);
      expect(notifier.sent.map((event) => event.kind), isEmpty);
      controller.dispose();
      notifier.dispose();
      api.close();
      await database.close();
    },
  );

  test(
    'confirmed logout still broadcasts when local deletion throws',
    () async {
      final sodium = await SodiumSumoInit.init();
      final database = ClientDatabase.forTesting(NativeDatabase.memory());
      final notifier = _RecordingSessionNotifier();
      final api = _NoopLogoutApi();
      final controller =
          AppController(
              sodium: sodium,
              database: database,
              secureStore: _LogoutSnapshotStore(throwOnDelete: true),
              sessionUpdateNotifierForTesting: notifier,
            )
            ..api = api
            ..session = const AuthSession(
              accountId: 'account-1',
              accessToken: 'access-1',
              expiresIn: 900,
              refreshToken: 'refresh-1',
              deviceId: 'device-1',
              vaults: [],
            )
            ..authenticatedUsernameForTesting = 'alice'
            ..stage = ClientStage.workspace;

      await controller.logout();

      expect(notifier.sent.map((event) => event.kind), [
        SessionUpdateKind.removed,
      ]);
      controller.dispose();
      notifier.dispose();
      api.close();
      await database.close();
    },
  );
}

class _RecordingSessionNotifier implements SessionUpdateNotifier {
  final StreamController<SessionUpdateEvent> _events =
      StreamController<SessionUpdateEvent>.broadcast();
  final List<SessionUpdateEvent> sent = [];

  @override
  Stream<SessionUpdateEvent> get updates => _events.stream;

  @override
  void signal(SessionUpdateEvent event) {
    sent.add(event);
    _events.add(event);
  }

  @override
  void dispose() => _events.close();
}

class _LogoutSnapshotStore extends ClientSecureStore {
  _LogoutSnapshotStore({this.result = true, this.throwOnDelete = false});

  final bool result;
  final bool throwOnDelete;

  @override
  Future<bool> deleteSessionCredentialsIfCurrent(
    String baseUrl,
    String username, {
    required String deviceId,
    required String expectedRefreshToken,
  }) async {
    if (throwOnDelete) throw StateError('secure storage unavailable');
    return result;
  }
}

class _NoopLogoutApi extends ApiClient {
  _NoopLogoutApi() : super(baseUrl: 'https://sync.example.test');

  @override
  Future<void> logout() async {}
}
