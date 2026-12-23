import '../l10n/l10n.dart';

/// The name of a group colour; a colour another client chose has none here,
/// and its swatch is shown beside this word instead of a code.
String groupColorName(AppLocalizations l10n, int color) => switch (color) {
  0x4FC3F7 => l10n.hostsColorBlue,
  0x4DB6AC => l10n.hostsColorTeal,
  0x81C784 => l10n.hostsColorGreen,
  0xFFD54F => l10n.hostsColorYellow,
  0xFF8A65 => l10n.hostsColorOrange,
  0xBA68C8 => l10n.hostsColorPurple,
  _ => l10n.hostsColorOther,
};
