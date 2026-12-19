// Field-level "latest version wins": what a stale device's edit becomes when
// it is put on top of a revision another device committed first.
import '../crypto/jcs.dart';
import 'host_endpoint_json.dart';
import 'models.dart';

/// Plaintext keys that are only meaningful together, per record type. Each
/// set is merged as one field: if the local edit changed any key of a unit,
/// the whole unit is the local one; otherwise the whole unit is the remote
/// one. Halves of two devices' units are never combined.
///
/// A type that is not listed (workspace, preference, shell history, wallpaper,
/// KnownHost, anything unknown) is not merged field by field at all.
///
/// A Host's connection fields are not listed here: they belong to protocol
/// endpoints and are merged by [_mergeHostEndpoints] (see there).
const latestWinsMergeUnits = <String, List<Set<String>>>{
  'host': [],
  'credential': [
    // One identity: the account, the kind of secret and the secret itself.
    {
      'username',
      'kind',
      'secret',
      'private_key',
      'passphrase',
      'fingerprint',
      'certificate',
    },
  ],
  'group': [],
  'snippet': [
    // What is executed: parameters and arguments belong to their body.
    {
      'body',
      'shell_kind',
      'execution_mode',
      'program',
      'arguments',
      'parameters',
    },
  ],
};

/// Inside `_manifest`, an attachment list and the object references it needs.
const latestWinsManifestUnit = {'attachments', 'object_refs'};

/// The keys this client reads and writes for each mergeable type. A key that
/// is not listed was written by a newer client; this client's models do not
/// carry it, so its absence from a local edit is not a deletion.
const _knownKeys = <String, Set<String>>{
  'host': {
    'id',
    'type',
    'name',
    'address',
    'port',
    'protocol',
    'rdp_cert_sha256',
    'username',
    'group_id',
    'credential_id',
    'login',
    'jump_host_id',
    'auth_kind',
    'color',
    'tags',
    'port_forward_profiles',
    'is_favorite',
    'endpoints',
    '_manifest',
  },
  'credential': {
    'id',
    'type',
    'name',
    'username',
    'kind',
    'secret',
    'private_key',
    'passphrase',
    'fingerprint',
    'certificate',
    '_manifest',
  },
  'group': {
    'id',
    'type',
    'name',
    'color',
    'parent_id',
    'default_credential_id',
    '_manifest',
  },
  'snippet': {
    'id',
    'type',
    'title',
    'body',
    'shell_kind',
    'execution_mode',
    'program',
    'arguments',
    'parameters',
    'tags',
    '_manifest',
  },
};

/// Whether [key] has the same value on both sides. A missing key and an
/// explicit null are the same value here: some writers omit a null field
/// and others write it, and that difference is not an edit.
bool _sameKey(
  Map<String, Object?> left,
  Map<String, Object?> right,
  String key,
) => canonicalJson(left[key]) == canonicalJson(right[key]);

