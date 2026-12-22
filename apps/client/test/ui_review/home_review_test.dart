// Screenshots and automatic findings of the Home page; see support.dart.
import 'package:aterm_client/ui/app_shell.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  for (final variant in uiVariants) {
    testWidgets('home ${variant.name}', (tester) async {
      final (app, database) = await reviewController();
      final found = await reviewUi(
        tester,
        name: 'home',
        variant: variant,
        home: () => AppShell(controller: app),
      );
      app.dispose();
      await database.close();
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}
