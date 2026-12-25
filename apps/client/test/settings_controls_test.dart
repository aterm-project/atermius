import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/settings_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [560.0, 300.0, 240.0]) {
    testWidgets('actions and choices align at $width', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: width,
              child: Column(
                children: [
                  SettingsActions(
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('add'),
                        onPressed: () {},
                        icon: const Icon(Icons.add),
                        label: const Text('Add member'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('invite'),
                        onPressed: () {},
                        child: const Text('Invite'),
                      ),
                    ],
                  ),
                  SettingsSegments<int>(
                    value: 0,
                    onChanged: (_) {},
                    options: const [
                      (
                        value: 0,
                        key: ValueKey('members'),
                        label: 'Members 123',
                        icon: null,
                      ),
                      (
                        value: 1,
                        key: ValueKey('teams'),
                        label: 'Teams 4',
                        icon: null,
                      ),
                      (
                        value: 2,
                        key: ValueKey('vaults'),
                        label: 'Vaults 0',
                        icon: null,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      Rect bounds(String key) => tester.getRect(find.byKey(ValueKey(key)));
      final add = bounds('add');
      final invite = bounds('invite');
      expect(add.width, invite.width);
      if (width >= 300) {
        expect(add.height, invite.height);
        expect(add.top, invite.top);
        expect(invite.left, greaterThan(add.right));
      } else {
        expect(add.width, width);
        expect(invite.top, greaterThan(add.bottom));
      }
      for (final name in ['teams', 'vaults']) {
        expect(bounds(name).width, closeTo(bounds('members').width, .01));
        expect(bounds(name).top, bounds('members').top);
        expect(bounds(name).height, bounds('members').height);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'navigation, external links and disclosures show different cues',
    (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Column(
              children: [
                SettingsLink(
                  label: 'Security',
                  icon: Icons.shield,
                  onTap: () => tapped = true,
                ),
                SettingsLink(
                  label: 'Downloads',
                  icon: Icons.download,
                  onTap: () {},
                  external: true,
                ),
                SettingsLink(
                  label: 'Sessions',
                  icon: Icons.devices,
                  onTap: () {},
                  expanded: false,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      expect(tapped, isTrue);
      expect(find.byIcon(Icons.arrow_outward_rounded), findsOneWidget);
      expect(find.byIcon(Icons.expand_more_rounded), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    },
  );
}
