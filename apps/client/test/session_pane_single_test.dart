import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('panes too small to read are shown one at a time', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final controller = SessionWorkspaceController()..activate('a');
    controller.split('b', 'a', SessionSplitEdge.right);
    controller.split('c', 'b', SessionSplitEdge.right);
    final root = controller.root;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: SessionWorkspaceView(
          controller: controller,
          terminalBuilder: (_, id) => SizedBox.expand(key: ValueKey('t-$id')),
        ),
      ),
    );
    Size size(String id) => tester.getSize(find.byKey(ValueKey('t-$id')));
    // The newest pane is in front and takes the whole width.
    expect(find.byKey(const ValueKey('t-c')), findsOneWidget);
    expect(find.byKey(const ValueKey('t-a')), findsNothing);
    expect(size('c').width, 320);

    await tester.tap(find.byKey(const ValueKey('pane-switch-a')));
    await tester.pumpAndSettle();
    expect(controller.selectedId, 'a');
    expect(size('a').width, 320);
    expect(find.byKey(const ValueKey('t-c')), findsNothing);

    // A larger window shows the unchanged split again.
    tester.view.physicalSize = const Size(1200, 640);
    await tester.pumpAndSettle();
    expect(identical(controller.root, root), isTrue);
    expect(find.byKey(const ValueKey('pane-switch-a')), findsNothing);
    for (final id in ['a', 'b', 'c']) {
      expect(size(id).width, lessThan(700));
    }
  });
}
