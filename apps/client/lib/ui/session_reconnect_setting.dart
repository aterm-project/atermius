import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../terminal/session_reconnect_policy.dart';
import 'app_theme.dart';
import 'page_kit.dart';
import 'whole_words.dart';

/// A reconnect interval or time limit in words ("30 seconds", "2 minutes",
/// "No limit").
String sessionReconnectDurationLabel(AppLocalizations l10n, int seconds) =>
    seconds == sessionReconnectNoLimit
    ? l10n.sessionReconnectNoLimit
    : seconds % 60 == 0
    ? l10n.sessionReconnectMinutes(seconds ~/ 60)
    : l10n.sessionReconnectSeconds(seconds);

/// Device-local "Automatic reconnect" setting: whether dropped sessions are
/// reconnected without the user, how often and for how long. Self-contained so
/// both settings pages (cloud workspace and local profile) embed it with a
/// single line.
class SessionReconnectSetting extends StatelessWidget {
  const SessionReconnectSetting({this.controller, super.key});

  /// Defaults to the process-wide [SessionReconnectController.instance].
  final SessionReconnectController? controller;

  @override
  Widget build(BuildContext context) {
    final reconnect = controller ?? SessionReconnectController.instance;
    return ListenableBuilder(
      listenable: reconnect,
      builder: (context, _) {
        final l10n = context.l10n;
        final policy = reconnect.policy;
        String label(int seconds, int standard) {
          final text = sessionReconnectDurationLabel(l10n, seconds);
          return seconds == standard
              ? l10n.sessionReconnectChoiceDefault(text)
              : text;
        }

        return Column(
          key: const ValueKey('session_reconnect_setting'),
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.sessionReconnectTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            appSwitchListTile(
              context,
              key: const ValueKey('session_reconnect_switch'),
              contentPadding: EdgeInsets.zero,
              title: WholeWords(child: Text(l10n.sessionReconnectSwitch)),
              value: policy.automatic,
              onChanged: (value) => unawaited(reconnect.setAutomatic(value)),
            ),
            const SizedBox(height: 4),
            WrappingDropdownField<int>(
              fieldKey: const ValueKey('session_reconnect_interval_dropdown'),
              label: l10n.sessionReconnectIntervalLabel,
              value: policy.intervalSeconds,
              choices: sessionReconnectIntervalChoices,
              textOf: (seconds) => label(seconds, sessionReconnectIntervalDefault),
              keyOf: (value) =>
                  ValueKey('session_reconnect_interval_option_$value'),
              onChanged: policy.automatic
                  ? (seconds) {
                      if (seconds == null) return;
                      unawaited(reconnect.setIntervalSeconds(seconds));
                    }
                  : null,
            ),
            const SizedBox(height: 12),
            WrappingDropdownField<int>(
              fieldKey: const ValueKey('session_reconnect_limit_dropdown'),
              label: l10n.sessionReconnectLimitLabel,
              value: policy.limitSeconds,
              choices: sessionReconnectLimitChoices,
              textOf: (seconds) => label(seconds, sessionReconnectLimitDefault),
              keyOf: (value) =>
                  ValueKey('session_reconnect_limit_option_$value'),
              onChanged: policy.automatic
                  ? (seconds) {
                      if (seconds == null) return;
                      unawaited(reconnect.setLimitSeconds(seconds));
                    }
                  : null,
            ),
            if (reconnect.writeFailed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    l10n.syncSettingsPreferenceSaveFailed,
                    key: const ValueKey('session_reconnect_save_failed'),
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
