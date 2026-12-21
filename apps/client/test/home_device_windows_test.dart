import 'dart:async';

// Hosts open in a tab on another device of this account (Session Sync) are
// listed first on Home and tinted like running Server Sync windows; opening
// one shows a chooser with live thumbnails and "New session" first.
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/terminal/session_preview.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/device_host_windows.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:xterm/xterm.dart';

const _vault = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _self = '11111111-1111-4111-8111-111111111111';
const _office = '22222222-2222-4222-8222-222222222222';
const _laptop = '33333333-3333-4333-8333-333333333333';
const _alpha = HostRecord(id: 'alpha', name: 'Alpha', address: 'a.test');
const _zulu = HostRecord(id: 'zulu', name: 'Zulu', address: 'z.test');

RemoteSessionInfo _session(
  String id, {
  String hostId = 'zulu',
  String? vaultId = _vault,
  RemoteSessionProtocol protocol = RemoteSessionProtocol.ssh,
  RemoteSessionKind kind = RemoteSessionKind.host,
  RemoteSessionState state = RemoteSessionState.connected,
  bool attachable = true,
  RemoteSessionVia via = RemoteSessionVia.local,
  int minute = 0,
  String? label,
  bool controlled = false,
}) => RemoteSessionInfo(
  sessionId: id,
  protocol: protocol,
  kind: kind,
  state: state,
  attachable: attachable,
  via: via,
  startedAt: DateTime.utc(2026, 12, 5, 10, minute),
  hostId: hostId,
  vaultId: vaultId,
  label: label,
  remoteController: controlled,
);

RemoteDeviceView _device(
  String id,
  String name,
  List<RemoteSessionInfo> sessions, {
  bool online = true,
  bool sessionSync = true,
  bool locked = false,
  bool pinLocked = false,
  bool remoteAccess = true,
  bool isSelf = false,
  Set<String> features = const {
    RemoteFeature.egress,
    RemoteFeature.attachTerminal,
    RemoteFeature.attachDesktop,
  },
}) => RemoteDeviceView(
  deviceId: id,
  name: name,
  platform: 'windows',
  online: online,
  remoteAccessEnabled: remoteAccess,
  locked: locked,
  sessionSync: sessionSync,
  pinRequired: false,
  pinLocked: pinLocked,
  features: features,
  sessions: sessions,
  isSelf: isSelf,
  keyFingerprint: 'SHA256:$name',
);

class _Directory extends ChangeNotifier implements RemoteDirectory {
  _Directory(this.views);
  List<RemoteDeviceView> views;
  int subscriptions = 0;

  void update(List<RemoteDeviceView> next) {
    views = next;
    notifyListeners();
  }

  @override
  bool get serverSupported => true;
  @override
  List<RemoteDeviceView> get devices => views;
  @override
  RemoteDeviceView? device(String deviceId) =>
      views.where((view) => view.deviceId == deviceId).firstOrNull;
  @override
  DateTime? get fetchedAt => DateTime.now();
  @override
  Future<void> refresh() async {}
  @override
  RemoteDirectorySubscription subscribe() {
    subscriptions++;
    return _Subscription(this);
  }
}

class _Subscription implements RemoteDirectorySubscription {
  _Subscription(this.directory);
  final _Directory directory;
  bool _cancelled = false;
  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    directory.subscriptions--;
  }
}

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
    required this.directory,
  });
  final _Directory directory;
  final attached = <(String, String, bool)>[];
  final connected = <String>[];
  final previewed = <String>[];
  final closedPreviews = <String>[];
  final previews = <String, SessionPreview>{};

  /// A thumbnail that shows one line at the session's 40×10 grid.
  @override
  SessionPreview previewDeviceSession(
    String deviceId,
    RemoteSessionInfo session,
  ) {
    previewed.add(session.sessionId);
    return previews[session.sessionId] = SessionPreview.terminal((resize) async {
      resize(40, 10);
      return TerminalPreviewSource(
        output: Stream.value('hello from ${session.sessionId}'),
        done: Completer<void>().future,
        close: () async => closedPreviews.add(session.sessionId),
      );
    });
  }

  @override
  RemoteDirectory get remoteDirectory => directory;

  @override
  Future<String?> openDeviceHostWindow(
    String deviceId,
    RemoteSessionInfo session, {
    required HostRecord host,
    required bool control,
  }) async {
    attached.add((deviceId, session.sessionId, control));
    return null;
  }

  @override
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async {
    connected.add(host.id);
  }
}

