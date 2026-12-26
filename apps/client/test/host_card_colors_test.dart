import 'dart:math' as math;

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/group_color_name.dart';
import 'package:aterm_client/ui/home_vault_switch.dart';
import 'package:aterm_client/ui/host_card_layout.dart';
import 'package:aterm_client/ui/ios_native/ios_hosts_tab.dart';
import 'package:aterm_client/ui/ios_native/ios_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('retired group colors display consistently in every picker', () {
    for (final old in [0x81C784, 0x4DB6AC, 0x00FF00, 0x4FC3F7]) {
      final display = groupDisplayColor(old);
      expect(groupColorOptions, isNot(contains(old)));
      expect(groupColorOptions, contains(display));
      expect(groupDisplayColor(display), display);
      final swatch = Color(0xFF000000 | display);
      expect(AppPalette.dark.groupSwatch(old), swatch);
      expect(resolveIosGroupColor(IosColors.light, old), swatch);
    }
    expect(groupDisplayColor(0x9955BB), 0x9955BB);
  });

  test('team badges avoid green even after the fixed colors run out', () {
    final colors = homeTeamColors(List.generate(80, (i) => 'vault-$i'));
    expect(colors.values.toSet(), hasLength(colors.length));
    for (final color in colors.values) {
      expect(HSLColor.fromColor(color).hue, isNot(inInclusiveRange(70, 185)));
    }
  });

  for (final accent in AppAccent.values) {
    for (final brightness in Brightness.values) {
      final p = AppPalette.resolve(accent, brightness);
      test('${accent.name} ${brightness.name} host and group details', () {
        final tones = {
          for (final protocol in HostProtocol.values)
            p.hostTone(
              HostRecord(
                id: 'id',
                name: 'host',
                address: 'host',
                protocol: protocol,
              ),
            ),
        };
        expect(tones, hasLength(HostProtocol.values.length));
        for (final color in [
          ...groupColorOptions,
          0xFFFFFF,
          0x111111,
          0x81C784,
          2,
        ]) {
          for (final bg in [
            p.surface,
            p.groupFill(color),
            p.tinted(p.hostBlue),
          ]) {
            final a = bg.computeLuminance() + .05;
            final b = p.groupForeground(color, bg).computeLuminance() + .05;
            expect(math.max(a, b) / math.min(a, b), greaterThanOrEqualTo(4.5));
          }
        }
      });
    }
  }
}
