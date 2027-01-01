import 'dart:convert';

import 'ansible_inventory_metadata.dart';
import 'connection_source.dart';
import 'host_operating_system.dart';
import '../l10n/l10n.dart';

Map<String, Object?>? _recordManifestFromJson(Map<String, dynamic> json) {
  final raw = json['_manifest'];
  if (raw == null) return null;
  if (raw is! Map) {
    throw const FormatException('Record _manifest must be a JSON object');
  }
  return Map<String, Object?>.from(raw);
}

enum RecordKind {
  host,
  credential,
  group,
  snippet,
  knownHost,
  preference,
  workspace,
  shellHistory,

  /// Account wallpaper (see `domain/vault_wallpaper.dart`).
  wallpaper,
}

enum AuthKind { password, privateKey }

enum HostProtocol {
  ssh(22, 'SSH'),
  rdp(3389, 'RDP'),
  vnc(5900, 'VNC'),

  /// Plaintext Telnet terminal (RFC 854). Login is always interactive; saved
  /// credentials, Jump Hosts and forwarding never apply.
  telnet(23, 'Telnet'),

  /// Authenticated by a device-local ADB identity, never a Host password.
  adb(5555, 'ADB');

  bool get acceptsLogin => this != telnet && this != adb;

  /// True for protocols rendered in a text terminal (SSH and Telnet).
  bool get isTerminal => this == ssh || this == telnet;

  const HostProtocol(this.defaultPort, this.label);
  final int defaultPort;
  final String label;
  static HostProtocol parse(Object? value) => value == null
      ? HostProtocol.ssh
      : HostProtocol.values.firstWhere(
          (p) => p.name == value,
          orElse: () => throw const FormatException('Unknown Host protocol'),
        );
}

enum SshPortForwardType { local, remote, dynamic }

const int maxHostPortForwardProfiles = 64;

/// A saved SSH forwarding rule (`ssh -L`, `-R` and `-D` semantics).
///
/// Listeners default to loopback. Binding a listener to a non-loopback
/// address, or letting a remote forward reach a non-loopback address from this
/// device, exposes a network path beyond this device and therefore requires
/// the explicit [exposeToNetwork] acknowledgement. The UI asks for a separate
/// confirmation before such a profile is saved and every time it is started.
class SshPortForwardProfile {
  const SshPortForwardProfile({
    required this.id,
    required this.name,
    required this.type,
    required this.bindAddress,
    required this.bindPort,
    this.destinationAddress,
    this.destinationPort,
    this.exposeToNetwork = false,
  });

  final String id;
  final String name;
  final SshPortForwardType type;

  /// Local listener for local/dynamic forwards, remote SSH listener for remote
  /// forwards. Loopback unless [exposeToNetwork] is set.
  final String bindAddress;
  final int bindPort;

  /// Remote endpoint for local forwards, device-side endpoint for remote
  /// forwards. Dynamic SOCKS profiles do not have a fixed destination.
  final String? destinationAddress;
  final int? destinationPort;

  /// Explicit acknowledgement that this profile may expose a listener or a
  /// device-side network path beyond loopback.
  final bool exposeToNetwork;

  /// True when the profile listens on, or connects from this device to, an
  /// address other than loopback.
  bool get exposesBeyondLoopback =>
      !isLoopbackForwardAddress(bindAddress) ||
      (type == SshPortForwardType.remote &&
          destinationAddress != null &&
          !isLoopbackForwardAddress(destinationAddress!));

  String? validate() {
    if (id.trim().isEmpty || id.length > 128) {
      return currentL10n.forwardProfileIdIsInvalid;
    }
    if (name.trim().isEmpty || name.length > 64) {
      return currentL10n.forwardProfileNameMustBe1;
    }
    if (!isValidForwardBindAddress(bindAddress)) {
      return currentL10n.forwardListenerAddressMustBeLocalhost;
    }
    if (!exposeToNetwork && !isLoopbackForwardAddress(bindAddress)) {
      return currentL10n.forwardListenersMustBindToLoopback;
    }
    if (bindPort < 0 || bindPort > 65535) {
      return currentL10n.forwardListenerPortMustBeBetween;
    }
    if (type == SshPortForwardType.dynamic) {
      if (destinationAddress != null || destinationPort != null) {
        return currentL10n.dynamicForwardingDoesNotHaveA;
      }
      return null;
    }
    final destination = destinationAddress;
    if (destination == null ||
        destination.trim().isEmpty ||
        destination != destination.trim() ||
        destination.length > 253 ||
        destination.contains(RegExp(r'[\s\x00-\x1f\x7f]'))) {
      return currentL10n.forwardDestinationHostIsInvalid;
    }
    final port = destinationPort;
    if (port == null || port < 1 || port > 65535) {
      return currentL10n.forwardDestinationPortMustBeBetween;
    }
    if (type == SshPortForwardType.remote &&
        !exposeToNetwork &&
        !isLoopbackForwardAddress(destination)) {
      return currentL10n.remoteForwardingTargetsMustUseThis;
    }
    return null;
  }

  SshPortForwardProfile copyWith({
    String? name,
    SshPortForwardType? type,
    String? bindAddress,
    int? bindPort,
    String? destinationAddress,
    int? destinationPort,
    bool clearDestination = false,
    bool? exposeToNetwork,
  }) => SshPortForwardProfile(
    id: id,
    name: name ?? this.name,
    type: type ?? this.type,
    bindAddress: bindAddress ?? this.bindAddress,
    bindPort: bindPort ?? this.bindPort,
    destinationAddress: clearDestination
        ? null
        : destinationAddress ?? this.destinationAddress,
    destinationPort: clearDestination
        ? null
        : destinationPort ?? this.destinationPort,
    exposeToNetwork: exposeToNetwork ?? this.exposeToNetwork,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'type': type.name,
    'bind_address': bindAddress,
    'bind_port': bindPort,
    if (destinationAddress != null) 'destination_address': destinationAddress,
    if (destinationPort != null) 'destination_port': destinationPort,
    // Omitted when false so loopback-only profiles keep their exact pre-
    // existing encrypted JSON shape.
    if (exposeToNetwork) 'expose_to_network': true,
  };

  factory SshPortForwardProfile.fromJson(Map<String, dynamic> json) {
    final rawType = json['type'];
    final type = SshPortForwardType.values.firstWhere(
      (value) => value.name == rawType,
      orElse: () =>
          throw const FormatException('Unknown SSH port forwarding type'),
    );
    final rawExpose = json['expose_to_network'];
    if (rawExpose != null && rawExpose is! bool) {
      throw const FormatException('Forward network exposure flag is invalid');
    }
    final profile = SshPortForwardProfile(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      type: type,
      bindAddress: json['bind_address'] as String? ?? '127.0.0.1',
      bindPort: (json['bind_port'] as num?)?.toInt() ?? 0,
      destinationAddress: json['destination_address'] as String?,
      destinationPort: (json['destination_port'] as num?)?.toInt(),
      exposeToNetwork: rawExpose == true,
    );
    final issue = profile.validate();
    if (issue != null) throw FormatException(issue);
    return profile;
  }

