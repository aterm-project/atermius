import '../crypto/jcs.dart';
import '../l10n/l10n.dart';
import 'host_endpoint_json.dart';
import 'merge.dart';
import 'models.dart';

enum HostSecurityMergeBranch { conflict, current }

class HostSecurityFieldPreview {
  const HostSecurityFieldPreview({
    required this.label,
    required this.base,
    required this.conflict,
    required this.current,
  });

  final String label;
  final String base;
  final String conflict;
  final String current;
}

/// Contains display-safe values only. Proxy credentials, host keys, trust
/// material, and attachment manifests are never returned to the widget.
class HostSecurityConflictMergePreview {
  const HostSecurityConflictMergePreview({
    required this.conflictId,
    required this.recordId,
    required this.branchRevisionId,
    required this.baseRevisionId,
    required this.currentHeadRevisionId,
    required this.fields,
  });

  final String conflictId;
  final String recordId;
  final String branchRevisionId;
  final String baseRevisionId;
  final String currentHeadRevisionId;
  final List<HostSecurityFieldPreview> fields;
}

enum HostSecurityMergeStatus { staged, reviewRequired }

class HostSecurityConflictMergeOutcome {
  const HostSecurityConflictMergeOutcome._({
    required this.status,
    this.resolutionRevisionId,
  });

  const HostSecurityConflictMergeOutcome.staged({required String revisionId})
    : this._(
        status: HostSecurityMergeStatus.staged,
        resolutionRevisionId: revisionId,
      );

  const HostSecurityConflictMergeOutcome.reviewRequired()
    : this._(status: HostSecurityMergeStatus.reviewRequired);

  final HostSecurityMergeStatus status;
  final String? resolutionRevisionId;
}

const hostSecurityMergeKeys = <String>{
  // Every other protocol's port, login and pinned certificate.
  'endpoints',
  'protocol',
  'rdp_cert_sha256',
  'login',
  'address',
  'port',
  'username',
  'auth_kind',
  'credential_id',
  'proxy',
  'jump_chain',
  'jump_host_id',
  'port_forward_profiles',
  'host_key',
  'known_host',
  'known_hosts',
  'host_trust',
};

const _supportedHostKeys = <String>{
  'endpoints',
  'protocol',
  'rdp_cert_sha256',
  'login',
  'id',
  'type',
  'name',
  'address',
  'port',
  'username',
  'group_id',
  'credential_id',
  'jump_host_id',
  'auth_kind',
  'color',
  'tags',
  'port_forward_profiles',
  'is_favorite',
  'proxy',
  'jump_chain',
  'host_key',
  'known_host',
  'known_hosts',
  'host_trust',
  'deleted',
  '_manifest',
};

List<({String label, String key})> get _displayFields => [
  (label: currentL10n.mergeFieldProtocol, key: 'protocol'),
  (label: currentL10n.mergeFieldRdpCertificate, key: 'rdp_cert_sha256'),
  (label: currentL10n.mergeFieldAddress, key: 'address'),
  (label: currentL10n.mergeFieldPort, key: 'port'),
  (label: currentL10n.mergeFieldSshUsername, key: 'username'),
  (label: currentL10n.mergeFieldAuthentication, key: 'auth_kind'),
  (label: currentL10n.mergeFieldHostLogin, key: 'login'),
  (label: currentL10n.mergeFieldCredentialOverride, key: 'credential_id'),
  (label: currentL10n.mergeFieldProxy, key: 'proxy'),
  (label: currentL10n.mergeFieldJumpRoute, key: 'jump_host_id'),
  (label: currentL10n.mergeFieldForwarding, key: 'port_forward_profiles'),
  (label: currentL10n.mergeFieldHostTrust, key: 'host_trust'),
];

/// Produces a safe review view only for a genuinely ambiguous Host connection
/// tuple: both verified branches changed connection-security fields from the
/// same base and the resulting tuples differ. Unknown schemas, divergent
/// non-security fields, and changed manifests fail closed.
HostSecurityConflictMergePreview? previewHostSecurityConflict({
  required String conflictId,
  required String recordId,
  required String baseRevisionId,
  required String branchRevisionId,
  required String currentHeadRevisionId,
  required Map<String, Object?> base,
  required Map<String, Object?> conflict,
  required Map<String, Object?> current,
}) {
  if (!_supportedHost(base, recordId) ||
      !_supportedHost(conflict, recordId) ||
      !_supportedHost(current, recordId) ||
      !_sameValue(base['_manifest'], conflict['_manifest']) ||
      !_sameValue(base['_manifest'], current['_manifest'])) {
    return null;
  }

  final conflictChanged = _tupleChanged(base, conflict);
  final currentChanged = _tupleChanged(base, current);
  final tupleDiffers = hostSecurityMergeKeys.any(
    (key) => !_sameField(conflict, current, key),
  );
  if (!conflictChanged || !currentChanged || !tupleDiffers) return null;

  final generic = mergeRecord(base: base, local: conflict, remote: current);
  if (generic.conflicts.keys.any(
    (key) => !hostSecurityMergeKeys.contains(key),
  )) {
    return null;
  }

  return HostSecurityConflictMergePreview(
    conflictId: conflictId,
    recordId: recordId,
    branchRevisionId: branchRevisionId,
    baseRevisionId: baseRevisionId,
    currentHeadRevisionId: currentHeadRevisionId,
    fields: List.unmodifiable(
      _endpointPreviewFields(base, conflict, current) ??
          [
            for (final field in _displayFields)
              HostSecurityFieldPreview(
                label: field.label,
                base: _displayValue(field.key, base),
                conflict: _displayValue(field.key, conflict),
                current: _displayValue(field.key, current),
              ),
          ],
    ),
  );
}

