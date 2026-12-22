import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'replacement_ticks_store.dart';

/// Native store: one small file, replaced atomically.
class FileReplacementTicksStore implements ReplacementTicksStore {
  Future<File> _file() async => File(
    '${(await getApplicationSupportDirectory()).path}/replacement-ticks-v1',
  );

  @override
  Future<String?> read() async {
    final file = await _file();
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> write(String value) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final temporary = await file.parent.createTemp('.replacement-ticks-');
    try {
      final candidate = File('${temporary.path}/value');
      await candidate.writeAsString(value, flush: true);
      await candidate.rename(file.path);
    } finally {
      await temporary.delete(recursive: true);
    }
  }
}

ReplacementTicksStore createReplacementTicksStore() =>
    FileReplacementTicksStore();