  @override
  bool operator ==(Object other) =>
      other is SshPortForwardProfile &&
      other.id == id &&
      other.name == name &&
      other.type == type &&
      other.bindAddress == bindAddress &&
      other.bindPort == bindPort &&
      other.destinationAddress == destinationAddress &&
      other.destinationPort == destinationPort &&
      other.exposeToNetwork == exposeToNetwork;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    type,
    bindAddress,
    bindPort,
    destinationAddress,
    destinationPort,
    exposeToNetwork,
  );
}

List<int>? _parseForwardIp(String value) {
  try {
    return Uri.parseIPv4Address(value);
  } on FormatException {
    // Not IPv4; try IPv6 below.
  }
  if (!value.contains(':') || value.contains('%')) return null;
  try {
    return Uri.parseIPv6Address(value);
  } on FormatException {
    return null;
  }
}

/// Accepts `localhost` and IPv4/IPv6 literals. Host names are rejected so a
/// listener never depends on DNS resolution at start time.
bool isValidForwardBindAddress(String value) =>
    value.toLowerCase() == 'localhost' || _parseForwardIp(value) != null;

/// `localhost`, 127.0.0.0/8, `::1` and IPv4-mapped loopback.
bool isLoopbackForwardAddress(String value) {
  if (value.toLowerCase() == 'localhost') return true;
  final bytes = _parseForwardIp(value);
  if (bytes == null) return false;
  if (bytes.length == 4) return bytes[0] == 127;
  final isV6Loopback =
      bytes.take(15).every((byte) => byte == 0) && bytes[15] == 1;
  final isMappedV4Loopback =
      bytes.take(10).every((byte) => byte == 0) &&
      bytes[10] == 0xff &&
      bytes[11] == 0xff &&
      bytes[12] == 127;
  return isV6Loopback || isMappedV4Loopback;
}

/// `0.0.0.0` / `::` listen on every interface of their family.
bool isWildcardForwardAddress(String value) {
  final bytes = _parseForwardIp(value);
  return bytes != null && bytes.every((byte) => byte == 0);
}

Set<String> _forwardListenerAddresses(String value) {
  if (value.toLowerCase() == 'localhost') return const {'127.0.0.1', '::1'};
  final bytes = _parseForwardIp(value);
  if (bytes == null) return {value.toLowerCase()};
  return {
    bytes.length == 4
        ? bytes.join('.')
        : bytes.map((byte) => byte.toRadixString(16)).join(':'),
  };
}

/// Whether two profiles would try to own the same listener on the same side
/// (device or SSH server). This is stricter than the persisted uniqueness
/// check: wildcard listeners and `localhost` (both loopback families) also
/// conflict. Used before saving new edits and before starting a listener.
bool sshPortForwardListenersConflict(
  SshPortForwardProfile a,
  SshPortForwardProfile b,
) {
  if (a.bindPort == 0 || b.bindPort == 0 || a.bindPort != b.bindPort) {
    return false;
  }
  if ((a.type == SshPortForwardType.remote) !=
      (b.type == SshPortForwardType.remote)) {
    return false;
  }
  if (isWildcardForwardAddress(a.bindAddress) ||
      isWildcardForwardAddress(b.bindAddress)) {
    return true;
  }
  return _forwardListenerAddresses(
    a.bindAddress,
  ).intersection(_forwardListenerAddresses(b.bindAddress)).isNotEmpty;
}

/// Maximum number of SSH Jump Hosts allowed before the final target.
const int maxJumpHostHops = 8;

/// Parses the comma-separated tags field while trimming whitespace and
/// dropping empty or case-insensitive duplicate labels.
List<String> parseHostTags(String input) {
  final seen = <String>{};
  return input
      .split(',')
      .map((tag) => tag.trim())
      .where((tag) => tag.isNotEmpty && seen.add(tag.toLowerCase()))
      .toList(growable: false);
}

/// Authentication saved inside the Host's encrypted record. Legacy shared
/// Credential references remain readable, but creating a Host needs no keychain.
class HostLogin {
  const HostLogin({
    required this.kind,
    this.password,
    this.privateKey,
    this.passphrase,
    this.certificate,
  });

  final AuthKind kind;
  final String? password;
  final String? privateKey;
  final String? passphrase;

  /// Optional OpenSSH user certificate for this endpoint's private key.
  final String? certificate;

  String? validate() {
    bool valid(String? value, int limit, {bool empty = false}) =>
        value != null &&
        (empty || value.isNotEmpty) &&
        !value.contains('\u0000') &&
        utf8.encode(value).length <= limit;
    if (kind == AuthKind.password) {
      if (!valid(password, 65536) ||
          privateKey != null ||
          passphrase != null ||
          certificate != null) {
        return currentL10n.enterAValidSshPassword;
      }
    } else if (!valid(privateKey, 262144) ||
        password != null ||
        (certificate != null && !valid(certificate, 32768)) ||
        (passphrase != null && !valid(passphrase, 16384, empty: true))) {
      return currentL10n.enterAValidSshPrivateKey;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    if (kind == AuthKind.password) 'password': password,
    if (kind == AuthKind.privateKey) 'private_key': privateKey,
    if (kind == AuthKind.privateKey && passphrase != null)
      'passphrase': passphrase,
    if (kind == AuthKind.privateKey && certificate != null)
      'certificate': certificate,
  };

  factory HostLogin.fromJson(Object? value) {
    if (value is! Map ||
        value.keys.any(
          (key) => !const {
            'kind',
            'password',
            'private_key',
            'passphrase',
            'certificate',
          }.contains(key),
        ) ||
        !AuthKind.values.any((kind) => kind.name == value['kind']) ||
        const [
          'password',
          'private_key',
          'passphrase',
          'certificate',
        ].any((key) => value[key] != null && value[key] is! String)) {
      throw const FormatException('Host login fields are invalid.');
    }
    final login = HostLogin(
      kind: AuthKind.values.byName(value['kind'] as String),
      password: value['password'] as String?,
      privateKey: value['private_key'] as String?,
      passphrase: value['passphrase'] as String?,
      certificate: value['certificate'] as String?,
    );
    if (login.validate() != null) {
      throw const FormatException('Host login fields are invalid.');
    }
    return login;
  }

  CredentialRecord forHost(HostRecord host) => CredentialRecord(
    id: host.id,
    name: host.name,
    username: host.username,
    kind: kind,
    secret: password,
    privateKey: privateKey,
    passphrase: passphrase,
    certificate: certificate,
  );

  @override
  bool operator ==(Object other) =>
      other is HostLogin &&
      kind == other.kind &&
      password == other.password &&
      privateKey == other.privateKey &&
      passphrase == other.passphrase &&
      certificate == other.certificate;

  @override
  int get hashCode =>
      Object.hash(kind, password, privateKey, passphrase, certificate);
}

/// One protocol a multi-protocol Host is reached by at its address.
///
/// A Host is one machine (one address, port ignored for identity) that may
/// offer several protocols at once, for example SSH, RDP and VNC. Each
/// protocol keeps its own port and login; everything about the machine
/// itself (name, address, group, tags, colour, Jump Host, connection source,
/// manifest settings) is shared. A Host has at most one endpoint per
/// [HostProtocol].
///
/// [HostRecord]'s own top-level connection fields are always one endpoint,
/// the *active* one ([HostRecord.protocol]); the others are kept in
/// [HostRecord.otherEndpoints]. See `docs/MULTI-PROTOCOL-HOSTS.md`.
class HostEndpoint {
  const HostEndpoint({
    required this.protocol,
    int? port,
    this.username = '',
    this.credentialId,
    this.login,
    this.authKind = AuthKind.password,
    this.rdpCertificateSha256,
    this.portForwardProfiles = const [],
  }) : port =
           port ??
           (protocol == HostProtocol.rdp
               ? 3389
               : protocol == HostProtocol.vnc
               ? 5900
               : protocol == HostProtocol.telnet
               ? 23
               : protocol == HostProtocol.adb
               ? 5555
               : 22);

