// Raw-JSON view of a stored Host's protocol endpoints, for code that works on
// record plaintext rather than on HostRecord: sync merges, conflict review,
// version history and the local repository's strict checks.
//
// A stored Host keeps its default endpoint in the top-level connection fields
// and the other protocols in `endpoints` (docs/MULTI-PROTOCOL-HOSTS.md).
import '../crypto/jcs.dart';
import 'models.dart';

/// Top-level Host keys that belong to the default endpoint, plus `endpoints`
/// itself. A change to any of them can move logins or connection targets
/// between protocols, so they are merged and reviewed as one unit unless the
/// per-protocol merge below proves a finer result safe.
const hostEndpointRecordKeys = <String>{
  'protocol',
  'port',
  'username',
  'credential_id',
  'login',
  'auth_kind',
  'rdp_cert_sha256',
  'port_forward_profiles',
  'endpoints',
};

/// Keys of one endpoint besides `protocol`, in the order an editor shows them.
const hostEndpointFieldKeys = <String>[
  'port',
  'username',
  'auth_kind',
  'login',
  'credential_id',
  'rdp_cert_sha256',
  'port_forward_profiles',
];

/// Where one endpoint connects: its port and, for RDP, the pinned
/// certificate of that port.
const hostEndpointTargetKeys = <String>{'port', 'rdp_cert_sha256'};

/// Who signs in on one endpoint and with what.
const hostEndpointLoginKeys = <String>{
  'username',
  'auth_kind',
  'credential_id',
  'login',
};

/// SSH forwarding rules of one endpoint.
const hostEndpointForwardKeys = <String>{'port_forward_profiles'};

/// The endpoints of one stored Host, keyed by protocol name, each with the
/// keys its JSON actually has (a missing key and an explicit null are kept
/// apart so a merge can write back the shape it read).
class HostEndpointsJson {
  const HostEndpointsJson({
    required this.defaultProtocol,
    required this.endpoints,
  });

  /// Name of the top-level (default) protocol.
  final String defaultProtocol;

  /// Protocol name → endpoint keys (never `protocol`).
  final Map<String, Map<String, Object?>> endpoints;

  /// Protocol names in [HostProtocol] order.
  List<String> get protocols => [
    for (final protocol in HostProtocol.values)
      if (endpoints.containsKey(protocol.name)) protocol.name,
  ];

  bool get isMultiProtocol => endpoints.length > 1;

  /// Reads [record]; null when its endpoint structure is not one this client
  /// understands (an unknown protocol, a repeated protocol, an endpoint that
  /// is not an object or has unknown keys).
  static HostEndpointsJson? tryParse(Map<String, Object?> record) {
    final rawProtocol = record['protocol'];
    final primary = _protocolName(rawProtocol);
    if (primary == null) return null;
    final endpoints = <String, Map<String, Object?>>{
      primary: {
        for (final key in hostEndpointFieldKeys)
          if (record.containsKey(key)) key: record[key],
      },
    };
    final raw = record['endpoints'];
    if (raw != null) {
      if (raw is! List || raw.length >= HostProtocol.values.length) {
        return null;
      }
      for (final entry in raw) {
        if (entry is! Map) return null;
        final keys = entry.keys;
        if (keys.any(
          (key) =>
              key is! String ||
              (key != 'protocol' && !hostEndpointFieldKeys.contains(key)),
        )) {
          return null;
        }
        final protocol = entry['protocol'];
        if (protocol is! String) return null;
        final name = _protocolName(protocol);
        if (name == null || endpoints.containsKey(name)) return null;
        endpoints[name] = {
          for (final key in hostEndpointFieldKeys)
            if (entry.containsKey(key)) key: entry[key],
        };
      }
    }
    return HostEndpointsJson(defaultProtocol: primary, endpoints: endpoints);
  }

