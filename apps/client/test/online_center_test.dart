import 'package:aterm_client/l10n/app_localizations.dart';
import 'package:aterm_client/ui/online_center.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final locale in ['en', 'zh', 'ja', 'ru']) {
    testWidgets(
      'Online settings validate quotas and preserve revision ($locale)',
      (tester) async {
        tester.view.physicalSize = const Size(390, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        const policy = <String, dynamic>{
          'revision': 9,
          'member_daily': 3,
          'instance_daily': 50,
          'lifetime_days': 7,
          'notice': 'Maintenance',
        };
        Map<String, dynamic>? saved;
        final labels = lookupAppLocalizations(Locale(locale));
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(locale),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    saved = await showDialog<Map<String, dynamic>>(
                      context: context,
                      builder: (_) =>
                          const OnlineSettingsDialog(settings: policy),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final save = find.widgetWithText(FilledButton, labels.save);
        Future<void> fill(String key, String value) async {
          final field = find.byKey(ValueKey(key));
          await tester.ensureVisible(field);
          await tester.enterText(field, value);
        }

        await fill('member_daily', '-1');
        await fill('instance_daily', '10001');
        await fill('lifetime_days', '0');
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.text(labels.onlineRange), findsNWidgets(3));
        expect(saved, isNull);
        await fill('member_daily', '0');
        await fill('instance_daily', '10');
        await fill('lifetime_days', '30');
        await tester.enterText(find.byType(TextFormField).last, '  Tonight  ');
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(saved, {
          'revision': 9,
          'member_daily': 0,
          'instance_daily': 10,
          'lifetime_days': 30,
          'notice': 'Tonight',
        });
      },
    );
  }
}
