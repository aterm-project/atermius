import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models.dart';
import '../../domain/snippet_invocation.dart';
import '../../l10n/l10n.dart';
import '../../storage/local_host_repository.dart';
import '../app_density.dart';
import '../app_theme.dart';

class LocalSnippetEditorDialog extends StatefulWidget {
  const LocalSnippetEditorDialog({
    super.key,
    required this.credentials,
    this.existing,
  });

  final SnippetRecord? existing;
  final List<LocalCredentialSummary> credentials;

  @override
  State<LocalSnippetEditorDialog> createState() =>
      _LocalSnippetEditorDialogState();
}

class _LocalSnippetEditorDialogState extends State<LocalSnippetEditorDialog> {
  final _uuid = const Uuid();
  late final TextEditingController _title = TextEditingController(
    text: widget.existing?.title ?? '',
  );
  late final TextEditingController _body = TextEditingController(
    text: widget.existing?.body ?? '',
  );
  late final TextEditingController _tags = TextEditingController(
    text: widget.existing?.tags.join(', ') ?? '',
  );
  late final TextEditingController _program = TextEditingController(
    text: widget.existing?.program ?? '',
  );
  late final TextEditingController _parameters = TextEditingController(
    text: jsonEncode(
      widget.existing?.parameters.map((item) => item.toJson()).toList() ??
          const [],
    ),
  );
  late final TextEditingController _arguments = TextEditingController(
    text: jsonEncode(
      widget.existing?.arguments.map((item) => item.toJson()).toList() ??
          const [],
    ),
  );
  late SnippetExecutionMode _mode =
      widget.existing?.executionMode ?? SnippetExecutionMode.script;
  late String _shell = widget.existing?.shell ?? 'bash';
  String? _error;

  @override
  void dispose() {
    // Snippets can contain sensitive command literals while the profile is
    // unlocked. Clear editable text when the dialog closes.
    _body.clear();
    _parameters.clear();
    _arguments.clear();
    _title.dispose();
    _body.dispose();
    _tags.dispose();
    _program.dispose();
    _parameters.dispose();
    _arguments.dispose();
    super.dispose();
  }

  List<Object?> _jsonArray(TextEditingController controller, String label) {
    final decoded = jsonDecode(controller.text);
    if (decoded is! List) {
      throw FormatException('$label must be a JSON array.');
    }
    return decoded.cast<Object?>();
  }

  void _save() {
    try {
      final title = _title.text.trim();
      if (title.isEmpty) throw FormatException(context.l10n.enterASnippetTitle);
      final parameters = _mode == SnippetExecutionMode.script
          ? const <SnippetParameter>[]
          : _jsonArray(
              _parameters,
              context.l10n.parameterDefinitions,
            ).map(SnippetParameter.fromJson).toList(growable: false);
      final arguments = _mode == SnippetExecutionMode.script
          ? const <SnippetArgument>[]
          : _jsonArray(
              _arguments,
              context.l10n.argumentList,
            ).map(SnippetArgument.fromJson).toList(growable: false);
      for (final parameter in parameters) {
        if (parameter.type != SnippetParameterType.credentialSecret) continue;
        final credential = widget.credentials
            .where((item) => item.id == parameter.credentialId)
            .firstOrNull;
        if (credential == null || credential.kind != AuthKind.password) {
          throw FormatException(
            context.l10n.credentialParameterNameMustReferenceA(parameter.name),
          );
        }
      }
      final candidate = SnippetRecord(
        id: widget.existing?.id ?? _uuid.v4(),
        title: title,
        body: _mode == SnippetExecutionMode.script ? _body.text : '',
        shell: _shell,
        executionMode: _mode,
        program: _mode == SnippetExecutionMode.script ? '' : _program.text,
        parameters: parameters,
        arguments: arguments,
        tags: _tags.text
            .split(',')
            .map((tag) => tag.trim())
            .where((tag) => tag.isNotEmpty)
            .toList(growable: false),
        manifest: widget.existing?.manifest,
      );
      validateSnippetDefinition(candidate);
      if (_mode == SnippetExecutionMode.script &&
          candidate.body.trim().isEmpty) {
        throw FormatException(context.l10n.enterTheScriptBody);
      }
      Navigator.pop(context, candidate);
    } on Object catch (error) {
      setState(
        () => _error = error is FormatException
            ? error.message
            : error.toString(),
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.existing == null
          ? context.l10n.addLocalSnippet
          : context.l10n.editLocalSnippet,
    ),
    scrollable: true,
    content: SizedBox(
      width: appDialogWidth(context, 600),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('local_snippet_title'),
            controller: _title,
            autofocus: true,
            maxLength: 128,
            decoration: InputDecoration(labelText: context.l10n.snippetTitle2),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<SnippetExecutionMode>(
            borderRadius: dropdownRadius(context),
            key: const ValueKey('local_snippet_mode'),
            isExpanded: true,
            initialValue: _mode,
            decoration: InputDecoration(labelText: context.l10n.executionType),
            items: [
              DropdownMenuItem(
                value: SnippetExecutionMode.script,
                child: Text(context.l10n.script),
              ),
              DropdownMenuItem(
                value: SnippetExecutionMode.bashCommand,
                child: Text(context.l10n.structuredBashCommand),
              ),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                _mode = value;
                if (value == SnippetExecutionMode.bashCommand) {
                  _shell = 'bash';
                }
                _error = null;
              });
            },
          ),
          const SizedBox(height: 10),
          if (_mode == SnippetExecutionMode.script) ...[
            DropdownButtonFormField<String>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_snippet_shell'),
              isExpanded: true,
              initialValue: _shell,
              decoration: InputDecoration(labelText: context.l10n.shellLabel),
              items: [
                const DropdownMenuItem(value: 'bash', child: Text('Bash')),
                const DropdownMenuItem(
                  value: 'powershell',
                  child: Text('PowerShell'),
                ),
                if (_shell != 'bash' && _shell != 'powershell')
                  DropdownMenuItem(
                    value: _shell,
                    child: Text(context.l10n.existingShellLabelShell(_shell)),
                  ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _shell = value);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_body'),
              controller: _body,
              minLines: 5,
              maxLines: 12,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: context.l10n.scriptBody,
                alignLabelWithHint: true,
              ),
            ),
          ] else ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Text(context.l10n.structuredCommandsSupportBashOnlyHere),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_program'),
              controller: _program,
              decoration: InputDecoration(labelText: context.l10n.program),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_parameters'),
              controller: _parameters,
              minLines: 3,
              maxLines: 6,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: context.l10n.parameterDefinitionsJsonArray,
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_arguments'),
              controller: _arguments,
              minLines: 3,
              maxLines: 7,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: context.l10n.argumentsJsonArray,
                alignLabelWithHint: true,
              ),
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('local_snippet_tags'),
            controller: _tags,
            decoration: InputDecoration(
              labelText: context.l10n.tagsCommaSeparated,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  key: const ValueKey('local_snippet_editor_error'),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const ValueKey('local_snippet_cancel'),
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        key: const ValueKey('local_snippet_save'),
        onPressed: _save,
        child: Text(context.l10n.saveEncryptedSnippet),
      ),
    ],
  );
}