/// Three-way merge of a [local] edit and a [remote] revision that were both
/// made from [base], where the local edit is the later writer:
///
/// * a field only the remote changed keeps the remote value;
/// * a field only the local edit changed keeps the local value;
/// * a field both changed takes the local value.
///
/// "Field" is a unit of [latestWinsMergeUnits], the attachment unit inside
/// `_manifest`, a part of one Host protocol endpoint (see
/// [_mergeHostEndpoints]), or a single key. Lists and maps (tags, port
/// forwards, jump host, every other manifest entry) are whole values. A key
/// this client does not know is carried as an opaque value: three-way when
/// the local edit has it, the remote state when it does not.
///
/// Returns null when the records cannot be merged field by field (a type
/// without a unit list, a tombstone, or records that disagree on id or
/// type); the caller then keeps the whole local record. The result is not
/// validated here.
Map<String, Object?>? mergeLatestWinsFields({
  required Map<String, Object?> base,
  required Map<String, Object?> local,
  required Map<String, Object?> remote,
}) {
  final type = base['type'];
  final units = latestWinsMergeUnits[type];
  final known = _knownKeys[type];
  if (units == null || known == null) return null;
  for (final record in [base, local, remote]) {
    if (record['type'] != type ||
        record['id'] is! String ||
        record['id'] != base['id'] ||
        record['deleted'] == true) {
      return null;
    }
  }

  final result = <String, Object?>{};
  void take(Map<String, Object?> source, String key) {
    if (source.containsKey(key)) result[key] = source[key];
  }

  final inUnit = <String>{};
  var hostEndpointsFine = false;
  if (type == RecordKind.host.name) {
    // Replacing a legacy Host's only protocol while another device changes
    // its connection cannot safely merge the old protocol's login into the
    // new one. Keep the later whole record, as for other unsafe merges.
    final parsed = [
      base,
      local,
      remote,
    ].map(HostEndpointsJson.tryParse).toList();
    if (parsed.every((host) => host != null && !host.isMultiProtocol) &&
        (parsed[0]!.defaultProtocol != parsed[1]!.defaultProtocol ||
            parsed[0]!.defaultProtocol != parsed[2]!.defaultProtocol)) {
      final keys = {'address', ...hostEndpointRecordKeys};
      bool same(Map<String, Object?> left, Map<String, Object?> right) =>
          keys.every((key) => _sameKey(left, right, key));
      if (!same(base, local) && !same(base, remote) && !same(local, remote)) {
        return null;
      }
    }
    // The address and every endpoint-bearing key are decided together.
    inUnit.addAll({'address', ...hostEndpointRecordKeys});
    final endpoints = _mergeHostEndpoints(
      base: base,
      local: local,
      remote: remote,
    );
    if (endpoints != null) {
      result.addAll(endpoints.value);
      hostEndpointsFine = endpoints.fine;
    } else {
      _takeHostEndpointUnit(result, base: base, local: local, remote: remote);
    }
  }
  for (final unit in units) {
    inUnit.addAll(unit);
    final source = unit.any((key) => !_sameKey(base, local, key))
        ? local
        : remote;
    for (final key in unit) {
      take(source, key);
    }
  }
  final keys = <String>{...base.keys, ...local.keys, ...remote.keys}
    ..removeAll(inUnit);
  for (final key in keys) {
    if (key == '_manifest' &&
        [
          base,
          local,
          remote,
        ].every((record) => !record.containsKey(key) || record[key] is Map)) {
      final manifest = _mergeManifest(
        base: base[key] as Map?,
        local: local[key] as Map?,
        remote: remote[key] as Map?,
      );
      if (manifest != null) result[key] = manifest;
      continue;
    }
    if (!known.contains(key) && !local.containsKey(key)) {
      take(remote, key);
      continue;
    }
    take(_sameKey(base, local, key) ? remote : local, key);
  }
  if (hostEndpointsFine && !_validHost(result)) {
    // The per-protocol result does not make a valid Host together with the
    // rest of the record: decide the endpoint keys as one unit instead.
    for (final key in {'address', ...hostEndpointRecordKeys}) {
      result.remove(key);
    }
    _takeHostEndpointUnit(result, base: base, local: local, remote: remote);
  }
  return result;
}

bool _validHost(Map<String, Object?> record) {
  try {
    return HostRecord.fromJson(Map<String, dynamic>.from(record)).validate() ==
        null;
  } on Object {
    return false;
  }
}

/// The coarse rule for a Host's connection: the address and every
/// endpoint-bearing key come from the local edit when it changed any of
/// them, else from the remote revision. Never a mix of the two.
void _takeHostEndpointUnit(
  Map<String, Object?> result, {
  required Map<String, Object?> base,
  required Map<String, Object?> local,
  required Map<String, Object?> remote,
}) {
  final unit = {'address', ...hostEndpointRecordKeys};
  final source = unit.any((key) => !_sameKey(base, local, key))
      ? local
      : remote;
  for (final key in unit) {
    if (source.containsKey(key)) result[key] = source[key];
  }
}

