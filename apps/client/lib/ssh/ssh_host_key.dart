import 'dart:convert';

import '../domain/known_host.dart';

class VerifiedTerminalHostKey {
  const VerifiedTerminalHostKey({
    required this.host,
    required this.port,
    required this.algorithm,
    required this.fingerprint,
  });

  final String host;
  final int port;
  final String algorithm;
  final String fingerprint;

  String get endpoint => endpointKey(host: host, port: port);
  String get key => '$endpoint|$algorithm';

  /// Includes the presented fingerprint so a changed key cannot consume a
  /// proof for another key at the same endpoint and algorithm.
  String get proofKey => jsonEncode([host, port, algorithm, fingerprint]);
}

class KnownHostApprovalRequest {
  const KnownHostApprovalRequest({
    required this.host,
    required this.port,
    required this.algorithm,
    required this.fingerprint,
    required this.previouslyRevoked,
    this.changed = false,
    this.savedKeys = const [],
    this.legacyAlgorithms = const [],
    this.offlineTransportUnavailable = false,
    this.tabId,
  });

  final String host;
  final int port;
  final String algorithm;
  final String fingerprint;
  final bool previouslyRevoked;

  /// Other keys ([savedKeys]) are trusted for this endpoint. Approving
  /// replaces them.
  final bool changed;
  final List<SavedHostKey> savedKeys;
  final List<String> legacyAlgorithms;
  final bool offlineTransportUnavailable;

  /// The tab whose connection asks: the review is shown inside that tab's
  /// pane, which is never selected for it (its tab shows a yellow dot).
  final String? tabId;

  String get endpoint => endpointKey(host: host, port: port);
}
