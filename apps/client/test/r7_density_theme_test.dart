import 'package:aterm_client/ui/app_density.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(
  Widget child, {
  required TargetPlatform platform,
  double textScale = 1,
  Locale locale = const Locale('en'),
}) {
  return MaterialApp(
    theme: buildAppTheme(
      locale: locale,
      platform: platform,
    ).copyWith(platform: platform),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(1280, 800),
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  testWidgets('Windows theme adds one point to compact chrome', (tester) async {
    late ThemeData theme;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            theme = Theme.of(context);
            return const SizedBox();
          },
        ),
        platform: TargetPlatform.windows,
      ),
    );
    final density = AppDensity.of(tester.element(find.byType(SizedBox)));
    expect(density.profile, AppDensityProfile.windows);
    final text = theme.textTheme;
    expect(text.bodyLarge!.fontSize, 15.5);
    expect(text.bodyMedium!.fontSize, 14);
    expect(text.titleLarge!.fontSize, 20);
    expect(text.headlineSmall!.fontSize, 22);
    // M3 line-height ratios survive (no clipped CJK/Cyrillic ascenders).
    expect(text.bodyLarge!.height, greaterThanOrEqualTo(1.2));
    expect(text.titleLarge!.height, greaterThanOrEqualTo(1.2));
    expect(theme.iconTheme.size, 21);
    expect(
      theme.inputDecorationTheme.contentPadding,
      const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
    );
    expect(theme.dialogTheme.titleTextStyle!.fontSize, 20);
  });

  // Fields stand beside each other in forms, so their text shares one line.
  testWidgets('a field with an icon puts its text where others do', (
    tester,
  ) async {
    Widget field(String key, {String? label, Widget? icon}) => TextField(
      key: ValueKey(key),
      controller: TextEditingController(text: 'edge'),
      textAlignVertical: icon == null ? null : TextAlignVertical.center,
      decoration: InputDecoration(labelText: label, prefixIcon: icon),
    );
    Widget dropdown(String key, {String? label, Widget? icon}) => Builder(
      builder: (context) => DropdownButtonFormField<int>(
        key: ValueKey(key),
        initialValue: 1,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: icon,
          prefixIconConstraints: icon == null
              ? null
              : dropdownIconConstraints(context),
        ),
        items: const [DropdownMenuItem(value: 1, child: Text('edge'))],
        onChanged: (_) {},
      ),
    );
    const icon = Icon(Icons.search);
    for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
      await tester.pumpWidget(
        _app(
          ListView(
            children: [
              field('label', label: 'Name'),
              field('label_icon', label: 'Name', icon: icon),
              field('lone'),
              field('lone_icon', icon: icon),
              dropdown('drop_label', label: 'Name'),
              dropdown('drop_label_icon', label: 'Name', icon: icon),
              dropdown('drop_lone'),
              dropdown('drop_lone_icon', icon: icon),
            ],
          ),
          platform: platform,
        ),
      );
      double center(String key) {
        final box = find.byKey(ValueKey(key));
        final text = find.descendant(
          of: box,
          matching: key.startsWith('drop')
              ? find.text('edge')
              : find.byType(EditableText),
        );
        expect(tester.getSize(box).height, greaterThanOrEqualTo(48));
        return tester.getCenter(text).dy - tester.getTopLeft(box).dy;
      }

      for (final key in ['label', 'lone', 'drop_label', 'drop_lone']) {
        expect(
          center('${key}_icon'),
          closeTo(center(key), .6),
          reason: '$platform $key',
        );
      }
      expect(center('lone'), closeTo(24, .6), reason: '$platform');
    }
  });

  testWidgets('touch keeps 48dp hit targets while glyphs shrink', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(
        IconButton(
          key: const Key('btn'),
          onPressed: () => taps++,
          icon: const Icon(Icons.add),
        ),
        platform: TargetPlatform.android,
      ),
    );
    final box = tester.getSize(find.byKey(const Key('btn')));
    expect(box.width, greaterThanOrEqualTo(48));
    expect(box.height, greaterThanOrEqualTo(48));
    expect(tester.getSize(find.byIcon(Icons.add)).width, 22);
    // Tap near the hit-box edge still lands.
    final rect = tester.getRect(find.byKey(const Key('btn')));
    await tester.tapAt(rect.topLeft + const Offset(2, 2));
    expect(taps, 1);
  });

  testWidgets('user text scaling is not overridden by density', (tester) async {
    Future<Size> measure(double scale) async {
      await tester.pumpWidget(
        _app(
          const Text('Hosts', key: Key('t')),
          platform: TargetPlatform.windows,
          textScale: scale,
        ),
      );
      return tester.getSize(find.byKey(const Key('t')));
    }

    final normal = await measure(1);
    final large = await measure(1.5);
    expect(large.height, closeTo(normal.height * 1.5, 1.0));
    expect(large.width, closeTo(normal.width * 1.5, 1.0));
  });
}
