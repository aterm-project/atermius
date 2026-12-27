import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Material, MaterialType;

import 'ios_tokens.dart';

/// The SSH host key question on iPhone.
///
/// A `CupertinoAlertDialog` scrolls its buttons once the text is long, and on a
/// small phone with large text the second button was below the fold. Here only
/// the text scrolls; both answers stay on screen, and rejecting is the
/// prominent, default one.
class IosHostKeyReview extends StatelessWidget {
  const IosHostKeyReview({
    super.key,
    required this.title,
    required this.message,
    required this.rejectLabel,
    required this.approveLabel,
    required this.onAnswer,
    this.details,
    this.destructive = false,
    this.rejectKey,
    this.approveKey,
  });

  final String title;
  final String message;
  final Widget? details;
  final String rejectLabel;
  final String approveLabel;
  final ValueChanged<bool> onAnswer;

  /// Trusting is a step back from an earlier revocation.
  final bool destructive;
  final Key? rejectKey;
  final Key? approveKey;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    Widget button(
      Key? key,
      String label,
      bool approved, {
      Color? fill,
      required Color color,
    }) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: CupertinoButton(
        key: key,
        color: fill,
        minimumSize: const Size.fromHeight(44),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        borderRadius: BorderRadius.circular(14),
        onPressed: () => onAnswer(approved),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: IosType.headline.copyWith(color: color),
        ),
      ),
    );
    // Also shown as a dialog, where no Material text style is above it.
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: c.cell,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(IosMetrics.groupRadius),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Flexible(
                      child: CupertinoScrollbar(
                        child: SingleChildScrollView(
                          primary: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                title,
                                textAlign: TextAlign.center,
                                style: IosType.headline.copyWith(
                                  color: c.label,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                message,
                                textAlign: TextAlign.center,
                                style: IosType.footnote.copyWith(
                                  color: c.label,
                                ),
                              ),
                              ?details,
                            ],
                          ),
                        ),
                      ),
                    ),
                    button(
                      approveKey,
                      approveLabel,
                      true,
                      color: destructive ? c.destructive : c.tint,
                    ),
                    button(
                      rejectKey,
                      rejectLabel,
                      false,
                      fill: c.tint,
                      color: c.onTint,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }
}
