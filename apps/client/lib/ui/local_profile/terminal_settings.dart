import 'package:flutter/material.dart';

import '../../domain/vault_preference.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../settings_scaffold.dart';
import '../terminal_keyword_highlight_settings.dart';
import '../terminal_palette_picker.dart';
import '../terminal_scrollback_setting.dart';
import '../terminal_shortcut_editor.dart';

/// A read failure disables edits in every category until a retry succeeds.
class LocalPreferenceError extends StatelessWidget {
  const LocalPreferenceError({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 12),
      Semantics(
        liveRegion: true,
        child: Text(
          message,
          key: const ValueKey('local_preference_load_error'),
          style: TextStyle(color: context.palette.orange),
        ),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const ValueKey('local_preference_retry'),
          onPressed: onRetry,
          icon: const Icon(Icons.refresh),
          label: Text(context.l10n.retryReading),
        ),
      ),
    ],
  );
}

typedef LocalPreferenceEdit<T> = ({
  T value,
  ValueChanged<T>? onChanged,
  VoidCallback? onSave,
});

class LocalTerminalSettings extends StatelessWidget {
  const LocalTerminalSettings({
    super.key,
    required this.error,
    required this.fontSize,
    required this.theme,
    required this.savedTheme,
  });

  final LocalPreferenceError? error;
  final LocalPreferenceEdit<int> fontSize;
  final LocalPreferenceEdit<VaultTerminalThemeChoice> theme;
  final VaultTerminalThemeChoice savedTheme;

  @override
  Widget build(BuildContext context) => SettingsCards(
    children: [
      if (error case final error?) SettingsCard(child: error),
      SettingsCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.terminalFontSize,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_terminal_font_size_dropdown'),
              initialValue: fontSize.value,
              decoration: InputDecoration(
                labelText: context.l10n.terminalFontSize2,
              ),
              items:
                  (VaultPreferenceRecord.supportedTerminalFontSizes.toList()
                        ..sort())
                      .map(
                        (size) => DropdownMenuItem<int>(
                          value: size,
                          child: Text('$size px'),
                        ),
                      )
                      .toList(growable: false),
              onChanged: fontSize.onChanged == null
                  ? null
                  : (value) {
                      if (value != null) fontSize.onChanged!(value);
                    },
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey('local_terminal_font_size_save'),
                onPressed: fontSize.onSave,
                icon: const Icon(Icons.save_outlined),
                label: Text(context.l10n.saveTerminalFontSize),
              ),
            ),
            const SizedBox(height: 18),
          ],
        ),
      ),
      SettingsCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.terminalTheme,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            TerminalSyncedThemeSelector(
              key: const ValueKey('local_terminal_theme_dropdown'),
              selected: theme.value,
              persisted: savedTheme,
              onSelected: theme.onChanged,
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey('local_terminal_theme_save'),
                onPressed: theme.onSave,
                icon: const Icon(Icons.save_outlined),
                label: Text(context.l10n.saveTerminalTheme),
              ),
            ),
            const SizedBox(height: 18),
          ],
        ),
      ),
      SettingsCard(child: TerminalPaletteGallery(synced: savedTheme)),
      const SettingsCard(child: TerminalScrollbackSetting()),
      SettingsCard(
        semanticContainer: false,
        child: TerminalKeywordHighlightSettings(synced: savedTheme),
      ),
    ],
  );
}

class LocalShortcutSettings extends StatelessWidget {
  const LocalShortcutSettings({
    super.key,
    required this.error,
    required this.controllers,
    required this.valid,
    required this.onChanged,
    required this.onSave,
    required this.onRestore,
  });

  final LocalPreferenceError? error;
  final Map<TerminalShortcutAction, TextEditingController> controllers;
  final bool valid;
  final VoidCallback? onChanged;
  final VoidCallback? onSave;
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) => SettingsCards(
    children: [
      if (error case final error?) SettingsCard(child: error),
      SettingsCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.terminalShortcuts,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(context.l10n.useTheModAltAndShift),
            const SizedBox(height: 8),
            TerminalShortcutEditor(
              controllers: controllers,
              fieldKey: (action) =>
                  ValueKey('local_terminal_shortcut_${action.name}'),
              enabled: onChanged != null,
              onChanged: () => onChanged?.call(),
            ),
            const SizedBox(height: 8),
            if (!valid)
              Text(
                context.l10n.invalidShortcutUseSupportedLetterDigit,
                key: const ValueKey(
                  'local_terminal_shortcuts_validation_error',
                ),
                style: TextStyle(color: context.palette.red),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('local_terminal_shortcuts_save'),
                  onPressed: valid ? onSave : null,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(context.l10n.saveShortcuts),
                ),
                TextButton.icon(
                  key: const ValueKey(
                    'local_terminal_shortcuts_restore_defaults',
                  ),
                  onPressed: onRestore,
                  icon: const Icon(Icons.restart_alt),
                  label: Text(context.l10n.restoreDefaultShortcuts),
                ),
              ],
            ),
          ],
        ),
      ),
    ],
  );
}