/// Rows for a Host that offers several protocols in any of the three
/// versions: the protocols and the default, the shared address, then each
/// protocol's own port, sign-in and pinned certificate labelled with the
/// protocol ("RDP · Port"), then the shared route and trust. A changed
/// default therefore shows as a changed default, not as a changed port or
/// user name. Null for single-protocol versions (the classic rows apply).
List<HostSecurityFieldPreview>? _endpointPreviewFields(
  Map<String, Object?> base,
  Map<String, Object?> conflict,
  Map<String, Object?> current,
) {
  final versions = [base, conflict, current];
  if (!versions.any(hostRecordJsonIsMultiProtocol)) return null;
  final parsed = [
    for (final version in versions) HostEndpointsJson.tryParse(version),
  ];
  if (parsed.any((version) => version == null)) return null;
  final l10n = currentL10n;
  final rows = <HostSecurityFieldPreview>[];
  void add(String label, String Function(int index) value) => rows.add(
    HostSecurityFieldPreview(
      label: label,
      base: value(0),
      conflict: value(1),
      current: value(2),
    ),
  );
  String protocolLabel(String name) =>
      HostProtocol.values.where((p) => p.name == name).firstOrNull?.label ??
      name;
  add(
    l10n.mpSyncProtocols,
    (index) => parsed[index]!.protocols.map(protocolLabel).join(', '),
  );
  add(
    l10n.mpSyncDefaultProtocol,
    (index) => protocolLabel(parsed[index]!.defaultProtocol),
  );
  add(l10n.mergeFieldAddress, (index) => _displayValue('address', versions[index]));
  for (final protocol in HostProtocol.values) {
    if (!parsed.any(
      (version) => version!.endpoints.containsKey(protocol.name),
    )) {
      continue;
    }
    final ssh = protocol == HostProtocol.ssh;
    for (final (key, label) in [
      ('port', l10n.port2),
      ('username', l10n.username),
      if (ssh) ('auth_kind', l10n.authentication),
      ('login', l10n.mpSyncSignIn),
      if (ssh) ('credential_id', l10n.r7NavKeychain),
      if (protocol == HostProtocol.rdp)
        ('rdp_cert_sha256', l10n.mpSyncCertificate),
      if (ssh) ('port_forward_profiles', l10n.r7NavPortForwarding),
    ]) {
      add('${protocol.label} · $label', (index) {
        final endpoint = parsed[index]!.endpoints[protocol.name];
        if (endpoint == null) return '—';
        if (key == 'port' && endpoint['port'] == null) {
          return l10n.mergeValueDefault('${protocol.defaultPort}');
        }
        if (key == 'username') {
          final value = endpoint[key];
          if (value is! String) return currentL10n.mergeValueInvalid;
          if (value.isEmpty) return '—';
          return value.length > 120 ? '${value.substring(0, 117)}…' : value;
        }
        if (key == 'rdp_cert_sha256') {
          return _isConfigured(endpoint[key]) ? '••••••••' : currentL10n.mergeValueNotConfigured;
        }
        if (key == 'login') {
          return _isConfigured(endpoint[key]) ? '••••••••' : currentL10n.mergeValueNotConfigured;
        }
        return _displayValue(key, endpoint);
      });
    }
  }
  for (final field in _displayFields) {
    if (const {'proxy', 'jump_host_id', 'host_trust'}.contains(field.key)) {
      add(field.label, (index) => _displayValue(field.key, versions[index]));
    }
  }
  return rows;
}

