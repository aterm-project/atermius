import 'dart:convert';

import 'mcp_activity.dart';
import 'mcp_tools.dart';
import 'mcp_ui.dart';

/// Longest argument summary kept for one call.
const mcpSummaryLength = 160;

/// Arguments that identify what a call acts on; the target name is shown
/// instead of the ID.
const _identifiers = {'session_id', 'host_id'};

/// Arguments that say nothing a person needs to see.
const _noise = {
  'expected_sha256',
  'timeout_seconds',
  'wait_seconds',
  'max_output_chars',
};

/// Arguments that carry file or document contents: only their size is
/// shown. `terminal_write` text is what the AI types, so it is shown.
const _contents = {'text', 'content', 'contents', 'data', 'body', 'stdin', 'old_text', 'new_text'};

/// Shown first and bare (without `name=`), in this order.
const _primary = [
  'command',
  'path',
  'pattern',
  'query',
  'keys',
  'message',
  'topic',
  'text',
];

/// The human-readable title of [tool] (its MCP `title`), or the tool name
/// for tools this build does not describe.
String mcpToolTitle(String tool) {
  for (final definition in mcpTools) {
    if (definition.name == tool) return definition.title;
  }
  return tool;
}

/// What a call asks for on one printable line: the command, path, keys or
/// message first, then the remaining arguments as `name=value`. Session and
/// host IDs are left out (the target is shown by name) and file contents are
/// never included, only their size. Control characters become visible
/// escapes and the line is cut at [max] characters.
String summarizeArguments(
  String tool,
  Map<String, dynamic> arguments, {
  int max = mcpSummaryLength,
}) {
  if (tool == 'desktop_task') return arguments['observe_only'] == true ? 'Open Skydive · observe' : 'Open Skydive';
  if (tool == 'desktop_act') {
    final steps = arguments['steps'] as List;
    return printableSummary(steps.map((s) => (s as Map)['type']).join(' → '), max: max);
  }
  if (_interfaceSummary(tool, arguments) case final summary?) {
    return printableSummary(summary, max: max);
  }
  final parts = <String>[];
  final shown = <String>{..._identifiers, ..._noise};
  bool isContent(String key) => _contents.contains(key) && !_typed(tool);
  for (final key in _primary) {
    if (!arguments.containsKey(key) || isContent(key)) continue;
    final value = _value(key, arguments[key]);
    shown.add(key);
    if (value != null && value.isNotEmpty) parts.add(value);
  }
  if (arguments['from'] case final Object from) {
    final to = arguments['to'];
    parts.add(
      '${_value('from', from)} → ${to == null ? '?' : _value('to', to)}',
    );
    shown.addAll(const ['from', 'to']);
  }
  for (final entry in arguments.entries) {
    if (shown.contains(entry.key) || entry.value == null) continue;
    if (entry.key == 'files' && entry.value is List) {
      parts.add(_count((entry.value as List).length, 'file'));
      continue;
    }
    if (_contents.contains(entry.key)) {
      parts.add(_size(entry.value));
      continue;
    }
    final value = _value(entry.key, entry.value);
    if (value != null) parts.add('${entry.key}=$value');
  }
  return printableSummary(parts.join(' · '), max: max);
}

/// A short outcome of a successful call (`exit 0`, `timed out`, `12 items`,
/// `matched`, `4096 bytes`, `saved` …), or null when there is nothing worth
/// showing beyond "done". Never includes output text.
String? summarizeResult(String tool, Map<String, Object?>? output) {
  if (output == null) return null;
  final outcome = _outcome(tool, output);
  // A host key the call trusted on its own is never left unsaid.
  final trusted = _trustedKeys(output['host_keys_trusted']);
  if (trusted == null) return outcome;
  return printableSummary(
    outcome == null ? trusted : '$trusted · $outcome',
    max: 160,
  );
}

