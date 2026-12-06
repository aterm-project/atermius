import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/terminal/terminal_size_follow.dart';
import 'package:aterm_client/ui/terminal_size_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

const _style = TerminalStyle(fontSize: 14, fontFamily: 'monospace');
const _padding = EdgeInsets.all(12);
final _viewKey = GlobalKey(debugLabel: 'terminal-view');

class _Harness {
  final reported = <(int, int)>[];
  var takes = 0;
}

Future<_Harness> _pump(
  WidgetTester tester,
  Terminal terminal,
  TerminalSizeFollow? follow, {
  Size box = const Size(400, 300),
  EdgeInsets safeArea = EdgeInsets.zero,
}) async {
  final harness = _Harness();
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizationSetup.delegates,
      supportedLocales: AppLocalizationSetup.locales,
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: box,
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(padding: safeArea),
              child: TerminalSizeFrame(
                follow: follow,
                textStyle: _style,
                padding: _padding,
                onPreferredSize: (columns, rows) =>
                    harness.reported.add((columns, rows)),
                onTakeSize: () => harness.takes++,
                builder: (context, autoResize) => TerminalView(
                  terminal,
                  key: _viewKey,
                  autoResize: autoResize,
                  textStyle: _style,
                  padding: _padding,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return harness;
}

(int, int) _gridFor(WidgetTester tester, Size box) {
  final context = tester.element(find.byType(TerminalSizeFrame));
  final cell = measureTerminalCell(_style, MediaQuery.textScalerOf(context));
  return (
    ((box.width - _padding.horizontal) / cell.width).floor(),
    ((box.height - _padding.vertical) / cell.height).floor(),
  );
}

void main() {
  testWidgets('a followed grid is kept and scaled down, never reflowed', (
    tester,
  ) async {
    final terminal = Terminal()..resize(120, 40);
    final harness = await _pump(
      tester,
      terminal,
      const TerminalSizeFollow(120, 40, canTake: true),
    );

    // The emulator keeps the session's grid.
    expect((terminal.viewWidth, terminal.viewHeight), (120, 40));
    // The whole grid is drawn inside the 400×300 view, with the same
    // proportions as at full size.
    final context = tester.element(find.byType(TerminalSizeFrame));
    final cell = measureTerminalCell(_style, MediaQuery.textScalerOf(context));
    final natural = Size(
      120 * cell.width + _padding.horizontal,
      40 * cell.height + _padding.vertical,
    );
    final drawn = tester.getRect(find.byKey(_viewKey));
    expect(drawn.left, 0);
    expect(drawn.top, 0);
    expect(natural.width > 400 || natural.height > 300, isTrue);
    expect(drawn.width, lessThanOrEqualTo(400.01));
    expect(drawn.height, lessThanOrEqualTo(300.01));
    expect(drawn.width / drawn.height, closeTo(natural.aspectRatio, 0.01));
    expect(drawn.width < natural.width, isTrue);
    // This view reports the grid it could show itself.
    expect(harness.reported, [_gridFor(tester, const Size(400, 300))]);
    // The size and "Fit to this window" are offered.
    expect(find.text('120×40'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('terminal-size-take')));
    expect(harness.takes, 1);
  });

  testWidgets('a Remote Access view shows the size without taking it', (
    tester,
  ) async {
    final terminal = Terminal()..resize(100, 30);
    await _pump(tester, terminal, const TerminalSizeFollow(100, 30));
    expect(find.text('100×30'), findsOneWidget);
    expect(find.byKey(const ValueKey('terminal-size-take')), findsNothing);
    expect((terminal.viewWidth, terminal.viewHeight), (100, 30));
  });

  testWidgets('following the grid this view already shows keeps the view, '
      'its state and the scale, and reports nothing new', (tester) async {
    final terminal = Terminal();
    await _pump(tester, terminal, null);
    final grid = (terminal.viewWidth, terminal.viewHeight);
    final state = _viewKey.currentState;
    expect(state, isNotNull);
    final harness = await _pump(
      tester,
      terminal,
      TerminalSizeFollow(grid.$1, grid.$2, canTake: true),
    );
    expect((terminal.viewWidth, terminal.viewHeight), grid);
    expect(find.byKey(const ValueKey('terminal-size-take')), findsNothing);
    expect(find.textContaining('×'), findsNothing);
    final context = tester.element(find.byType(TerminalSizeFrame));
    final cell = measureTerminalCell(_style, MediaQuery.textScalerOf(context));
    expect(
      tester.getRect(find.byKey(_viewKey)).width,
      closeTo(grid.$1 * cell.width + _padding.horizontal, 0.01),
    );
    // The same frame: the grid it reported before is still current.
    expect(harness.reported, isEmpty);
    // The TerminalView moved into the scaled frame without losing its state
    // (focus, selection, scroll position), and back again.
    expect(identical(_viewKey.currentState, state), isTrue);
    await _pump(tester, terminal, null);
    expect(identical(_viewKey.currentState, state), isTrue);
  });

  testWidgets('a followed grid stays clear of the safe area at the bottom', (
    tester,
  ) async {
    final terminal = Terminal()..resize(120, 40);
    const safeArea = EdgeInsets.only(top: 20, bottom: 40);
    await _pump(
      tester,
      terminal,
      const TerminalSizeFollow(120, 40, canTake: true),
      safeArea: safeArea,
    );
    final drawn = tester.getRect(find.byKey(_viewKey));
    expect(drawn.top, closeTo(20, 0.01));
    expect(drawn.bottom, lessThanOrEqualTo(300 - 40 + 0.01));
    final badge = tester.getRect(
      find.byKey(const ValueKey('terminal-size-take')),
    );
    expect(badge.bottom, lessThanOrEqualTo(300 - 40));
  });

  testWidgets('without a followed size the view sizes the session itself', (
    tester,
  ) async {
    final terminal = Terminal();
    final harness = await _pump(tester, terminal, null);
    final grid = _gridFor(tester, const Size(400, 300));
    expect((terminal.viewWidth, terminal.viewHeight), grid);
    expect(harness.reported, [grid]);
    expect(find.textContaining('×'), findsNothing);
  });
}
