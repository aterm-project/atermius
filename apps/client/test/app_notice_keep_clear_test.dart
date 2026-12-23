import 'package:aterm_client/ui/app_notice.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<double> noticeTop(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext context;
    var header = true;
    late StateSetter setState;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: StatefulBuilder(
          builder: (c, set) {
            context = c;
            setState = set;
            return Align(
              alignment: Alignment.topCenter,
              child: header
                  ? const Padding(
                      padding: EdgeInsets.only(top: 100),
                      child: AppNoticeKeepClear(
                        child: SizedBox(height: 40, width: 300),
                      ),
                    )
                  : const SizedBox.shrink(),
            );
          },
        ),
      ),
    );
    AppNotices.of(context).show('Connected');
    await tester.pumpAndSettle();
    final top = tester.getTopLeft(find.byType(AppNoticeCard)).dy;
    // Without the header the notice returns to its usual place.
    setState(() => header = false);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(AppNoticeCard)).dy, lessThan(100));
    AppNotices.of(context).clear();
    await tester.pumpAndSettle();
    return top;
  }

  testWidgets('a notice starts below marked controls on a narrow window', (
    tester,
  ) async {
    expect(await noticeTop(tester, const Size(360, 720)), 148);
  });

  testWidgets('a wide window keeps the notice position', (tester) async {
    expect(await noticeTop(tester, const Size(1200, 800)), lessThan(100));
  });
}
