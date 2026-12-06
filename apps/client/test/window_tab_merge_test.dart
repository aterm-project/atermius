import 'dart:async';

import 'package:aterm_client/platform/window_geometry.dart';
import 'package:aterm_client/platform/window_tab_merge.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:aterm_client/ui/file_workspace_tabs.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Geometry extends WindowGeometry {
  @override
  Future<Offset?> screenPositionForTabDrop(Offset position) async => position;
}

void main() {
  test(
    'drop waits for hover acknowledgement and commits exactly once',
    () async {
      final owner = WindowTabMergeOwner();
      final hoverGate = Completer<bool>();
      final actions = <WindowTabMergeAction>[];
      var committed = 0;
      late final WindowTabMergeClient client;
      owner.onRequest = (action, _) async {
        actions.add(action);
        return action == WindowTabMergeAction.hover ? hoverGate.future : true;
      };
      client = WindowTabMergeClient((request) {
        owner.receive(
          request,
          send: (reply) => client.receive(reply),
          onMerged: () async => committed++,
        );
      }, geometry: _Geometry());
      final hovering = client.hover(const Offset(100, 20));
      await Future<void>.delayed(Duration.zero);
      final dropping = client.mergeBack(viewPosition: const Offset(100, 20));
      hoverGate.complete(true);
      await hovering;
      expect(await dropping, isTrue);
      expect(actions, [WindowTabMergeAction.hover, WindowTabMergeAction.drop]);
      expect(committed, 1);
      client.close();
      owner.close();
    },
  );

  test('malformed merge messages cannot commit a transfer', () {
    final owner = WindowTabMergeOwner();
    for (final request in [
      {'type': 'tab_merge_request', 'request': 1, 'action': 'unknown'},
      {'type': 'tab_merge_request', 'request': 1, 'action': 'drop'},
      {
        'type': 'tab_merge_request',
        'request': 1,
        'action': 'drop',
        'x': double.nan,
        'y': 0,
      },
      {
        'type': 'tab_merge_request',
        'request': 1,
        'action': 'drop',
        'x': 1000001,
        'y': 0,
      },
      {'type': 'tab_merge_request', 'request': 0, 'action': 'returnToSource'},
      {
        'type': 'tab_merge_request',
        'request': 1,
        'action': 'returnToSource',
        'extra': true,
      },
    ]) {
      expect(
        () => owner.receive(
          request,
          send: (_) => fail('malformed request was acknowledged'),
          onMerged: () async => fail('malformed request committed'),
        ),
        throwsFormatException,
      );
    }
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('native drop inserts at the indicated tab at scale $scale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = scale;
      tester.view.physicalSize = Size(1200 * scale, 700 * scale);
      addTearDown(tester.view.reset);
      const channel = MethodChannel('atermius/window_geometry');
      var overWindow = true;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method != 'tabDropTarget' || !overWindow) return null;
        return call.arguments;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final owner = Object();
      final reordered = <(String, String?)>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: Column(
              children: [
                WorkspaceTabBar(
                  windowOwner: owner,
                  tabs: const [
                    WorkspaceTab(id: 'home', title: 'Home', isHome: true),
                    WorkspaceTab(id: 'a', title: 'alpha'),
                    WorkspaceTab(id: 'b', title: 'beta'),
                  ],
                  selectedId: 'a',
                  onSelect: (_) {},
                  onClose: (_) {},
                  onReorder: (id, before) => reordered.add((id, before)),
                ),
                const Expanded(child: SizedBox()),
              ],
            ),
          ),
        ),
      );
      final target = WindowTabMergeTarget.forOwner(owner)!;
      final a = tester.getRect(find.byKey(const ValueKey('workspace-tab-a')));
      final b = tester.getRect(find.byKey(const ValueKey('workspace-tab-b')));
      final insertBeforeB = await target.hitTest(
        'returning',
        Offset(b.left + 10, b.center.dy) * scale,
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workspace-tab-merge-marker')),
        findsOneWidget,
      );
      expect(reordered, isEmpty);
      insertBeforeB!();
      await tester.pump();
      expect(reordered, [('returning', 'b')]);
      final append = await target.hitTest(
        'returning',
        Offset(b.right + 20, b.center.dy) * scale,
      );
      append!();
      await tester.pump();
      expect(reordered.last, ('returning', null));
      final insertFirst = await target.hitTest(
        'returning',
        Offset(a.left - 5, a.center.dy) * scale,
      );
      insertFirst!();
      await tester.pump();
      expect(reordered.last, ('returning', 'a'));
      expect(
        await target.hitTest(
          'returning',
          Offset(a.center.dx, a.bottom + 100) * scale,
        ),
        isNull,
      );
      overWindow = false;
      expect(await target.hitTest('returning', b.center * scale), isNull);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workspace-tab-merge-marker')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
      expect(WindowTabMergeTarget.forOwner(owner), isNull);
    });
  }

  testWidgets(
    'the captured gap survives receiving a tab and resizing the target strip',
    (tester) async {
      const channel = MethodChannel('atermius/window_geometry');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.arguments,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 700);
      addTearDown(tester.view.reset);
      final owner = Object(), order = WorkspaceTabOrder();
      var restored = false;
      late StateSetter update;
      var ids = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                final tabs = order.arrange([
                  const WorkspaceTab(id: 'a', title: 'alpha'),
                  const WorkspaceTab(id: 'b', title: 'beta'),
                  if (restored)
                    const WorkspaceTab(id: 'returning', title: 'returning'),
                ], (tab) => tab.id);
                ids = tabs.map((tab) => tab.id).toList();
                return WorkspaceTabBar(
                  windowOwner: owner,
                  tabs: tabs,
                  selectedId: 'a',
                  onSelect: (_) {},
                  onClose: (_) {},
                  onReorder: (id, before) =>
                      update(() => order.move(id, before)),
                );
              },
            ),
          ),
        ),
      );
      final b = tester.getRect(find.byKey(const ValueKey('workspace-tab-b')));
      final insert = await WindowTabMergeTarget.forOwner(owner)!
          .prepare(Offset(b.left + 5, b.center.dy));
      update(() => restored = true);
      tester.view.physicalSize = const Size(600, 700);
      await tester.pump();
      await insert!('returning');
      await tester.pump();
      await tester.pump();
      expect(ids, ['a', 'returning', 'b']);
    },
  );

  testWidgets(
    'moved tabs merge from their menu or a mouse release outside the window',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1600, 1200);
      addTearDown(tester.view.reset);
      final merges = <Offset?>[];
      final hover = <Offset?>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: WorkspaceTabBar(
              tabs: const [
                WorkspaceTab(
                  id: 'moved',
                  title: 'Moved',
                  canDetach: false,
                  canMergeBack: true,
                ),
              ],
              selectedId: 'moved',
              onSelect: (_) {},
              onClose: (_) {},
              onMergeBack: (id, {dropPosition}) => merges.add(dropPosition),
              onMergeHover: (id, position) => hover.add(position),
            ),
          ),
        ),
      );
      final tab = find.byKey(const ValueKey('workspace-tab-moved'));
      await tester.tap(tab, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Merge tab back to original window'));
      await tester.pumpAndSettle();
      expect(merges, [null]);
      final start = tester.getCenter(tab);
      const outside = Offset(300, -80);
      final cancelled = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await cancelled.moveTo(outside);
      await tester.pump();
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(merges, [null]);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(12, 0));
      await tester.pump();
      await gesture.moveTo(outside);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(merges, [null, outside * 2]);
      expect(hover, contains(outside * 2));
    },
  );
}
