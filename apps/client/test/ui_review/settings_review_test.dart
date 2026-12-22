// Screenshots and automatic findings of the Settings page; see support.dart.
// Every section as it opens ("<id>") and drawn tall enough to show all of it
// ("<id>_full").
import 'package:aterm_client/app_update/app_update_controller.dart';
import 'package:aterm_client/app_update/app_update_backend.dart';
import 'package:aterm_client/app_update/app_update_channel.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/mcp_settings_panel.dart';
import 'package:aterm_client/ui/remote_access_settings.dart';
import 'package:aterm_client/ui/settings_scaffold.dart';
import 'package:aterm_client/web_update/web_app_update_monitor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/remote_access_settings_fake.dart';
import 'settings_fakes.dart';
import 'settings_review_support.dart';
import 'settings_update_fakes.dart';
import 'support.dart';

const _sections = [
  'workspace',
  'sync',
  'mcp',
  'remote-access',
  'appearance',
  'terminal',
  'connections',
  'remote-desktop',
  'shortcuts',
  'security',
  'device-login',
  'vaults',
  'data',
  'trust',
  'updates',
  'notifications',
  'about',
];

const _iosPhone = UiVariant(
  'iphone_light_zh',
  Size(390, 844),
  TargetPlatform.iOS,
  brightness: Brightness.light,
);

UiVariant _tall(UiVariant v) => UiVariant(
  v.name,
  Size(v.size.width, v.size.width < 600 ? 3200 : 2400),
  v.platform,
  brightness: v.brightness,
  language: v.language,
  textScale: v.textScale,
);

/// The panels whose services are process-wide, shown in the real scaffold.
Widget _standalone(String id) => Scaffold(
  body: Builder(
    builder: (context) => SettingsScaffold(
      sectionToOpen: id,
      sections: [
        SettingsSection(
          id: 'mcp',
          title: 'AI / MCP',
          icon: Icons.hub_outlined,
          builder: (_) => McpSettingsPanel(
            service: ReviewMcpService(),
            background: FakeAppBackground(),
          ),
        ),
        SettingsSection(
          id: 'remote-access',
          title: lookupTitle(context),
          icon: Icons.settings_remote_outlined,
          builder: (_) => RemoteAccessSettingsView(
            remoteAccess: FakeRemoteAccessSettings(),
            background: FakeAppBackground(),
          ),
        ),
      ],
    ),
  ),
);

String lookupTitle(BuildContext context) => switch (Localizations.localeOf(
  context,
).languageCode) {
  'zh' => '远程访问',
  _ => 'Remote Access',
};

Future<AppUpdateController> _updates() async {
  final controller = AppUpdateController(
    currentTag: reviewCurrentTag,
    target: AppUpdateTarget.windowsX64,
    channel: ReviewChannel()..release = reviewRelease(reviewNextTag),
    backend: ReviewBackend(),
    settings: MemoryAppUpdateSettingStore(true),
    startDelay: const Duration(days: 1),
    stagedPollInterval: const Duration(days: 1),
    applyWatchdog: const Duration(milliseconds: 10),
  );
  await controller.start();
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  for (final id in _sections) {
    for (final base in [...uiVariants, _iosPhone]) {
      testWidgets('$id ${base.name}', (tester) async {
        for (final full in [false, true]) {
          final variant = full ? _tall(base) : base;
          final (app, database) = await settingsController();
          WebAppUpdateMonitor? monitor;
          AppUpdateController? update;
          if (id == 'updates') {
            monitor = WebAppUpdateMonitor(
              currentBuildId: 'a',
              probeBuildId: () async => 'b',
              reload: () async {},
              checkInterval: const Duration(days: 1),
            );
            await tester.runAsync(() async {
              await monitor!.checkNow();
              update = await _updates();
            });
            AppUpdateController.instance = update;
          }
          final standalone = id == 'mcp' || id == 'remote-access';
          final found = await reviewUi(
            tester,
            name: full ? '${id}_full' : id,
            variant: variant,
            audit: !full,
            home: () => standalone
                ? _standalone(id)
                : AppShell(controller: app, webAppUpdateMonitor: monitor),
            act: standalone
                ? null
                : () async => SettingsScaffold.requestSection(id),
          );
          AppUpdateController.instance = null;
          update?.dispose();
          monitor?.dispose();
          app.dispose();
          await database.close();
          expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
        }
      });
    }
  }
}
