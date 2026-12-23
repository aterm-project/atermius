import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/l10n.dart';
import '../terminal/terminal_scrollback.dart';
import 'app_theme.dart';
import 'page_kit.dart';

/// Device-local "Scrollback" setting: how many lines each terminal opened
/// from now on keeps. Self-contained so both settings pages (cloud workspace
/// and local profile) embed it with a single line.
class TerminalScrollbackSetting extends StatelessWidget {
  const TerminalScrollbackSetting({this.controller, super.key});

  /// Defaults to the process-wide [TerminalScrollbackController.instance].
  final TerminalScrollbackController? controller;


  @override
  Widget build(BuildContext context) {
    final scrollback = controller ?? TerminalScrollbackController.instance;
    return ListenableBuilder(
      listenable: scrollback,
      builder: (context, _) {
        final l10n = context.l10n;
        final numbers = NumberFormat.decimalPattern(l10n.localeName);
        String label(int lines) {
          final count = numbers.format(lines);
          return lines == terminalScrollbackDefault
              ? l10n.terminalScrollbackLinesDefault(count)
              : l10n.terminalScrollbackLines(count);
        }

        return Column(
          key: const ValueKey('terminal_scrollback_setting'),
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.terminalScrollbackTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 10),
            WrappingDropdownField<int>(
              fieldKey: const ValueKey('terminal_scrollback_dropdown'),
              label: l10n.terminalScrollbackFieldLabel,
              value: scrollback.lines,
              choices: terminalScrollbackChoices,
              textOf: label,
              keyOf: (value) => ValueKey('terminal_scrollback_option_$value'),
              onChanged: (lines) {
                if (lines == null) return;
                unawaited(scrollback.select(lines));
              },
            ),
            if (scrollback.writeFailed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    l10n.syncSettingsPreferenceSaveFailed,
                    key: const ValueKey('terminal_scrollback_save_failed'),
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: context.palette.orange,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
