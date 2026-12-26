part of 'mcp_tools.dart';

const _digest = {'type': 'string', 'minLength': 64, 'maxLength': 64};
const _fileText = {'type': 'string', 'maxLength': mcpTextBytes};
const _batchTools = [
  McpToolDefinition(
    'ssh_run_many',
    'Run the same command on 1–8 distinct SSH hosts in parallel. Returns results in request order, each with its own output, error or run_id. A failure does not roll back other hosts. Never retry the whole batch automatically.',
    {
      'hosts': {
        'type': 'array',
        'minItems': 1,
        'maxItems': 8,
        'items': {'type': 'string', 'minLength': 1, 'maxLength': 255},
      },
      ..._runOptions,
    },
    required: ['hosts', 'command'],
    mutating: true,
    title: 'Run a command on multiple hosts',
  ),
  McpToolDefinition(
    'sftp_patch_text',
    'Replace exactly one literal occurrence of old_text in a UTF-8 file with new_text. Requires the SHA-256 from sftp_read_text. Both versions must fit in 64 KiB.',
    {
      'session_id': _id,
      'path': _path,
      'expected_sha256': _digest,
      'old_text': {..._fileText, 'minLength': 1},
      'new_text': _fileText,
    },
    required: ['session_id', 'path', 'expected_sha256', 'old_text', 'new_text'],
    mutating: true,
    title: 'Patch a remote text file',
  ),
  McpToolDefinition(
    'sftp_sync_directory',
    'Preview a UTF-8 file tree under an existing absolute directory. Each file has a relative path and text. To create missing directories and files and update changed files, set dry_run=false and supply expected_sha256 from the preview for each replacement. No deletion or symlink traversal. Per-file saves, not a transaction. Inspect results before retrying.',
    {
      'session_id': _id,
      'path': _path,
      'dry_run': _bool,
      'files': {
        'type': 'array',
        'minItems': 1,
        'maxItems': 32,
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'properties': {
            'path': _path,
            'text': _fileText,
            'expected_sha256': _digest,
          },
          'required': ['path', 'text'],
        },
      },
    },
    required: ['session_id', 'path', 'files'],
    mutating: true,
    title: 'Sync a remote text directory',
  ),
];

extension _BatchTools on McpToolRunner {
  Future<Map<String, Object?>> _runMany(
    Map<String, dynamic> args,
    McpCallContext context,
  ) async {
    final seen = <String>{};
    final options = Map<String, dynamic>.of(args)..remove('hosts');
    final hosts = (args['hosts'] as List).cast<String>();
    // Resolve each alias before starting its command. Only the first reference
    // to a machine may execute, even when later entries use another name.
    Future<Map<String, Object?>> one(String ref) async {
      try {
        final host = _resolveHost(ref);
        if (!seen.add(host.id)) {
          throw const McpToolException(
            'duplicate_host',
            'Host already included in this batch.',
          );
        }
        final result = await _run({...options, 'host': host.id}, context);
        return {'host': ref, ...result};
      } on McpToolException catch (e) {
        context.check();
        return {
          'host': ref,
          'error': e.code,
          'message': e.message,
          if (e.data != null) 'data': e.data,
        };
      } catch (_) {
        context.check();
        return {
          'host': ref,
          'error': 'operation_failed',
          'message': 'Check the session before retrying.',
        };
      }
    }

    final results = await Future.wait(hosts.map(one));
    context.check();
    final trusted = [
      for (final result in results) ...?result['host_keys_trusted'] as List?,
    ];
    return {
      'results': results,
      if (trusted.isNotEmpty) 'host_keys_trusted': trusted,
    };
  }

  Future<Map<String, Object?>> _syncDirectory(
    Map<String, dynamic> args,
    McpCallContext context,
  ) async {
    final root = args['path'] as String;
    final files = (args['files'] as List).cast<Map>();
    final preview = args['dry_run'] as bool? ?? true;
    // Use the same session checks, lstat, exclusive create and conditional
    // save as the individual SFTP tools. The outer call holds the file lock.
    return mcpSyncFiles(
      root,
      files,
      preview,
      (name, path, params) => call(name, {
        'session_id': args['session_id'],
        'path': path,
        ...params,
      }, context),
    );
  }
}