/// Merges ordinary non-conflicting Host fields, then copies the entire
/// connection-security tuple from one reviewed branch. It never combines
/// address/port/proxy/jump/trust values from different branches.
Map<String, Object?>? mergeHostSecurityConflictRecord({
  required String recordId,
  required Map<String, Object?> base,
  required Map<String, Object?> conflict,
  required Map<String, Object?> current,
  required HostSecurityMergeBranch choice,
}) {
  if (!_supportedHost(base, recordId) ||
      !_supportedHost(conflict, recordId) ||
      !_supportedHost(current, recordId) ||
      !_sameValue(base['_manifest'], conflict['_manifest']) ||
      !_sameValue(base['_manifest'], current['_manifest']) ||
      !_tupleChanged(base, conflict) ||
      !_tupleChanged(base, current) ||
      !hostSecurityMergeKeys.any(
        (key) => !_sameField(conflict, current, key),
      )) {
    return null;
  }

  final generic = mergeRecord(base: base, local: conflict, remote: current);
  if (generic.conflicts.keys.any(
    (key) => !hostSecurityMergeKeys.contains(key),
  )) {
    return null;
  }

  final selected = choice == HostSecurityMergeBranch.conflict
      ? conflict
      : current;
  final merged = Map<String, Object?>.from(generic.value);
  for (final key in hostSecurityMergeKeys) {
    if (selected.containsKey(key)) {
      merged[key] = selected[key];
    } else {
      merged.remove(key);
    }
  }
  try {
    final host = HostRecord.fromJson(Map<String, dynamic>.from(merged));
    if (host.validate() != null || host.id != recordId) return null;
  } on Object {
    return null;
  }
  return merged;
}

bool _supportedHost(Map<String, Object?> value, String recordId) {
  if (value.keys.any((key) => !_supportedHostKeys.contains(key)) ||
      value['id'] != recordId ||
      value['type'] != RecordKind.host.name ||
      value['deleted'] == true ||
      (value['auth_kind'] != null &&
          !AuthKind.values.any((kind) => kind.name == value['auth_kind']))) {
    return false;
  }
  try {
    final host = HostRecord.fromJson(Map<String, dynamic>.from(value));
    return host.id == recordId && host.validate() == null;
  } on Object {
    return false;
  }
}

bool _tupleChanged(Map<String, Object?> base, Map<String, Object?> other) =>
    hostSecurityMergeKeys.any((key) => !_sameField(base, other, key));

bool _sameField(
  Map<String, Object?> left,
  Map<String, Object?> right,
  String key,
) =>
    left.containsKey(key) == right.containsKey(key) &&
    _sameValue(left[key], right[key]);

bool _sameValue(Object? left, Object? right) {
  try {
    return canonicalJson(left) == canonicalJson(right);
  } on Object {
    return false;
  }
}

String _displayValue(String key, Map<String, Object?> record) {
  switch (key) {
    case 'address':
      final value = record[key];
      if (value is! String || value.isEmpty) return currentL10n.mergeValueInvalid;
      return value.length > 120 ? '${value.substring(0, 117)}…' : value;
    case 'port':
      final value = record[key];
      if (value == null && !record.containsKey(key)) return currentL10n.mergeValueDefault('22');
      return value is int ? '$value' : currentL10n.mergeValueInvalid;
    case 'username':
      final value = record[key];
      if (value is! String || value.isEmpty) return currentL10n.mergeValueInvalid;
      return value.length > 120 ? '${value.substring(0, 117)}…' : value;
    case 'auth_kind':
      final value = record[key];
      if (value == null && !record.containsKey(key))
        return currentL10n.mergeValueDefault('password');
      return value is String ? value : currentL10n.mergeValueInvalid;
    case 'credential_id':
      return _isConfigured(record[key])
          ? currentL10n.mergeValueSelected
          : currentL10n.mergeValueNoOverride;
    case 'proxy':
      return _isConfigured(record[key]) ? '••••••••' : currentL10n.mergeValueNotConfigured;
    case 'jump_host_id':
      final chain = record['jump_chain'];
      final jump = record[key];
      if (!_isConfigured(jump) && !_isConfigured(chain))
        return currentL10n.mergeValueNotConfigured;
      if (jump is String && jump.length >= 8) {
        return currentL10n.mergeValueHost(jump.substring(0, 8));
      }
      if (chain is List) return currentL10n.mergeValueRouteSteps(chain.length);
      return currentL10n.mergeValueConfigured;
    case 'port_forward_profiles':
      final value = record[key];
      return value is List && value.isNotEmpty
          ? currentL10n.mergeValueRules(value.length)
          : currentL10n.mergeValueNone;
    case 'host_trust':
      final configured = [
        'host_key',
        'known_host',
        'known_hosts',
        'host_trust',
      ].any((field) => _isConfigured(record[field]));
      return configured
          ? currentL10n.mergeValueTrusted
          : currentL10n.mergeValueNoTrust;
    default:
      return '••••••••';
  }
}

bool _isConfigured(Object? value) {
  if (value == null || value == false || value == '') return false;
  if (value is List) return value.isNotEmpty;
  if (value is Map) return value.isNotEmpty;
  return true;
}
