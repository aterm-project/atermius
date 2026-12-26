import 'package:flutter/painting.dart';

import '../l10n/l10n.dart';

/// Shared by the account, local and iPhone editors. Keep an imported color
/// selectable, without adding a second entry for a retired swatch.
const groupColorOptions = [
  0,
  0x4FC3F7,
  0x8978F5,
  0xBA68C8,
  0xF47198,
  0xFF8A65,
  0xFFD54F,
];

/// Green and teal are retired. Only translate the displayed color, so an
/// unrelated edit to an existing group preserves its stored RGB value.
int groupDisplayColor(int value) {
  if (value < 0x10) return value;
  final rgb = value & 0xFFFFFF;
  final hsl = HSLColor.fromColor(Color(0xFF000000 | rgb));
  if (hsl.hue >= 70 && hsl.hue < 190) {
    return hsl.hue < 150 ? 0xF47198 : 0x8978F5;
  }
  return value;
}

/// The name of a group colour; a colour another client chose has none here,
/// and its swatch is shown beside this word instead of a code.
String groupColorName(AppLocalizations l10n, int color) => switch (color) {
  0x4FC3F7 => l10n.hostsColorBlue,
  0x8978F5 => l10n.themeAccentViolet,
  0xF47198 => l10n.themeAccentRose,
  0xFFD54F => l10n.hostsColorYellow,
  0xFF8A65 => l10n.hostsColorOrange,
  0xBA68C8 => l10n.hostsColorPurple,
  _ => l10n.hostsColorOther,
};
