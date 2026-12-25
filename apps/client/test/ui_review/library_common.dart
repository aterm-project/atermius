// Shared bits of the Library review (keychain, snippets, trust, logs, imports).
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// Small dialogs are looked at in these.
final dialogVariants = uiVariants
    .where(
      (v) => const {
        'desktop_dark_zh',
        'desktop_light_en',
        'phone_light_zh',
        'phone_narrow_ru_large',
      }.contains(v.name),
    )
    .toList();

typedef Act = Future<void> Function(WidgetTester tester);

/// One state of the signed-in workspace, rendered once per variant.
void scenario(
  String name, {
  required WorkspacePage page,
  required Widget Function(AppController app) home,
  void Function(AppController app)? setup,
  Act? act,
  List<UiVariant> variants = uiVariants,
  bool canWrite = true,
  bool seed = true,
  Future<(AppController, ClientDatabase)> Function()? create,
}) {
  for (final variant in variants) {
    testWidgets('$name ${variant.name}', (tester) async {
      late AppController app;
      late ClientDatabase database;
      await tester.runAsync(() async {
        final made = await (create?.call() ??
            reviewController(page: page, canWrite: canWrite, seed: seed));
        app = made.$1;
        database = made.$2;
      });
      setup?.call(app);
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => home(app),
        act: act == null ? null : () => act(tester),
      );
      app.dispose();
      await tester.runAsync(database.close);
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

/// Taps [finder] if the variant shows it, scrolling it into view first.
Future<bool> tapIfShown(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) return false;
  await tester.ensureVisible(finder.first);
  await tester.pump();
  await tester.tap(finder.first, warnIfMissed: false);
  await settleUi(tester);
  return true;
}

/// support.dart loads the CJK font under the Chinese names only; Japanese and
/// menu text ask for these too.
Future<void> loadLibraryFonts() async {
  await loadUiFonts();
  final font = File('${Platform.environment['HOME']}/.local/share/fonts/NotoSansSC-Regular.otf');
  if (!font.existsSync()) return;
  final bytes = ByteData.sublistView(font.readAsBytesSync());
  for (final family in ['Noto Sans JP', 'Noto Sans CJK JP', 'Noto Sans CJK SC']) {
    await (FontLoader(family)..addFont(Future.value(bytes))).load();
  }
}