/// `trusted host key SHA256:…` for the keys a call approved by `host_key`.
String? _trustedKeys(Object? keys) {
  if (keys is! List || keys.isEmpty) return null;
  final fingerprints = [
    for (final key in keys)
      if (key is Map && key['fingerprint'] is String) key['fingerprint'],
  ];
  return keys.length == 1
      ? 'trusted new host key ${fingerprints.firstOrNull ?? ''}'.trimRight()
      : 'trusted ${keys.length} new host keys ${fingerprints.join(', ')}'
            .trimRight();
}

String? _outcome(String tool, Map<String, Object?> output) {
  if (_interfaceResult(tool, output) case final result?) {
    return printableSummary(result, max: 120);
  }
  if (output['completed_steps'] case final int steps) return _count(steps, 'step');
  if (output['timed_out'] == true) return 'timed out';
  if (output['cancelled'] == true) return 'cancelled';
  if (output['exit_signal'] case final String signal when signal.isNotEmpty) {
    return printableSummary('signal $signal', max: 40);
  }
  if (output['exit_code'] case final int code) return 'exit $code';
  if (output['running'] == true) return 'running';
  if (output['stopped'] == true) return 'stopped';
  if (output['matched'] == true) return 'matched';
  if (output['idle'] == true) return 'idle';
  if (output['items'] case final List items) {
    final total = output['total'];
    if (total is int && total != items.length) {
      return '${items.length} of ${_count(total, 'item')}';
    }
    final more = output['next_offset'] != null ? ' (more)' : '';
    return '${_count(items.length, 'item')}$more';
  }
  switch (output['matches']) {
    case final List matches:
      return _count(matches.length, 'match', 'matches');
    case final int matches:
      return _count(matches, 'match', 'matches');
  }
  if (output['sessions'] case final List sessions) {
    return sessions.length == 1 ? 'opened' : '${sessions.length} opened';
  }
  if (output['line_count'] case final int lines) return _count(lines, 'line');
  if (output['count'] case final int count) {
    return tool == 'ssh_process_snapshot'
        ? _count(count, 'process', 'processes')
        : _count(count, 'item');
  }
  if (output['bytes'] case final int bytes) return _count(bytes, 'byte');
  for (final flag in _flags) {
    if (output[flag] == true) return flag;
  }
  if (tool.startsWith('terminal_') && output['text'] is String) {
    final text = output['text']! as String;
    if (text.isEmpty) return _count(0, 'line');
    return _count('\n'.allMatches(text.trimRight()).length + 1, 'line');
  }
  if (output['hostname'] case final String host when host.isNotEmpty) {
    return printableSummary(host, max: 60);
  }
  return null;
}

/// [McpActivity.printable], also making invisible direction overrides
/// visible so a summary cannot be shown in a misleading order.
String printableSummary(String value, {int max = mcpSummaryLength}) {
  final visible = value.replaceAllMapped(
    _bidi,
    (m) => '\\u{${m[0]!.runes.single.toRadixString(16).padLeft(4, '0')}}',
  );
  return McpActivity.printable(visible, max: max);
}

final _bidi = RegExp('[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]');

const _flags = [
  'saved',
  'sent',
  'shown',
  'written',
  'created',
  'renamed',
  'removed',
  'closed',
  'focused',
];

/// Tools whose `text` argument is typed input rather than file contents.
bool _typed(String tool) => tool == 'terminal_write';

String _count(int count, String one, [String? many]) =>
    '$count ${count == 1 ? one : many ?? '${one}s'}';

String _size(Object? value) => value is String
    ? _count(utf8.encode(value).length, 'byte')
    : value is List
    ? _count(value.length, 'byte')
    : '…';

String? _value(String key, Object? value) => switch (value) {
  null => null,
  final String text => text,
  final List list when key == 'keys' => list.join(' '),
  final List list => list.map((item) => _value(key, item) ?? '').join(', '),
  final Map map => jsonEncode(map),
  _ => value.toString(),
};

