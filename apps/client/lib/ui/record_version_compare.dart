// "Compare, then restore": the fields of an older version of a Vault record
// next to the current version, shown before the restore is written. Secrets
// (passwords, private keys, passphrases) are never shown; a row only says
// whether they differ.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../crypto/jcs.dart';
import '../domain/host_endpoint_json.dart';
import '../domain/host_operating_system.dart'
    show hostOperatingSystemManifestKey;
import '../domain/models.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'record_history_dialog.dart'
    show
        recordHistoryChangedFields,
        recordHistoryComparable,
        recordHistoryFieldLabel;
import 'surfaces.dart';

/// One compared field.
class RecordVersionFieldRow {
  const RecordVersionFieldRow({
    required this.field,
    required this.label,
    required this.current,
    required this.version,
    required this.changed,
  });

  /// Plaintext key, `_manifest.<entry>` for one manifest entry, or for a
  /// Host compared protocol by protocol `protocols`, `default_protocol` or
  /// `<protocol>.<key>` (see [recordHistoryComparable]).
  final String field;
  final String label;
  final String current;
  final String version;
  final bool changed;
}

/// Resolves a referenced record ([kind] is `credential`, `group` or `host`)
/// to the name shown for it; null when it no longer exists.
typedef RecordReferenceName = String? Function(String kind, String id);

const _manifestKey = '_manifest';
const _hidden = '••••••';

/// Host fields in the order the editor shows them; other keys follow sorted.
const _hostFieldOrder = [
  'name',
  'address',
  'port',
  'protocol',
  'username',
  'auth_kind',
  'login',
  'credential_id',
  'jump_host_id',
  'group_id',
  'tags',
  'port_forward_profiles',
  'color',
  'is_favorite',
  'rdp_cert_sha256',
];

/// Keys whose value is secret wherever they appear.
bool _secretKey(String key) {
  final k = key.toLowerCase();
  return k == 'secret' ||
      k == 'password' ||
      k == 'private_key' ||
      k == 'passphrase' ||
      k.contains('token') ||
      k.endsWith('_secret') ||
      k.endsWith('_password');
}

/// Whether [value] of [field] has content this comparison never shows.
bool _holdsSecret(String field, Object? value) {
  if (_secretKey(field.split('.').last)) return value != null;
  return switch (value) {
    final Map m => m.entries.any(
      (e) => (_secretKey('${e.key}') && e.value != null) ||
          _holdsSecret('', e.value),
    ),
    final List l => l.any((x) => _holdsSecret('', x)),
    _ => false,
  };
}

