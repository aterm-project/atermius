/// Reads one Vault for the list of credentials to replace, without selecting
/// it and without writing anything to this device: the signed membership
/// history and the current records come from the ordinary sync routes and are
/// verified like synchronized ones. The server learns nothing about the list.
library;

import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart' show SodiumException;

import '../api/api_client.dart';
import '../crypto/membership_rules.dart';
import '../crypto/vault_crypto.dart';
import '../domain/credential_replacement.dart';
import '../sync/sync_repository.dart' show validatedSignerDirectory;

const _pageSize = 100;
const _maxPages = 1000;

typedef VaultReplacementReading = ({List<ReplacementRow> rows, int unreadable});

/// [keys] maps `epoch:membershipVersion` to the Vault key, and `''` to the
/// current one. Null when the person was never a member of the Vault.
Future<VaultReplacementReading?> readVaultForReplacement({
  required ApiClient api,
  required VaultCrypto crypto,
  required DeviceIdentity identity,
  required String serverSpaceId,
  required VaultDescriptor vault,
  required Map<String, Uint8List> keys,
  required String userId,
}) async {
  final devices = [...await api.devices(), ...await api.vaultDevices(vault.id)];
  final signers = validatedSignerDirectory(
    identity: identity,
    devices: devices,
  );
  final accounts = {
    for (final device in devices)
      if (device['device_id'] case final String id)
        id: device['user_id'] as String?,
  };

  final response = await api.membership(vault.id);
  final entries =
      (response['manifests'] ??
              response['memberships'] ??
              response['entries'] ??
              response['chain'])
          as List? ??
      const [];
  final chain = await crypto.verifyMembershipChain(
    vaultId: vault.id,
    entries: [
      for (final entry in entries) Map<String, dynamic>.from(entry as Map),
    ],
    signerPublicKeys: signers,
    expectedLatestVersion: int.parse(vault.membershipVersion),
  );
  validateMembershipChainRules(
    chain: chain,
    signerUserId: (deviceId) => accounts[deviceId],
  );
  final standing = membershipStanding(chain, userId);
  if (!standing.wasMember) return null;

  /// Null for anything not signed by a known device, bound to this Vault and
  /// readable with a key this device holds.
  Future<VersionedRecord?> open(
    Object? raw,
    String recordId,
    Object? revisionId,
  ) async {
    if (raw is! Map) return null;
    try {
      final envelope = Map<String, dynamic>.from(raw);
      final header = crypto.validateRecordEnvelope(envelope);
      final signer = signers[header['device_id']];
      final version = header['membership_version'];
      final key = keys['${header['key_epoch']}:$version'] ?? keys[''];
      if (header['server_space_id'] != serverSpaceId ||
          header['vault_id'] != vault.id ||
          header['record_id'] != recordId ||
          header['revision_id'] != revisionId ||
          signer == null ||
          key == null) {
        return null;
      }
      final plaintext = await crypto.decryptRecord(
        vaultKey: Uint8List.fromList(key),
        envelope: envelope,
        authorPublicKey: Uint8List.fromList(signer),
      );
      if (plaintext['id'] != recordId) return null;
      return VersionedRecord(
        plaintext: plaintext,
        membershipVersion: int.parse('$version'),
        operation: '${header['operation']}',
      );
    } on FormatException {
      return null;
    } on SodiumException {
      return null;
    }
  }

  final snapshot = await api.createSnapshot(vault.id);
  final snapshotId = snapshot['snapshot_id'] as String;
  final records = <VersionedRecord>[];
  var unreadable = 0;
  String? cursor;
  for (var page = 0; ; page++) {
    if (page == _maxPages) {
      throw const FormatException('The Vault has too many records to list.');
    }
    final json = await api.snapshot(
      snapshotId,
      limit: _pageSize,
      pageCursor: cursor,
    );
    for (final item in (json['manifest'] as List).cast<Map>()) {
      if (item['kind'] == 'graveyard' || item['deleted'] == true) continue;
      final record = await open(
        item['envelope'],
        '${item['record_id']}',
        item['revision_id'],
      );
      if (record == null) {
        unreadable++;
      } else if (record.plaintext['deleted'] != true) {
        records.add(record);
      }
    }
    if (json['has_more'] != true) break;
    cursor = json['next_page_cursor'] as String;
  }

  Future<List<VersionedRecord?>> versions(String recordId) async {
    final Map<String, dynamic> history;
    try {
      history = await api.recordRevisions(vault.id, recordId);
    } on ApiException catch (error) {
      // No history on this server: nothing can be shown to have changed.
      if (const {404, 405, 501}.contains(error.statusCode)) return const [];
      rethrow;
    }
    return [
      for (final item in (history['revisions'] as List).cast<Map>())
        await open(item['envelope'], recordId, item['revision_id']),
    ];
  }

  final result = await replacementRows(
    vaultId: vault.id,
    records: records,
    lostAt: standing.lostAt,
    versions: versions,
  );
  return (rows: result.rows, unreadable: unreadable + result.unreadable);
}
