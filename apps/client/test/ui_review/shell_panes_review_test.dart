// UI review of the shell pieces that are not pages: update banner, window
// sets strip and split panes; see support.dart.
import 'dart:async';

import 'package:aterm_client/app_update/app_update_backend.dart';
import 'package:aterm_client/app_update/app_update_channel.dart';
import 'package:aterm_client/app_update/app_update_controller.dart';
import 'package:aterm_client/domain/window_combination.dart';
import 'package:aterm_client/ui/app_update_widgets.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:aterm_client/ui/window_combinations.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _current = 'local-20261124.2-178e1a78f57b';
const _next = 'local-20261124.3-0123456789ab';

AppUpdateRelease _release(String tag) => AppUpdateRelease(
  tag: tag,
  title: 'Atermius $tag',
  page: Uri.parse('https://example.invalid/$tag'),
  assetName: 'atermius-$tag.zip',
  assetUrl: Uri.parse('https://example.invalid/$tag.zip'),
  size: 100,
  sha256: 'a' * 64,
);

class _Channel implements AppUpdateChannel {
  AppUpdateRelease? release;
  @override
  Future<AppUpdateRelease?> latest({
    required String currentTag,
    required AppUpdateTarget target,
    Set<String> excludedTags = const {},
  }) async => excludedTags.contains(release?.tag) ? null : release;
}

class _Backend implements AppUpdateBackend {
  bool installable = true;
  AppUpdateStaged? stagedNow;
  AppUpdateResult? result;
  AppUpdateApplyProblem? applyProblem;
  int applied = 0;
  bool others = false;
  Completer<void>? downloadGate, prepareGate;
  final closedOthers = <bool>[];

  @override
  Future<bool> canInstall() async => installable;
  @override
  Future<AppUpdateStaged?> staged(String currentTag) async => stagedNow;
  @override
  Future<Set<String>> blockedTags() async => {};
  @override
  Future<AppUpdateResult?> takeResult() async => result;
  @override
  Future<bool> metered() async => false;
  @override
  Stream<AppUpdateApplyProblem> get problems => const Stream.empty();
  @override
  Future<AppUpdateStaged?> stage(
    AppUpdateRelease release, {
    required void Function(double fraction) onProgress,
  }) async {
    onProgress(.42);
    await downloadGate?.future;
    onProgress(1);
    await prepareGate?.future;
    return stagedNow = AppUpdateStaged(release: release, path: '/x');
  }

  @override
  Future<AppUpdateApplyProblem?> apply(
    AppUpdateStaged staged, {
    bool closeOthers = false,
  }) async {
    applied++;
    closedOthers.add(closeOthers);
    return applyProblem;
  }

  @override
  Future<bool> othersRunning() async => others;

  @override
  Stream<void> get closeRequests => const Stream.empty();

  @override
  Future<bool> applyOnExit() async => false;

  @override
  Future<void> cleanup(String currentTag) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  for (final variant in uiVariants) {
    for (final failed in [false, true]) {
      testWidgets('banner $failed ${variant.name}', (tester) async {
        final backend = _Backend();
        if (failed) {
          backend.result = const AppUpdateResult(
            tag: _next,
            succeeded: false,
          );
        } else {
          backend.stagedNow = AppUpdateStaged(
            release: _release(_next),
            path: '/x',
          );
        }
        final controller = AppUpdateController(
          currentTag: _current,
          target: AppUpdateTarget.windowsX64,
          channel: _Channel(),
          backend: backend,
          settings: MemoryAppUpdateSettingStore(true),
          startDelay: const Duration(days: 1),
          stagedPollInterval: const Duration(days: 1),
          applyWatchdog: const Duration(milliseconds: 10),
        );
        addTearDown(controller.dispose);
        await tester.runAsync(controller.start);
        final found = await reviewUi(
          tester,
          name: failed ? 'banner_failed' : 'banner_ready',
          variant: variant,
          home: () => Scaffold(
            body: Column(
              children: [
                AppUpdateBanner(controller: controller, openSessions: () => 2),
                WindowCombinationsStrip(
                  load: () async => [
                    for (final (i, name) in [
                      'Morning checks',
                      'European customer databases and their read replicas',
                      '网关',
                    ].indexed)
                      WindowCombination(
                        id: 'w$i',
                        name: name,
                        panes: [CombinationPane(kind: 'console')],
                        tree: const {'pane': 0},
                        activePane: 0,
                      ),
                  ],
                  open: (_) async {},
                  remove: (_) async {},
                ),
              ],
            ),
          ),
        );
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
    testWidgets('panes ${variant.name}', (tester) async {
      final workspace = SessionWorkspaceController()..activate('one');
      addTearDown(workspace.dispose);
      workspace.split('two', 'one', SessionSplitEdge.right);
      workspace.split('three', 'two', SessionSplitEdge.bottom);
      workspace.activate('one');
      final found = await reviewUi(
        tester,
        name: 'panes',
        variant: variant,
        home: () => Scaffold(
          body: SafeArea(
            child: SessionWorkspaceView(
              controller: workspace,
              onClose: (_) {},
              onUnsplit: (_) {},
              onDuplicate: (_) {},
              onSplit: (_, _) {},
              paneLabel: (id) => id == 'one'
                  ? 'a-very-long-host-name-that-people-really-type.internal'
                  : id,
              paneStatus: (id) => 'SSH',
              terminalBuilder: (context, id) => ColoredBox(
                color: const Color(0xff101418),
                child: Center(
                  child: Text(
                    '$id \$ uptime',
                    style: const TextStyle(color: Color(0xffd0d5da)),
                  ),
                ),
              ),
            ),
          ),
        ),
        act: () async {
          final handle = find.byWidgetPredicate(
            (w) => w.key.toString().contains('pane-handle') ||
                w.key.toString().contains('session-pane-handle'),
          );
          if (handle.evaluate().isEmpty) return;
          if (variant.platform == TargetPlatform.android) {
            await tester.tap(handle.first, warnIfMissed: false);
          } else {
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            addTearDown(mouse.removePointer);
            await mouse.addPointer(location: Offset.zero);
            await mouse.moveTo(tester.getCenter(handle.first));
          }
        },
      );
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}