/// Merges a Host's address and protocol endpoints (`protocol`, `port`,
/// `username`, `auth_kind`, `credential_id`, `login`, `rdp_cert_sha256`,
/// `port_forward_profiles` at the top level for the default protocol, the
/// others under `endpoints`).
///
/// Every endpoint is keyed by its protocol, so the result never repeats a
/// protocol and never gives one protocol's login to another. Inside one
/// endpoint three parts are merged like units: the target (port and pinned
/// RDP certificate), the sign-in (user name, authentication, credential,
/// login) and the SSH forwards. Which protocols exist and which is the
/// default follow the same rule: a protocol the local edit added, removed or
/// changed in any way has the local presence; otherwise the remote one. The
/// address belongs with every endpoint's target: when the local edit changed
/// the address, or the remote changed it while the local edit changed any
/// target, every target (and the set of protocols and the default) comes
/// from the local edit; when only the remote changed it, from the remote.
///
/// Three single-protocol revisions of the same protocol are merged exactly
/// as before endpoints existed (`fine` false): connection unit and sign-in
/// unit, key shapes as read. Returns null when the endpoint structure of a
/// revision cannot be read or the per-protocol result has no protocol or
/// loses its default; the caller then takes the whole unit from one side.
({Map<String, Object?> value, bool fine})? _mergeHostEndpoints({
  required Map<String, Object?> base,
  required Map<String, Object?> local,
  required Map<String, Object?> remote,
}) {
  final b = HostEndpointsJson.tryParse(base);
  final l = HostEndpointsJson.tryParse(local);
  final r = HostEndpointsJson.tryParse(remote);
  if (b == null || l == null || r == null) return null;

  if (!b.isMultiProtocol && !l.isMultiProtocol && !r.isMultiProtocol) {
    // One protocol on every side: the two classic units, as read.
    // Changing a legacy Host's sole protocol is a replacement, not an
    // instruction to add the former protocol back as another endpoint.
    final value = <String, Object?>{};
    for (final unit in const [
      {'protocol', 'address', 'port', 'rdp_cert_sha256'},
      {'username', 'auth_kind', 'credential_id', 'login'},
      {'port_forward_profiles'},
      {'endpoints'},
    ]) {
      final source = unit.any((key) => !_sameKey(base, local, key))
          ? local
          : remote;
      for (final key in unit) {
        if (source.containsKey(key)) value[key] = source[key];
      }
    }
    return (value: value, fine: false);
  }

  bool targetChanged(HostEndpointsJson from, HostEndpointsJson to) {
    if (from.defaultProtocol != to.defaultProtocol) return true;
    final protocols = {...from.endpoints.keys, ...to.endpoints.keys};
    return protocols.any(
      (protocol) => !_sameEndpointPart(
        from.endpoints[protocol],
        to.endpoints[protocol],
        hostEndpointTargetKeys,
        presence: true,
      ),
    );
  }

  final addressLocal = !_sameKey(base, local, 'address');
  final addressRemote = !_sameKey(base, remote, 'address');
  // Null: decide the targets protocol by protocol.
  final HostEndpointsJson? targets;
  final Map<String, Object?> addressSource;
  if (addressLocal || (addressRemote && targetChanged(b, l))) {
    targets = l;
    addressSource = local;
  } else if (addressRemote) {
    targets = r;
    addressSource = remote;
  } else {
    targets = null;
    addressSource = remote;
  }

  final present = <String>[];
  for (final protocol in HostProtocol.values) {
    final name = protocol.name;
    if (targets != null) {
      if (targets.endpoints.containsKey(name)) present.add(name);
      continue;
    }
    final bE = b.endpoints[name];
    final lE = l.endpoints[name];
    final rE = r.endpoints[name];
    final localTouched = !_sameEndpointPart(
      bE,
      lE,
      hostEndpointFieldKeys,
      presence: true,
    );
    if (localTouched ? lE != null : rE != null) present.add(name);
  }
  if (present.isEmpty) return null;

  final String defaultProtocol;
  if (targets != null) {
    defaultProtocol = targets.defaultProtocol;
  } else {
    defaultProtocol = b.defaultProtocol != l.defaultProtocol
        ? l.defaultProtocol
        : r.defaultProtocol;
  }
  if (!present.contains(defaultProtocol)) return null;

  Map<String, Object?> part(
    String protocol,
    Set<String> keys, {
    bool target = false,
  }) {
    final bE = b.endpoints[protocol];
    final lE = l.endpoints[protocol];
    final rE = r.endpoints[protocol];
    final Map<String, Object?> source;
    if (target && targets != null) {
      source = targets.endpoints[protocol]!;
    } else if (lE != null && (bE == null || !_sameEndpointPart(bE, lE, keys))) {
      source = lE;
    } else {
      source = rE ?? lE!;
    }
    return {
      for (final key in keys)
        if (source.containsKey(key)) key: source[key],
    };
  }

  final merged = HostEndpointsJson(
    defaultProtocol: defaultProtocol,
    endpoints: {
      for (final protocol in present)
        protocol: {
          ...part(protocol, hostEndpointTargetKeys, target: true),
          ...part(protocol, hostEndpointLoginKeys),
          ...part(protocol, hostEndpointForwardKeys),
        },
    },
  );
  final value = <String, Object?>{
    if (addressSource.containsKey('address'))
      'address': addressSource['address'],
    ...merged.toRecordKeys(),
  };
  // Written the way the Host model writes them, when the model reads them.
  try {
    final normalized = HostRecord.fromJson({
      'id': base['id'],
      'name': 'merge',
      ...value,
    }).toJson();
    for (final key in hostEndpointRecordKeys) {
      if (normalized.containsKey(key)) {
        value[key] = normalized[key];
      } else {
        value.remove(key);
      }
    }
  } on Object {
    return null;
  }
  return (value: value, fine: true);
}

