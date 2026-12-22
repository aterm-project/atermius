import 'dart:io';

import 'package:aterm_client/storage/app_animations_store.dart';
import 'package:aterm_client/storage/app_animations_store_native.dart';
import 'package:aterm_client/ui/app_animations.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/app_theme_mode.dart';
import 'package:aterm_client/l10n/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';

void main() {
  useAppLocaleFixture('en');
  tearDown(() => AppAnimationsController.debugInstance = null);

  group('AppAnimationsController', () {
    test('starts off below 16 GB and on otherwise, until the user chooses', () {
      expect(AppAnimationsController(lowMemory: true).enabled, isFalse);
      expect(AppAnimationsController(lowMemory: false).enabled, isTrue);
      expect(AppAnimationsController(lowMemory: true).automatic, isTrue);
      expect(appAnimationsMemoryThreshold, 16 * 1024 * 1024 * 1024);
    });

    test('a stored choice wins over the memory default', () async {
      for (final (stored, lowMemory, enabled, automatic) in [
        (null, true, false, true),
        ('1', true, true, false),
        (' 1\n', true, true, false),
        ('0', false, false, false),
        ('yes', true, false, true),
        ('yes', false, true, true),
      ]) {
        final controller = AppAnimationsController(lowMemory: lowMemory);
        await controller.load(MemoryAppAnimationsStore(stored));
        expect(controller.enabled, enabled, reason: '$stored $lowMemory');
        expect(controller.automatic, automatic, reason: '$stored $lowMemory');
      }
    });

    test('keeps the latest choice and reports a failed write', () async {
      final store = MemoryAppAnimationsStore();
      final controller = AppAnimationsController(lowMemory: true);
      await controller.load(store);
      await controller.setEnabled(true);
      expect(store.value, '1');
      expect(controller.enabled, isTrue);
      expect(controller.automatic, isFalse);
      store.failWith = StateError('disk full');
      await controller.setEnabled(false);
      expect(controller.enabled, isFalse);
      expect(controller.writeFailed, isTrue);
      store.failWith = null;
      await controller.setEnabled(false);
      expect(controller.writeFailed, isFalse);
      expect(store.value, '0');
    });

    test('a choice made while the store is read wins', () async {
      final controller = AppAnimationsController(lowMemory: true);
      final loading = controller.load(MemoryAppAnimationsStore('0'));
      final choosing = controller.setEnabled(true);
      await loading;
      await choosing;
      expect(controller.enabled, isTrue);
    });

    test('native store round-trips through its file', () async {
      final directory = await Directory.systemTemp.createTemp('animations-');
      addTearDown(() => directory.delete(recursive: true));
      final store = FileAppAnimationsStore(directory: () async => directory);
      expect(await store.read(), isNull);
      await store.write('1');
      expect(
        await FileAppAnimationsStore(directory: () async => directory).read(),
        '1',
      );
    });

    test('only Windows and macOS have the setting', () {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final platform in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          appAnimationsOffered,
          platform == TargetPlatform.windows ||
              platform == TargetPlatform.macOS,
          reason: '$platform',
        );
      }
    });
  });

  group('every window root', () {
    Future<_Probe> pump(
      WidgetTester tester,
      AppAnimationsController animations,
    ) async {
      final probe = _Probe();
      await tester.pumpWidget(
        AppThemeModeBuilder(
          controller: AppThemeController(),
          animations: animations,
          builder: (context, mode) =>
              MaterialApp(themeMode: mode, home: _ProbeView(probe)),
        ),
      );
      return probe;
    }

    testWidgets('has no animations while the setting is off', (tester) async {
      final animations = AppAnimationsController(lowMemory: true);
      final probe = await pump(tester, animations);
      expect(probe.disableAnimations, isTrue);
      expect(probe.motion, MotionLevel.off);

      await animations.setEnabled(true);
      await tester.pump();
      expect(probe.disableAnimations, isFalse);
      expect(probe.motion, MotionLevel.full);
      // The app below is updated in place: sessions keep their State.
      expect(probe.states, 1);
    });

    testWidgets('leaves the system setting alone while on', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final probe = await pump(
        tester,
        AppAnimationsController(lowMemory: false),
      );
      expect(probe.disableAnimations, isTrue);
    });
  });

  testWidgets('the switch tells why it is off and turns animations on', (
    tester,
  ) async {
    final store = MemoryAppAnimationsStore();
    final animations = AppAnimationsController(lowMemory: true);
    await animations.load(store);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: AppAnimationsSetting(controller: animations)),
      ),
    );
    final toggle = find.byKey(const ValueKey('app_animations_switch'));
    expect(find.text('Animations'), findsOneWidget);
    expect(
      find.text('Off by default: this computer has less than 16 GB of memory.'),
      findsOneWidget,
    );
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(animations.enabled, isTrue);
    expect(store.value, '1');
    expect(
      find.text('Off by default: this computer has less than 16 GB of memory.'),
      findsNothing,
    );
  });
}

class _Probe {
  bool? disableAnimations;
  MotionLevel? motion;
  int states = 0;
}

class _ProbeView extends StatefulWidget {
  const _ProbeView(this.probe);
  final _Probe probe;

  @override
  State<_ProbeView> createState() => _ProbeViewState();
}

class _ProbeViewState extends State<_ProbeView> {
  @override
  void initState() {
    super.initState();
    widget.probe.states++;
  }

  @override
  Widget build(BuildContext context) {
    widget.probe
      ..disableAnimations = MediaQuery.disableAnimationsOf(context)
      ..motion = AppMotion.levelOf(context);
    return const SizedBox.shrink();
  }
}
