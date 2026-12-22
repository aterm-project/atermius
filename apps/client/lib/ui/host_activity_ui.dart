// What a Host card, the Host's properties and the connect path show of
// `host_activity_v1`: who else is connected, and maintenance.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../cloud/host_activity.dart';
import '../cloud/host_activity_note.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';

/// "14:05", with the date when it is not today.
String hostUseTime(BuildContext context, DateTime time) {
  final local = time.toLocal(), now = clock.now();
  final material = MaterialLocalizations.of(context);
  final clockText = material.formatTimeOfDay(
    TimeOfDay.fromDateTime(local),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return local.year == now.year &&
          local.month == now.month &&
          local.day == now.day
      ? clockText
      : '${material.formatShortMonthDay(local)} $clockText';
}

String _maintenanceText(BuildContext context, HostMaintenance mark) => [
  context.l10n.hostUseMaintenanceBy(
    mark.setBy,
    hostUseTime(context, mark.until),
  ),
  if (mark.note case final note? when note.isNotEmpty) note,
].join('\n');

/// Keeps the current Vault's activity polled while [child] is on screen.
class HostActivityWatch extends StatefulWidget {
  const HostActivityWatch({
    super.key,
    required this.service,
    required this.child,
  });

  final HostActivityService service;
  final Widget child;

  @override
  State<HostActivityWatch> createState() => _HostActivityWatchState();
}

class _HostActivityWatchState extends State<HostActivityWatch> {
  VoidCallback? _release;
  HostActivityService? _watched;

  void _follow() {
    // A page kept offstage is not on screen.
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && identical(_watched, widget.service)) return;
    _release?.call();
    _release = null;
    _watched = null;
    if (visible) {
      _watched = widget.service;
      _release = widget.service.watch();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(HostActivityWatch oldWidget) {
    super.didUpdateWidget(oldWidget);
    _follow();
  }

  @override
  void dispose() {
    _release?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The compact sign on a Host card; nothing when nobody else is connected
/// and no maintenance is set.
class HostActivitySign extends StatelessWidget {
  const HostActivitySign({
    super.key,
    required this.hostId,
    this.people = const [],
    this.maintenance,
  });

  final String hostId;
  final List<HostUsePerson> people;
  final HostMaintenance? maintenance;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final mark = maintenance;
    if (people.isEmpty && mark == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (mark != null)
            Tooltip(
              key: ValueKey('host-maintenance-$hostId'),
              message: _maintenanceText(context, mark),
              child: Semantics(
                label:
                    '${context.l10n.hostUseMaintenance}: '
                    '${_maintenanceText(context, mark)}',
                child: Icon(
                  Icons.build_outlined,
                  size: 15,
                  color: palette.orange,
                ),
              ),
            ),
          if (mark != null && people.isNotEmpty) const SizedBox(width: 4),
          if (people.isNotEmpty)
            Tooltip(
              key: ValueKey('host-in-use-$hostId'),
              message: [
                for (final person in people)
                  context.l10n.hostUsePerson(
                    person.username,
                    hostUseTime(context, person.since),
                  ),
              ].join('\n'),
              child: Semantics(
                label:
                    '${context.l10n.hostUseInUse}: '
                    '${people.map((person) => person.username).join(', ')}',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.person, size: 15, color: palette.teal),
                    if (people.length > 1)
                      Text(
                        '${people.length}',
                        style: TextStyle(fontSize: 11, color: palette.teal),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Rows of the Host's properties.
Map<String, String> hostActivityRows(
  BuildContext context,
  HostActivityService service,
  String hostId,
) {
  final people = service.othersOn(hostId);
  final mark = service.maintenanceOn(hostId);
  return {
    if (people.isNotEmpty)
      context.l10n.hostUseInUse: [
        for (final person in people)
          context.l10n.hostUsePerson(
            person.username,
            hostUseTime(context, person.since),
          ),
      ].join('\n'),
    if (mark != null)
      context.l10n.hostUseMaintenance: _maintenanceText(context, mark),
  };
}

/// Asked in the active pane before connecting to a Host under somebody else's
/// maintenance.
Future<bool> confirmHostMaintenance(
  BuildContext context,
  HostRecord host,
  HostMaintenance mark,
) async =>
    await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('host-maintenance-confirm'),
        title: Text('${context.l10n.hostUseMaintenance} · ${host.name}'),
        content: Text(_maintenanceText(context, mark)),
        actions: [
          TextButton(
            key: const ValueKey('host-maintenance-cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('host-maintenance-connect'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.hostUseConnectAnyway),
          ),
        ],
      ),
    ) ==
    true;

const _durations = [
  Duration(minutes: 30),
  Duration(hours: 1),
  Duration(hours: 4),
  Duration(days: 1),
  Duration(days: 7),
];

/// Sets, replaces or ends the maintenance mark of [host] (editors and owners).
Future<void> showHostMaintenanceDialog(
  BuildContext context,
  AppController app,
  HostRecord host,
) => showAppDialog<void>(
  context: context,
  builder: (context) => _MaintenanceDialog(app: app, host: host),
);

class _MaintenanceDialog extends StatefulWidget {
  const _MaintenanceDialog({required this.app, required this.host});

  final AppController app;
  final HostRecord host;

  @override
  State<_MaintenanceDialog> createState() => _MaintenanceDialogState();
}

class _MaintenanceDialogState extends State<_MaintenanceDialog> {
  late final HostActivityService _service = widget.app.hostActivity;
  late final HostMaintenance? _current = _service.maintenanceOn(widget.host.id);
  late final _note = TextEditingController(text: _current?.note ?? '');
  late final String _vault;
  Duration _duration = _durations[1];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _vault = widget.app.currentVaultId;
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    // Another Vault was selected behind the dialog.
    if (widget.app.currentVaultId != _vault) {
      Navigator.pop(context);
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppNotices.of(
        context,
      ).show(widget.app.friendlyError(error), tone: AppNoticeTone.error);
    }
  }

  String _label(Duration duration) => duration.inDays > 0
      ? context.l10n.hostUseDays(duration.inDays)
      : duration.inHours > 0
      ? context.l10n.hostUseHours(duration.inHours)
      : context.l10n.hostUseMinutes(duration.inMinutes);

  @override
  Widget build(BuildContext context) {
    final current = _current;
    return AlertDialog(
      title: Text('${context.l10n.hostUseMaintenance} · ${widget.host.name}'),
      content: SizedBox(
        width: appDialogWidth(context, 360),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (current != null) ...[
                Text(
                  context.l10n.hostUseMaintenanceBy(
                    current.setBy,
                    hostUseTime(context, current.until),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Text(context.l10n.hostUseDuration),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final duration in _durations)
                    ChoiceChip(
                      key: ValueKey(
                        'host-maintenance-for-${duration.inMinutes}',
                      ),
                      label: Text(_label(duration)),
                      selected: _duration == duration,
                      onSelected: _busy
                          ? null
                          : (_) => setState(() => _duration = duration),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('host-maintenance-note'),
                controller: _note,
                enabled: !_busy,
                maxLength: hostMaintenanceNoteLimit,
                decoration: InputDecoration(
                  labelText: context.l10n.hostUseNote,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (current != null)
          TextButton(
            key: const ValueKey('host-maintenance-end'),
            onPressed: _busy
                ? null
                : () => _run(() => _service.clearMaintenance(widget.host.id)),
            child: Text(context.l10n.hostUseEnd),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('host-maintenance-set'),
          onPressed: _busy
              ? null
              : () => _run(
                  () => _service.setMaintenance(
                    widget.host.id,
                    clock.now().add(_duration),
                    note: _note.text,
                  ),
                ),
          child: Text(context.l10n.hostUseSet),
        ),
      ],
    );
  }
}