/// Whether two endpoints have the same value for [keys]. With [presence], a
/// protocol on one side only is a difference; otherwise both must exist.
bool _sameEndpointPart(
  Map<String, Object?>? left,
  Map<String, Object?>? right,
  Iterable<String> keys, {
  bool presence = false,
}) {
  if (left == null || right == null) {
    return presence && left == null && right == null;
  }
  return sameHostEndpointKeys(left, right, keys);
}

/// The same rule one level down. Null means the merged record has no
/// manifest.
Map<String, Object?>? _mergeManifest({
  required Map<Object?, Object?>? base,
  required Map<Object?, Object?>? local,
  required Map<Object?, Object?>? remote,
}) {
  Map<String, Object?> entries(Map<Object?, Object?>? value) => {
    for (final entry in (value ?? const {}).entries)
      if (entry.key case final String key) key: entry.value,
  };
  final b = entries(base);
  final l = entries(local);
  final r = entries(remote);
  final result = <String, Object?>{};
  final attachments = latestWinsManifestUnit.any((key) => !_sameKey(b, l, key))
      ? l
      : r;
  for (final key in latestWinsManifestUnit) {
    if (attachments.containsKey(key)) result[key] = attachments[key];
  }
  final keys = <String>{...b.keys, ...l.keys, ...r.keys}
    ..removeAll(latestWinsManifestUnit);
  for (final key in keys) {
    final source = _sameKey(b, l, key) ? r : l;
    if (source.containsKey(key)) result[key] = source[key];
  }
  if (result.isNotEmpty) return result;
  // Empty either way: keep the key only where the winning side has one.
  final localChanged =
      (base == null) != (local == null) || canonicalJson(b) != canonicalJson(l);
  return (localChanged ? local : remote) == null ? null : result;
}
