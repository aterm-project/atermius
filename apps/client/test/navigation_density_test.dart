import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_density.dart';
import 'package:aterm_client/ui/app_menu.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/settings_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(TargetPlatform platform, Widget child) => MaterialApp(
  theme: buildAppTheme(platform: platform),
  localizationsDelegates: AppLocalizationSetup.delegates,
  supportedLocales: AppLocalizationSetup.locales,
  home: Scaffold(body: child),
);

SettingsScaffold _settings({String? selected}) => SettingsScaffold(
  sectionToOpen: selected,
  sections: [
    for (var i = 0; i < 17; i++)
      SettingsSection(
        id: '$i',
        title: i == 15 ? 'Account and device information' : 'Item $i',
        icon: Icons.tune,
        builder: (_) => Text('Page $i'),
      ),
  ],
);

void main() {
  final navigation = find.byKey(const ValueKey('settings_category_navigation'));
  Finder row(int i) => find.byKey(ValueKey('settings_category_$i'));

  testWidgets(
    'the settings column fits the window and reveals linked sections',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      await tester.pumpWidget(_app(TargetPlatform.windows, _settings()));
      await tester.pumpAndSettle();
      expect(tester.getSize(row(0)).height, 38);
      final width = tester.getSize(navigation).width;
      expect(width, inInclusiveRange(200, 272));
      await tester.binding.setSurfaceSize(const Size(1100, 490));
      await tester.pumpAndSettle();
      expect(tester.getSize(row(0)).height, 30);
      expect(tester.getSize(row(15)).height, greaterThan(30));
      SettingsScaffold.requestSection('16');
      await tester.pumpAndSettle();
      expect(find.text('Page 16'), findsOneWidget);
      expect(tester.getSize(navigation).width, width);
      expect(row(16).hitTestable(), findsOneWidget);
      expect(row(0).hitTestable(), findsNothing);
      await tester.drag(navigation, const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(row(0).hitTestable(), findsOneWidget);
      await tester.tap(row(0));
      await tester.pumpAndSettle();
      expect(find.text('Page 0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a tablet scrolls instead of shrinking category targets', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(TargetPlatform.android, _settings(selected: '16')),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(row(0)).height, greaterThanOrEqualTo(48));
    expect(row(16).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.android,
  ]) {
    testWidgets(
      '$platform lists and menus share a minimum and allow wrapping',
      (tester) async {
        final density = AppDensity.forPlatform(platform);
        await tester.pumpWidget(
          _app(
            platform,
            SizedBox(
              width: 320,
              child: Column(
                children: [
                  const ListTile(key: ValueKey('plain'), title: Text('Role')),
                  const ListTile(
                    key: ValueKey('multi'),
                    title: Text('Role'),
                    subtitle: Text('Read only'),
                  ),
                  PopupMenuButton<int>(
                    itemBuilder: (context) => [
                      appMenuItem(
                        context,
                        value: 0,
                        key: const ValueKey('menu'),
                        child: const Text('Edit'),
                      ),
                      appCheckedMenuItem(
                        context,
                        key: const ValueKey('checked'),
                        value: 1,
                        checked: true,
                        child: const Text('Name'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.tap(find.byType(PopupMenuButton<int>));
        await tester.pumpAndSettle();
        double height(String key) =>
            tester.getSize(find.byKey(ValueKey(key))).height;
        for (final key in ['plain', 'menu', 'checked']) {
          expect(height(key), density.menuItemHeight, reason: key);
        }
        expect(height('multi'), greaterThan(height('plain')));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