@visibleForTesting
String mcpPatchText(String text, String oldText, String newText) {
  if (oldText.isEmpty ||
      !text.contains(oldText) ||
      text.indexOf(oldText) != text.lastIndexOf(oldText)) {
    throw const McpToolException(
      'patch_conflict',
      'old_text must occur exactly once.',
    );
  }
  return text.replaceFirst(oldText, newText);
}

typedef McpFileOp = Future<Map<String, Object?>> Function(
  String,
  String,
  Map<String, Object?>,
);

@visibleForTesting
Future<Map<String, Object?>> mcpSyncFiles(
  String root,
  List<Map> files,
  bool preview,
  McpFileOp op,
) async {
  const invalid = McpToolException(
    'invalid_path',
    'Use distinct relative file paths under an absolute directory, without empty, dot, parent or control components.',
  );
  bool safe(String s) =>
      !s.contains(RegExp(r'[\x00-\x1f\x7f\\]')) &&
      !s.split('/').any((p) => p.isEmpty || p == '.' || p == '..');
  if (!root.startsWith('/') || (root != '/' && !safe(root.substring(1)))) {
    throw invalid;
  }
  final base = root == '/' ? '' : root;
  final paths = <String>{};
  final dirs = <String>{};
  for (final file in files) {
    final relative = file['path'] as String;
    final text = file['text'] as String;
    final path = '$base/$relative';
    if (!safe(relative) || path.length > 4096 || !paths.add(path)) {
      throw invalid;
    }
    if (utf8.encode(text).length > mcpTextBytes || text.contains('\x00')) {
      throw const McpToolException(
        'invalid_text',
        'Each file must be UTF-8 text up to 64 KiB without NUL.',
      );
    }
    final parts = path.split('/');
    for (var i = 2; i < parts.length; i++) {
      dirs.add(parts.take(i).join('/'));
    }
  }
  if (dirs.length > 128 || dirs.any(paths.contains)) throw invalid;
  final create = <String>{};
  for (final dir in dirs) {
    final stat = await op('sftp_stat', dir, {});
    if (stat['exists'] == false && dir.startsWith('$base/')) {
      create.add(dir);
    } else if (stat['type'] != 'directory') {
      throw const McpToolException(
        'invalid_path',
        'Missing root, symbolic link or non-directory in path.',
      );
    }
  }
  final rows = <Map<String, Object?>>[];
  for (final file in files) {
    final path = "$base/${file['path']}";
    final stat = await op('sftp_stat', path, {});
    final expected = file['expected_sha256'] as String?;
    String? digest;
    var action = 'create';
    if (stat['exists'] == true) {
      if (stat['type'] != 'file') throw invalid;
      final current = await op('sftp_read_text', path, {});
      digest = current['sha256'] as String;
      action = current['text'] == file['text'] ? 'unchanged' : 'replace';
    }
    if (expected != null && expected.toLowerCase() != digest) {
      throw const McpToolException(
        'file_changed',
        'Preview again. A file has changed.',
      );
    }
    if (!preview && action == 'replace' && expected == null) {
      throw const McpToolException(
        'baseline_required',
        'Supply expected_sha256 for every replacement.',
      );
    }
    rows.add({'path': file['path'], 'action': action, 'sha256': ?digest});
  }
  if (!preview) {
    for (final dir in create) {
      await op('sftp_mkdir', dir, {});
    }
    for (final (i, row) in rows.indexed) {
      if (row['action'] == 'unchanged') continue;
      final result = await op('sftp_write_text', "$base/${row['path']}", {
        'mode': row['action'],
        'text': files[i]['text'],
        if (row['sha256'] != null) 'expected_sha256': row['sha256'],
      });
      row['saved'] = result['saved'];
      row['permission_restore_failed'] = result['permission_restore_failed'];
    }
  }
  return {'dry_run': preview, 'directories': create.toList(), 'files': rows};
}