  final HostProtocol protocol;
  final int port;
  final String username;
  final String? credentialId;
  final HostLogin? login;
  final AuthKind authKind;
  final String? rdpCertificateSha256;

  /// SSH only.
  final List<SshPortForwardProfile> portForwardProfiles;

  static const _jsonKeys = {
    'protocol',
    'port',
    'username',
    'credential_id',
    'login',
    'auth_kind',
    'rdp_cert_sha256',
    'port_forward_profiles',
  };

  HostEndpoint copyWith({
    int? port,
    String? username,
    String? credentialId,
    bool clearCredential = false,
    HostLogin? login,
    bool clearLogin = false,
    AuthKind? authKind,
    String? rdpCertificateSha256,
    bool clearRdpCertificate = false,
    List<SshPortForwardProfile>? portForwardProfiles,
  }) => HostEndpoint(
    protocol: protocol,
    port: port ?? this.port,
    username: username ?? this.username,
    credentialId: clearCredential ? null : credentialId ?? this.credentialId,
    login: clearLogin ? null : login ?? this.login,
    authKind: authKind ?? login?.kind ?? this.authKind,
    rdpCertificateSha256: clearRdpCertificate
        ? null
        : rdpCertificateSha256 ?? this.rdpCertificateSha256,
    portForwardProfiles: portForwardProfiles ?? this.portForwardProfiles,
  );

  Map<String, Object?> toJson() => {
    'protocol': protocol.name,
    'port': port,
    'username': username,
    if (credentialId != null) 'credential_id': credentialId,
    if (login != null) 'login': login!.toJson(),
    'auth_kind': authKind.name,
    if (rdpCertificateSha256 != null) 'rdp_cert_sha256': rdpCertificateSha256,
    if (portForwardProfiles.isNotEmpty)
      'port_forward_profiles': portForwardProfiles
          .map((profile) => profile.toJson())
          .toList(growable: false),
  };

