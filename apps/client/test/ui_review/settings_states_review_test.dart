// Settings states beyond the ordinary filled page: conflicts, errors,
// read-only, repair, wallpaper and the merge dialogs.
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/settings_scaffold.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'settings_review_support.dart';
import 'support.dart';

const _small = ['desktop_dark_zh', 'desktop_light_en', 'phone_light_zh',
  'phone_narrow_ru_large'];

typedef _State = ({
  String name,
  String section,
  bool readOnly,
  bool conflicts,
  bool prefs,
  String sync,
  String? tapKey,
});

_State _s(
  String name,
  String section, {
  bool readOnly = false,
  bool conflicts = false,
  bool prefs = false,
  String sync = 'idle',
  String? tapKey,
}) => (
  name: name,
  section: section,
  readOnly: readOnly,
  conflicts: conflicts,
  prefs: prefs,
  sync: sync,
  tapKey: tapKey,
);

final _states = [
  _s('sync_conflicts', 'sync', conflicts: true),
  _s('sync_offline', 'sync', sync: 'offline'),
  _s('sync_resnapshot', 'sync', sync: 'resnapshot_required'),
  _s('dialog_host_merge', 'sync', conflicts: true,
      tapKey: 'host-security-merge-open'),
  _s('dialog_credential_merge', 'sync', conflicts: true,
      tapKey: 'credential-merge-open'),
  _s('readonly_workspace', 'workspace', readOnly: true),
  _s('readonly_terminal', 'terminal', readOnly: true),
  _s('readonly_shortcuts', 'shortcuts', readOnly: true),
  _s('repair_workspace', 'workspace', prefs: true),
  _s('repair_terminal', 'terminal', prefs: true),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  final variants = [
    for (final v in uiVariants)
      if (_small.contains(v.name)) v,
  ];

  for (final state in _states) {
    for (final base in variants) {
      testWidgets('${state.name} ${base.name}', (tester) async {
        final dialog = state.tapKey != null;
        final variant = dialog
            ? base
            : UiVariant(
                base.name,
                Size(base.size.width, 1800),
                base.platform,
                brightness: base.brightness,
                language: base.language,
                textScale: base.textScale,
              );
        final (app, database) = await settingsController(
          canWrite: !state.readOnly,
          conflicts: state.conflicts,
          prefConflicts: state.prefs,
          syncStatus: state.sync,
        );
        if (state.name == 'dialog_credential_merge') app.openConflicts = [];
        final found = await reviewUi(
          tester,
          name: state.name,
          variant: variant,
          home: () => AppShell(controller: app),
          act: () async {
            SettingsScaffold.requestSection(state.section);
            await settleUi(tester);
            if (state.tapKey case final key?) {
              final button = find.byKey(ValueKey(key));
              if (button.evaluate().isEmpty) return;
              await tester.ensureVisible(button.first);
              await settleUi(tester);
              await tester.tap(button.first);
            }
          },
        );
        app.dispose();
        await database.close();
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
  }

  for (final base in variants) {
    testWidgets('wallpaper ${base.name}', (tester) async {
      final controller = (await tester.runAsync(() async {
        final created = WallpaperController();
        await created.load(MemoryWallpaperStore());
        await created.setImageBytes(await reviewWallpaperPng());
        return created;
      }))!;
      WallpaperController.debugInstance = controller;
      final (app, database) = await settingsController();
      await reviewUi(
        tester,
        name: 'wallpaper',
        variant: UiVariant(
          base.name,
          Size(base.size.width, base.size.width < 600 ? 1800 : 1300),
          base.platform,
          brightness: base.brightness,
          language: base.language,
          textScale: base.textScale,
        ),
        home: () => WallpaperWindowHost(
          controller: controller,
          child: AppShell(controller: app),
        ),
        act: () async => SettingsScaffold.requestSection('appearance'),
      );
      WallpaperController.debugInstance = null;
      app.dispose();
      await database.close();
      controller.dispose();
    });
  }
}
