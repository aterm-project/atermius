import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'local_vault_database.dart';

/// Mirrors drift_flutter's default database path. Only called once the
/// profile is locked and its database and sessions have closed.
Future<void> deleteIosVaultFiles(String id, {required bool icloud}) async {
  await removeIosVaultAt(
    await getApplicationDocumentsDirectory(),
    id,
    icloud: icloud,
  );
}

Future<void> removeIosVaultAt(
  Directory directory,
  String id, {
  required bool icloud,
}) async {
  final name = localVaultDatabaseName(
    id,
    prefix: icloud
        ? icloudVaultDatabaseNamePrefix
        : localVaultDatabaseNamePrefix,
  );
  final database = p.join(directory.path, '$name.sqlite');
  for (final suffix in ['-shm', '-wal', '-journal', '']) {
    final file = File('$database$suffix');
    try {
      await file.delete();
    } on PathNotFoundException {
      // Missing databases and interrupted deletions are safe to retry.
    }
  }
}
