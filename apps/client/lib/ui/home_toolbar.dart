import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_density.dart';

const homeToolbarFontSize = 15.0;

/// Match the Vault scope track. On touch screens each segment needs a
/// full tap target inside the track's 3 dp inset on either side.
double homeToolbarHeight(BuildContext context) {
  final base = AppDensity.of(context).isCompact
      ? 36.0
      : kMinInteractiveDimension + 6;
  final fontSize = MediaQuery.textScalerOf(context).scale(homeToolbarFontSize);
  return math.max(base, (fontSize * 1.4).ceilToDouble() + 14);
}
