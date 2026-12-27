// Native iOS follows the Android reference for the wallpaper, the terminal's
// overlay and the bars. Nothing here runs on a device: the real
// LocalProfileFlow is driven with a fake SSH session on an iPhone, an iPad
// and an Android phone, and what is painted is sampled from the raster.
//
// The wallpaper is a solid #3366CC image without blur, so every surface has
// one color: the terminal's overlay over it is #141C33 in both themes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/platform/native_coordination.dart';
import 'package:aterm_client/platform/window_chrome.dart';
import 'package:aterm_client/ssh/local_profile_ssh_controller.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/sync/known_host_decision_lock.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/ios_native/ios_native.dart';
import 'package:aterm_client/ui/ios_native/ios_unlock_view.dart';
import 'package:aterm_client/ui/local_profile_flow.dart';
import 'package:aterm_client/ui/terminal_keybar.dart';
import 'package:aterm_client/ui/terminal_palette.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:aterm_client/ui/window_caption.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:uuid/uuid.dart';

import '../support/l10n_fixture.dart';
import '../support/settings_navigation.dart';

const _password = 'correct horse battery staple';
const _fingerprint = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

const _imageColor = Color(0xFF3366CC);

/// The terminal's overlay over [_imageColor] at the automatic opacity: what
/// the Android reference shows behind its status bar, its tab bar, its
/// terminal and its keybar (asserted on Android below).
const _terminalOverlay = Color(0xFF141C33);

/// The window's overlay over [_imageColor] at the automatic opacity: what the
/// Android reference shows behind every other page (asserted below too).
Color _windowOverlay(Brightness brightness) => brightness == Brightness.dark
    ? const Color(0xFF263D6C)
    : const Color(0xFFC3CFE4);

typedef _Device = ({
  String name,
  TargetPlatform platform,
  Size size,
  double top,
  double bottom,
});

const _iPhone = (
  name: 'iPhone',
  platform: TargetPlatform.iOS,
  size: Size(420, 912),
  top: 59.0,
  bottom: 34.0,
);
const _iPad = (
  name: 'iPad',
  platform: TargetPlatform.iOS,
  size: Size(1024, 768),
  top: 24.0,
  bottom: 20.0,
);
const _androidPhone = (
  name: 'Android phone',
  platform: TargetPlatform.android,
  size: Size(420, 912),
  top: 24.0,
  bottom: 16.0,
);

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return ((la > lb ? la : lb) + .05) / ((la > lb ? lb : la) + .05);
}

/// Within one 8-bit level per channel. A bar blends the terminal background
/// as a color with a fractional alpha, the terminal view as an 8-bit one, so
/// at some opacities the two round differently, on every platform.
Matcher _sameSurfaceAs(Color expected) => predicate<Color>(
  (color) =>
      (color.r - expected.r).abs() <= 1.01 / 255 &&
      (color.g - expected.g).abs() <= 1.01 / 255 &&
      (color.b - expected.b).abs() <= 1.01 / 255,
  'the surface $expected',
);

