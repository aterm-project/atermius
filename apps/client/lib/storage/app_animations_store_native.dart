import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'app_animations_store.dart';

/// Native store: one small file, replaced atomically (temporary file +
/// rename) so a crash never leaves a half-written value.
class FileAppAnimationsStore implements AppAnimationsStore {
  FileAppAnimationsStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directory;
  static const _maxLength = 16;

  Future<File> _file() async =>
      File('${(await _directory()).path}/app-animations-v1');

  @override
  Future<String?> read() async {
    final file = await _file();
    if (!await file.exists()) return null;
    if (await file.length() > _maxLength) return null;
    final value = (await file.readAsString()).trim();
    return value.isEmpty ? null : value;
  }

  @override
  Future<void> write(String value) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final temporary = await file.parent.createTemp('.app-animations-');
    try {
      final candidate = File('${temporary.path}/value');
      await candidate.writeAsString(value, flush: true);
      await candidate.rename(file.path);
    } finally {
      await temporary.delete(recursive: true);
    }
  }
}

AppAnimationsStore createAppAnimationsStore() => FileAppAnimationsStore();
