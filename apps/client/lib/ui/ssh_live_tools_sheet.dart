import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../ssh/ssh_live_tools.dart';
import '../ssh/ssh_service.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'ios_native/ios_native.dart';
import 'surfaces.dart';
import 'app_motion.dart';

String sshLiveToolsMenuLabel(BuildContext context) =>
    context.l10n.liveToolsMenu;

/// 弹出只读「在线 SSH 诊断小工具」工作台，在不干扰交互终端的情况下快速巡检远端主机。
Future<void> showSshLiveToolsSheet(
  BuildContext context, {
  required HostRecord host,
  required SshConnection connection,
}) {
  if (isIosPhone(context)) {
    return showIosDetentSheet<void>(
      context,
      detents: const [0.78, 0.94],
      initial: 0.78,
      builder: (sheetContext, scrollController) => _SshLiveToolsView(
        host: host,
        connection: connection,
        scrollController: scrollController,
        iosCompact: true,
      ),
    );
  }
  return showAppDialog<void>(
    context: context,
    builder: (dialogContext) {
      final size = MediaQuery.sizeOf(dialogContext);
      final p = dialogContext.palette;
      // The sheet is the canvas its blocks sit on: no outline, the dialog
      // radius, never glass (it floats over the terminal).
      final radius = BorderRadius.circular(
        AppDensity.of(dialogContext).radiusDialog,
      );
      return Dialog(
        backgroundColor: p.background,
        shape: RoundedRectangleBorder(borderRadius: radius),
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
          width: math.min(720, size.width - 48),
          height: math.min(640, size.height - 48),
          child: ClipRRect(
            borderRadius: radius,
            child: _SshLiveToolsView(
              host: host,
              connection: connection,
              iosCompact: false,
            ),
          ),
        ),
      );
    },
  );
}

enum _LiveToolTab { overview, network, processes, logs }

class _SshLiveToolsView extends StatefulWidget {
  const _SshLiveToolsView({
    required this.host,
    required this.connection,
    required this.iosCompact,
    this.scrollController,
  });

  final HostRecord host;
  final SshConnection connection;
  final bool iosCompact;
  final ScrollController? scrollController;

  @override
  State<_SshLiveToolsView> createState() => _SshLiveToolsViewState();
}

class _SshLiveToolsViewState extends State<_SshLiveToolsView> {
  _LiveToolTab _tab = _LiveToolTab.overview;
  bool _loading = false;
  bool _copied = false;
  String? _error;
  SshExecCancellation? _activeCancel;

  Map<String, Object?>? _overview;
  Map<String, Object?>? _network;
  Map<String, Object?>? _processes;
  Map<String, Object?>? _logs;

  String _netMode = 'listening_ports';
  String _procSort = 'cpu';
  String _logSource = 'journal';

