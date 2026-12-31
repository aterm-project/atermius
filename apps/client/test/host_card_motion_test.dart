import 'package:aterm_client/ui/host_card_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _cell = Size(100, 50);

class _Grid extends StatelessWidget {
  const _Grid(
    this.motion,
    this.ids, {
    this.scope = '',
    this.columns = 2,
    this.onTap,
  });
  final HostListMotion motion;
  final List<String> ids;
  final String scope;
  final int columns;
  final ValueChanged<String>? onTap;

  @override
  Widget build(BuildContext context) {
    final places = {for (final (index, id) in ids.indexed) id: index};
    motion.arrange(
      scope,
      places,
      HostCellLayout.grid(columns: columns, cell: _cell, viewportHeight: 300),
    );
    return Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: _cell.width * columns,
        height: 300,
        child: GridView.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: _cell.height,
          ),
          itemCount: ids.length,
          addRepaintBoundaries: false,
          addSemanticIndexes: false,
          findChildIndexCallback: (key) =>
              places[(key as ValueKey<String>).value],
          itemBuilder: (_, index) => HostCardMotion(
            key: ValueKey(ids[index]),
            list: motion,
            id: ids[index],
            index: index,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onTap?.call(ids[index]),
              child: SizedBox.expand(
                key: ValueKey('card ${ids[index]}'),
                child: Text(ids[index]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  Future<void> show(
    WidgetTester tester,
    Widget grid, {
    MediaQueryData? media,
  }) => tester.pumpWidget(
    MediaQuery(
      data: media ?? const MediaQueryData(size: Size(800, 600)),
      child: Directionality(textDirection: TextDirection.ltr, child: grid),
    ),
  );
  Offset at(WidgetTester tester, String id) =>
      tester.getTopLeft(find.byKey(ValueKey('card $id')));
  double opacity(WidgetTester tester, String id) => tester
      .widget<Opacity>(
        find
            .ancestor(
              of: find.byKey(ValueKey('card $id')),
              matching: find.byType(Opacity),
            )
            .first,
      )
      .opacity;

  testWidgets('a new order glides from the old places', (tester) async {
    final motion = HostListMotion();
    await show(tester, _Grid(motion, const ['a', 'b', 'c', 'd']));
    expect(at(tester, 'a'), Offset.zero, reason: 'the first list is in place');
    final element = tester.element(find.byKey(const ValueKey('card a')));

    await show(tester, _Grid(motion, const ['d', 'c', 'b', 'a']));
    expect(at(tester, 'a'), Offset.zero);
    expect(at(tester, 'd'), const Offset(100, 50));
    await tester.pump(const Duration(milliseconds: 60));
    final middle = at(tester, 'a');
    expect(middle.dx, inExclusiveRange(0, 100));
    expect(middle.dy, inExclusiveRange(0, 50));

    // Sorted again on the way: on from there, not from the old place.
    await show(tester, _Grid(motion, const ['a', 'b', 'c', 'd']));
    expect(at(tester, 'a').dx, moreOrLessEquals(middle.dx, epsilon: .01));
    await tester.pumpAndSettle();
    expect(at(tester, 'a'), Offset.zero);
    expect(at(tester, 'd'), const Offset(100, 50));
    expect(opacity(tester, 'a'), 1);
    expect(tester.element(find.byKey(const ValueKey('card a'))), same(element));
  });

  testWidgets('a click on a moving card opens the card that is seen there', (
    tester,
  ) async {
    final motion = HostListMotion();
    final tapped = <String>[];
    Widget grid(List<String> ids) => _Grid(motion, ids, onTap: tapped.add);
    await show(tester, grid(const ['a', 'b', 'c', 'd']));
    await show(tester, grid(const ['d', 'a', 'b', 'c']));
    // Still painted in the old places.
    for (final id in ['a', 'b', 'c', 'd']) {
      await tester.tap(find.byKey(ValueKey('card $id')));
    }
    expect(tapped, ['a', 'b', 'c', 'd']);
    tapped.clear();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    // Halfway they cross: the one in front is the one that is hit.
    final order = ['d', 'a', 'b', 'c'];
    for (final id in order) {
      final center = tester.getCenter(find.byKey(ValueKey('card $id')));
      await tester.tapAt(center);
      expect(
        tapped.removeLast(),
        order.lastWhere(
          (other) => (at(tester, other) & _cell).contains(center),
        ),
      );
    }
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(50, 25));
    expect(tapped, ['d']);
  });

  testWidgets('a hidden page is sorted without a glide', (tester) async {
    final motion = HostListMotion();
    Widget page(List<String> ids, {required bool shown}) =>
        TickerMode(enabled: shown, child: _Grid(motion, ids));
    await show(tester, page(const ['a', 'b'], shown: false));
    await show(tester, page(const ['b', 'a'], shown: false));
    expect(at(tester, 'a'), const Offset(100, 0));
    await show(tester, page(const ['b', 'a'], shown: true));
    expect(at(tester, 'a'), const Offset(100, 0));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a new host fades in and the others make room', (tester) async {
    final motion = HostListMotion();
    await show(tester, _Grid(motion, const ['a', 'c']));
    await show(tester, _Grid(motion, const ['a', 'b', 'c']));
    expect(opacity(tester, 'b'), 0);
    expect(at(tester, 'a'), Offset.zero);
    expect(at(tester, 'c'), const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(opacity(tester, 'b'), 1);
    expect(at(tester, 'c'), const Offset(0, 50));
  });

  testWidgets('the same order, another list and a resize do not move', (
    tester,
  ) async {
    final motion = HostListMotion();
    await show(tester, _Grid(motion, const ['a', 'b', 'c', 'd']));
    await show(tester, _Grid(motion, const ['a', 'b', 'c', 'd']));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await show(tester, _Grid(motion, const ['c', 'a'], scope: 'text'));
    expect(at(tester, 'c'), Offset.zero);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await show(tester, _Grid(motion, const ['a', 'c'], columns: 1));
    expect(at(tester, 'a'), Offset.zero);
    expect(at(tester, 'c'), const Offset(0, 50));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a card from far away fades in beside its place', (tester) async {
    final motion = HostListMotion();
    final ids = [for (var i = 0; i < 80; i++) 'h$i'];
    await show(tester, _Grid(motion, ids));
    await show(tester, _Grid(motion, ids.reversed.toList()));
    expect(opacity(tester, 'h79'), 0);
    expect(at(tester, 'h79').dy, lessThan(_cell.height));
    await tester.pumpAndSettle();
    expect(at(tester, 'h79'), Offset.zero);

    // Scrolled into view later: already in place.
    await tester.drag(find.byType(GridView), const Offset(0, -600));
    await tester.pump();
    for (final card in tester.widgetList<Opacity>(find.byType(Opacity))) {
      expect(card.opacity, 1);
    }
  });

  testWidgets('without animations the order changes at once', (tester) async {
    final motion = HostListMotion();
    const media = MediaQueryData(size: Size(800, 600), disableAnimations: true);
    await show(tester, _Grid(motion, const ['a', 'b']), media: media);
    await show(tester, _Grid(motion, const ['b', 'a']), media: media);
    expect(at(tester, 'a'), const Offset(100, 0));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('rows move by their own height', (tester) async {
    final motion = HostListMotion();
    Widget rows(List<String> ids) {
      motion.arrange('', {
        for (final (index, id) in ids.indexed) id: index,
      }, const HostCellLayout.rows());
      return Column(
        children: [
          for (final id in ids)
            HostCardMotion(
              key: ValueKey(id),
              list: motion,
              id: id,
              child: SizedBox(key: ValueKey('card $id'), height: 40, width: 90),
            ),
        ],
      );
    }

    await show(tester, rows(const ['a', 'b', 'c']));
    final top = at(tester, 'a').dy;
    await show(tester, rows(const ['c', 'a', 'b']));
    expect(at(tester, 'c').dy, top + 80);
    expect(at(tester, 'a').dy, top);
    await tester.pumpAndSettle();
    expect(at(tester, 'c').dy, top);
  });
}