  factory HostEndpoint.fromJson(Object? raw) {
    if (raw is! Map ||
        raw.keys.any((key) => !_jsonKeys.contains(key)) ||
        raw['protocol'] is! String) {
      throw const FormatException('Host endpoint is invalid');
    }
    final json = Map<String, dynamic>.from(raw);
    final protocol = HostProtocol.parse(json['protocol']);
    final port = json['port'];
    final username = json['username'];
    final credentialId = json['credential_id'];
    final authKind = json['auth_kind'];
    final certificate = json['rdp_cert_sha256'];
    if ((port != null && port is! int) ||
        (username != null && username is! String) ||
        (credentialId != null && credentialId is! String) ||
        (authKind != null &&
            !AuthKind.values.any((kind) => kind.name == authKind)) ||
        (certificate != null && certificate is! String)) {
      throw const FormatException('Host endpoint is invalid');
    }
    return HostEndpoint(
      protocol: protocol,
      port: port as int?,
      username: username as String? ?? '',
      credentialId: credentialId as String?,
      login: json.containsKey('login')
          ? HostLogin.fromJson(json['login'])
          : null,
      authKind: authKind == null
          ? AuthKind.password
          : AuthKind.values.byName(authKind as String),
      rdpCertificateSha256: certificate as String?,
      portForwardProfiles: _portForwardProfilesFromJson(
        json['port_forward_profiles'],
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HostEndpoint &&
      other.protocol == protocol &&
      other.port == port &&
      other.username == username &&
      other.credentialId == credentialId &&
      other.login == login &&
      other.authKind == authKind &&
      other.rdpCertificateSha256 == rdpCertificateSha256 &&
      _sameProfiles(other.portForwardProfiles, portForwardProfiles);

  @override
  int get hashCode => Object.hash(
    protocol,
    port,
    username,
    credentialId,
    login,
    authKind,
    rdpCertificateSha256,
    Object.hashAll(portForwardProfiles),
  );

  static bool _sameProfiles(
    List<SshPortForwardProfile> a,
    List<SshPortForwardProfile> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Normalized address used to tell whether two Hosts are the same machine.
/// Ports are ignored on purpose: one machine offers SSH, RDP and VNC on
/// different ports. Case, surrounding whitespace, IPv6 brackets and a
/// trailing DNS root dot do not matter.
String hostAddressIdentity(String address) {
  var value = address.trim().toLowerCase();
  if (value.startsWith('[') && value.endsWith(']')) {
    value = value.substring(1, value.length - 1);
  }
  while (value.endsWith('.') && value.length > 1) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/// Address and port for people, an IPv6 address in brackets. Display only:
/// what is stored, compared or sent keeps its own form.
String displayEndpoint(String address, int port) =>
    address.contains(':') && !address.startsWith('[')
    ? '[$address]:$port'
    : '$address:$port';

class HostRecord {
  const HostRecord({
    required this.id,
    required this.name,
    required this.address,
    int? port,
    this.protocol = HostProtocol.ssh,
    this.rdpCertificateSha256,
    this.username = '',
    this.groupId,
    this.credentialId,
    this.login,
    this.jumpHostId,
    this.authKind = AuthKind.password,
    this.color = 0,
    this.tags = const [],
    this.portForwardProfiles = const [],
    this.isFavorite = false,
    this.lastConnected,
    this.revisionId,
    this.baseRevisionId,
    this.online = false,
    this.manifest,
    this.otherEndpoints = const [],
    HostProtocol? defaultProtocol,
  }) : port =
           port ??
           (protocol == HostProtocol.rdp
               ? 3389
               : protocol == HostProtocol.vnc
               ? 5900
               : protocol == HostProtocol.telnet
               ? 23
               : protocol == HostProtocol.adb
               ? 5555
               : 22),
       _defaultProtocol = defaultProtocol;

  /// The protocols besides the active one ([protocol]) this Host offers at
  /// the same address, in [HostProtocol] order. Never contains [protocol].
  /// Empty for an ordinary single-protocol Host.
  final List<HostEndpoint> otherEndpoints;

  /// Stored default when this record is a view for another protocol (see
  /// [forProtocol]); null when the active protocol is the default.
  final HostProtocol? _defaultProtocol;

  final String id;
  final String name;
  final String address;
  final int port;
  final HostProtocol protocol;
  final String? rdpCertificateSha256;
  final String username;
  final String? groupId;
  final String? credentialId;
  final HostLogin? login;

  /// Optional ID of the next Host used to reach this Host over SSH.
  /// References form a bounded, acyclic chain of at most [maxJumpHostHops].
  final String? jumpHostId;
  final AuthKind authKind;
  final int color;
  final List<String> tags;
  final List<SshPortForwardProfile> portForwardProfiles;
  final bool isFavorite;
  final DateTime? lastConnected;
  final String? revisionId;
  final String? baseRevisionId;
  final bool online;
  final Map<String, Object?>? manifest;

  // ---------------------------------------------------------------------
  // Multi-protocol Hosts (docs/MULTI-PROTOCOL-HOSTS.md)
  //
  // The top-level connection fields (protocol, port, username, credentialId,
  // login, authKind, rdpCertificateSha256, portForwardProfiles) always
  // describe the *active* endpoint. A record read from storage is active on
  // its default protocol. [forProtocol] returns a view of the same Host,
  // active on another of its protocols, with the same id. Every connection
  // path takes such a view, so code that reads `host.protocol`, `host.port`
  // or `host.login` keeps working unchanged. Saving a view stores the whole
  // Host again with its default unchanged: [toJson] is canonical.
  // ---------------------------------------------------------------------

  /// The protocol this Host connects with when none is chosen (shown first,
  /// used by a plain click).
  HostProtocol get defaultProtocol => _defaultProtocol ?? protocol;

  /// True when this record is a view for a protocol other than the default.
  bool get isProtocolView =>
      _defaultProtocol != null && _defaultProtocol != protocol;

  /// The active endpoint, from the top-level fields.
  HostEndpoint get activeEndpoint => HostEndpoint(
    protocol: protocol,
    port: port,
    username: username,
    credentialId: credentialId,
    login: login,
    authKind: authKind,
    rdpCertificateSha256: rdpCertificateSha256,
    portForwardProfiles: portForwardProfiles,
  );

  /// Every endpoint: the default first, then the others in [HostProtocol]
  /// order.
  List<HostEndpoint> get endpoints {
    final all = [activeEndpoint, ...otherEndpoints]
      ..sort((a, b) => a.protocol.index.compareTo(b.protocol.index));
    final primary = defaultProtocol;
    final index = all.indexWhere((e) => e.protocol == primary);
    if (index > 0) all.insert(0, all.removeAt(index));
    return List.unmodifiable(all);
  }

  /// The protocols this Host offers, default first.
  List<HostProtocol> get protocols =>
      endpoints.map((e) => e.protocol).toList(growable: false);

  bool get isMultiProtocol => otherEndpoints.isNotEmpty;

  bool supports(HostProtocol value) =>
      protocol == value || otherEndpoints.any((e) => e.protocol == value);

  HostEndpoint? endpointFor(HostProtocol value) {
    if (protocol == value) return activeEndpoint;
    for (final endpoint in otherEndpoints) {
      if (endpoint.protocol == value) return endpoint;
    }
    return null;
  }

  /// A view of this Host active on [value] (same id, same shared fields).
  /// Throws [StateError] when the Host does not offer [value].
  HostRecord forProtocol(HostProtocol value) {
    if (value == protocol) return this;
    final target = endpointFor(value);
    if (target == null) {
      throw StateError('Host $id does not offer ${value.label}.');
    }
    final others =
        [
          activeEndpoint,
          ...otherEndpoints.where((e) => e.protocol != value),
        ]..sort((a, b) => a.protocol.index.compareTo(b.protocol.index));
    final primary = defaultProtocol;
    return _withActive(
      target,
      others,
      defaultProtocol: primary == value ? null : primary,
    );
  }

  /// [forProtocol], or null when the Host does not offer [value].
  HostRecord? tryForProtocol(HostProtocol? value) =>
      value == null || !supports(value) ? null : forProtocol(value);

  /// This Host active on its default protocol (what [toJson] stores).
  HostRecord get canonical {
    if (!isProtocolView) {
      return _defaultProtocol == null ? this : _clearDefaultMarker();
    }
    return forProtocol(_defaultProtocol!);
  }

  /// Adds [endpoint], or replaces this Host's endpoint for its protocol. The
  /// active protocol and the default stay as they are.
  HostRecord withEndpoint(HostEndpoint endpoint) {
    if (endpoint.protocol == protocol) {
      return _withActive(
        endpoint,
        otherEndpoints,
        defaultProtocol: _defaultProtocol,
      );
    }
    final others = [
      ...otherEndpoints.where((e) => e.protocol != endpoint.protocol),
      endpoint,
    ]..sort((a, b) => a.protocol.index.compareTo(b.protocol.index));
    return _withActive(
      activeEndpoint,
      others,
      defaultProtocol: _defaultProtocol,
    );
  }

  /// Removes [value]. Removing the active protocol makes the default (or,
  /// when [value] is the default, the first remaining protocol) active and
  /// default. Throws [StateError] when [value] is the only protocol.
  HostRecord withoutProtocol(HostProtocol value) {
    if (!supports(value)) return this;
    if (!isMultiProtocol) {
      throw StateError('A Host needs at least one protocol.');
    }
    if (value != protocol) {
      return _withActive(
        activeEndpoint,
        otherEndpoints.where((e) => e.protocol != value).toList(),
        defaultProtocol: _defaultProtocol == value ? null : _defaultProtocol,
      );
    }
    final remaining = endpoints.where((e) => e.protocol != value).toList();
    final next = remaining.first;
    return _withActive(next, remaining.skip(1).toList(), defaultProtocol: null);
  }

  /// Makes [value] the default protocol (and the active one).
  HostRecord withDefaultProtocol(HostProtocol value) =>
      forProtocol(value)._clearDefaultMarker();

  HostRecord _clearDefaultMarker() => _withActive(
    activeEndpoint,
    otherEndpoints,
    defaultProtocol: null,
  );

  HostRecord _withActive(
    HostEndpoint active,
    List<HostEndpoint> others, {
    required HostProtocol? defaultProtocol,
  }) => HostRecord(
    id: id,
    name: name,
    address: address,
    port: active.port,
    protocol: active.protocol,
    rdpCertificateSha256: active.rdpCertificateSha256,
    username: active.username,
    groupId: groupId,
    credentialId: active.credentialId,
    login: active.login,
    jumpHostId: jumpHostId,
    authKind: active.authKind,
    color: color,
    tags: tags,
    portForwardProfiles: active.portForwardProfiles,
    isFavorite: isFavorite,
    lastConnected: lastConnected,
    revisionId: revisionId,
    baseRevisionId: baseRevisionId,
    online: online,
    manifest: manifest,
    otherEndpoints: List.unmodifiable(others),
    defaultProtocol: defaultProtocol == active.protocol
        ? null
        : defaultProtocol,
  );

  /// Same machine as [other]: equal [hostAddressIdentity], ports ignored.
  bool sameAddressAs(HostRecord other) =>
      hostAddressIdentity(address).isNotEmpty &&
      hostAddressIdentity(address) == hostAddressIdentity(other.address);

  AnsibleInventoryImportMetadata? get ansibleInventoryImport =>
      readAnsibleInventoryMetadata(manifest);

  static const _legacySshKey = 'ssh_legacy_algorithms';

  /// The legacy SSH-only connection choice (`cloud` / `device`), kept in
  /// step with [HostConnectionSource.manifestKey] (design §13.1).
  static const sshConnectionModeKey = HostConnectionSource.legacySshKey;

  /// The explicit Connection Source after legacy reconciliation; null when
  /// unset (Local, or the account's SSH default).
  HostConnectionSource? get connectionSource =>
      HostConnectionSource.ofHost(this);

  /// Derived from [connectionSource] for SSH Hosts: Server is true, Local
  /// and a remote client are false, unset is null (also for other
  /// protocols).
  bool? get prefersCloudSsh => protocol != HostProtocol.ssh
      ? null
      : switch (connectionSource?.kind) {
          null => null,
          HostConnectionSourceKind.server => true,
          _ => false,
        };

  /// Writes Server (true), Local (false) or unset (null) as this SSH Host's
  /// Connection Source. Other protocols only lose a stale legacy SSH key.
  HostRecord copyWithCloudSshPreference(bool? cloud) {
    if (!supports(HostProtocol.ssh)) {
      if (manifest?.containsKey(sshConnectionModeKey) != true) return this;
      final settings = {...?manifest}..remove(sshConnectionModeKey);
      return copyWith(manifest: settings, clearManifest: settings.isEmpty);
    }
    return HostConnectionSource.write(
      this,
      switch (cloud) {
        null => null,
        true => HostConnectionSource.server,
        false => HostConnectionSource.local,
      },
    );
  }

  // Records predating the switch used compatibility mode. Keep that
  // interpretation on read, and write the preference explicitly on creation.
  bool get legacySshEnabled =>
      supports(HostProtocol.ssh) && (legacySshPreference ?? true);

  bool? get legacySshPreference => switch (manifest?[_legacySshKey]) {
    final bool enabled => enabled,
    _ => null,
  };

  HostRecord copyWithLegacySsh(bool enabled, {bool explicit = false}) {
    if (supports(HostProtocol.ssh)) {
      if (!explicit && legacySshEnabled == enabled) return this;
      return copyWith(manifest: {...?manifest, _legacySshKey: enabled});
    }
    if (manifest?.containsKey(_legacySshKey) != true) return this;
    final settings = {...?manifest}..remove(_legacySshKey);
    return copyWith(manifest: settings, clearManifest: settings.isEmpty);
  }

  String get _operatingSystemEndpoint =>
      jsonEncode([protocol.name, address, port, username, jumpHostId]);

  HostOperatingSystem? get detectedOperatingSystem {
    final metadata = manifest?[hostOperatingSystemManifestKey];
    if (metadata is! Map || metadata['endpoint'] != _operatingSystemEndpoint) {
      return null;
    }
    return HostOperatingSystem.read(manifest);
  }

  HostRecord copyWithDetectedOperatingSystem(HostOperatingSystem system) =>
      copyWith(
        manifest: {
          ...?manifest,
          hostOperatingSystemManifestKey: {
            ...system.toJson(),
            'endpoint': _operatingSystemEndpoint,
          },
        },
      );

  /// For people: an IPv6 address is bracketed, as everywhere else.
  String get endpoint => displayEndpoint(address, port);

  /// Shown when picking or reading a saved host, including protocols such
  /// as ADB that authenticate the client without a username.
  String get endpointLabel => username.isEmpty
      ? '${protocol.label} · $endpoint'
      : '$username@$endpoint';

  String? validate() {
    final issue = _validateActive();
    if (issue != null || otherEndpoints.isEmpty) return issue;
    final seen = {protocol};
    for (final endpoint in otherEndpoints) {
      if (!seen.add(endpoint.protocol)) {
        return currentL10n.hostProtocolListedTwice(endpoint.protocol.label);
      }
    }
    for (final endpoint in otherEndpoints) {
      final issue = forProtocol(endpoint.protocol)._validateActive();
      if (issue != null) return '${endpoint.protocol.label}: $issue';
    }
    return null;
  }

  String? _validateActive() {
    if (rdpCertificateSha256 != null &&
        (protocol != HostProtocol.rdp ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(rdpCertificateSha256!)))
      {
return currentL10n.rdpCertificateFingerprintMustContain64;
}
    if (name.trim().isEmpty) return currentL10n.hostNameIsRequired;
    if (address.trim().isEmpty) return currentL10n.hostAddressIsRequired;
    if (port < 1 || port > 65535) return currentL10n.portMustBeBetween1And;
    if (protocol == HostProtocol.ssh && username.trim().isEmpty)
      {
return currentL10n.usernameIsRequired;
}
    if (protocol == HostProtocol.adb &&
        (username.isNotEmpty ||
            login != null ||
            credentialId != null ||
            authKind != AuthKind.password ||
            portForwardProfiles.isNotEmpty)) {
      return currentL10n.adbHostInvalid;
    }
    if (protocol == HostProtocol.telnet &&
        (jumpHostId != null ||
            portForwardProfiles.isNotEmpty ||
            authKind != AuthKind.password ||
            credentialId != null ||
            login != null)) {
      return currentL10n.telnetHostSettingsInvalid;
    }
    if (protocol != HostProtocol.ssh &&
        (portForwardProfiles.isNotEmpty ||
            authKind != AuthKind.password ||
            credentialId != null)) {
      return currentL10n.remoteDesktopsUsePasswordLoginWithout;
    }
    if (login != null) {
      final issue = login!.validate();
      if (issue != null) return issue;
      if (credentialId != null || authKind != login!.kind) {
        return currentL10n.hostLoginAndAuthenticationSettingsDo;
      }
    }
    if (portForwardProfiles.length > maxHostPortForwardProfiles) {
      return currentL10n.aHostCanHaveAtMost2(maxHostPortForwardProfiles);
    }
    final profileIds = <String>{};
    final listeners = <String>{};
    for (final profile in portForwardProfiles) {
      final issue = profile.validate();
      if (issue != null) return issue;
      if (!profileIds.add(profile.id)) {
        return currentL10n.forwardProfileIdsMustBeUnique;
      }
      if (profile.bindPort != 0) {
        final address = _normalizedForwardBindAddress(profile.bindAddress);
        final side = profile.type == SshPortForwardType.remote
            ? 'remote'
            : 'device';
        if (!listeners.add('$side|$address|${profile.bindPort}')) {
          return currentL10n.forwardListenerAddressAndPortMust;
        }
      }
    }
    return null;
  }

  HostRecord copyWith({
    String? name,
    String? address,
    int? port,
    HostProtocol? protocol,
    String? rdpCertificateSha256,
    bool clearRdpCertificate = false,
    String? username,
    String? groupId,
    bool clearGroup = false,
    String? credentialId,
    bool clearCredential = false,
    HostLogin? login,
    bool clearLogin = false,
    String? jumpHostId,
    bool clearJumpHost = false,
    AuthKind? authKind,
    int? color,
    List<String>? tags,
    List<SshPortForwardProfile>? portForwardProfiles,
    bool? isFavorite,
    DateTime? lastConnected,
    String? revisionId,
    String? baseRevisionId,
    bool? online,
    Map<String, Object?>? manifest,
    bool clearManifest = false,
    List<HostEndpoint>? otherEndpoints,
  }) => HostRecord(
    id: id,
    name: name ?? this.name,
    address: address ?? this.address,
    port: port ?? this.port,
    protocol: protocol ?? this.protocol,
    rdpCertificateSha256: clearRdpCertificate
        ? null
        : rdpCertificateSha256 ?? this.rdpCertificateSha256,
    username: username ?? this.username,
    groupId: clearGroup ? null : groupId ?? this.groupId,
    credentialId: clearCredential ? null : credentialId ?? this.credentialId,
    login: clearLogin ? null : login ?? this.login,
    jumpHostId: clearJumpHost ? null : jumpHostId ?? this.jumpHostId,
    authKind: authKind ?? login?.kind ?? this.authKind,
    color: color ?? this.color,
    tags: tags ?? this.tags,
    portForwardProfiles: portForwardProfiles ?? this.portForwardProfiles,
    isFavorite: isFavorite ?? this.isFavorite,
    lastConnected: lastConnected ?? this.lastConnected,
    revisionId: revisionId ?? this.revisionId,
    baseRevisionId: baseRevisionId ?? this.baseRevisionId,
    online: online ?? this.online,
    manifest: clearManifest ? null : manifest ?? this.manifest,
    otherEndpoints: otherEndpoints ?? this.otherEndpoints,
    defaultProtocol: _defaultProtocol,
  );

  HostRecord copyWithAnsibleInventoryImport(
    AnsibleInventoryImportMetadata? metadata,
  ) {
    final nextManifest = writeAnsibleInventoryMetadata(manifest, metadata);
    return copyWith(
      manifest: nextManifest,
      clearManifest: nextManifest == null,
    );
  }

  /// Stored form, always canonical: the top-level connection fields are the
  /// default endpoint (what older clients read as the Host) and `endpoints`
  /// lists the other protocols. A view from [forProtocol] stores the same
  /// JSON as the record it came from.
  Map<String, Object?> toJson() =>
      isProtocolView || _defaultProtocol != null
      ? canonical._activeJson()
      : _activeJson();

  Map<String, Object?> _activeJson() => {
    'id': id,
    'type': RecordKind.host.name,
    'name': name,
    'address': address,
    'port': port,
    if (protocol != HostProtocol.ssh) 'protocol': protocol.name,
    if (rdpCertificateSha256 != null) 'rdp_cert_sha256': rdpCertificateSha256,
    'username': username,
    'group_id': groupId,
    'credential_id': credentialId,
    if (login != null) 'login': login!.toJson(),
    'jump_host_id': jumpHostId,
    'auth_kind': authKind.name,
    'color': color,
    'tags': tags,
    if (portForwardProfiles.isNotEmpty)
      'port_forward_profiles': portForwardProfiles
          .map((profile) => profile.toJson())
          .toList(growable: false),
    'is_favorite': isFavorite,
    if (otherEndpoints.isNotEmpty)
      'endpoints': otherEndpoints
          .map((endpoint) => endpoint.toJson())
          .toList(growable: false),
    if (manifest != null) '_manifest': manifest,
  };

  factory HostRecord.fromJson(Map<String, dynamic> json) {
    final manifest = _recordManifestFromJson(json);
    readAnsibleInventoryMetadata(manifest);
    return HostRecord(
      id: json['id'] as String,
      name: json['name'] as String? ?? currentL10n.unnamedHost,
      address: json['address'] as String? ?? '',
      port:
          (json['port'] as num?)?.toInt() ??
          HostProtocol.parse(json['protocol']).defaultPort,
      protocol: HostProtocol.parse(json['protocol']),
      rdpCertificateSha256: json['rdp_cert_sha256'] as String?,
      username: json['username'] as String? ?? '',
      groupId: json['group_id'] as String?,
      credentialId: json['credential_id'] as String?,
      login: json.containsKey('login')
          ? HostLogin.fromJson(json['login'])
          : null,
      jumpHostId: json['jump_host_id'] as String?,
      authKind: AuthKind.values.firstWhere(
        (v) => v.name == json['auth_kind'],
        orElse: () => AuthKind.password,
      ),
      color: (json['color'] as num?)?.toInt() ?? 0,
      tags: (json['tags'] as List<dynamic>? ?? const []).cast<String>(),
      portForwardProfiles: _portForwardProfilesFromJson(
        json['port_forward_profiles'],
      ),
      isFavorite: json['is_favorite'] as bool? ?? false,
      revisionId: json['revision_id'] as String?,
      manifest: manifest,
      otherEndpoints: hostEndpointsFromJson(
        json['endpoints'],
        HostProtocol.parse(json['protocol']),
      ),
    );
  }

  static const demo = [
    HostRecord(
      id: 'demo-edge-01',
      name: 'Production · Edge 01',
      address: 'edge-01.example.net',
      username: 'deploy',
      groupId: 'production',
      color: 0,
      tags: ['production', 'api'],
      isFavorite: true,
      online: true,
    ),
    HostRecord(
      id: 'demo-db-01',
      name: 'Primary database',
      address: '10.14.0.8',
      username: 'admin',
      groupId: 'production',
      color: 1,
      tags: ['production', 'database'],
    ),
    HostRecord(
      id: 'demo-staging',
      name: 'Staging cluster',
      address: 'staging-01.example.net',
      username: 'ubuntu',
      groupId: 'staging',
      color: 2,
      tags: ['staging'],
      lastConnected: null,
    ),
    HostRecord(
      id: 'demo-nas',
      name: 'Home lab NAS',
      address: '192.168.1.20',
      username: 'alex',
      groupId: 'homelab',
      color: 3,
      tags: ['homelab', 'storage'],
    ),
  ];
}

/// Parses a stored Host's `endpoints` list: at most one entry per protocol,
/// none for the Host's top-level (default) [primary] protocol. Sorted in
/// [HostProtocol] order.
List<HostEndpoint> hostEndpointsFromJson(Object? raw, HostProtocol primary) {
  if (raw == null) return const [];
  if (raw is! List || raw.length >= HostProtocol.values.length) {
    throw const FormatException('Host endpoints are invalid');
  }
  final seen = {primary};
  final endpoints = <HostEndpoint>[];
  for (final entry in raw) {
    final endpoint = HostEndpoint.fromJson(entry);
    if (!seen.add(endpoint.protocol)) {
      throw const FormatException('Host endpoints repeat a protocol');
    }
    endpoints.add(endpoint);
  }
  endpoints.sort((a, b) => a.protocol.index.compareTo(b.protocol.index));
  return List.unmodifiable(endpoints);
}

List<SshPortForwardProfile> _portForwardProfilesFromJson(Object? raw) {
  if (raw == null) return const [];
  if (raw is! List || raw.length > maxHostPortForwardProfiles) {
    throw const FormatException('Host port forward profiles are invalid');
  }
  final profiles = raw
      .map((entry) {
        if (entry is! Map) {
          throw const FormatException('Host port forward profile is invalid');
        }
        return SshPortForwardProfile.fromJson(Map<String, dynamic>.from(entry));
      })
      .toList(growable: false);
  if (profiles.map((profile) => profile.id).toSet().length != profiles.length) {
    throw const FormatException('Host port forward profile IDs are duplicated');
  }
  final listeners = <String>{};
  for (final profile in profiles) {
    if (profile.bindPort == 0) continue;
    final address = _normalizedForwardBindAddress(profile.bindAddress);
    final side = profile.type == SshPortForwardType.remote
        ? 'remote'
        : 'device';
    if (!listeners.add('$side|$address|${profile.bindPort}')) {
      throw const FormatException('Host port forward listeners are duplicated');
    }
  }
  return profiles;
}

String _normalizedForwardBindAddress(String address) {
  final normalized = address.toLowerCase();
  return normalized == 'localhost' ? '127.0.0.1' : normalized;
}

class CredentialRecord {
  const CredentialRecord({
    required this.id,
    required this.name,
    required this.username,
    this.kind = AuthKind.password,
    this.secret,
    this.privateKey,
    this.passphrase,
    this.fingerprint,
    this.certificate,
    this.revisionId,
    this.manifest,
  });

  final String id;
  final String name;
  final String username;
  final AuthKind kind;
  final String? secret;
  final String? privateKey;
  final String? passphrase;
  final String? fingerprint;

  /// Optional OpenSSH user certificate (`*-cert.pub` line) bound to
  /// [privateKey]. Public data, but treated as a credential field for merge
  /// review because it changes which identity authenticates.
  final String? certificate;
  final String? revisionId;
  final Map<String, Object?>? manifest;

  Map<String, Object?> toJson() => {
    'id': id,
    'type': RecordKind.credential.name,
    'name': name,
    'username': username,
    'kind': kind.name,
    if (secret != null) 'secret': secret,
    if (privateKey != null) 'private_key': privateKey,
    if (passphrase != null) 'passphrase': passphrase,
    if (fingerprint != null) 'fingerprint': fingerprint,
    if (certificate != null) 'certificate': certificate,
    if (manifest != null) '_manifest': manifest,
  };

  factory CredentialRecord.fromJson(Map<String, dynamic> json) =>
      CredentialRecord(
        id: json['id'] as String,
        name: json['name'] as String? ?? 'Credential',
        username: json['username'] as String? ?? '',
        kind: AuthKind.values.firstWhere(
          (value) => value.name == json['kind'],
          orElse: () => AuthKind.password,
        ),
        secret: json['secret'] as String?,
        privateKey: json['private_key'] as String?,
        passphrase: json['passphrase'] as String?,
        fingerprint: json['fingerprint'] as String?,
        certificate: json['certificate'] as String?,
        manifest: _recordManifestFromJson(json),
      );
}

class SnippetRecord {
  const SnippetRecord({
    required this.id,
    required this.title,
    required this.body,
    this.shell = 'bash',
    this.executionMode = SnippetExecutionMode.script,
    this.program = '',
    this.arguments = const [],
    this.parameters = const [],
    this.tags = const [],
    this.revisionId,
    this.manifest,
  });

  final String id;
  final String title;
  final String body;
  final String shell;
  final SnippetExecutionMode executionMode;
  final String program;
  final List<SnippetArgument> arguments;
  final List<SnippetParameter> parameters;
  final List<String> tags;
  final String? revisionId;
  final Map<String, Object?>? manifest;

  Map<String, Object?> toJson() => {
    'id': id,
    'type': RecordKind.snippet.name,
    'title': title,
    'body': body,
    'shell_kind': shell,
    if (executionMode != SnippetExecutionMode.script) ...{
      'execution_mode': executionMode.name,
      'program': program,
      'arguments': arguments.map((argument) => argument.toJson()).toList(),
      'parameters': parameters.map((parameter) => parameter.toJson()).toList(),
    },
    'tags': tags,
    if (manifest != null) '_manifest': manifest,
  };

  factory SnippetRecord.fromJson(Map<String, dynamic> json) {
    final rawMode = json['execution_mode'] as String?;
    final mode = SnippetExecutionMode.values.firstWhere(
      (value) => value.name == (rawMode ?? 'script'),
      orElse: () =>
          throw FormatException('Unknown snippet execution mode: $rawMode'),
    );
    final rawArguments = json['arguments'];
    final rawParameters = json['parameters'];
    if (rawArguments != null && rawArguments is! List) {
      throw const FormatException('Snippet arguments must be a JSON array');
    }
    if (rawParameters != null && rawParameters is! List) {
      throw const FormatException('Snippet parameters must be a JSON array');
    }
    return SnippetRecord(
      id: json['id'] as String,
      title: json['title'] as String? ?? currentL10n.untitledSnippet,
      body: json['body'] as String? ?? '',
      shell: json['shell_kind'] as String? ?? 'bash',
      executionMode: mode,
      program: json['program'] as String? ?? '',
      arguments: (rawArguments as List<dynamic>? ?? const [])
          .map((value) => SnippetArgument.fromJson(value))
          .toList(growable: false),
      parameters: (rawParameters as List<dynamic>? ?? const [])
          .map((value) => SnippetParameter.fromJson(value))
          .toList(growable: false),
      tags: (json['tags'] as List<dynamic>? ?? const []).cast<String>(),
      manifest: _recordManifestFromJson(json),
    );
  }
}

enum SnippetExecutionMode { script, bashCommand }

enum SnippetParameterType { text, credentialSecret }

class SnippetParameter {
  const SnippetParameter.text({required this.name, this.defaultValue})
    : type = SnippetParameterType.text,
      credentialId = null;

  const SnippetParameter.credential({
    required this.name,
    required this.credentialId,
  }) : type = SnippetParameterType.credentialSecret,
       defaultValue = null;

  final String name;
  final SnippetParameterType type;
  final String? defaultValue;
  final String? credentialId;

  Map<String, Object?> toJson() => {
    'name': name,
    'type': type.name,
    if (defaultValue != null) 'default': defaultValue,
    if (credentialId != null) 'credential_id': credentialId,
  };

  factory SnippetParameter.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Snippet parameter must be a JSON object');
    }
    final json = Map<String, dynamic>.from(value);
    final name = json['name'];
    final type = json['type'];
    if (name is! String || type is! String) {
      throw const FormatException('Snippet parameter requires name and type');
    }
    return switch (type) {
      'text' => SnippetParameter._parseTextSnippetParameter(json, name),
      'credentialSecret' => SnippetParameter._parseCredentialSnippetParameter(
        json,
        name,
      ),
      _ => throw FormatException('Unknown snippet parameter type: $type'),
    };
  }

  static SnippetParameter _parseTextSnippetParameter(
    Map<String, dynamic> json,
    String name,
  ) {
    _requireSnippetKeys(json, const {'name', 'type', 'default'});
    if (json.containsKey('credential_id')) {
      throw const FormatException(
        'Text parameters cannot reference Credentials',
      );
    }
    return SnippetParameter.text(
      name: name,
      defaultValue: json['default'] as String?,
    );
  }

  static SnippetParameter _parseCredentialSnippetParameter(
    Map<String, dynamic> json,
    String name,
  ) {
    _requireSnippetKeys(json, const {'name', 'type', 'credential_id'});
    if (json.containsKey('default')) {
      throw const FormatException('Credential parameters cannot have defaults');
    }
    final credentialId = json['credential_id'];
    if (credentialId is! String || credentialId.isEmpty) {
      throw const FormatException(
        'Credential parameter requires credential_id',
      );
    }
    return SnippetParameter.credential(name: name, credentialId: credentialId);
  }
}

class SnippetArgument {
  const SnippetArgument.literal(this.value) : parameter = null;
  const SnippetArgument.reference(this.parameter) : value = null;

  final String? value;
  final String? parameter;

  Map<String, Object?> toJson() => parameter == null
      ? {'kind': 'literal', 'value': value}
      : {'kind': 'parameter', 'name': parameter};

  factory SnippetArgument.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Snippet argument must be a JSON object');
    }
    final json = Map<String, dynamic>.from(value);
    return switch (json['kind']) {
      'literal' when json['value'] is String =>
        SnippetArgument._parseLiteralSnippetArgument(json),
      'parameter' when json['name'] is String =>
        SnippetArgument._parseReferenceSnippetArgument(json),
      _ => throw const FormatException('Invalid snippet argument object'),
    };
  }

  static SnippetArgument _parseLiteralSnippetArgument(
    Map<String, dynamic> json,
  ) {
    _requireSnippetKeys(json, const {'kind', 'value'});
    return SnippetArgument.literal(json['value'] as String);
  }

  static SnippetArgument _parseReferenceSnippetArgument(
    Map<String, dynamic> json,
  ) {
    _requireSnippetKeys(json, const {'kind', 'name'});
    return SnippetArgument.reference(json['name'] as String);
  }
}

void _requireSnippetKeys(Map<String, dynamic> json, Set<String> allowed) {
  if (json.keys.any((key) => !allowed.contains(key))) {
    throw const FormatException(
      'Snippet definition contains unsupported fields',
    );
  }
}

class GroupRecord {
  const GroupRecord({
    required this.id,
    required this.name,
    this.color = 0,
    this.parentId,
    this.defaultCredentialId,
    this.manifest,
  });

  final String id;
  final String name;
  final int color;
  final String? parentId;
  final String? defaultCredentialId;
  final Map<String, Object?>? manifest;

  Map<String, Object?> toJson() => {
    'id': id,
    'type': RecordKind.group.name,
    'name': name,
    'color': color,
    'parent_id': parentId,
    if (defaultCredentialId != null)
      'default_credential_id': defaultCredentialId,
    if (manifest != null) '_manifest': manifest,
  };

  factory GroupRecord.fromJson(Map<String, dynamic> json) {
    const payloadKeys = {
      'id',
      'type',
      'name',
      'color',
      'parent_id',
      'default_credential_id',
      '_record_id',
      '_revision_id',
      '_manifest',
    };
    if (json.keys.any((key) => !payloadKeys.contains(key)) ||
        !json.keys.toSet().containsAll(const {
          'id',
          'type',
          'name',
          'color',
          'parent_id',
        })) {
      throw const FormatException('Group record has an invalid field set.');
    }

    final id = json['id'];
    final type = json['type'];
    final name = json['name'];
    final color = json['color'];
    final parentId = json['parent_id'];
    final defaultCredentialId = json['default_credential_id'];
    final recordId = json['_record_id'];
    final revisionId = json['_revision_id'];
    if (id is! String || !_isCanonicalGroupUuid(id)) {
      throw const FormatException('Group id must be a canonical UUID.');
    }
    if (type != RecordKind.group.name) {
      throw const FormatException('Group record type is invalid.');
    }
    if (json.containsKey('_record_id') &&
        (recordId is! String ||
            !_isCanonicalGroupUuid(recordId) ||
            recordId != id)) {
      throw const FormatException('Group repository record id is invalid.');
    }
    if (json.containsKey('_revision_id') &&
        (revisionId is! String || !_isCanonicalGroupUuid(revisionId))) {
      throw const FormatException('Group revision id is invalid.');
    }
    if (name is! String ||
        name.trim().isEmpty ||
        utf8.encode(name.trim()).length > 256 ||
        RegExp(r'[\u0000-\u001f\u007f]').hasMatch(name)) {
      throw const FormatException('Group name is invalid.');
    }
    if (color is! int || color < 0 || color > 0x7fffffff) {
      throw const FormatException('Group color is invalid.');
    }
    if (parentId != null &&
        (parentId is! String || !_isCanonicalGroupUuid(parentId))) {
      throw const FormatException('Group parent id is invalid.');
    }
    if (defaultCredentialId != null &&
        (defaultCredentialId is! String ||
            !_isCanonicalGroupUuid(defaultCredentialId))) {
      throw const FormatException('Group default credential id is invalid.');
    }
    Map<String, Object?>? manifest;
    if (json.containsKey('_manifest')) {
      final rawManifest = json['_manifest'];
      if (rawManifest == null) {
        manifest = null;
      } else if (rawManifest is! Map ||
          rawManifest.keys.any((key) => key is! String)) {
        throw const FormatException('Group manifest must be a JSON object.');
      } else {
        manifest = Map<String, Object?>.from(rawManifest);
      }
    }
    return GroupRecord(
      id: id,
      name: name,
      color: color,
      parentId: parentId as String?,
      defaultCredentialId: defaultCredentialId as String?,
      manifest: manifest,
    );
  }
}

final _canonicalGroupUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

bool _isCanonicalGroupUuid(String value) => _canonicalGroupUuid.hasMatch(value);

/// Canonical comparison key for sibling Group names.
///
/// Group names are case-insensitive within one parent and ignore surrounding
/// whitespace. The stored display name itself is trimmed when it is saved.
String normalizeGroupName(String name) => name.trim().toLowerCase();