  final _tcpHostCtrl = TextEditingController(text: '127.0.0.1');
  final _tcpPortCtrl = TextEditingController(text: '5432');
  final _unitCtrl = TextEditingController(text: 'sshd');
  final _pathCtrl = TextEditingController(text: '/var/log/syslog');
  final _filterCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_runCurrentTab());
  }

  @override
  void dispose() {
    _activeCancel?.cancel();
    _tcpHostCtrl.dispose();
    _tcpPortCtrl.dispose();
    _unitCtrl.dispose();
    _pathCtrl.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _runCurrentTab() async {
    _activeCancel?.cancel();
    final cancel = SshExecCancellation();
    _activeCancel = cancel;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _copied = false;
      });
    }
    try {
      switch (_tab) {
        case _LiveToolTab.overview:
          final data = await SshLiveTools.systemOverview(
            widget.connection,
            cancellation: cancel,
          );
          if (mounted && identical(_activeCancel, cancel)) {
            setState(() => _overview = data);
          }
        case _LiveToolTab.network:
          final port = int.tryParse(_tcpPortCtrl.text.trim());
          final data = await SshLiveTools.networkProbe(
            widget.connection,
            mode: _netMode,
            host: _netMode == 'tcp_check' ? _tcpHostCtrl.text : null,
            port: _netMode == 'tcp_check' ? port : null,
            cancellation: cancel,
          );
          if (mounted && identical(_activeCancel, cancel)) {
            setState(() => _network = data);
          }
        case _LiveToolTab.processes:
          final data = await SshLiveTools.processSnapshot(
            widget.connection,
            sortBy: _procSort,
            limit: 15,
            cancellation: cancel,
          );
          if (mounted && identical(_activeCancel, cancel)) {
            setState(() => _processes = data);
          }
        case _LiveToolTab.logs:
          final data = await SshLiveTools.serviceLogs(
            widget.connection,
            source: _logSource,
            unit: _logSource == 'journal' ? _unitCtrl.text : null,
            path: _logSource == 'file' ? _pathCtrl.text : null,
            lines: 80,
            contains: _filterCtrl.text,
            cancellation: cancel,
          );
          if (mounted && identical(_activeCancel, cancel)) {
            setState(() => _logs = data);
          }
      }
    } on SshLiveToolAbortedException catch (e) {
      if (mounted && identical(_activeCancel, cancel) && !e.cancelled) {
        setState(() => _error = context.l10n.liveToolsTimeout);
      }
    } on FormatException {
      // What the tool refused to send: one of the fields of this tab.
      if (mounted && identical(_activeCancel, cancel)) {
        setState(
          () => _error = switch (_tab) {
            _LiveToolTab.logs when _badLogFilter =>
              context.l10n.liveToolsBadFilter,
            _LiveToolTab.logs when _logSource == 'file' =>
              context.l10n.liveToolsBadPath,
            _LiveToolTab.logs => context.l10n.liveToolsBadUnit,
            _ => context.l10n.liveToolsBadTarget,
          },
        );
      }
    } on Object catch (e) {
      if (mounted && identical(_activeCancel, cancel)) {
        setState(
          () => _error =
              sshConnectionFriendlyError(e) ?? context.l10n.liveToolsFailed,
        );
      }
    } finally {
      if (mounted && identical(_activeCancel, cancel)) {
        setState(() => _loading = false);
      }
    }
  }

  bool get _badLogFilter =>
      _filterCtrl.text.length > 256 ||
      _filterCtrl.text.contains(RegExp(r'[\x00-\x1f\x7f]'));

  Map<String, Object?>? get _currentPayload => switch (_tab) {
    _LiveToolTab.overview => _overview,
    _LiveToolTab.network => _network,
    _LiveToolTab.processes => _processes,
    _LiveToolTab.logs => _logs,
  };

  Future<void> _copyPayload() async {
    final payload = _currentPayload;
    if (payload == null) return;
    final text = const JsonEncoder.withIndent('  ').convert(payload);
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bodyList = ListView(
      controller: widget.scrollController,
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        MediaQuery.paddingOf(context).bottom + 20,
      ),
      children: [
        if (_tab == _LiveToolTab.network) _buildNetworkControls(p),
        if (_tab == _LiveToolTab.processes) _buildProcessControls(p),
        if (_tab == _LiveToolTab.logs) _buildLogControls(p),
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Column(
                children: [
                  const CupertinoActivityIndicator(),
                  const SizedBox(height: 10),
                  Text(
                    context.l10n.liveToolsReading,
                    style: TextStyle(color: p.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          )
        else if (_error != null)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.errorContainer,
              borderRadius: _blockRadius,
            ),
            child: Text(
              _error!,
              style: TextStyle(color: p.onErrorContainer, fontSize: 13),
            ),
          )
        else
          _buildResultBody(p),
      ],
    );

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            widget.iosCompact ? 4 : 16,
            12,
            8,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final title = Text(
                context.l10n.liveToolsTitle,
                style: TextStyle(
                  color: p.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              );
              final host = Text(
                '${widget.host.name} · ${widget.host.endpoint}',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.muted, fontSize: 12),
              );
              final actions = <Widget>[
                IconButton(
                  tooltip: context.l10n.liveToolsCopyJson,
                  onPressed: _currentPayload == null ? null : _copyPayload,
                  icon: Icon(
                    _copied ? IosIcons.check : IosIcons.copy,
                    size: 18,
                    color: _copied ? p.accent : p.text,
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.refresh,
                  onPressed: _loading ? null : _runCurrentTab,
                  icon: Icon(Icons.refresh_rounded, size: 18, color: p.text),
                ),
              ];
              final close = IconButton(
                tooltip: context.l10n.close,
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(IosIcons.clear, size: 20, color: p.muted),
              );
              // Three buttons beside the title leave it a word per line on a
              // narrow phone: copy and refresh then share the host's row.
              if (constraints.maxWidth < 360) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: title),
                        close,
                      ],
                    ),
                    Row(
                      children: [
                        Expanded(child: host),
                        ...actions,
                      ],
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [title, const SizedBox(height: 2), host],
                    ),
                  ),
                  ...actions,
                  close,
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: SizedBox(
            width: double.infinity,
            child: CupertinoSlidingSegmentedControl<_LiveToolTab>(
              groupValue: _tab,
              children: {
                _LiveToolTab.overview: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      context.l10n.liveToolsOverview,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
                _LiveToolTab.network: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      context.l10n.liveToolsNetwork,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
                _LiveToolTab.processes: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      context.l10n.liveToolsProcesses,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
                _LiveToolTab.logs: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      context.l10n.liveToolsLogs,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
              },
              onValueChanged: (next) {
                if (next == null || next == _tab) return;
                setState(() => _tab = next);
                final existing = _currentPayload;
                if (existing == null) {
                  unawaited(_runCurrentTab());
                } else {
                  setState(() => _error = null);
                }
              },
            ),
          ),
        ),
        Expanded(child: bodyList),
      ],
    );
  }

  /// Blocks sit 16 px inside the sheet's edge: the concentric radius.
  BorderRadius get _blockRadius {
    final density = AppDensity.of(context);
    return BorderRadius.circular(
      concentricRadius(density.radiusDialog, 16, floor: density.radiusMd),
    );
  }

  Widget _buildNetworkControls(AppPalette p) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: _blockRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: Text(context.l10n.liveToolsListening),
                selected: _netMode == 'listening_ports',
                onSelected: (_) {
                  setState(() => _netMode = 'listening_ports');
                  unawaited(_runCurrentTab());
                },
              ),
              ChoiceChip(
                label: Text(context.l10n.liveToolsTcpCheck),
                selected: _netMode == 'tcp_check',
                onSelected: (_) => setState(() => _netMode = 'tcp_check'),
              ),
            ],
          ),
          if (_netMode == 'tcp_check') ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _tcpHostCtrl,
                    decoration: InputDecoration(
                      labelText: context.l10n.host,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 1,
                  child: TextField(
                    controller: _tcpPortCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.l10n.port,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _loading ? null : _runCurrentTab,
                  child: Text(context.l10n.liveToolsRun),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProcessControls(AppPalette p) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      child: Wrap(
        spacing: 8,
        children: [
          ChoiceChip(
            label: Text(context.l10n.liveToolsSortCpu),
            selected: _procSort == 'cpu',
            onSelected: (_) {
              setState(() => _procSort = 'cpu');
              unawaited(_runCurrentTab());
            },
          ),
          ChoiceChip(
            label: Text(context.l10n.liveToolsSortMemory),
            selected: _procSort == 'memory',
            onSelected: (_) {
              setState(() => _procSort = 'memory');
              unawaited(_runCurrentTab());
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLogControls(AppPalette p) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: _blockRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('journalctl'),
                selected: _logSource == 'journal',
                onSelected: (_) => setState(() => _logSource = 'journal'),
              ),
              ChoiceChip(
                label: Text(context.l10n.liveToolsLogFile),
                selected: _logSource == 'file',
                onSelected: (_) => setState(() => _logSource = 'file'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _logSource == 'journal' ? _unitCtrl : _pathCtrl,
                  decoration: InputDecoration(
                    labelText: _logSource == 'journal'
                        ? context.l10n.liveToolsUnit
                        : context.l10n.liveToolsPath,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _filterCtrl,
                  decoration: InputDecoration(
                    labelText: context.l10n.liveToolsFilter,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _loading ? null : _runCurrentTab,
                child: Text(context.l10n.liveToolsFetch),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildResultBody(AppPalette p) {
    switch (_tab) {
      case _LiveToolTab.overview:
        final data = _overview;
        if (data == null) return const SizedBox.shrink();
        final mem = data['memory'] as Map<String, Object?>?;
        final disk = data['disk_root'] as Map<String, Object?>?;
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: _blockRadius,
          ),
          child: Column(
            children: [
              _kvRow(p, context.l10n.liveToolsHostname, '${data['hostname'] ?? '-'}'),
              _kvRow(p, context.l10n.liveToolsOs, '${data['os'] ?? '-'}'),
              _kvRow(p, context.l10n.liveToolsKernel, '${data['kernel'] ?? '-'} · ${data['arch'] ?? '-'}'),
              _kvRow(p, context.l10n.liveToolsCores, '${data['cpu_cores'] ?? '-'}'),
              _kvRow(p, context.l10n.liveToolsLoad, '${data['load_average'] ?? '-'}'),
              if (mem != null)
                _kvRow(
                  p,
                  context.l10n.liveToolsMemory,
                  mem['used_mb'] != null
                      ? '${mem['used_mb']} / ${mem['total_mb']} MB'
                      : context.l10n.liveToolsMemoryFree(
                          '${mem['available_mb'] ?? '-'}',
                          '${mem['total_mb'] ?? '-'}',
                        ),
                ),
              if (disk != null)
                _kvRow(
                  p,
                  context.l10n.liveToolsRootDisk,
                  '${disk['capacity'] ?? '-'} (${disk['mount'] ?? '/'})',
                ),
              _kvRow(p, context.l10n.liveToolsUptime, '${data['uptime'] ?? '-'}', last: true),
            ],
          ),
        );
      case _LiveToolTab.network:
        final data = _network;
        if (data == null) return const SizedBox.shrink();
        if (data['mode'] == 'tcp_check') {
          final reachable = data['reachable'] == true;
          // Reachable tints the block toward the accent (no outline).
          return Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: reachable ? p.tinted(p.accent) : p.surface,
              borderRadius: _blockRadius,
            ),
            child: Row(
              children: [
                Icon(
                  reachable ? IosIcons.success : IosIcons.warning,
                  color: reachable ? p.accent : p.red,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${data['host']}:${data['port']} → ${switch (data['status']) {
                      'open' => context.l10n.liveToolsPortOpen,
                      'closed' => context.l10n.liveToolsPortClosed,
                      _ => context.l10n.liveToolsPortUnknown,
                    }}',
                    style: TextStyle(
                      color: p.text,
                      fontWeight: FontWeight.w600,
                      fontFamily: 'Menlo',
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        final listeners = (data['listeners'] as List? ?? const [])
            .cast<Map<String, String>>();
        return _monoBlock(
          p,
          listeners.isEmpty
              ? (data['raw'] as String? ?? '-')
              : [
                  for (final row in listeners)
                    '${(row['proto'] ?? '').padRight(6)} ${(row['local'] ?? '').padRight(26)} ${row['state'] ?? ''}',
                ].join('\n'),
        );
      case _LiveToolTab.processes:
        final data = _processes;
        if (data == null) return const SizedBox.shrink();
        final items = (data['items'] as List? ?? const [])
            .cast<Map<String, Object?>>();
        return _monoBlock(
          p,
          items.isEmpty
              ? '-'
              : [
                  'PID     USER         %CPU   %MEM  COMMAND',
                  for (final item in items)
                    '${'${item['pid']}'.padRight(7)} '
                        '${'${item['user']}'.padRight(12)} '
                        '${'${item['cpu_percent']}'.padLeft(5)} '
                        '${'${item['mem_percent']}'.padLeft(6)}  '
                        '${item['command']}',
                ].join('\n'),
        );
      case _LiveToolTab.logs:
        final data = _logs;
        if (data == null) return const SizedBox.shrink();
        final text = data['journalctl_available'] == false
            ? context.l10n.liveToolsNoJournal
            : ((data['text'] as String?)?.trim().isNotEmpty == true
                  ? data['text'] as String
                  : context.l10n.liveToolsNoLines);
        return _monoBlock(p, text);
    }
  }

  Widget _kvRow(AppPalette p, String label, String value, {bool last = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 9),
      // A soft rule between rows inside the one block.
      decoration: BoxDecoration(
        border: last ? null : Border(bottom: BorderSide(color: p.separator)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(label, style: TextStyle(color: p.muted, fontSize: 12.5)),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                color: p.text,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _monoBlock(AppPalette p, String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.codeBackground,
        borderRadius: _blockRadius,
      ),
      child: SelectableText(
        text,
        style: TextStyle(
          color: p.codeText,
          fontSize: 11.5,
          height: 1.4,
          fontFamily: 'Menlo',
        ),
      ),
    );
  }
}