void main() {
  group('deviceHostWindows', () {
    Map<String, List<DeviceHostWindow>> windows(
      List<RemoteDeviceView> devices, {
      bool desktopAttach = true,
    }) => deviceHostWindows(
      devices,
      vaultId: _vault,
      selfDeviceId: _self,
      desktopAttach: desktopAttach,
    );

    test('lists attachable Host tabs of reachable devices, oldest first', () {
      final found = windows([
        _device(_office, 'Office PC', [
          _session('late', minute: 9),
          _session('early', minute: 1),
          _session('a1', hostId: 'alpha'),
        ]),
      ]);
      expect(found.keys, unorderedEquals(['zulu', 'alpha']));
      expect(
        [for (final w in found['zulu']!) w.session.sessionId],
        ['early', 'late'],
      );
      expect(found['zulu']!.first.device.name, 'Office PC');
    });

    test('ignores this device, unreachable devices and Session Sync off', () {
      final one = [_session('s')];
      expect(
        windows([
          _device(_self, 'Desk', one, isSelf: true),
          // The same device under its id, without the self flag.
          _device(_self, 'Desk', one),
          _device(_office, 'Office PC', one, online: false),
          _device(_office, 'Office PC', one, locked: true),
          _device(_office, 'Office PC', one, remoteAccess: false),
          _device(_office, 'Office PC', one, sessionSync: false),
        ]),
        isEmpty,
      );
    });

    test('ignores tabs that cannot be attached here', () {
      expect(
        windows([
          _device(_office, 'Office PC', [
            _session('other-vault', vaultId: 'another-vault'),
            _session('busy', attachable: false),
            _session('cloud', via: RemoteSessionVia.server),
            _session('retrying', state: RemoteSessionState.reconnecting),
            _session('quick', kind: RemoteSessionKind.quick),
            _session('console', protocol: RemoteSessionProtocol.console),
          ]),
          _device(
            _laptop,
            'Laptop',
            [_session('old-version')],
            features: const {RemoteFeature.egress},
          ),
        ]),
        isEmpty,
      );
      final desktop = [
        _device(_office, 'Office PC', [
          _session('rdp', protocol: RemoteSessionProtocol.rdp),
        ]),
      ];
      expect(windows(desktop, desktopAttach: false), isEmpty);
      expect(windows(desktop).keys, ['zulu']);
      // A PIN lockout is the target's to enforce: its tabs stay listed.
      expect(
        windows([
          _device(_office, 'Office PC', [_session('s')], pinLocked: true),
        ]).keys,
        ['zulu'],
      );
      // A Host tab without a Vault of its own still names a saved Host.
      expect(
        windows([
          _device(_office, 'Office PC', [_session('s', vaultId: null)]),
        ]).keys,
        ['zulu'],
      );
    });
  });

  group('Home', () {
    Future<_Controller> mount(
      WidgetTester tester,
      List<RemoteDeviceView> devices,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = ClientDatabase.forTesting(NativeDatabase.memory());
      final app =
          _Controller(
              sodium: await SodiumSumoInit.init(),
              database: db,
              secureStore: ClientSecureStore(),
              directory: _Directory(devices),
            )
            ..stage = ClientStage.workspace
            ..page = WorkspacePage.hosts
            ..activeVault = const VaultDescriptor(
              id: _vault,
              role: 'owner',
              activeKeyEpoch: '1',
              membershipVersion: '1',
            );
      app.hosts.addAll([_alpha, _zulu]);
      addTearDown(() async {
        app.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: buildAppTheme(),
          home: AppShell(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      return app;
    }

    Finder card(String id) => find.byKey(ValueKey('host_connect_$id'));
    Color? tint(WidgetTester tester, String id) => tester
        .widget<Card>(
          find.ancestor(of: card(id), matching: find.byType(Card)).first,
        )
        .color;
    bool before(WidgetTester tester, String first, String second) {
      final a = tester.getTopLeft(card(first));
      final b = tester.getTopLeft(card(second));
      return a.dy < b.dy || (a.dy == b.dy && a.dx < b.dx);
    }

    testWidgets('a Host open on another device comes first, tinted, and '
        'opening it attaches to that tab', (tester) async {
      final app = await mount(tester, [
        _device(_office, 'Office PC', [_session('s1')]),
      ]);
      expect(app.directory.subscriptions, greaterThan(0));
      expect(before(tester, 'zulu', 'alpha'), isTrue);
      expect(tint(tester, 'zulu'), isNotNull);
      expect(tint(tester, 'alpha'), isNull);
      expect(
        find.byKey(const ValueKey('host-device-badge-zulu')),
        findsOneWidget,
      );

      // Nothing opens at once: the chooser shows the tab with a live
      // thumbnail at its own grid, and "New session" above it.
      await tester.tap(card('zulu'));
      await tester.pumpAndSettle();
      expect(app.attached, isEmpty);
      expect(find.text('Choose a session'), findsOneWidget);
      final sessionCard = find.byKey(
        const ValueKey('device-host-window-$_office-s1'),
      );
      expect(app.previewed, ['s1']);
      final thumbnail = find.descendant(
        of: sessionCard,
        matching: find.byType(TerminalView),
      );
      expect(thumbnail, findsOneWidget);
      final terminal = tester.widget<TerminalView>(thumbnail).terminal;
      expect((terminal.viewWidth, terminal.viewHeight), (40, 10));
      expect(terminal.buffer.lines[0].toString(), startsWith('hello from s1'));
      final newSession = find.byKey(const ValueKey('host-window-new'));
      expect(
        tester.getTopLeft(newSession).dy,
        lessThan(tester.getTopLeft(sessionCard).dy),
      );
      await tester.tap(sessionCard);
      await tester.pumpAndSettle();
      expect(app.attached, [(_office, 's1', true)]);
      expect(app.connected, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(app.previews['s1']!.isClosed, isTrue);
      expect(app.closedPreviews, ['s1']);

      // The tab closes there: the Host goes back to its sorted place.
      app.directory.update([_device(_office, 'Office PC', const [])]);
      await tester.pumpAndSettle();
      expect(before(tester, 'alpha', 'zulu'), isTrue);
      expect(tint(tester, 'zulu'), isNull);
      await tester.tap(card('zulu'));
      await tester.pumpAndSettle();
      expect(app.connected, ['zulu']);
      expect(app.attached, hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(app.directory.subscriptions, 0);
    });

    testWidgets('several windows of one Host offer a chooser with a new '
        'connection', (tester) async {
      final app = await mount(tester, [
        _device(_office, 'Office PC', [
          _session('s1', label: 'root@zulu', controlled: true),
        ]),
        _device(_laptop, 'Laptop', [_session('s2', minute: 5)]),
      ]);
      await tester.tap(card('zulu'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a session'), findsOneWidget);
      expect(app.previewed, ['s1', 's2']);
      expect(find.text('root@zulu'), findsOneWidget);
      expect(
        find.text('On Office PC · Controlled from another device'),
        findsOneWidget,
      );
      expect(find.text('On Laptop'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('device-host-window-$_laptop-s2')),
      );
      await tester.pumpAndSettle();
      expect(app.attached, [(_laptop, 's2', true)]);

      await tester.tap(card('zulu'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('host-window-new')));
      await tester.pumpAndSettle();
      expect(find.text('Choose a session'), findsNothing);
      expect(app.connected, ['zulu']);
      expect(app.attached, hasLength(1));
    });

    testWidgets('the menu of a running Host offers a new connection', (
      tester,
    ) async {
      final app = await mount(tester, [
        _device(_office, 'Office PC', [_session('s1')]),
      ]);
      await tester.tap(card('alpha'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.text('New connection'), findsNothing);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      await tester.tap(card('zulu'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('New connection'));
      await tester.pumpAndSettle();
      expect(app.connected, ['zulu']);
      expect(app.attached, isEmpty);
    });
  });
}