  /// Writes [endpoints] back as record keys: the default endpoint's keys at
  /// the top level (`protocol` left out for SSH, as [HostRecord.toJson]
  /// does) and the others under `endpoints` in [HostProtocol] order. Keys of
  /// [hostEndpointRecordKeys] that are not written are absent from the
  /// result.
  Map<String, Object?> toRecordKeys() {
    final result = <String, Object?>{};
    final primary = endpoints[defaultProtocol]!;
    if (defaultProtocol != HostProtocol.ssh.name) {
      result['protocol'] = defaultProtocol;
    }
    result.addAll(primary);
    final others = [
      for (final protocol in protocols)
        if (protocol != defaultProtocol)
          {'protocol': protocol, ...endpoints[protocol]!},
    ];
    if (others.isNotEmpty) result['endpoints'] = others;
    return result;
  }

  static String? _protocolName(Object? value) {
    if (value == null) return HostProtocol.ssh.name;
    if (value is! String) return null;
    for (final protocol in HostProtocol.values) {
      if (protocol.name == value) return protocol.name;
    }
    return null;
  }
}

/// Whether two endpoint maps have the same value for every key in [keys]
/// (all endpoint keys when null). A missing key and an explicit null are the
/// same value; so are a missing and an empty forwarding list, which
/// [HostRecord.toJson] and [HostEndpoint.toJson] leave out.
bool sameHostEndpointKeys(
  Map<String, Object?>? left,
  Map<String, Object?>? right, [
  Iterable<String>? keys,
]) {
  if (left == null || right == null) return left == null && right == null;
  for (final key in keys ?? hostEndpointFieldKeys) {
    if (_normalizedEndpointValue(key, left[key]) !=
        _normalizedEndpointValue(key, right[key])) {
      return false;
    }
  }
  return true;
}

String _normalizedEndpointValue(String key, Object? value) {
  if (key == 'port_forward_profiles' && value is List && value.isEmpty) {
    return canonicalJson(null);
  }
  try {
    return canonicalJson(value);
  } on Object {
    // Not JSON at all: never equal to anything else.
    return '\u0000${identityHashCode(value)}';
  }
}

/// A host record whose endpoint keys are replaced by per-protocol pseudo
/// fields, so two versions can be compared protocol by protocol however the
/// default moved between them:
///
/// * `protocols`: the protocol names in [HostProtocol] order;
/// * `default_protocol`: the default protocol name;
/// * `<protocol>.<key>`: one endpoint key, e.g. `rdp.port`, `ssh.login`.
///
/// Every other key is kept as it is. Returns null when [record] has no
/// readable endpoint structure.
Map<String, Object?>? flattenHostEndpoints(Map<String, Object?> record) {
  final parsed = HostEndpointsJson.tryParse(record);
  if (parsed == null) return null;
  final result = <String, Object?>{
    for (final entry in record.entries)
      if (!hostEndpointRecordKeys.contains(entry.key)) entry.key: entry.value,
    'protocols': parsed.protocols,
    'default_protocol': parsed.defaultProtocol,
  };
  for (final protocol in parsed.protocols) {
    final endpoint = parsed.endpoints[protocol]!;
    for (final key in hostEndpointFieldKeys) {
      if (!endpoint.containsKey(key)) continue;
      final value = endpoint[key];
      // An empty forwarding list is the same as none (see above).
      if (key == 'port_forward_profiles' && value is List && value.isEmpty) {
        continue;
      }
      result['$protocol.$key'] = value;
    }
  }
  return result;
}

/// Whether [record] stores more than one protocol (has a non-empty
/// `endpoints` list).
bool hostRecordJsonIsMultiProtocol(Map<String, Object?> record) {
  final raw = record['endpoints'];
  return raw is List && raw.isNotEmpty;
}

/// Splits a pseudo field of [flattenHostEndpoints] into its protocol and
/// endpoint key; null for any other field.
({HostProtocol protocol, String key})? hostEndpointPseudoField(String field) {
  final dot = field.indexOf('.');
  if (dot <= 0) return null;
  final name = field.substring(0, dot);
  final key = field.substring(dot + 1);
  if (!hostEndpointFieldKeys.contains(key)) return null;
  for (final protocol in HostProtocol.values) {
    if (protocol.name == name) return (protocol: protocol, key: key);
  }
  return null;
}