/// Sorted list of compared fields with display values for both sides.
///
/// A Host that offers several protocols in either version is compared
/// protocol by protocol: each protocol's port and sign-in gets its own row
/// ("RDP · Port"), next to rows for the protocols and the default.
List<RecordVersionFieldRow> recordVersionCompareRows({
  required AppLocalizations l10n,
  required Map<String, dynamic> current,
  required Map<String, dynamic> version,
  RecordReferenceName? referenceName,
}) {
  final type = version['type'] ?? current['type'];
  (current, version) = recordHistoryComparable(newer: current, older: version);
  final changed = recordHistoryChangedFields(
    newer: current,
    older: version,
  ).toSet();
  final fields = <String>{};
  for (final source in [current, version]) {
    for (final key in source.keys) {
      if (key == 'id' || key == 'type' || key == 'deleted') continue;
      if (key == _manifestKey) {
        final manifest = source[key];
        if (manifest is Map) {
          for (final entry in manifest.keys) {
            // object_refs only carries the attachments' storage references.
            if (entry == 'object_refs') continue;
            fields.add('$_manifestKey.$entry');
          }
        } else if (manifest != null) {
          fields.add(_manifestKey);
        }
        continue;
      }
      if (key.startsWith('_')) continue;
      fields.add(key);
    }
  }
  if (changed.contains('$_manifestKey.object_refs')) {
    // A storage-only change still shows on the attachments row.
    fields.add('$_manifestKey.attachments');
  }
  int rank(String field) {
    if (type == 'host') {
      final index = _hostFieldOrder.indexOf(field);
      if (index >= 0) return index * 100;
      // Protocols, the default, then each protocol's own fields, where the
      // single-protocol connection fields would be.
      final protocolRank = _hostFieldOrder.indexOf('protocol') * 100;
      if (field == 'protocols') return protocolRank + 1;
      if (field == 'default_protocol') return protocolRank + 2;
      final endpoint = hostEndpointPseudoField(field);
      if (endpoint != null) {
        return protocolRank +
            10 +
            endpoint.protocol.index * 10 +
            hostEndpointFieldKeys.indexOf(endpoint.key);
      }
    }
    return field.startsWith(_manifestKey) ? 200000 : 100000;
  }

  final ordered = fields.toList()
    ..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : a.compareTo(b);
    });
  Object? valueOf(Map<String, dynamic> source, String field) {
    if (!field.startsWith('$_manifestKey.')) return source[field];
    final manifest = source[_manifestKey];
    return manifest is Map ? manifest[field.substring(_manifestKey.length + 1)] : null;
  }

  return [
    for (final field in ordered)
      () {
        final isChanged =
            changed.contains(field) ||
            (field == '$_manifestKey.attachments' &&
                changed.contains('$_manifestKey.object_refs'));
        var currentText = _display(
          l10n,
          field,
          valueOf(current, field),
          referenceName,
        );
        var versionText = _display(
          l10n,
          field,
          valueOf(version, field),
          referenceName,
        );
        var shownChanged = isChanged;
        if (isChanged && currentText == versionText) {
          if (_holdsSecret(field, valueOf(current, field)) ||
              _holdsSecret(field, valueOf(version, field))) {
            // Only hidden content differs (a password, a key).
            versionText = '$versionText · ${l10n.recordCompareSecretDiffers}';
          } else {
            // Different encodings of the same thing (no attachments vs an
            // empty attachment list): nothing the user could tell apart.
            shownChanged = false;
          }
        }
        return RecordVersionFieldRow(
          field: field,
          label: recordHistoryFieldLabel(l10n, type, field),
          current: currentText,
          version: versionText,
          changed: shownChanged,
        );
      }(),
  ];
}

String _display(
  AppLocalizations l10n,
  String field,
  Object? value,
  RecordReferenceName? referenceName,
) {
  if (value == null) return '—';
  if (value is String && value.trim().isEmpty) return '—';
  if (value is List && value.isEmpty) return '—';
  final key = field.split('.').last;
  if (_secretKey(key)) return _hidden;
  // A Host endpoint field is shown like the field it stands for.
  final endpoint = hostEndpointPseudoField(field);
  if (endpoint != null) field = endpoint.key;
  switch (field) {
    case 'credential_id' || 'default_credential_id':
      return _reference(l10n, referenceName, 'credential', value);
    case 'group_id' || 'parent_id':
      return _reference(l10n, referenceName, 'group', value);
    case 'jump_host_id':
      return _reference(l10n, referenceName, 'host', value);
    case 'auth_kind' || 'kind':
      return _authKind(l10n, value);
    case 'protocol' || 'default_protocol':
      return _protocolLabel(value);
    case 'protocols':
      return value is List ? value.map(_protocolLabel).join(', ') : '$value';
    case 'login':
      if (value is! Map) return _hidden;
      final kind = _authKind(l10n, value['kind']);
      final hasSecret = value.entries.any(
        (e) => _secretKey('${e.key}') && '${e.value ?? ''}'.isNotEmpty,
      );
      return hasSecret ? '$kind $_hidden' : kind;
    case 'color':
      if (value is int) {
        if (value == 0) return '—';
        return '#${(value & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
      }
      return '$value';
    case 'tags':
      return value is List ? value.join(', ') : '$value';
    case 'port_forward_profiles':
      if (value is! List) return '$value';
      return [for (final item in value) _portForward(item)].join('\n');
    case '$_manifestKey.attachments':
      return value is List
          ? (value.isEmpty ? '—' : l10n.recordCompareAttachmentCount(value.length))
          : l10n.recordCompareSet;
    case '$_manifestKey.$hostOperatingSystemManifestKey':
      if (value is Map) {
        final name = value['display_name'];
        if (name is String && name.trim().isNotEmpty) return name;
      }
      return l10n.recordCompareSet;
  }
  if (value is bool) return value ? l10n.recordCompareYes : l10n.recordCompareNo;
  if (value is num || value is String) return '$value';
  return _compact(value);
}

