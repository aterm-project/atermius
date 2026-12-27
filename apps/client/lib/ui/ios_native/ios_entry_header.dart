import 'package:flutter/cupertino.dart' show CupertinoPageScaffold;
import 'package:flutter/material.dart';

import 'ios_icons.dart';
import 'ios_list.dart' show IosGroupedBackground;
import 'ios_tokens.dart';

/// Keep the action above the scrollable content, including on a short phone.
/// The child owns the bottom safe area.
class IosEntryLayout extends StatelessWidget {
  const IosEntryLayout({
    super.key,
    required this.action,
    required this.child,
    this.resizeToAvoidBottomInset = false,
  });

  final Widget action;
  final Widget child;

  /// Set for forms. Embedded pages such as the lock screen resize themselves.
  final bool resizeToAvoidBottomInset;

  @override
  Widget build(BuildContext context) => CupertinoPageScaffold(
    backgroundColor: IosColors.of(context).groupedBackground,
    resizeToAvoidBottomInset: resizeToAvoidBottomInset,
    child: IosGroupedBackground(
      child: DefaultTextStyle(
        style: IosType.body.copyWith(color: IosColors.of(context).label),
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 16, top: 4),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: action,
                ),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Shared identity block for workspace selection and all account steps.
class IosEntryHeader extends StatelessWidget {
  const IosEntryHeader({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    final compact = MediaQuery.sizeOf(context).height < 640;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        children: [
          IosIconTile(
            icon: icon,
            color: c.tint,
            glyphColor: c.onTint,
            size: compact ? 48 : 64,
            glyphSize: compact ? 24 : 30,
          ),
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: IosType.title2.copyWith(color: c.label),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: IosType.subheadline.copyWith(color: c.secondaryLabel),
          ),
        ],
      ),
    );
  }
}
