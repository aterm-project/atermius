import '../domain/models.dart';
import '../sync/sync_repository.dart';

typedef RecordSnapshot = ({
  List<Map<String, dynamic>> records,
  Map<String, String> headRevisionIds,
});

/// The local encrypted operations used by record writers. Repository
/// replacement, key lifetime, network sync and projection belong to the caller.
class RecordWriteStore {
  const RecordWriteStore(this._repository);

  final SyncRepository _repository;

  Iterable<String> get unavailableRecordIds => _repository.unavailableRecordIds;

  Future<Map<String, dynamic>?> loadRecord(String id) =>
      _repository.loadRecord(id);

  Future<RecordSnapshot> snapshot() =>
      _repository.loadRecordsWithHeadRevisionSnapshot();

  Future<String> save({
    required String recordId,
    required Map<String, Object?> plaintext,
    required String? baseRevisionId,
    String? expectedCachedHeadRevisionId,
    Map<String, String>? expectedVaultHeadRevisionIds,
    bool preserveOutboxChain = false,
  }) async {
    final envelope = await _repository.saveRecord(
      recordId: recordId,
      plaintext: plaintext,
      baseRevisionId: baseRevisionId,
      expectedCachedHeadRevisionId: expectedCachedHeadRevisionId,
      expectedVaultHeadRevisionIds: expectedVaultHeadRevisionIds,
      preserveOutboxChain: preserveOutboxChain,
      operation: baseRevisionId == null ? 'create' : 'update',
    );
    return (envelope['header'] as Map<String, dynamic>)['revision_id']
        as String;
  }

  Future<void> delete(
    String id,
    RecordKind kind, {
    required String? baseRevisionId,
    Map<String, String>? expectedVaultHeadRevisionIds,
  }) async {
    await _repository.saveRecord(
      recordId: id,
      plaintext: {'id': id, 'type': kind.name, 'deleted': true},
      baseRevisionId: baseRevisionId,
      expectedCachedHeadRevisionId: expectedVaultHeadRevisionIds == null
          ? null
          : baseRevisionId,
      expectedVaultHeadRevisionIds: expectedVaultHeadRevisionIds,
      operation: 'delete',
      cleanupAttachmentJobsOnDelete: kind == RecordKind.host,
    );
  }
}