/// What an element is called in a summary: its name as the last snapshots
/// showed it to the client, else its ref.
String _element(Object? ref) {
  final known = McpUiRefs.of(ref);
  if (known == null) return ref is String ? ref : 'the focused element';
  return known.label.isEmpty ? 'a ${known.role}' : '"${known.label}"';
}

/// One readable line for the tools that operate the interface and answer
/// prompts (`click "Connect"`), or null for every other tool. Text typed
/// into a field that hides it, or into one the client was never shown, is
/// not included: only its length.
String? _interfaceSummary(String tool, Map<String, dynamic> arguments) {
  switch (tool) {
    case 'ui_click':
      final verb = switch (arguments['gesture']) {
        'long_press' => 'long-press',
        'right_click' => 'right-click',
        'double_click' => 'double-click',
        _ => 'click',
      };
      return '$verb ${_element(arguments['ref'])}';
    case 'ui_set_text':
      final known = McpUiRefs.of(arguments['ref']);
      final text = arguments['text'];
      final length = text is String ? text.runes.length : 0;
      final enter = arguments['submit'] == true ? ' + Enter' : '';
      if (known == null || known.secret || text is! String) {
        return 'type $length hidden ${length == 1 ? 'character' : 'characters'} '
            'into ${_element(arguments['ref'])}$enter';
      }
      return 'type "$text" into ${_element(arguments['ref'])}$enter';
    case 'ui_scroll':
      final direction = arguments['direction'];
      return direction == 'into_view'
          ? 'scroll ${_element(arguments['ref'])} into view'
          : 'scroll $direction in ${_element(arguments['ref'])}';
    case 'ui_press_key':
      final keys = arguments['keys'];
      final where = arguments['ref'] == null
          ? ''
          : ' in ${_element(arguments['ref'])}';
      return 'press ${keys is List ? keys.join(', ') : ''}$where';
    case 'session_answer_prompt':
      return arguments['approve'] == true ? 'approve' : 'reject';
  }
  return null;
}

/// The state a session result reports, in words.
String? _sessionOutcome(Object? session) {
  if (session is! Map) return null;
  return switch (session['state']) {
    'waiting' => 'waiting for an answer',
    'connecting' || 'reconnecting' => 'connecting',
    final String state => state,
    _ => null,
  };
}

String? _interfaceResult(String tool, Map<String, Object?> output) {
  switch (tool) {
    case 'session_answer_prompt':
      final prompt = output['prompt'];
      if (prompt is! Map) return null;
      final what = switch (prompt['kind']) {
        'ssh_host_key' => 'host key',
        'rdp_certificate' => 'RDP certificate',
        _ => 'prompt',
      };
      final status = switch (prompt['key_status']) {
        'new' => ' (new)',
        'revoked' => ' (REVOKED BEFORE)',
        'changed' => ' (CHANGED)',
        _ => '',
      };
      final fingerprint = prompt['fingerprint'];
      return '${output['answered']} $what'
          '${fingerprint is String ? ' $fingerprint' : ''}$status';
    case 'session_wait':
      if (output['timed_out'] == true) return 'still connecting';
      return _sessionOutcome(output['session']);
    case 'host_connect' || 'console_open':
      if (output['sessions'] case [final Map session]) {
        final state = _sessionOutcome(session);
        // A plain "opened" for a tab that is simply there.
        return state == null || state == 'connected' ? null : state;
      }
      if (output['pending'] == true) return 'connecting';
    case 'ui_snapshot':
      if (output['elements'] case final List elements) {
        final total = output['total'];
        return total is int && total != elements.length
            ? '${elements.length} of ${_count(total, 'element')}'
            : _count(elements.length, 'element');
      }
    case 'ui_click':
      return output['method'] == 'pointer' ? 'clicked (pointer)' : 'clicked';
    case 'ui_set_text':
      return output['submitted'] == true ? 'typed and submitted' : 'typed';
    case 'ui_scroll':
      return 'scrolled';
    case 'ui_press_key':
      return '${output['handled']} of ${output['pressed']} handled';
  }
  return null;
}
