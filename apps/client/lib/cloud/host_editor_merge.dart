import 'package:flutter/foundation.dart' show listEquals;

import '../crypto/jcs.dart';
import '../desktop/desktop_resolution.dart' show vncSettingsManifestKey;
import '../desktop/rdp_settings.dart' show rdpSettingsManifestKey;
import '../domain/connection_source.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';

/// Reapply the user's edits to the current encrypted record's projection.
/// A version restore also owns color and forwarding. A normal edit preserves
/// those values from the latest revision. Neither operation mutates its inputs.
HostRecord mergeHostEditorChanges({
  required HostRecord original,
  required HostRecord edited,
  required HostRecord latest,
  bool restoreVersion = false,
}) {
  // A multi-protocol Host is merged in its stored (canonical) form: the
  // shared fields one by one, and each protocol's endpoint on its own.
  original = original.canonical;
  edited = edited.canonical;
  latest = latest.canonical;
  T choose<T>(String label, T originalValue, T editedValue, T latestValue) {
    final userChanged = editedValue != originalValue;
    final siblingChanged = latestValue != originalValue;
    if (userChanged && siblingChanged && editedValue != latestValue) {
      throw FormatException(currentL10n.theHostsLabelFieldWasAlso(label));
    }
    return userChanged ? editedValue : latestValue;
  }

  List<String> chooseTags() {
    final userChanged = !listEquals(edited.tags, original.tags);
    final siblingChanged = !listEquals(latest.tags, original.tags);
    if (userChanged &&
        siblingChanged &&
        !listEquals(edited.tags, latest.tags)) {
      throw FormatException(currentL10n.theHostsTagsFieldWasAlso);
    }
    return userChanged ? edited.tags : latest.tags;
  }

  // The Host editor does not own these; only a version restore sets them.
  // They belong to the SSH endpoint.
  List<SshPortForwardProfile> choosePortForwards(
    HostEndpoint? originalEndpoint,
    HostEndpoint? editedEndpoint,
    HostEndpoint? latestEndpoint,
  ) {
    final originalForwards = originalEndpoint?.portForwardProfiles ?? const [];
    final editedForwards = editedEndpoint?.portForwardProfiles ?? const [];
    final latestForwards = latestEndpoint?.portForwardProfiles ?? const [];
    if (!restoreVersion) {
      // A protocol the editor just added has none of its own yet.
      return latestEndpoint == null ? editedForwards : latestForwards;
    }
    final userChanged = !listEquals(editedForwards, originalForwards);
    final siblingChanged = !listEquals(latestForwards, originalForwards);
    if (userChanged &&
        siblingChanged &&
        !listEquals(editedForwards, latestForwards)) {
      throw FormatException(
        currentL10n.theHostsLabelFieldWasAlso(currentL10n.r7NavPortForwarding),
      );
    }
    return userChanged ? editedForwards : latestForwards;
  }

  // One protocol's endpoint. Port forwards are compared apart (above), so
  // they never make the editor's copy look changed.
  HostEndpoint? withoutForwards(HostEndpoint? endpoint) =>
      endpoint?.copyWith(portForwardProfiles: const []);

  HostEndpoint? chooseEndpoint(HostProtocol protocol) {
    final originalEndpoint = original.endpointFor(protocol);
    final editedEndpoint = edited.endpointFor(protocol);
    final latestEndpoint = latest.endpointFor(protocol);
    final o = withoutForwards(originalEndpoint);
    final e = withoutForwards(editedEndpoint);
    final l = withoutForwards(latestEndpoint);
    final HostEndpoint? chosen;
    if (e == o) {
      chosen = l;
    } else if (l == o || e == l) {
      chosen = e;
    } else if (o == null || e == null || l == null) {
      // Added on both sides differently, or removed on one side and
      // changed on the other.
      throw FormatException(
        currentL10n.theHostsLabelFieldWasAlso(protocol.label),
      );
    } else {
      chosen = HostEndpoint(
        protocol: protocol,
        port: choose(currentL10n.port2, o.port, e.port, l.port),
        username: choose(
          currentL10n.userName,
          o.username,
          e.username,
          l.username,
        ),
        credentialId: choose(
          currentL10n.sshCredentials2,
          o.credentialId,
          e.credentialId,
          l.credentialId,
        ),
        login: choose(currentL10n.sshSignInDetails, o.login, e.login, l.login),
        authKind: choose(
          currentL10n.authenticationMethod,
          o.authKind,
          e.authKind,
          l.authKind,
        ),
        rdpCertificateSha256: choose(
          currentL10n.rdpCertificate,
          o.rdpCertificateSha256,
          e.rdpCertificateSha256,
          l.rdpCertificateSha256,
        ),
      );
    }
    if (chosen == null) return null;
    return protocol == HostProtocol.ssh
        ? chosen.copyWith(
            portForwardProfiles: choosePortForwards(
              originalEndpoint,
              editedEndpoint,
              latestEndpoint,
            ),
          )
        : chosen;
  }

  // RDP and VNC settings live in the manifest. Each entry is one field:
  // the user's change wins over the latest head, a sibling change is kept,
  // and different changes to the same entry are a collision. Compared as
  // canonical JSON, so key order or a missing-versus-null entry is not a
  // change.
  Map<String, Object?>? chooseEditorManifest() {
    final next = {...?latest.manifest};
    for (final (key, label) in _hostEditorManifestEntries) {
      final originalValue = canonicalJson(original.manifest?[key]);
      final editedValue = canonicalJson(edited.manifest?[key]);
      final latestValue = canonicalJson(latest.manifest?[key]);
      final userChanged = editedValue != originalValue;
      if (userChanged &&
          latestValue != originalValue &&
          editedValue != latestValue) {
        throw FormatException(currentL10n.theHostsLabelFieldWasAlso(label));
      }
      if (!userChanged) continue;
      final value = edited.manifest?[key];
      if (value == null) {
        next.remove(key);
      } else {
        next[key] = value;
      }
    }
    return next.isEmpty ? null : next;
  }

  final endpoints = <HostEndpoint>[
    for (final protocol in HostProtocol.values)
      if (original.supports(protocol) ||
          edited.supports(protocol) ||
          latest.supports(protocol))
        ?chooseEndpoint(protocol),
  ];
  if (endpoints.isEmpty) {
    throw FormatException(
      currentL10n.theHostsLabelFieldWasAlso(currentL10n.protocol2),
    );
  }
  final wantedDefault = choose(
    currentL10n.protocol2,
    original.defaultProtocol,
    edited.defaultProtocol,
    latest.defaultProtocol,
  );
  final primary =
      endpoints.where((e) => e.protocol == wantedDefault).firstOrNull ??
      endpoints.first;

  return HostRecord(
    id: latest.id,
    name: choose(currentL10n.name, original.name, edited.name, latest.name),
    address: choose(
      currentL10n.address,
      original.address,
      edited.address,
      latest.address,
    ),
    port: primary.port,
    protocol: primary.protocol,
    rdpCertificateSha256: primary.rdpCertificateSha256,
    username: primary.username,
    groupId: choose(
      currentL10n.groups,
      original.groupId,
      edited.groupId,
      latest.groupId,
    ),
    credentialId: primary.credentialId,
    login: primary.login,
    jumpHostId: choose(
      currentL10n.jumpHost,
      original.jumpHostId,
      edited.jumpHostId,
      latest.jumpHostId,
    ),
    tags: chooseTags(),
    authKind: primary.authKind,
    color: restoreVersion
        ? choose(currentL10n.color2, original.color, edited.color, latest.color)
        : latest.color,
    portForwardProfiles: primary.portForwardProfiles,
    isFavorite: choose(
      'Favorite',
      original.isFavorite,
      edited.isFavorite,
      latest.isFavorite,
    ),
    lastConnected: latest.lastConnected,
    revisionId: latest.revisionId,
    baseRevisionId: latest.baseRevisionId,
    online: latest.online,
    manifest: chooseEditorManifest(),
    otherEndpoints: [
      for (final endpoint in endpoints)
        if (endpoint.protocol != primary.protocol) endpoint,
    ],
  ).copyWithLegacySsh(
    choose(
      currentL10n.legacySshCompatibility,
      original.legacySshEnabled,
      edited.legacySshEnabled,
      latest.legacySshEnabled,
    ),
  );
}

/// Whether [a] and [b] use the same credential for every protocol.
bool sameEndpointCredentials(HostRecord a, HostRecord b) {
  final left = {
    for (final endpoint in a.endpoints)
      endpoint.protocol: endpoint.credentialId,
  };
  final right = {
    for (final endpoint in b.endpoints)
      endpoint.protocol: endpoint.credentialId,
  };
  return left.length == right.length &&
      left.entries.every(
        (entry) =>
            right.containsKey(entry.key) && right[entry.key] == entry.value,
      );
}

/// Manifest entries the Host editor writes, with the label of the editor
/// section they come from. Every other entry (attachments, the detected
/// operating system, import metadata) has other writers and is taken from
/// the latest head.
List<(String, String)> get _hostEditorManifestEntries => [
  (rdpSettingsManifestKey, currentL10n.rdpOptions),
  (vncSettingsManifestKey, currentL10n.vncDisplay),
  // The Connection Source and its legacy SSH projection (design §13.1).
  (HostConnectionSource.manifestKey, currentL10n.connectionSourceTitle),
  (HostRecord.sshConnectionModeKey, currentL10n.connectionSourceTitle),
];
