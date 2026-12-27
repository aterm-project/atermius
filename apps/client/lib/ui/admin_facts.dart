import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/l10n.dart';
import 'admin_table.dart';
import 'app_theme.dart';

String adminCount(int value) => NumberFormat.decimalPattern().format(value);

/// One fact of an admin card: its name, and its value in normal text.
class AdminLine extends StatelessWidget {
  const AdminLine({
    super.key,
    required this.label,
    required this.value,
    this.id = false,
  });
  final String label;
  final String value;

  /// An identifier, set in fixed pitch.
  final bool id;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        SizedBox(
          width: MediaQuery.sizeOf(context).width < 480 ? 112 : 180,
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: context.palette.muted),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            label: value,
            child: SelectableText(
              value,
              style: TextStyle(
                fontSize: 13,
                fontFamily: id ? 'monospace' : null,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// The email of an account whose username is something else.
String? adminSecondaryEmail(String username, String? email) =>
    email == username ? null : email;

/// A table's name cell, with the email under the username when there is one.
Widget adminNamesCell(BuildContext context, Widget name, String? email) =>
    email == null
    ? name
    : Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          name,
          const SizedBox(height: 2),
          adminCell(context, email, muted: true),
        ],
      );

/// An account's or a Vault's status as a small coloured label.
class AdminStatusPill extends StatelessWidget {
  const AdminStatusPill({required this.status, super.key});

  final String status;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final color = switch (status) {
      'active' => palette.lime,
      'disabled' => palette.red,
      _ => palette.muted,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        _adminAccountStatusLabel(context, status),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// Display label for an account's stable status id; unknown ids are shown
/// verbatim.
String _adminAccountStatusLabel(BuildContext context, String status) =>
    switch (status) {
      'active' => context.l10n.adminPanelAccountStatusActive,
      'disabled' => context.l10n.adminPanelAccountStatusDisabled,
      'deleting' => context.l10n.adminPanelAccountStatusDeleting,
      _ => status,
    };