String _protocolLabel(Object? value) =>
    HostProtocol.values.where((p) => p.name == value).firstOrNull?.label ??
    '$value';

String _reference(
  AppLocalizations l10n,
  RecordReferenceName? referenceName,
  String kind,
  Object value,
) {
  final id = '$value';
  final name = referenceName?.call(kind, id);
  return name ?? l10n.recordCompareMissing;
}

String _authKind(AppLocalizations l10n, Object? value) => switch (value) {
  'password' => l10n.password,
  'privateKey' || 'private_key' => l10n.pemPrivateKey,
  null => '—',
  _ => '$value',
};

String _portForward(Object? item) {
  if (item is! Map) return _compact(item);
  final type = '${item['type'] ?? ''}';
  final letter = switch (type) {
    'local' => 'L',
    'remote' => 'R',
    'dynamic' => 'D',
    _ => type,
  };
  final bind = '${item['bind_address'] ?? ''}:${item['bind_port'] ?? ''}';
  final destination = item['destination_address'] == null
      ? ''
      : ' → ${item['destination_address']}:${item['destination_port'] ?? ''}';
  final name = '${item['name'] ?? ''}'.trim();
  return '${name.isEmpty ? '' : '$name: '}$letter $bind$destination';
}

/// Maps and lists of non-secret settings (RDP options and the like) as one
/// short line; secret keys inside are hidden.
String _compact(Object? value) {
  Object? scrub(Object? v, [String key = '']) {
    if (_secretKey(key) && v != null) return _hidden;
    return switch (v) {
      final Map m => {for (final e in m.entries) '${e.key}': scrub(e.value, '${e.key}')},
      final List l => [for (final x in l) scrub(x, key)],
      _ => v,
    };
  }

  final text = canonicalJson(scrub(value));
  final plain = text.startsWith('"') ? jsonDecode(text) as String : text;
  return plain.length > 240 ? '${plain.substring(0, 240)}…' : plain;
}

/// Shows the comparison and returns true when the user confirmed the restore.
///
/// [intro] is the restore explanation (when it is written and what happens to
/// attachments); it keeps the key `record_history_restore_confirm_body`.
Future<bool> showRecordVersionCompareDialog(
  BuildContext context, {
  required List<RecordVersionFieldRow> rows,
  required String versionTime,
  required String intro,
}) async =>
    await showAppDialog<bool>(
      context: context,
      builder: (_) => RecordVersionCompareDialog(
        rows: rows,
        versionTime: versionTime,
        intro: intro,
      ),
    ) ==
    true;

class RecordVersionCompareDialog extends StatefulWidget {
  const RecordVersionCompareDialog({
    required this.rows,
    required this.versionTime,
    required this.intro,
    super.key,
  });

  final List<RecordVersionFieldRow> rows;
  final String versionTime;
  final String intro;

  @override
  State<RecordVersionCompareDialog> createState() =>
      _RecordVersionCompareDialogState();
}

