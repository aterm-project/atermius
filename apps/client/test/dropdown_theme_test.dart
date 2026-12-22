import 'package:aterm_client/ui/app_density.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return ((x > y ? x : y) + .05) / ((x > y ? y : x) + .05);
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('${brightness.name}: an opened list looks like a menu and a '
        'chosen row stays readable', (tester) async {
      final theme = buildAppTheme(brightness: brightness);
      final palette = theme.extension<AppPalette>()!;
      expect(theme.canvasColor, theme.popupMenuTheme.color);
      expect(
        _contrast(theme.listTileTheme.selectedColor!, palette.accentContainer),
        greaterThanOrEqualTo(4.5),
      );
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (value) {
              context = value;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(
        dropdownRadius(context),
        BorderRadius.circular(AppDensity.of(context).radiusMd),
      );
    });
  }
}
