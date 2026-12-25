// Shared harness for UI review: renders a page at the sizes, themes and
// languages people really use, writes screenshots and lists what a machine can
// see (overflow, cut-off text, small or unnamed controls, weak contrast).
//
// Nothing is written unless ATERMIUS_UI_CAPTURE_DIR is set; the page is
// rendered and checked for layout exceptions either way.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/app_localizations.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

final uiCaptureDir = Platform.environment['ATERMIUS_UI_CAPTURE_DIR'];

const reviewVaultId = '11111111-1111-4111-8111-111111111111';

@immutable
class UiVariant {
  const UiVariant(
    this.name,
    this.size,
    this.platform, {
    this.brightness = Brightness.dark,
    this.language = 'zh',
    this.textScale = 1,
  });

  final String name;
  final Size size;
  final TargetPlatform platform;
  final Brightness brightness;
  final String language;
  final double textScale;
}

/// Look at each of these; ru is the longest language, 320 the narrowest phone.
const uiVariants = [
  UiVariant('desktop_dark_zh', Size(1440, 900), TargetPlatform.windows),
  UiVariant(
    'desktop_light_en',
    Size(1440, 900),
    TargetPlatform.windows,
    brightness: Brightness.light,
    language: 'en',
  ),
  UiVariant(
    'window_small_ru',
    Size(900, 620),
    TargetPlatform.windows,
    language: 'ru',
  ),
  UiVariant(
    'phone_light_zh',
    Size(390, 844),
    TargetPlatform.android,
    brightness: Brightness.light,
  ),
  UiVariant(
    'phone_narrow_ru_large',
    Size(320, 640),
    TargetPlatform.android,
    language: 'ru',
    textScale: 1.3,
  ),
  UiVariant(
    'tablet_dark_ja',
    Size(1024, 768),
    TargetPlatform.android,
    language: 'ja',
  ),
];

bool _fontsLoaded = false;

/// Real fonts, so text has real widths. Call it in setUpAll.
Future<void> loadUiFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  final material =
      '${Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/.cache/atermius/flutter'}'
      '/bin/cache/artifacts/material_fonts';
  final cjk =
      Platform.environment['ATERMIUS_UI_FONTS_CJK'] ??
      '${Platform.environment['HOME']}/.local/share/fonts/NotoSansSC-Regular.otf';
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    for (final path in paths) {
      final file = File(path);
      if (file.existsSync()) {
        loader.addFont(
          Future.value(ByteData.sublistView(file.readAsBytesSync())),
        );
      }
    }
    await loader.load();
  }

  for (final family in ['Roboto', 'Segoe UI']) {
    await load(family, [
      for (final weight in ['Regular', 'Medium', 'Bold'])
        '$material/Roboto-$weight.ttf',
    ]);
  }
  // FlutterTest is the engine's own test font: it draws a box for a few CJK
  // characters and would be asked before the fallback.
  for (final family in ['Noto Sans SC', 'NotoSansSC', 'FlutterTest', 'Ahem']) {
    await load(family, [cjk]);
  }
  for (final family in ['monospace', 'Consolas', 'JetBrains Mono']) {
    await load(family, [
      '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
      '$material/Roboto-Regular.ttf',
    ]);
  }
  await load('MaterialIcons', ['$material/MaterialIcons-Regular.otf']);
  await load('AtermiusIcons', ['assets/fonts/atermius_icons.ttf']);
}

/// A signed-in workspace with ordinary looking synthetic data. Seed what a
/// page needs on top of it. [disposeReviewController] ends it.
Future<(AppController, ClientDatabase)> reviewController({
  WorkspacePage page = WorkspacePage.hosts,
  bool canWrite = true,
  bool seed = true,
}) async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final app =
      AppController(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
        )
        ..stage = ClientStage.workspace
        ..page = page
        ..activeVault = VaultDescriptor(
          id: reviewVaultId,
          role: canWrite ? 'owner' : 'viewer',
          activeKeyEpoch: '1',
          membershipVersion: '1',
          canWrite: canWrite,
        );
  if (seed) {
    app.groups.addAll(const [
      GroupRecord(id: 'g-prod', name: 'Production', color: 0x4FC3F7),
      GroupRecord(
        id: 'g-eu',
        name: 'European customer databases and their read replicas',
        color: 0x81C784,
        parentId: 'g-prod',
      ),
      GroupRecord(id: 'g-empty', name: '空分组'),
    ]);
    app.credentials.addAll(const [
      CredentialRecord(
        id: 'c-key',
        name: 'Operations deploy key',
        username: 'deploy',
        kind: AuthKind.privateKey,
        fingerprint: 'SHA256:3f9a1c0e8b7d6a5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9b',
      ),
      CredentialRecord(id: 'c-pw', name: 'Windows', username: 'Administrator'),
    ]);
    app.hosts.addAll([
      const HostRecord(
        id: 'h1',
        name: 'db-primary',
        address: '10.0.1.21',
        username: 'root',
        groupId: 'g-prod',
        credentialId: 'c-key',
        isFavorite: true,
        tags: ['postgres', 'critical'],
      ),
      const HostRecord(
        id: 'h2',
        name: 'build-windows-runner',
        address: '10.0.3.40',
        port: 3389,
        username: 'Administrator',
        protocol: HostProtocol.rdp,
        groupId: 'g-eu',
        credentialId: 'c-pw',
      ),
      const HostRecord(
        id: 'h3',
        name: 'a-very-long-host-name-that-people-really-type.internal.example',
        address: '2001:db8:85a3::8a2e:370:7334',
        port: 22022,
        username: 'operations-team',
      ),
      const HostRecord(id: 'h4', name: '网关', address: '192.0.2.1'),
      for (var i = 5; i < 18; i++)
        HostRecord(
          id: 'h$i',
          name: 'web-${'$i'.padLeft(2, '0')}',
          address: '192.0.2.$i',
          username: 'root',
        ),
    ]);
  }
  return (app, database);
}

