const supported = false;
Future<bool> read() async => true;
Future<void> write(bool value) async => throw UnsupportedError('Windows only');
