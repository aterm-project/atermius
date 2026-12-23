import 'package:aterm_client/ui/host_card_layout.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a card text shows itself whole on hover only when cut', (
    tester,
  ) async {
    const long = 'a-very-long-host-name-that-does-not-fit.internal.example';
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: SizedBox(
            width: 120,
            // The grid of Home asks for intrinsic heights.
            child: IntrinsicHeight(
              child: Column(
                children: [HostCardText(long), HostCardText('db')],
              ),
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);

    await mouse.moveTo(tester.getCenter(find.text('db')));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('db'), findsOneWidget);

    await mouse.moveTo(tester.getCenter(find.text(long)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(long), findsNWidgets(2));
  });
}
