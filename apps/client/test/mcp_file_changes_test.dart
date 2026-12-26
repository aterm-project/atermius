import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/mcp/mcp_call_summary.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only a unique literal may be replaced', () {
    expect(mcpPatchText('a.b', '.', 'xx'), 'axxb');
    for (final old in ['aa', 'missing', '']) {
      expect(
        () => mcpPatchText('aaa', old, 'new'),
        throwsA(isA<McpToolException>()),
      );
    }
    expect(
      summarizeArguments('sftp_patch_text', {
        'old_text': 'private',
        'new_text': 'secret',
      }),
      isNot(contains('private')),
    );
    expect(
      summarizeArguments('sftp_sync_directory', {
        'files': [
          {'text': 'secret'},
        ],
      }),
      isNot(contains('secret')),
    );
  });
  test('sync validates all baselines before applying the plan', () async {
    final writes = <String>[];
    Future<Map<String, Object?>> op(
      String name,
      String path,
      Map<String, Object?> args,
    ) async {
      if (name == 'sftp_stat') {
        if (path == '/dir') return {'exists': true, 'type': 'directory'};
        if (path == '/dir/a') return {'exists': true, 'type': 'file'};
        if (path == '/dir/link') return {'exists': true, 'type': 'symlink'};
        return {'exists': false};
      }
      if (name == 'sftp_read_text') {
        return {'sha256': 'a' * 64, 'text': 'original'};
      }
      writes.add('$name $path');
      return {'saved': true};
    }

    final files = [
      {'path': 'sub/b', 'text': 'new'},
      {'path': 'a', 'text': 'edit'},
    ];
    final plan = await mcpSyncFiles('/dir', files, true, op);
    expect((plan['files'] as List).last['action'], 'replace');
    await expectLater(
      mcpSyncFiles('/dir', files, false, op),
      throwsA(isA<McpToolException>()),
    );
    for (final path in ['../etc', '/abs', 'link/file', './a', 'b//c']) {
      await expectLater(
        mcpSyncFiles(
          '/dir',
          [
            {'path': path, 'text': 'xx'},
          ],
          false,
          op,
        ),
        throwsA(isA<McpToolException>()),
      );
    }
    expect(writes, isEmpty);
    files.last['expected_sha256'] = 'a' * 64;
    await mcpSyncFiles('/dir', files, false, op);
    expect(writes, [
      'sftp_mkdir /dir/sub',
      'sftp_write_text /dir/sub/b',
      'sftp_write_text /dir/a',
    ]);
  });
}