class _RecordVersionCompareDialogState
    extends State<RecordVersionCompareDialog> {
  bool _showUnchanged = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final density = AppDensity.of(context);
    final changed = widget.rows.where((r) => r.changed).toList();
    final unchanged = widget.rows.length - changed.length;
    final visible = _showUnchanged
        ? widget.rows
        : changed;
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    return AlertDialog(
      title: Text(l10n.recordHistoryRestoreConfirmTitle),
      content: SizedBox(
        width: appDialogWidth(context, 760),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 560;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.intro,
                  key: const ValueKey('record_history_restore_confirm_body'),
                ),
                SizedBox(height: density.space4),
                Text(
                  changed.isEmpty
                      ? l10n.recordCompareNoFieldDiff
                      : l10n.recordCompareChangedCount(changed.length),
                  key: const ValueKey('record_compare_summary'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                SizedBox(height: density.space3),
                if (visible.isNotEmpty)
                  Flexible(
                    child: AppBlock(
                      clip: true,
                      padding: EdgeInsets.zero,
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          if (wide)
                            _row(
                              context,
                              header: true,
                              label: l10n.recordCompareField,
                              current: l10n.recordCompareCurrent,
                              version: l10n.recordCompareThisVersionAt(
                                widget.versionTime,
                              ),
                            ),
                          for (final row in visible)
                            wide
                                ? _row(
                                    context,
                                    key: ValueKey('record_compare_row_${row.field}'),
                                    label: row.label,
                                    current: row.current,
                                    version: row.version,
                                    changed: row.changed,
                                  )
                                : _stacked(context, row),
                        ],
                      ),
                    ),
                  ),
                if (unchanged > 0)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const ValueKey('record_compare_toggle_unchanged'),
                      onPressed: () =>
                          setState(() => _showUnchanged = !_showUnchanged),
                      child: Text(
                        _showUnchanged
                            ? l10n.recordCompareHideUnchanged
                            : l10n.recordCompareShowUnchanged(unchanged),
                      ),
                    ),
                  )
                else
                  SizedBox(height: density.space2),
                if (!wide)
                  Text(
                    l10n.recordCompareThisVersionAt(widget.versionTime),
                    style: muted,
                  ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('record_history_restore_cancel'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cancel2),
        ),
        FilledButton(
          key: const ValueKey('record_history_restore_confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.recordHistoryRestoreThis),
        ),
      ],
    );
  }

  Widget _row(
    BuildContext context, {
    Key? key,
    required String label,
    required String current,
    required String version,
    bool header = false,
    bool changed = false,
  }) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    final base = TextStyle(
      fontSize: 13,
      fontWeight: header ? FontWeight.w600 : FontWeight.w400,
      color: header ? palette.muted : null,
    );
    return Container(
      key: key,
      color: changed ? palette.accent.withValues(alpha: .12) : null,
      padding: EdgeInsets.symmetric(
        horizontal: density.space4,
        vertical: density.space3,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              label,
              style: base.copyWith(
                fontWeight: header || changed ? FontWeight.w600 : null,
              ),
            ),
          ),
          SizedBox(width: density.space3),
          Expanded(flex: 5, child: SelectableText(current, style: base)),
          SizedBox(width: density.space3),
          Expanded(
            flex: 5,
            child: SelectableText(
              version,
              style: base.copyWith(
                color: changed && !header ? palette.accent : null,
                fontWeight: changed && !header ? FontWeight.w600 : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stacked(BuildContext context, RecordVersionFieldRow row) {
    final l10n = context.l10n;
    final palette = context.palette;
    final density = AppDensity.of(context);
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    return Container(
      key: ValueKey('record_compare_row_${row.field}'),
      color: row.changed ? palette.accent.withValues(alpha: .12) : null,
      padding: EdgeInsets.symmetric(
        horizontal: density.space4,
        vertical: density.space3,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(row.label, style: const TextStyle(fontWeight: FontWeight.w600)),
          SizedBox(height: density.space1),
          Text(l10n.recordCompareCurrent, style: muted),
          SelectableText(row.current),
          SizedBox(height: density.space1),
          Text(l10n.recordCompareThisVersion, style: muted),
          SelectableText(
            row.version,
            style: row.changed
                ? TextStyle(color: palette.accent, fontWeight: FontWeight.w600)
                : null,
          ),
        ],
      ),
    );
  }
}
