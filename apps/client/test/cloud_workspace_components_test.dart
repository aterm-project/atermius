import 'package:aterm_client/domain/workspace_layout.dart';
import 'package:aterm_client/ui/cloud_workspace/split_workspace_layout.dart';
import 'package:aterm_client/ui/cloud_workspace/terminal_search_session.dart';
import 'package:aterm_client/ui/terminal_tools_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('closing one pane cancels its pending search refresh only', (
    tester,
  ) async {
    final first = Terminal()..write('one');
    final second = Terminal()..write('one one');
    var firstUpdates = 0;
    final a = TerminalSearchSession(first, onChanged: () => firstUpdates++);
    final b = TerminalSearchSession(second, onChanged: () {});
    addTearDown(b.dispose);

    a.updateQuery('one');
    b.updateQuery('one');
    await tester.pump(const Duration(milliseconds: 200));
    expect(a.matches, hasLength(1));
    expect(b.matches, hasLength(2));
    b.nextMatch();
    final selected = b.selectedIndex;

    first.write(' one');
    second.write(' one');
    a.dispose();
    final updatesAtClose = firstUpdates;
    first.write(' one');
    await tester.pump(const Duration(milliseconds: 200));

    expect(firstUpdates, updatesAtClose);
    expect(a.controller.highlights, isEmpty);
    expect(b.matches, hasLength(3));
    expect(b.selectedIndex, selected);
    b.clearQuery();
    expect(b.controller.highlights, isEmpty);
  });

  testWidgets('nested panes inherit only the tools inset that overlaps them', (
    tester,
  ) async {
    const left = ValueKey('left');
    const upper = ValueKey('upper');
    const lower = ValueKey('lower');
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: TerminalToolsInset(
          right: 120,
          child: SplitWorkspaceLayoutPreview(
            axis: WorkspaceSplitAxis.horizontal,
            ratioBasisPoints: 5000,
            firstPane: SizedBox.expand(key: left),
            secondPane: SplitWorkspaceLayoutPreview(
              axis: WorkspaceSplitAxis.vertical,
              ratioBasisPoints: 4000,
              firstPane: SizedBox.expand(key: upper),
              secondPane: SizedBox.expand(key: lower),
            ),
          ),
        ),
      ),
    );

    double inset(Key key) =>
        TerminalToolsInset.of(tester.element(find.byKey(key)));
    expect(inset(left), 0);
    expect(inset(upper), 120);
    expect(inset(lower), 120);
  });
}
