/// What the signed-in account may do on this instance, as `GET /me` reports
/// it. The server decides every request again; this only chooses what to show.
library;

import 'package:flutter/foundation.dart';

/// Wire names of the instance capabilities.
abstract final class InstanceCapability {
  static const overviewRead = 'overview.read';
  static const accountsRead = 'accounts.read';
  static const accountsWrite = 'accounts.write';
  static const organizationsRead = 'organizations.read';
  static const organizationsWrite = 'organizations.write';
  static const vaultsRead = 'vaults.read';
  static const vaultsQuota = 'vaults.quota';
  static const auditRead = 'audit.read';
  static const rolesWrite = 'roles.write';

  /// Everything the server keeps for root administrators.
  static const root = 'root';
}

@immutable
class InstanceAccess {
  const InstanceAccess._({
    required this.role,
    required this.blockedByMfa,
    required this._capabilities,
    required this._everything,
  });

  static const none = InstanceAccess._(
    role: null,
    blockedByMfa: false,
    capabilities: {},
    everything: false,
  );

  /// A server without instance roles reports only `instance_admin`, which
  /// means everything.
  factory InstanceAccess.fromPolicy(Map<String, dynamic>? policy) {
    if (policy == null) return none;
    final root = policy['instance_admin'] == true;
    final list = policy['instance_capabilities'];
    if (list is! List) {
      return root
          ? const InstanceAccess._(
              role: 'root',
              blockedByMfa: false,
              capabilities: {},
              everything: true,
            )
          : none;
    }
    final role = policy['instance_role'];
    return InstanceAccess._(
      role: root ? 'root' : (role is String ? role : null),
      blockedByMfa: !root && policy['instance_role_blocked'] == 'mfa',
      capabilities: {...list.whereType<String>()},
      everything: root,
    );
  }

  /// `root`, `admin`, `auditor`, or null without an effective role.
  final String? role;

  /// A stored role that does not work until two-step sign-in is enabled.
  final bool blockedByMfa;

  final Set<String> _capabilities;
  final bool _everything;

  bool get isRoot => role == 'root';

  /// Whether the admin console has anything to say to this account.
  bool get opensConsole => role != null || blockedByMfa;

  bool can(String capability) =>
      _everything || _capabilities.contains(capability);

  /// Whether something [other] could do is gone here.
  bool losesAnythingOf(InstanceAccess other) =>
      (other._everything && !_everything) ||
      (other.role != null && role == null) ||
      (!_everything && other._capabilities.any((c) => !can(c)));
}
