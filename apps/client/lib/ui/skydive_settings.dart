import 'package:flutter/material.dart';

import '../mcp/mcp_tools.dart';
import '../desktop/desktop_session.dart';
import '../mcp/mcp_workspace.dart';
import '../l10n/l10n.dart';
import 'password_field.dart';
import 'mcp_ui_protected.dart';
import 'settings_scaffold.dart';

/// Pair outside the MCP protocol so a remote client cannot redirect frames.
class SkydiveSettings extends StatefulWidget {
  const SkydiveSettings({required this.scope, super.key});
  final String scope;
  @override
  State<SkydiveSettings> createState() => _SkydiveSettingsState();
}

class _SkydiveSettingsState extends State<SkydiveSettings> {
  Future<void> configure(bool zh) async {
    final scope = widget.scope;
    if (SkydivePair.active(scope)) {
      setState(() => SkydivePair.disconnect(scope));
      return;
    }
    final input = TextEditingController();
    var failed = false;
    try {
      await showDialog<void>(
        context: context,
        builder: (dialog) => McpUiProtected(
          child: StatefulBuilder(
            builder: (context, change) => AlertDialog(
              title: Text(zh ? '连接 Open Skydive' : 'Pair Open Skydive'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh ? '桌面任务会将远程画面发送到配对的规划器。仅使用自己信任的服务。只在当前工作区和本次运行中有效。' : 'Desktop tasks send remote frames to the paired planner. Use only a trusted service. Pairing lasts for this workspace and app run.',
                    ),
                    const SizedBox(height: 16),
                    PasswordField(
                      fieldKey: const ValueKey('skydive_pairing'),
                      controller: input,
                      decoration: InputDecoration(
                        labelText: 'client.json',
                        errorText: failed
                            ? (zh ? '请核对地址与配对密钥' : 'Check the address and key')
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(zh ? '取消' : 'Cancel'),
                ),
                FilledButton(
                  onPressed: () {
                    if (!mounted || widget.scope != scope) {
                      Navigator.pop(dialog);
                      return;
                    }
                    try {
                      SkydivePair.pair(scope, input.text);
                    } on FormatException {
                      change(() => failed = true);
                      return;
                    }
                    Navigator.pop(dialog);
                  },
                  child: Text(zh ? '配对' : 'Pair'),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      input.dispose();
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final active = SkydivePair.active(widget.scope);
    return McpUiProtected(
      child: SettingsCard(
        child: Row(
          children: [
            const Icon(Icons.visibility_outlined),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Open Skydive'),
                  Text(
                    active
                        ? (zh ? '已配置桌面任务规划器' : 'Desktop planner configured')
                        : (zh
                              ? '由当前 AI 查看画面并决策'
                              : 'Current AI handles desktop actions'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => configure(zh),
              child: Text(
                active ? (zh ? '断开' : 'Unpair') : (zh ? '配对' : 'Pair'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final _localScopes = Expando<String>();
int _nextScope = 0;

Future<void> showSkydiveTask(BuildContext context, DesktopSession desktop) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => McpUiProtected(child: _TaskDialog(desktop)),
    );

class _TaskDialog extends StatefulWidget {
  const _TaskDialog(this.desktop);
  final DesktopSession desktop;
  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> with WidgetsBindingObserver {
  late final scope = _localScopes[widget.desktop] ??=
      'local-desktop-${++_nextScope}';
  final goal = TextEditingController();
  bool observe = true;
  McpCallContext? task;
  String status = '';
  List<Map<String, Object>> controls = const [];
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      task?.cancel();
      if (controls.isNotEmpty && mounted) setState(() => controls = const []);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    task?.cancel();
    goal.dispose();
    super.dispose();
  }

  Future<void> run(bool zh, {bool readControls = false}) async {
    final request = readControls ? 'controls' : goal.text.trim();
    if (task != null || request.isEmpty) return;
    final local =
        widget.desktop.adbConnection != null && isAndroidControlGoal(request);
    if (!local && !SkydivePair.active(scope)) {
      setState(() => status = zh ? '请先配对规划器' : 'Pair the planner first');
      return;
    }
    final call = McpCallContext(() {
      if (!mounted ||
          widget.desktop.state != 'connected' ||
          ModalRoute.of(context)?.isCurrent != true) {
        throw const McpToolException('stopped', 'Desktop no longer active');
      }
    });
    setState(() {
      task = call;
      controls = const [];
      status = zh ? '正在观察远程画面…' : 'Observing remote desktop…';
    });
    try {
      final result = await runLocalDesktopTask(
        widget.desktop,
        scope,
        request,
        local || observe,
        call,
      );
      if (local && result['state'] == 'done' && !call.cancelled && mounted) {
        controls = (result['controls'] as List).cast<Map<String, Object>>();
        status = context.l10n.adbControlSnapshot;
        return;
      }
      status = switch (result['state']) {
        'done' => zh ? '已核对画面，目标已完成' : 'Verified on screen',
        'handoff' => zh ? '需要你接管操作' : 'Manual control required',
        'blocked' => zh ? '已拦截该操作' : 'Action blocked',
        'limit' || 'timeout' => zh ? '达到执行上限，已停止' : 'Reached task limit',
        _ =>
          zh
              ? '未能核实结果，请检查远程画面'
              : 'Check the remote desktop to verify the result',
      };
    } catch (_) {
      status = call.cancelled
          ? (zh ? '已停止' : 'Stopped')
          : (zh
                ? '操作已中断，请检查连接和远程画面'
                : 'Interrupted. Check the connection and desktop.');
    } finally {
      call.pngBase64 = null;
      if (mounted) setState(() => task = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return AlertDialog(
      title: const Text('Open Skydive'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IgnorePointer(
              ignoring: task != null,
              child: SkydiveSettings(scope: scope),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: goal,
              enabled: task == null,
              maxLength: 600,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: zh ? '桌面任务' : 'Goal',
                hintText: zh
                    ? '点击 Settings 然后等待出现 General'
                    : 'click Settings then wait for General',
              ),
            ),
            CheckboxListTile(
              value: observe,
              contentPadding: EdgeInsets.zero,
              title: Text(zh ? '仅观察，不操作' : 'Observe only'),
              onChanged: task == null
                  ? (v) => setState(() => observe = v ?? true)
                  : null,
            ),
            if (widget.desktop.adbConnection != null)
              OutlinedButton.icon(
                key: const ValueKey('skydive_android_controls'),
                icon: const Icon(Icons.account_tree_outlined, size: 18),
                label: Text(context.l10n.adbReadControls),
                onPressed: task == null
                    ? () => run(zh, readControls: true)
                    : null,
              ),
            if (status.isNotEmpty) Text(status),
            if (controls.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final item in controls)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          (item['name'] as String).isEmpty
                              ? item['role'] as String
                              : item['name'] as String,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        "${item['x']}, ${item['y']}",
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        if (task == null) ...[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(zh ? '关闭' : 'Close'),
          ),
          FilledButton(
            onPressed: () => run(zh),
            child: Text(zh ? '开始' : 'Start'),
          ),
        ] else
          FilledButton(
            onPressed: () => task?.cancel(),
            child: Text(zh ? '停止并接管' : 'Stop and take over'),
          ),
      ],
    );
  }
}