void main() {
  useAppLocaleFixture('zh');
  TestWidgetsFlutterBinding.ensureInitialized();

  late VaultCrypto crypto;
  late Directory directory;
  late LocalProfileCatalog catalog;
  late LocalProfileRecord profileRecord;
  late UnlockedLocalProfile unlockedFixture;
  late List<LocalVaultDatabase> openedDatabases;
  late _FakeSshHarness sshHarness;
  late String hostId;

  setUpAll(() async {
    crypto = VaultCrypto(await SodiumSumoInit.init());
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('aterm-ios-wallpaper-');
    coordinationDirectory = () async =>
        Directory('${directory.path}/coordination');
    catalog = LocalProfileCatalog.forTesting(
      NativeDatabase(File('${directory.path}/catalog.sqlite')),
    );
    final realService = LocalProfileService(catalog: catalog, crypto: crypto);
    final seeded = await realService.create(password: _password);
    profileRecord = seeded.record;

    final seedDb = await LocalVaultDatabase.openForTesting(
      executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
      profileId: profileRecord.profileId,
      localDataDomainId: profileRecord.localDataDomainId,
      localVaultId: profileRecord.localVaultId,
    );
    final seedRepo = LocalHostRepository(
      database: seedDb,
      profile: seeded,
      crypto: crypto,
    );
    final credId = const Uuid().v4();
    await seedRepo.createCredential(
      CredentialRecord(
        id: credId,
        name: 'root key',
        username: 'root',
        kind: AuthKind.password,
        secret: 's3cr3t-password',
      ),
    );
    final saved = await seedRepo.createHost(
      HostRecord(
        id: const Uuid().v4(),
        name: 'node-01',
        address: '10.0.1.10',
        port: 22,
        username: 'root',
        credentialId: credId,
      ),
    );
    hostId = saved.id;
    await seedDb.close();
    unlockedFixture = seeded;
    openedDatabases = [];
    sshHarness = _FakeSshHarness();
  });

  tearDown(() async {
    for (final db in openedDatabases.reversed) {
      try {
        await db.close();
      } on Object {
        // Flow may already have closed the database.
      }
    }
    await unlockedFixture.lock();
    await catalog.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Future<void> pumpUntilIdle(WidgetTester tester) async {
    var idleFrames = 0;
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      final busy =
          find.byType(CupertinoActivityIndicator).evaluate().isNotEmpty ||
          find.byType(CircularProgressIndicator).evaluate().isNotEmpty ||
          find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
      idleFrames = busy ? 0 : idleFrames + 1;
      if (idleFrames >= 4) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
    }
  }

  Future<void> pumpUntilVisible(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (finder.evaluate().isNotEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
    }
    fail('Expected $finder to become visible.');
  }

  /// A few frames for an animated surface (push, overlay change) to settle.
  /// Not pumpAndSettle: the session bar and the terminal keep tickers.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> drainClose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(seconds: 6));
  }

  final boundary = GlobalKey();

  Future<Uint8List> solidPng(Color color) async {
    final recorder = ui.PictureRecorder();
    Canvas(
      recorder,
    ).drawRect(const Rect.fromLTWH(0, 0, 64, 64), Paint()..color = color);
    final picture = recorder.endRecording();
    final image = await picture.toImage(64, 64);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  Future<WallpaperController> wallpaperOf(
    WidgetTester tester,
    WallpaperLayoutMode? mode,
  ) async {
    final controller = (await tester.runAsync(() async {
      final created = WallpaperController();
      await created.load(MemoryWallpaperStore());
      created.setBlur(0);
      if (mode != null) {
        created.setMode(mode);
        expect(await created.setImageBytes(await solidPng(_imageColor)), isNull);
      }
      return created;
    }))!;
    addTearDown(controller.dispose);
    return controller;
  }

  Future<Color Function(Offset)> raster(WidgetTester tester) async {
    final (data, width) = (await tester.runAsync(() async {
      final shot =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = await shot.toByteData(format: ui.ImageByteFormat.rawRgba);
      final width = shot.width;
      shot.dispose();
      return (bytes!, width);
    }))!;
    return (p) {
      final i = (p.dy.round() * width + p.dx.round()) * 4;
      return Color.fromARGB(
        255,
        data.getUint8(i),
        data.getUint8(i + 1),
        data.getUint8(i + 2),
      );
    };
  }

  /// The app root as main.dart builds it: wallpaper host outermost, then the
  /// window chrome, then the flow.
  Widget buildFlowApp({
    required TargetPlatform platform,
    required Brightness brightness,
    required WallpaperController wallpaper,
    required WindowChromeController chrome,
  }) => RepaintBoundary(
    key: boundary,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizationSetup.delegates,
      supportedLocales: AppLocalizationSetup.locales,
      theme: buildAppTheme(platform: platform, brightness: Brightness.light),
      darkTheme: buildAppTheme(platform: platform, brightness: Brightness.dark),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      builder: (context, child) => WallpaperWindowHost(
        controller: wallpaper,
        child: WindowsWindowChrome(
          controller: chrome,
          navigationEmbedded: () => true,
          child: child!,
        ),
      ),
      home: LocalProfileFlow(
        catalog: catalog,
        service: _SinglePreUnlockedService(
          record: profileRecord,
          unlocked: unlockedFixture,
        ),
        crypto: crypto,
        persistentMode: true,
        onExit: () {},
        quarantineRegistry: DatabaseQuarantineRegistry(),
        databaseFactory: (profile, {required mode}) async {
          final r = profile.record;
          final db = await LocalVaultDatabase.openForTesting(
            executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
            profileId: r.profileId,
            localDataDomainId: r.localDataDomainId,
            localVaultId: r.localVaultId,
            mode: mode,
          );
          openedDatabases.add(db);
          return db;
        },
        sshControllerFactory: (repository) => LocalProfileSshController(
          repository: repository,
          serviceForTesting: sshHarness.createService(
            knownHostDecisionLock: repository.knownHostDecisionLock,
          ),
        ),
      ),
    ),
  );

  final sessionBar = find.byKey(const ValueKey('ios_session_bar'));
  final sessionTitle = find.byKey(const ValueKey('ios_session_bar_title'));
  final sessionBack = find.byKey(const ValueKey('ios_session_bar_back'));
  final terminalView = find.byKey(const ValueKey('local_ssh_terminal_view'));
  final hostKeyApprove = find.byKey(
    const ValueKey('local_ssh_host_key_approve'),
  );
  final navBar = find.byKey(const ValueKey('workspace_navigation_bar'));

  /// Runs [body] as native [device]: its platform, its screen and its insets.
  Future<void> onDevice(
    WidgetTester tester,
    _Device device,
    Future<void> Function() body, {
    String? terminalPalette,
  }) async {
    debugDefaultTargetPlatformOverride = device.platform;
    try {
      if (terminalPalette != null) {
        unawaited(TerminalPaletteController.instance.select(terminalPalette));
        addTearDown(() => TerminalPaletteController.instance.select(null));
      }
      tester.view.physicalSize = device.size;
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = FakeViewPadding(
        top: device.top,
        bottom: device.bottom,
      );
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetPadding();
      });
      await body();
      await drainClose(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<WallpaperController> pumpFlow(
    WidgetTester tester,
    _Device device,
    Brightness brightness,
    WallpaperLayoutMode? mode,
  ) async {
    final wallpaper = await wallpaperOf(tester, mode);
    final chrome = WindowChromeController(supported: false);
    addTearDown(chrome.dispose);
    await tester.pumpWidget(
      buildFlowApp(
        platform: device.platform,
        brightness: brightness,
        wallpaper: wallpaper,
        chrome: chrome,
      ),
    );
    await pumpUntilIdle(tester);
    return wallpaper;
  }

  Future<void> unlock(WidgetTester tester) async {
    if (find.byType(IosUnlockView).evaluate().isEmpty) {
      final pick = find.byKey(
        ValueKey('local_profile_${profileRecord.profileId}'),
      );
      if (pick.evaluate().isNotEmpty) {
        await tester.tap(pick.first);
        await tester.pump();
      }
    }
    await tester.enterText(
      find.byKey(const ValueKey('local_profile_unlock_password')),
      _password,
    );
    await tester.tap(find.byKey(const ValueKey('local_profile_unlock_button')));
    await pumpUntilIdle(tester);
    await tester.pump(const Duration(milliseconds: 600));
  }

  /// Taps the host and stops at the host key question: the connection panel
  /// covers the session.
  Future<void> startConnecting(WidgetTester tester) async {
    final hostRow = find.byKey(ValueKey('local_host_$hostId'));
    if (hostRow.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        hostRow,
        240,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tester.pumpAndSettle();
    await tester.tap(hostRow.first);
    await pumpUntilVisible(tester, hostKeyApprove);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> finishConnecting(WidgetTester tester) async {
    await tester.tap(hostKeyApprove);
    await pumpUntilVisible(tester, terminalView);
    await settle(tester);
  }

  Future<void> openTerminal(WidgetTester tester) async {
    await unlock(tester);
    await startConnecting(tester);
    await finishConnecting(tester);
  }

  /// A point of the terminal body away from the prompt.
  Offset terminalPoint(WidgetTester tester) {
    final rect = tester.getRect(terminalView);
    return Offset(rect.right - 8, rect.bottom - 8);
  }

  /// A point of the session bar between the back button and the title.
  Offset sessionBarGap(WidgetTester tester) => Offset(
    (tester.getRect(sessionBack).right + tester.getRect(sessionTitle).left) / 2,
    tester.getRect(sessionBar).bottom - 22,
  );

  Color inkOf(WidgetTester tester, Finder within) => tester
      .widget<Text>(
        find.descendant(of: within, matching: find.byType(Text)).first,
      )
      .style!
      .color!;

  /// The backdrop filter of the session bar itself (its glass buttons have
  /// their own, further down).
  BackdropFilter sessionBarFilter(WidgetTester tester) =>
      tester.widget<BackdropFilter>(
        find
            .descendant(of: sessionBar, matching: find.byType(BackdropFilter))
            .first,
      );

  IosPushStack pushStack(WidgetTester tester) =>
      tester.widget<IosPushStack>(find.byType(IosPushStack));

  for (final brightness in Brightness.values) {
    testWidgets('iPhone session bar and status-bar inset take the terminal\'s '
        'wallpaper overlay (${brightness.name})', (tester) async {
      await onDevice(tester, _iPhone, () async {
        const device = _iPhone;
        final wallpaper = await pumpFlow(
          tester,
          device,
          brightness,
          WallpaperLayoutMode.window,
        );
        final status = Offset(device.size.width * .75, device.top / 2);
        await unlock(tester);

        // While it connects the bar is the connection panel's surface.
        await startConnecting(tester);
        final panel = tester
            .widget<Material>(
              find.byKey(const ValueKey('connect_progress_pane')),
            )
            .color!;
        expect(
          tester.widget<IosSessionBar>(find.byType(IosSessionBar)),
          isA<IosSessionBar>()
              .having((bar) => bar.backgroundColor, 'backgroundColor', panel)
              .having((bar) => bar.onTerminalOverlay, 'onTerminalOverlay', false),
        );
        expect(
          find.descendant(
            of: find.byType(IosPushStack),
            matching: find.byKey(const ValueKey('wallpaper_terminal_bar')),
          ),
          findsNothing,
        );

        await finishConnecting(tester);
        final terminalElement = tester.element(terminalView);
        final titleState = tester.state(
          find.ancestor(
            of: sessionTitle,
            matching: find.byWidgetPredicate(
              (widget) => '${widget.runtimeType}' == '_SessionTitleSwitcher',
            ),
          ),
        );
        final bar = tester.getRect(sessionBar);
        expect(bar.top, 0);
        expect(bar.bottom, device.top + 44);

        for (final overlay in [null, .3, 0.0, 1.0]) {
          wallpaper.setOverlay(overlay, persist: false);
          await settle(tester);
          final at = await raster(tester);
          final surface = at(status);
          // One surface from the top edge of the screen into the terminal.
          for (final point in [
            Offset(status.dx, 1),
            Offset(status.dx, device.top - 1),
            sessionBarGap(tester),
            Offset(sessionBarGap(tester).dx, bar.bottom - 1),
          ]) {
            expect(at(point), surface, reason: 'overlay $overlay at $point');
          }
          for (final point in [
            Offset(status.dx, bar.bottom + 1),
            terminalPoint(tester),
          ]) {
            expect(
              at(point),
              _sameSurfaceAs(surface),
              reason: 'overlay $overlay at $point',
            );
          }
          expect(tester.element(terminalView), same(terminalElement));
        }
        wallpaper.setOverlay(0, persist: false);
        await settle(tester);
        expect((await raster(tester))(status), _imageColor);
        wallpaper.setOverlay(null, persist: false);
        await settle(tester);
        final at = await raster(tester);
        expect(at(status), _terminalOverlay);
        expect(at(sessionBarGap(tester)), _terminalOverlay);
        expect(at(terminalPoint(tester)), _terminalOverlay);

        // Neither blur nor the glass saturation filter on that surface.
        expect(sessionBarFilter(tester).enabled, isFalse);
        expect(
          tester.widget<IosSessionBar>(find.byType(IosSessionBar)).onTerminalOverlay,
          isTrue,
        );
        // The surface is dark in both themes: dark palette on it.
        expect(Theme.of(tester.element(sessionTitle)).brightness, Brightness.dark);
        for (final ink in [
          inkOf(tester, sessionTitle),
          inkOf(tester, sessionBack),
        ]) {
          expect(_contrast(ink, _terminalOverlay), greaterThanOrEqualTo(4.5));
        }
        // Light status text, from the shell's own region: the strip of the
        // shared shell paints nothing here.
        final style = pushStack(tester).detailStatusBarStyle!;
        expect(style.statusBarBrightness, Brightness.dark);
        expect(SystemChrome.latestStyle!.statusBarBrightness, Brightness.dark);
        final strip = tester.widget<WallpaperStatusBar>(
          find.byType(WallpaperStatusBar),
        );
        expect(strip.terminalBackground, isNull);
        expect(strip.backgroundColor, isNull);

        // Leaving the whole-window wallpaper gives the bar its own fill back
        // without rebuilding the bar or the session.
        await tester.runAsync(() async {
          wallpaper.setMode(WallpaperLayoutMode.panes);
          await wallpaper.debugIdle.timeout(const Duration(seconds: 10));
        });
        await settle(tester);
        expect(sessionBarFilter(tester).enabled, isTrue);
        expect(
          find.descendant(
            of: find.byType(IosPushStack),
            matching: find.byKey(const ValueKey('wallpaper_terminal_bar')),
          ),
          findsNothing,
        );
        expect(tester.element(terminalView), same(terminalElement));
        expect(
          tester.state(
            find.ancestor(
              of: sessionTitle,
              matching: find.byWidgetPredicate(
                (widget) => '${widget.runtimeType}' == '_SessionTitleSwitcher',
              ),
            ),
          ),
          same(titleState),
        );
        await tester.runAsync(() => wallpaper.debugIdle);
      });
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('iPhone keybar and home-indicator strip continue the '
        'terminal\'s wallpaper overlay (${brightness.name})', (tester) async {
      await onDevice(tester, _iPhone, () async {
        const device = _iPhone;
        final wallpaper = await pumpFlow(
          tester,
          device,
          brightness,
          WallpaperLayoutMode.window,
        );
        await openTerminal(tester);
        final keybar = find.byType(TerminalKeybar);
        final escape = find.descendant(of: keybar, matching: find.text('Esc'));
        final keys = tester.getRect(keybar);
        // The bar reaches the bottom edge: it pads itself by the inset.
        expect(keys.bottom, device.size.height);
        expect(keys.top, tester.getRect(terminalView).bottom);
        final strip = Offset(
          device.size.width * .75,
          device.size.height - device.bottom / 2,
        );
        final at = await raster(tester);
        expect(at(terminalPoint(tester)), _terminalOverlay);
        for (final point in [
          Offset(keys.right - 1, keys.top + 1),
          Offset(keys.left + 1, keys.top + 1),
          strip,
          Offset(4, device.size.height - 3),
        ]) {
          expect(at(point), _terminalOverlay, reason: '$point');
        }
        expect(Theme.of(tester.element(escape)).brightness, Brightness.dark);
        expect(
          _contrast(
            DefaultTextStyle.of(tester.element(escape)).style.color!,
            _terminalOverlay,
          ),
          greaterThanOrEqualTo(4.5),
        );

        // With a wallpaper per pane it is the keyboard-accessory glass of
        // the app theme again.
        await tester.runAsync(() async {
          wallpaper.setMode(WallpaperLayoutMode.panes);
          await wallpaper.debugIdle.timeout(const Duration(seconds: 10));
        });
        await settle(tester);
        expect(Theme.of(tester.element(escape)).brightness, brightness);
        expect((await raster(tester))(strip), isNot(_terminalOverlay));
        await tester.runAsync(() => wallpaper.debugIdle);
      });
    });
  }

  // The bar is filled with the terminal's color, so its title and buttons
  // follow that color, not the app theme (1.15:1 and 1.04:1 before).
  for (final (brightness, palette) in [
    (Brightness.light, null),
    (Brightness.dark, null),
    (Brightness.light, 'ayu-light'),
    (Brightness.dark, 'ayu-light'),
  ]) {
    testWidgets('iPhone session bar inks read on the terminal color '
        '(${brightness.name} app, ${palette ?? 'default'} terminal)', (
      tester,
    ) async {
      await onDevice(tester, _iPhone, terminalPalette: palette, () async {
        await pumpFlow(tester, _iPhone, brightness, null);
        await openTerminal(tester);
        final at = await raster(tester);
        final bar = at(sessionBarGap(tester));
        expect(
          ThemeData.estimateBrightnessForColor(bar),
          palette == null ? Brightness.dark : Brightness.light,
        );
        expect(
          Theme.of(tester.element(sessionTitle)).brightness,
          ThemeData.estimateBrightnessForColor(bar),
        );
        expect(
          _contrast(inkOf(tester, sessionTitle), bar),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrast(inkOf(tester, sessionBack), bar),
          greaterThanOrEqualTo(4.5),
        );
        expect(sessionBarFilter(tester).enabled, isTrue);
        expect(
          pushStack(tester).detailStatusBarStyle!.statusBarBrightness,
          ThemeData.estimateBrightnessForColor(bar),
        );
      });
    });
  }

  // Under a wallpaper the terminal draws a light palette in its dark variant;
  // the bar, the fill around the terminal and the status text follow it.
  for (final mode in WallpaperLayoutMode.values) {
    testWidgets('iPhone session bar follows the terminal\'s dark wallpaper '
        'palette (light terminal palette, ${mode.name} wallpaper)', (
      tester,
    ) async {
      await onDevice(tester, _iPhone, terminalPalette: 'ayu-light', () async {
        final wallpaper = await pumpFlow(tester, _iPhone, Brightness.dark, mode);
        await openTerminal(tester);
        final at = await raster(tester);
        final bar = at(sessionBarGap(tester));
        expect(bar.computeLuminance(), lessThan(.05));
        expect(
          at(Offset(_iPhone.size.width * .75, _iPhone.top / 2)),
          bar,
        );
        expect(at(terminalPoint(tester)).computeLuminance(), lessThan(.05));
        expect(Theme.of(tester.element(sessionTitle)).brightness, Brightness.dark);
        expect(
          _contrast(inkOf(tester, sessionTitle), bar),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          pushStack(tester).detailStatusBarStyle!.statusBarBrightness,
          Brightness.dark,
        );
        await tester.runAsync(() => wallpaper.debugIdle);
      });
    });
  }

  // On Android the scaffold is the translucent window overlay, so a
  // whole-window wallpaper shows on every page. The iPhone shell's pages are
  // opaque (they slide over each other): each continues the wallpaper under
  // the same overlay, and its grouped blocks keep their own fill.
  for (final brightness in Brightness.values) {
    testWidgets('iPhone pages continue the whole-window wallpaper under the '
        'window\'s overlay (${brightness.name})', (tester) async {
      await onDevice(tester, _iPhone, () async {
        const device = _iPhone;
        final wallpaper = await pumpFlow(
          tester,
          device,
          brightness,
          WallpaperLayoutMode.window,
        );
        final overlay = _windowOverlay(brightness);
        final w = device.size.width, h = device.size.height;
        final edges = [
          Offset(w * .75, device.top / 2),
          const Offset(3, 2),
          Offset(w - 3, 100),
          Offset(3, device.top + 44 + 60),
          Offset(w - 3, 300),
          const Offset(3, 600),
          Offset(w - 3, h - 3),
        ];
        Future<void> expectPage(Color color, String page) async {
          final at = await raster(tester);
          for (final point in edges) {
            expect(at(point), color, reason: '$page at $point');
          }
        }

        // The unlock page.
        expect(find.byType(IosUnlockView), findsOneWidget);
        await expectPage(overlay, 'unlock');
        await unlock(tester);

        // Home: a large-title page. Its navigation bar is clear until
        // content scrolls under it, and does not blur the wallpaper.
        expect(find.byKey(const ValueKey('ios_glass_tab_bar')), findsOneWidget);
        await expectPage(overlay, 'hosts');
        final colors = IosColors.of(tester.element(find.byType(IosHomeShell)));
        final hostRow = tester.getRect(find.byKey(ValueKey('local_host_$hostId')));
        expect(
          (await raster(tester))(Offset(hostRow.right - 4, hostRow.center.dy)),
          colors.cell,
        );
        expect(_contrast(colors.label, overlay), greaterThanOrEqualTo(4.5));
        // Status text reads on the page, by the reference's contrast rule.
        expect(SystemChrome.latestStyle!.statusBarBrightness, brightness);
        expect(pushStack(tester).homeStatusBarStyle!.statusBarBrightness, brightness);

        // Settings: scrolled content gets the frosted bar back.
        await tester.tap(find.byKey(const ValueKey('ios_tab_settings')));
        await settle(tester);
        await expectPage(overlay, 'settings');
        BackdropFilter barFilter() => tester.widget<BackdropFilter>(
          find
              .descendant(
                of: find.byType(CupertinoSliverNavigationBar),
                matching: find.byType(BackdropFilter),
              )
              .first,
        );
        expect(barFilter().enabled, isFalse);
        final list = find.byKey(const ValueKey('ios_settings_category_list'));
        final scrollable = tester.state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        );
        final pageElement = tester.element(list);
        // A shorter screen, so that the list scrolls under the bar.
        tester.view.physicalSize = Size(w, 560);
        await settle(tester);
        expect(scrollable.position.maxScrollExtent, greaterThan(200));
        // The large title collapses first: nothing is under the bar yet.
        scrollable.position.jumpTo(30);
        await tester.pump();
        await tester.pump();
        expect(barFilter().enabled, isFalse);
        expect((await raster(tester))(edges.first), overlay);
        scrollable.position.jumpTo(200);
        await settle(tester);
        expect(barFilter().enabled, isTrue);
        expect((await raster(tester))(edges.first), isNot(overlay));
        // The status text reads on what is under it: the frosted fill while
        // content is under the bar, the wallpaper while the bar is clear.
        // With no overlay over the mid-blue image the two differ in the
        // light theme.
        wallpaper.setOverlay(0, persist: false);
        await settle(tester);
        expect(SystemChrome.latestStyle!.statusBarBrightness, brightness);
        scrollable.position.jumpTo(0);
        await settle(tester);
        expect(SystemChrome.latestStyle!.statusBarBrightness, Brightness.dark);
        wallpaper.setOverlay(null, persist: false);
        await settle(tester);
        expect(barFilter().enabled, isFalse);
        tester.view.physicalSize = device.size;
        await settle(tester);
        await expectPage(overlay, 'settings, back at the top');

        // A pushed page slides over the list: both stay opaque.
        await openSettingsCategory(tester, 'terminal');
        await settle(tester);
        expect(
          find.byKey(const ValueKey('local_terminal_font_size_dropdown')),
          findsOneWidget,
        );
        expect((await raster(tester))(const Offset(3, 2)), overlay);
        expect((await raster(tester))(Offset(w - 3, h - 3)), overlay);
        await tester.tap(find.byKey(const ValueKey('ios_settings_back_button')));
        await settle(tester);

        // Without the whole-window wallpaper the pages are the grouped color
        // again, in the same slots.
        await tester.runAsync(() async {
          wallpaper.setMode(WallpaperLayoutMode.panes);
          await wallpaper.debugIdle.timeout(const Duration(seconds: 10));
        });
        await settle(tester);
        expect(tester.element(list), same(pageElement));
        expect(barFilter().enabled, isTrue);
        final at = await raster(tester);
        expect(at(Offset(w - 3, 300)), colors.groupedBackground);
        expect(at(Offset(w - 3, h - 3)), colors.groupedBackground);
        await tester.runAsync(() => wallpaper.debugIdle);
      });
    });

    testWidgets('iPhone pages keep the grouped color and the bar fill without '
        'a wallpaper (${brightness.name})', (tester) async {
      await onDevice(tester, _iPhone, () async {
        const device = _iPhone;
        await pumpFlow(tester, device, brightness, null);
        final grouped = brightness == Brightness.dark
            ? const Color(0xFF000000)
            : const Color(0xFFF2F2F7);
        final status = Offset(device.size.width * .75, device.top / 2);
        final edge = Offset(device.size.width - 3, device.size.height * .5);
        var at = await raster(tester);
        expect(at(status), grouped);
        expect(at(edge), grouped);
        await unlock(tester);
        at = await raster(tester);
        expect(at(edge), grouped);
        // The navigation bar's own fill over the page, as before.
        expect(
          at(status),
          brightness == Brightness.dark
              ? const Color(0xFF000000)
              : const Color(0xFFF7F7F8),
        );
        expect(
          find.byKey(const ValueKey('wallpaper_page_backdrop')),
          findsNothing,
        );
        expect(pushStack(tester).homeStatusBarStyle, isNull);
      });
    });
  }

  // The shared shell in the real flow: an iPad continues the tab bar's
  // surface behind the status bar, as the Android reference does.
  for (final device in [_iPad, _androidPhone]) {
    for (final brightness in Brightness.values) {
      testWidgets('${device.name}: status bar, tab bar and terminal are one '
          'surface over a whole-window wallpaper (${brightness.name})', (
        tester,
      ) async {
        await onDevice(tester, device, () async {
          final wallpaper = await pumpFlow(
            tester,
            device,
            brightness,
            WallpaperLayoutMode.window,
          );
          final status = Offset(device.size.width * .75, device.top / 2);
          // Every page but a terminal is under the window's overlay.
          expect((await raster(tester))(status), _windowOverlay(brightness));
          await unlock(tester);
          expect((await raster(tester))(status), _windowOverlay(brightness));
          expect(find.byType(WorkspaceTabBar), findsOneWidget);
          await startConnecting(tester);
          await finishConnecting(tester);
          final bar = tester.getRect(navBar);
          expect(bar.top, device.top);
          final at = await raster(tester);
          expect(at(status), _terminalOverlay);
          expect(at(Offset(status.dx, device.top - 1)), _terminalOverlay);
          expect(
            at(Offset(device.size.width * .55, bar.top + 1)),
            _terminalOverlay,
          );
          expect(at(terminalPoint(tester)), _terminalOverlay);
          final keys = tester.getRect(find.byType(TerminalKeybar));
          expect(at(Offset(keys.right - 2, keys.top + 1)), _terminalOverlay);
          final style = SystemChrome.latestStyle!;
          if (device.platform == TargetPlatform.iOS) {
            expect(style.statusBarBrightness, Brightness.dark);
          } else {
            expect(style.statusBarIconBrightness, Brightness.light);
          }
          await tester.runAsync(() => wallpaper.debugIdle);
        });
      });
    }
  }
}

class _SinglePreUnlockedService implements LocalProfileService {
  _SinglePreUnlockedService({required this.record, required this.unlocked});

  final LocalProfileRecord record;
  final UnlockedLocalProfile unlocked;

  @override
  Future<bool> isDeviceManaged(String profileId) async => false;

  @override
  Future<UnlockedLocalProfile?> tryResume() async => null;

  @override
  Future<void> remember(UnlockedLocalProfile profile) async {}

  @override
  Future<void> forgetResume() async {}

  @override
  Future<UnlockedLocalProfile> unlock({
    required String profileId,
    required String password,
  }) async {
    if (profileId != record.profileId || password != _password) {
      throw const FormatException('Invalid password');
    }
    return unlocked;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSshHarness {
  final sessions = <_FakeSession>[];

  SshService createService({
    required KnownHostDecisionLock knownHostDecisionLock,
  }) => SshService(
    api: null,
    deviceId: 'ios-wallpaper-test-device',
    useRelay: false,
    knownHostDecisionLock: knownHostDecisionLock,
    directSocketConnector: (_, _) async => _FakeSocket(),
    sshClientFactory:
        ({
          required socket,
          required username,
          required identities,
          required onPasswordRequest,
          required onUserInfoRequest,
          required onVerifyHostKey,
          required handshakeTimeout,
          required authTimeout,
        }) {
          final session = _FakeSession();
          sessions.add(session);
          return _FakeClient(
            session: session,
            authenticate: () async {
              final approved = await onVerifyHostKey(
                'ssh-ed25519',
                Uint8List.fromList(utf8.encode(_fingerprint)),
              );
              if (!approved) throw SSHAuthFailError('untrusted key');
            },
          );
        },
  );
}

class _FakeClient implements SSHClient {
  _FakeClient({
    required this.session,
    required Future<void> Function() authenticate,
  }) : _authenticated = authenticate();

  final SSHSession session;
  final Future<void> _authenticated;
  final Completer<void> _done = Completer<void>();
  bool closed = false;

  @override
  Future<void> get authenticated => _authenticated;

  @override
  Future<void> get done => _done.future;

  @override
  Future<SSHSession> shell({
    SSHPtyConfig? pty = const SSHPtyConfig(),
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) async => session;

  @override
  Future<void> close() async {
    closed = true;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements SSHSession {
  bool get closed => _stdout.isClosed;
  final _stdout = StreamController<Uint8List>(sync: true);
  final _stderr = StreamController<Uint8List>(sync: true);

  @override
  Stream<Uint8List> get stdout => _stdout.stream;

  @override
  Stream<Uint8List> get stderr => _stderr.stream;

  @override
  void close() {
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }

  @override
  void write(Uint8List data) {}

  @override
  void resizeTerminal(
    int width,
    int height, [
    int pixelWidth = 0,
    int pixelHeight = 0,
  ]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSocket implements SSHSocket {
  _FakeSocket() {
    _outgoing.stream.listen((_) {});
  }

  final _closed = Completer<void>();
  final _outgoing = StreamController<List<int>>();

  @override
  Stream<Uint8List> get stream => const Stream<Uint8List>.empty();

  @override
  StreamSink<List<int>> get sink => _outgoing.sink;

  @override
  Future<void> get done => _closed.future;

  @override
  Future<void> close() async {
    if (!_outgoing.isClosed) await _outgoing.close();
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  void destroy() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> flush() async {}
}
