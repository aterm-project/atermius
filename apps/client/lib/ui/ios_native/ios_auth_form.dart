import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../apple_hig.dart' show AppleHaptics;
import 'ios_native.dart';

/// The main action stays in the scroll view so long translated labels can wrap.
class IosAuthButton extends StatelessWidget {
  const IosAuthButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.destructive = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final colors = IosColors.of(context);
    final enabled = !busy && onPressed != null;
    final foreground = destructive ? Colors.white : colors.onTint;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: IosMetrics.sectionMargin),
      child: CupertinoButton(
        color: destructive ? colors.destructive : colors.tint,
        disabledColor: colors.fill,
        minimumSize: const Size(44, 50),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        borderRadius: BorderRadius.circular(28),
        onPressed: enabled
            ? () {
                AppleHaptics.light(context);
                onPressed!();
              }
            : null,
        child: busy
            ? Semantics(
                label: label,
                liveRegion: true,
                child: const CupertinoActivityIndicator(),
              )
            : Text(
                label,
                textAlign: TextAlign.center,
                style: IosType.headline.copyWith(
                  color: enabled ? foreground : colors.secondaryLabel,
                ),
              ),
      ),
    );
  }
}

class IosAuthMessage extends StatelessWidget {
  const IosAuthMessage(this.text, {super.key, this.error = false});

  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final colors = IosColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: IosType.subheadline.copyWith(
            color: error ? colors.destructive : colors.secondaryLabel,
          ),
        ),
      ),
    );
  }
}

/// Both recovery methods ask for the same credentials. Keep the fields in the
/// same order, with each method's own controller, key and validation.
class IosRecoveryFields extends StatelessWidget {
  const IosRecoveryFields({
    super.key,
    required this.username,
    required this.code,
    required this.password,
    required this.confirmation,
    this.deviceName,
    required this.onSubmit,
    this.busy = false,
  });

  final TextEditingController username;
  final TextEditingController code;
  final TextEditingController password;
  final TextEditingController confirmation;
  final TextEditingController? deviceName;
  final VoidCallback onSubmit;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final reset = deviceName == null;
    final prefix = reset ? 'reset' : 'account_recovery';
    return IosListSection(
      children: [
        IosTextFieldRow(
          fieldKey: ValueKey('${prefix}_username'),
          controller: username,
          label: l10n.emailOrUsername,
          autofocus: username.text.isEmpty,
          enabled: !busy,
          textInputAction: TextInputAction.next,
        ),
        IosTextFieldRow(
          fieldKey: ValueKey('${prefix}_code'),
          controller: code,
          label: reset ? l10n.resetCode : l10n.recoveryCode,
          autofocus: username.text.isNotEmpty,
          enabled: !busy,
          secret: true,
          textInputAction: TextInputAction.next,
        ),
        IosTextFieldRow(
          fieldKey: ValueKey('${prefix}_new_password'),
          controller: password,
          label: l10n.newMasterPassword12Characters,
          enabled: !busy,
          secret: true,
          textInputAction: TextInputAction.next,
        ),
        IosTextFieldRow(
          fieldKey: ValueKey(
            reset ? 'reset_confirmation' : 'account_recovery_confirm_password',
          ),
          controller: confirmation,
          label: l10n.confirmNewMasterPassword,
          enabled: !busy,
          secret: true,
          textInputAction: reset ? TextInputAction.go : TextInputAction.next,
          onSubmitted: reset && !busy ? (_) => onSubmit() : null,
        ),
        if (deviceName case final name?)
          IosTextFieldRow(
            controller: name,
            label: l10n.newDeviceName,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => onSubmit(),
          ),
      ],
    );
  }
}
