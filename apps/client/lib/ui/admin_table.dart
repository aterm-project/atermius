/// The one look of the admin console's lists: a card with its title and
/// actions, a table whose rows open a panel on the right, and one pager.
library;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'admin_reauth.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'surfaces.dart';

/// A date as the language on screen writes it, in local time.
String adminDate(BuildContext context, DateTime value, {bool time = false}) {
  final format = DateFormat.yMMMd(
    Localizations.localeOf(context).toString(),
  );
  if (time) format.add_Hm();
  return format.format(value.toLocal());
}

/// A size short enough for a column.
String adminBytes(int value) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var amount = value.toDouble();
  var unit = 0;
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;
    unit++;
  }
  return '${unit == 0 ? value : amount.toStringAsFixed(1)} ${units[unit]}';
}

class AdminCard extends StatelessWidget {
  const AdminCard({
    required this.title,
    required this.children,
    this.actions = const [],
    this.primary,
    super.key,
  });

  final String title;

  /// Small buttons beside the title.
  final List<Widget> actions;

  /// A labelled button: beside the title, or below it on a narrow card.
  final Widget? primary;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(17),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 460;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (!narrow) ?primary,
                  ...actions,
                ],
              ),
              if (narrow) ?primary,
              ...children,
            ],
          );
        },
      ),
    ),
  );
}

/// The refresh button of a list's heading.
class AdminRefreshButton extends StatelessWidget {
  const AdminRefreshButton({
    required this.tooltip,
    required this.busy,
    required this.onPressed,
    super.key,
  });

  final String tooltip;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: busy ? null : onPressed,
    icon: busy
        ? const SizedBox(
            width: 17,
            height: 17,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.refresh_rounded),
  );
}

class AdminColumn {
  const AdminColumn(this.label, {this.width, this.flex = 1});

  final String label;

  /// A fixed width; without one the column shares the rest by [flex].
  final double? width;
  final int flex;
}

class AdminRow {
  const AdminRow({
    required this.key,
    required this.cells,
    required this.compact,
    this.onTap,
    this.open = false,
    this.action,
  });

  final Key key;

  /// One per column.
  final List<Widget> cells;

  /// The same row as lines, for a narrow window.
  final List<Widget> compact;
  final VoidCallback? onTap;
  final bool open;

  /// A button of its own at the end of the row.
  final Widget? action;
}

class AdminTable extends StatelessWidget {
  const AdminTable({
    required this.columns,
    required this.rows,
    this.compactBelow = 620,
    super.key,
  });

  final List<AdminColumn> columns;
  final List<AdminRow> rows;
  final double compactBelow;

  static const _chevronWidth = 22.0;
  static const _actionWidth = 40.0;

  Widget _sized(AdminColumn column, Widget child) => column.width != null
      ? SizedBox(width: column.width, child: child)
      : Expanded(flex: column.flex, child: child);

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    final head = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: palette.muted,
    );
    final hasAction = rows.any((row) => row.action != null);
    final opens = rows.any((row) => row.onTap != null);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < compactBelow;
        return Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: palette.blockFill(SurfaceScope.depthOf(context) + 1),
            borderRadius: BorderRadius.circular(
              SurfaceScope.concentric(
                context,
                fallback: density.radiusLg,
                floor: density.radiusMd,
              ),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact)
                  Container(
                    color: palette.surfaceSoft,
                    padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
                    child: Row(
                      children: [
                        for (final column in columns)
                          _sized(
                            column,
                            Text(
                              column.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: head,
                            ),
                          ),
                        if (hasAction) const SizedBox(width: _actionWidth),
                        if (opens) const SizedBox(width: _chevronWidth),
                      ],
                    ),
                  ),
                for (final (index, row) in rows.indexed) ...[
                  if (index > 0) const Divider(height: 1, thickness: 1),
                  _row(context, row, compact, hasAction, opens),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _row(
    BuildContext context,
    AdminRow row,
    bool compact,
    bool hasAction,
    bool opens,
  ) {
    final palette = context.palette;
    final content = Container(
      color: row.open ? palette.lime.withValues(alpha: .14) : null,
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
      child: Row(
        children: [
          if (compact)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: row.compact,
              ),
            )
          else
            for (final (i, cell) in row.cells.indexed)
              _sized(
                columns[i],
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Align(alignment: Alignment.centerLeft, child: cell),
                ),
              ),
          if (row.action != null)
            SizedBox(width: _actionWidth, child: row.action)
          else if (hasAction && !compact)
            const SizedBox(width: _actionWidth),
          if (opens)
            SizedBox(
              width: _chevronWidth,
              child: row.onTap == null
                  ? null
                  : Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: palette.muted,
                    ),
            ),
        ],
      ),
    );
    final tappable = InkWell(onTap: row.onTap, child: content);
    // One node per row: a button named after what it holds. A row with a
    // button of its own keeps the two apart.
    return row.action == null
        ? MergeSemantics(key: row.key, child: tappable)
        : KeyedSubtree(key: row.key, child: tappable);
  }
}

/// The text styles of a table's cells.
Text adminCellTitle(String text) => Text(
  text,
  maxLines: 1,
  softWrap: false,
  overflow: TextOverflow.ellipsis,
  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
);

Widget adminCell(BuildContext context, String text, {bool muted = false}) =>
    Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        color: muted ? context.palette.muted : null,
      ),
    );

/// Previous and next, only when there is another page.
class AdminPager extends StatelessWidget {
  const AdminPager({
    required this.onPrevious,
    required this.onNext,
    required this.hasPrevious,
    required this.hasNext,
    this.previousLabel,
    this.nextLabel,
    this.label,
    super.key,
  });

  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final bool hasPrevious;
  final bool hasNext;
  final String? previousLabel;
  final String? nextLabel;

  /// Where one is, when no line above the table says it.
  final String? label;

  @override
  Widget build(BuildContext context) {
    if (!hasPrevious && !hasNext) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (label case final label?)
            Text(
              label,
              style: TextStyle(fontSize: 12, color: context.palette.muted),
            ),
          OutlinedButton.icon(
            onPressed: hasPrevious ? onPrevious : null,
            icon: const Icon(Icons.chevron_left_rounded),
            label: Text(previousLabel ?? context.l10n.previous),
          ),
          OutlinedButton.icon(
            onPressed: hasNext ? onNext : null,
            icon: const Icon(Icons.chevron_right_rounded),
            label: Text(nextLabel ?? context.l10n.next),
          ),
        ],
      ),
    );
  }
}

/// One fact in a details panel: its name above, its value below.
class AdminField extends StatelessWidget {
  const AdminField(this.label, this.value, {this.id = false, super.key});

  final String label;
  final String value;

  /// An identifier, set in fixed pitch.
  final bool id;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 11, color: context.palette.muted),
        ),
        const SizedBox(height: 2),
        Semantics(
          label: value,
          child: SelectableText(
            value,
            style: TextStyle(fontSize: 13, fontFamily: id ? 'monospace' : null),
          ),
        ),
      ],
    ),
  );
}

/// [showAdminSideSheet] whose content follows the controller.
Future<void> showAdminDetails({
  required BuildContext context,
  required AppController app,
  required String title,
  required WidgetBuilder builder,
  bool Function()? allowed,
}) => showAdminSideSheet(
  context: context,
  app: app,
  title: title,
  allowed: allowed,
  builder: (_) => ListenableBuilder(
    listenable: app,
    builder: (context, _) => builder(context),
  ),
);