/// Renders [home] as [variant], lets [act] bring it into the state to look at,
/// then writes `<name>__<variant>.png` and `.txt`. Returns what was found.
Future<List<String>> reviewUi(
  WidgetTester tester, {
  required String name,
  required UiVariant variant,
  required Widget Function() home,
  Future<void> Function()? act,
  bool audit = true,
}) async {
  debugDefaultTargetPlatformOverride = variant.platform;
  tester.view.physicalSize = variant.size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = variant.textScale;
  final locale = Locale(variant.language);
  final previousL10n = currentL10n;
  debugCurrentL10n = lookupAppLocalizations(locale);
  final semantics = tester.ensureSemantics();
  final found = <String>[];
  final key = GlobalKey();
  void exceptions(String when) {
    for (
      Object? error = tester.takeException();
      error != null;
      error = tester.takeException()
    ) {
      found.add('EXCEPTION $when: ${'$error'.split('\n').first}');
    }
  }

  try {
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: _withRealFonts(
            buildAppTheme(
              locale: locale,
              platform: variant.platform,
              brightness: variant.brightness,
            ),
          ),
          home: home(),
        ),
      ),
    );
    await settleUi(tester);
    exceptions('first frame');
    if (act != null) {
      await act();
      await settleUi(tester);
      exceptions('after acting');
    }
    if (audit) {
      found.addAll(_cutText(variant.size));
      for (final MapEntry(key: what, value: guideline) in {
        'SMALL TARGET': variant.platform == TargetPlatform.android
            ? androidTapTargetGuideline
            : const MinimumTapTargetGuideline(size: Size(24, 24), link: ''),
        'NO NAME': labeledTapTargetGuideline,
        'CONTRAST': textContrastGuideline,
      }.entries) {
        final result = await guideline.evaluate(tester);
        if (!result.passed) {
          found.addAll(
            '${result.reason}'
                .split('\n')
                .where(
                  (line) =>
                      line.trim().isNotEmpty &&
                      !line.startsWith('See also') &&
                      !line.startsWith('The computed colors') &&
                      !line.startsWith('light - '),
                )
                .map(
                  (line) =>
                      '$what ${line.trim().replaceAll(_semanticsNoise, '')}',
                ),
          );
        }
      }
    }
    final dir = uiCaptureDir;
    if (dir != null && dir.isNotEmpty) {
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        Directory(dir).createSync(recursive: true);
        File('$dir/${name}__${variant.name}.png').writeAsBytesSync(
          png!.buffer.asUint8List(),
        );
        File('$dir/${name}__${variant.name}.txt').writeAsStringSync(
          found.isEmpty ? 'nothing found\n' : '${found.join('\n')}\n',
        );
      });
    }
    return found;
  } finally {
    semantics.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    debugCurrentL10n = previousL10n;
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    debugDefaultTargetPlatformOverride = null;
  }
}

final _semanticsNoise = RegExp(
  r'(tags: \[[^\]]*\], |actions: \[[^\]]*\], |flags: \[[^\]]*\], |'
  r'traversalParentIdentifier: [^,]*, |, textDirection: \w+|, indexInParent: \d+)',
);

/// Like pumpAndSettle, for pages that never stop (progress, polling).
Future<void> settleUi(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

ThemeData _withRealFonts(ThemeData base) => base.copyWith(
  textTheme: base.textTheme.apply(fontFamily: 'Roboto'),
  primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'Roboto'),
);

/// Text on screen that ends in an ellipsis or is cut by its line limit.
List<String> _cutText(Size size) {
  final screen = Offset.zero & size;
  final found = <String>[];
  void visit(RenderObject object) {
    if (object is RenderParagraph &&
        object.attached &&
        object.hasSize &&
        object.didExceedMaxLines) {
      final at =
          MatrixUtils.transformRect(
            object.getTransformTo(null),
            Offset.zero & object.size,
          );
      if (at.overlaps(screen)) {
        final text = object.text.toPlainText();
        found.add(
          'CUT "${text.length > 70 ? '${text.substring(0, 70)}…' : text}" at '
          '${at.left.round()},${at.top.round()} '
          '${at.width.round()}x${at.height.round()}',
        );
      }
    }
    object.visitChildrenForSemantics(visit);
  }

  visit(RendererBinding.instance.renderViews.first);
  return found;
}
