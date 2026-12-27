import 'package:aterm_client/sftp/sftp_session_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late SftpSessionService service;
  late List<String?> lookups;
  setUp(() {
    lookups = [];
    service = SftpSessionService(
      tabFor: (id) {
        lookups.add(id);
        return null;
      },
      isTabOpen: (_) => fail('Unexpected session'),
      onChanged: () => fail('Unexpected directory change'),
      onNotice: fail,
      onError: fail,
      friendlyError: (error) => error.toString(),
      saveFile: ({required fileName, required mediaType, required bytes}) =>
          fail('Unexpected file picker'),
    );
  });

  test(
    'unsafe basenames and remote paths fail before session lookup',
    () async {
      for (final name in ['..', 'a/b', r'a\b', 'a\u0000b']) {
        await expectLater(
          service.makeSftpDirectory(name),
          throwsFormatException,
        );
        await expectLater(
          service.downloadSftpFile(name),
          throwsFormatException,
        );
      }
      for (final path in ['', '/x\n', '/x\u0080', '/' * 4097]) {
        await expectLater(
          service.downloadSftpFile('file', remotePath: path),
          throwsFormatException,
        );
      }
      expect(lookups, isEmpty);
    },
  );

  test(
    'download limits are checked before resolving the selected tab',
    () async {
      const limit = 16 * 1024 * 1024;
      for (final size in [0, -1, limit + 1]) {
        await expectLater(
          service.downloadSftpFile('file', maximumBytes: size),
          throwsFormatException,
        );
      }
      expect(lookups, isEmpty);
      for (final size in [1, limit]) {
        await expectLater(
          service.downloadSftpFile(
            'file',
            maximumBytes: size,
            sessionId: 'tab',
          ),
          throwsStateError,
        );
      }
      expect(lookups, ['tab', 'tab']);
    },
  );
}
