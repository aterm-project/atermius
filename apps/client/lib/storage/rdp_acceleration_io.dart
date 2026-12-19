import 'dart:io';

import 'package:path_provider/path_provider.dart';

bool get supported => Platform.isWindows;

Future<File> _file() async => File(
  '${(await getApplicationSupportDirectory()).path}/rdp-acceleration-v1',
);

Future<bool> read() async {
  final file = await _file();
  if (!await file.exists() || await file.length() > 8) return true;
  return (await file.readAsString()).trim() != '0';
}

Future<void> write(bool value) async {
  final file = await _file();
  await file.parent.create(recursive: true);
  final temp = await file.parent.createTemp('.rdp-acceleration-');
  try {
    final next = File('${temp.path}/value');
    await next.writeAsString(value ? '1' : '0', flush: true);
    await next.rename(file.path);
  } finally {
    await temp.delete(recursive: true);
  }
}
