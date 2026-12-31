import 'package:aterm_client/platform/window_chrome.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/window_caption.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// The merged Windows title bar has no system caption: the empty space next
// to the tabs is the only thing that moves the window. A full tab strip must
// not take all of it.

const _channel = MethodChannel('atermius/window_chrome');
final _drag = find.byKey(const ValueKey('window_caption_drag_area'));
final _more = find.byKey(const ValueKey('workspace-more-tabs-button'));
final _home = find.byKey(const ValueKey('workspace-tab-home'));
final _scrollbar = find.byKey(const ValueKey('workspace-tab-scrollbar'));

List<WorkspaceTab> _tabs(int count) => [
  const WorkspaceTab(id: 'home', title: 'Hosts', isHome: true),
  for (var i = 0; i < count; i++)
    WorkspaceTab(id: 'session-$i', title: 'Session $i'),
];

void main() {
  final calls = <String>[];
  late WindowChromeController chrome;
  setUp(() async {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call.method);
          return {
            'enabled': true,
            'maximized': false,
            'minimized': false,
            'focused': true,
            'captionHeight': 31.0,
          };
        });
    chrome = WindowChromeController(supported: true);
    await chrome.start();
  });
  tearDown(() {
    chrome.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  Future<List<String?>> pumpBar(
    WidgetTester tester, {
    required double width,
    required int sessions,
  }) async {
    tester.view.physicalSize = Size(width, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final reordered = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(platform: TargetPlatform.windows),
        home: WindowChromeScope(
          controller: chrome,
          child: Scaffold(
            body: Column(
              children: [
                WorkspaceTabBar(
                  tabs: _tabs(sessions),
                  selectedId: 'session-0',
                  onSelect: (_) {},
                  onClose: (_) {},
                  onReorder: (id, before) => reordered.add('$id>$before'),
                  onSearch: () {},
                  homeMenuActions: [
                    WorkspaceAction(
                      'open_settings',
                      'Settings',
                      Icons.settings_outlined,
                      () {},
                    ),
                  ],
                ),
                const Expanded(child: SizedBox()),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    return reordered;
  }

  ScrollableState strip(WidgetTester tester) => tester.state(
    find.descendant(
      of: find.byType(WorkspaceTabBar),
      matching: find.byType(Scrollable),
    ),
  );

  testWidgets('only a real pull moves the window, a slipping click does not', (
    tester,
  ) async {
    await pumpBar(tester, width: 1200, sessions: 2);
    Future<void> press(Offset travel, {int times = 1}) async {
      for (var i = 0; i < times; i++) {
        final gesture = await tester.startGesture(
          tester.getCenter(_drag),
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveBy(travel);
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pumpAndSettle();
    }

    calls.clear();
    await press(const Offset(4, 3));
    expect(calls, isNot(contains('beginDrag')));
    await press(const Offset(3, 2), times: 2);
    expect(calls, contains('toggleMaximize'));
    expect(calls, isNot(contains('beginDrag')));
    await press(const Offset(6, 5));
    expect(calls.where((call) => call == 'beginDrag'), hasLength(1));
  });

  testWidgets('a full tab strip scrolls under drag space that stays in view', (
    tester,
  ) async {
    await pumpBar(tester, width: 1000, sessions: 20);
    expect(_scrollbar, findsOneWidget);
    expect(_drag, findsOneWidget);
    final area = tester.getRect(_drag);
    expect(area.width, greaterThanOrEqualTo(48));
    expect(area.right, lessThanOrEqualTo(tester.getRect(_more).left));

    Finder session(int i) => find.byKey(ValueKey('workspace-tab-session-$i'));
    bool hit(Finder finder, Offset point) {
      final path = {
        for (final entry in tester.hitTestOnBinding(point).path) entry.target,
      };
      return finder.evaluate().any((e) => path.contains(e.renderObject));
    }

    // Scrolled to either end, the tabs stay left of it and never take
    // its pointer.
    for (final end in [true, false]) {
      final position = strip(tester).position;
      position.jumpTo(
        end ? position.maxScrollExtent : position.minScrollExtent,
      );
      await tester.pump();
      expect(tester.getRect(_drag), area);
      if (end) {
        expect(tester.getRect(session(19)).right, lessThanOrEqualTo(area.left));
      } else {
        expect(
          tester.getRect(session(0)).left,
          greaterThanOrEqualTo(tester.getRect(_home).right),
        );
      }
      for (final x in [area.left + 1, area.center.dx, area.right - 1]) {
        final point = Offset(x, area.center.dy);
        expect(hit(_drag, point), isTrue);
        for (var i = 0; i < 20; i++) {
          expect(hit(session(i), point), isFalse);
        }
      }
    }

    await tester.dragFrom(area.center, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c == 'beginDrag'), hasLength(1));

    await tester.tapAt(area.center);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(area.center);
    await tester.pumpAndSettle();
    expect(calls.where((c) => c == 'toggleMaximize'), hasLength(1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a tab dropped on the drag space moves to the end', (
    tester,
  ) async {
    final reordered = await pumpBar(tester, width: 1000, sessions: 20);
    final area = tester.getRect(_drag);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('workspace-tab-session-1'))),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    const steps = 10;
    final from = tester.getCenter(
      find.byKey(const ValueKey('workspace-tab-session-1')),
    );
    for (var i = 1; i <= steps; i++) {
      await gesture.moveTo(Offset.lerp(from, area.center, i / steps)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(reordered, ['session-1>null']);
    expect(calls, isNot(contains('beginDrag')));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets(
    'narrow windows keep drag space: Home narrows first, then folds away',
    (tester) async {
      var sawHome = false, sawFolded = false;
      // Narrower still, the menu, search and window buttons leave the tab
      // area less than the switcher plus this space; the switcher stays.
      for (final width in [520.0, 460.0, 420.0, 390.0, 360.0, 330.0]) {
        await pumpBar(tester, width: width, sessions: 3);
        expect(_drag, findsOneWidget, reason: 'at $width');
        final area = tester.getRect(_drag);
        expect(area.width, greaterThanOrEqualTo(32), reason: 'at $width');
        expect(area.right, lessThanOrEqualTo(tester.getRect(_more).left));
        if (_home.evaluate().isNotEmpty) {
          sawHome = true;
          expect(tester.getRect(_home).right, lessThanOrEqualTo(area.left));
        } else {
          sawFolded = true;
        }
      }
      expect(sawHome, isTrue);
      expect(sawFolded, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
