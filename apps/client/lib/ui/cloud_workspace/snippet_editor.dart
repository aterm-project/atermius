import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../domain/snippet_invocation.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../workspace_widgets.dart';

const _uuid = Uuid();

Future<void> editSnippet(
  BuildContext context,
  AppController app, [
  SnippetRecord? existing,
]) async {
  final title = TextEditingController(text: existing?.title ?? '');
  final body = TextEditingController(text: existing?.body ?? '');
  final tags = TextEditingController(text: existing?.tags.join(', ') ?? '');
  final program = TextEditingController(text: existing?.program ?? '');
  final parameters = TextEditingController(
    text: jsonEncode(
      existing?.parameters.map((item) => item.toJson()).toList() ?? const [],
    ),
  );
  final arguments = TextEditingController(
    text: jsonEncode(
      existing?.arguments.map((item) => item.toJson()).toList() ?? const [],
    ),
  );
  var mode = existing?.executionMode ?? SnippetExecutionMode.script;
  var shell = existing?.shell ?? 'bash';
  String? validationError;
  Future<void>? dialogTransitionFinished;
  final result = await showAppDialog<SnippetRecord>(
    context: context,
    builder: (dialogContext) {
      dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
          .then<void>((_) {});
      return StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(
            existing == null
                ? context.l10n.newCommandSnippet
                : context.l10n.editCommandSnippet,
          ),
          content: SizedBox(
            width: appDialogWidth(context, 600),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: title,
                    decoration: InputDecoration(labelText: context.l10n.title),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<SnippetExecutionMode>(
                    borderRadius: dropdownRadius(context),
                    isExpanded: true,
                    initialValue: mode,
                    decoration: InputDecoration(
                      labelText: context.l10n.executionMode,
                    ),
                    items: [
                      DropdownMenuItem(
                        value: SnippetExecutionMode.script,
                        child: Text(context.l10n.freeFormScriptLegacy),
                      ),
                      DropdownMenuItem(
                        value: SnippetExecutionMode.bashCommand,
                        child: Text(context.l10n.structuredBashCommand2),
                      ),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setDialogState(() {
                        mode = value;
                        if (mode == SnippetExecutionMode.bashCommand) {
                          shell = 'bash';
                        }
                        validationError = null;
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  if (mode == SnippetExecutionMode.script) ...[
                    DropdownButtonFormField<String>(
                      borderRadius: dropdownRadius(context),
                      isExpanded: true,
                      initialValue: shell,
                      decoration: InputDecoration(
                        labelText: context.l10n.shellLabel2,
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: 'bash',
                          child: Text('Bash'),
                        ),
                        const DropdownMenuItem(
                          value: 'powershell',
                          child: Text('PowerShell'),
                        ),
                        if (shell != 'bash' && shell != 'powershell')
                          DropdownMenuItem(
                            value: shell,
                            child: Text(
                              context.l10n.existingShellLabelShell2(shell),
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) setDialogState(() => shell = value);
                      },
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: body,
                      minLines: 5,
                      maxLines: 12,
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: InputDecoration(
                        labelText: context.l10n.scriptBody2,
                        alignLabelWithHint: true,
                      ),
                    ),
                  ] else ...[
                    TextField(
                      key: const ValueKey('snippet-program'),
                      controller: program,
                      decoration: InputDecoration(
                        labelText: context.l10n.program2,
                        hintText: context.l10n.eGGrep,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const ValueKey('snippet-parameter-definitions'),
                      controller: parameters,
                      minLines: 3,
                      maxLines: 6,
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: InputDecoration(
                        labelText: context.l10n.parameterDefinitionsJsonArray2,
                        helperText: '[{"name":"pattern","type":"text"}]',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const ValueKey('add_credential_secret_parameter'),
                        onPressed:
                            app.credentials.any(
                              (item) =>
                                  item.kind == AuthKind.password &&
                                  (item.secret ?? '').isNotEmpty,
                            )
                            ? () async {
                                final parameter =
                                    await _promptCredentialSnippetParameter(
                                      dialogContext,
                                      app,
                                    );
                                if (parameter == null) return;
                                try {
                                  final existing = _parseSnippetJsonArray(
                                    parameters.text,
                                  );
                                  existing.add(parameter.toJson());
                                  parameters.text = jsonEncode(existing);
                                  setDialogState(() => validationError = null);
                                } catch (error) {
                                  setDialogState(
                                    () => validationError = _snippetEditError(
                                      app,
                                      error,
                                    ),
                                  );
                                }
                              }
                            : null,
                        icon: const Icon(Icons.key_outlined, size: 16),
                        label: Text(context.l10n.addCredentialSecretParameter),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: arguments,
                      minLines: 3,
                      maxLines: 7,
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: InputDecoration(
                        labelText: context.l10n.argumentsJsonArray2,
                        helperText: '[{"kind":"literal","value":"-e"},{"kind":"parameter","name":"pattern"}]',
                        alignLabelWithHint: true,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: tags,
                    decoration: InputDecoration(
                      labelText: context.l10n.tagsSeparatedByCommas,
                    ),
                  ),
                  if (validationError != null) ...[
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        validationError!,
                        style: TextStyle(color: context.palette.red),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.l10n.cancel2),
            ),
            FilledButton(
              onPressed: () {
                try {
                  final parsedParameters = mode == SnippetExecutionMode.script
                      ? const <SnippetParameter>[]
                      : _parseSnippetJsonArray(parameters.text)
                            .map(SnippetParameter.fromJson)
                            .toList(growable: false);
                  final parsedArguments = mode == SnippetExecutionMode.script
                      ? const <SnippetArgument>[]
                      : _parseSnippetJsonArray(arguments.text)
                            .map(SnippetArgument.fromJson)
                            .toList(growable: false);
                  final candidate = SnippetRecord(
                    id: existing?.id ?? _uuid.v4(),
                    title: title.text.trim(),
                    body: mode == SnippetExecutionMode.script ? body.text : '',
                    shell: shell,
                    executionMode: mode,
                    program: mode == SnippetExecutionMode.script
                        ? ''
                        : program.text,
                    arguments: parsedArguments,
                    parameters: parsedParameters,
                    tags: tags.text
                        .split(',')
                        .map((tag) => tag.trim())
                        .where((tag) => tag.isNotEmpty)
                        .toList(),
                    manifest: existing?.manifest,
                  );
                  if (candidate.title.isEmpty) {
                    throw FormatException(context.l10n.snippetTitleIsRequired);
                  }
                  validateSnippetDefinition(candidate);
                  for (final parameter in parsedParameters) {
                    if (parameter.type !=
                        SnippetParameterType.credentialSecret) {
                      continue;
                    }
                    final credential = app.credentials
                        .where((item) => item.id == parameter.credentialId)
                        .firstOrNull;
                    if (credential == null) {
                      throw FormatException(
                        context.l10n.credentialReferenceNameWasNotFound(
                          parameter.name,
                        ),
                      );
                    }
                    if (credential.kind != AuthKind.password ||
                        (credential.secret ?? '').isEmpty) {
                      throw FormatException(
                        context.l10n.credentialReferenceNameMustPointTo(
                          parameter.name,
                        ),
                      );
                    }
                  }
                  if (mode == SnippetExecutionMode.script &&
                      candidate.body.trim().isEmpty) {
                    throw FormatException(context.l10n.snippetScriptIsRequired);
                  }
                  Navigator.pop(dialogContext, candidate);
                } catch (error) {
                  setDialogState(
                    () => validationError = _snippetEditError(app, error),
                  );
                }
              },
              child: Text(context.l10n.saveSnippet),
            ),
          ],
        ),
      );
    },
  );
  if (dialogTransitionFinished != null) await dialogTransitionFinished;
  title.dispose();
  body.dispose();
  tags.dispose();
  program.dispose();
  parameters.dispose();
  arguments.dispose();
  if (result == null) return;
  try {
    await app.saveSnippet(result);
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

/// The reason a snippet was not accepted, without the exception's class name.
String _snippetEditError(AppController app, Object error) =>
    error is FormatException ? error.message : app.friendlyError(error);

Future<SnippetParameter?> _promptCredentialSnippetParameter(
  BuildContext context,
  AppController app,
) async {
  final candidates = app.credentials
      .where(
        (item) =>
            item.kind == AuthKind.password && (item.secret ?? '').isNotEmpty,
      )
      .toList(growable: false);
  if (candidates.isEmpty) return Future<SnippetParameter?>.value(null);
  final name = TextEditingController(text: 'token');
  var selectedCredentialId = candidates.first.id;
  Future<void>? dialogTransitionFinished;
  final result = await showAppDialog<SnippetParameter>(
    context: context,
    builder: (dialogContext) {
      dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
          .then<void>((_) {});
      return StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text(context.l10n.addCredentialSecretParameter),
          content: SizedBox(
            width: appDialogWidth(context, 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const ValueKey('snippet-secret-parameter-name'),
                  controller: name,
                  decoration: InputDecoration(
                    labelText: context.l10n.parameterName,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  borderRadius: dropdownRadius(context),
                  key: const ValueKey('snippet-secret-credential-choice'),
                  isExpanded: true,
                  initialValue: selectedCredentialId,
                  decoration: InputDecoration(
                    labelText: context.l10n.passwordCredential,
                  ),
                  items: [
                    for (final credential in candidates)
                      DropdownMenuItem(
                        value: credential.id,
                        child: Text(
                          credential.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => selectedCredentialId = value);
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.l10n.cancel2),
            ),
            FilledButton(
              onPressed: () {
                final parameterName = name.text.trim();
                if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,63}$')
                    .hasMatch(parameterName)) {
                  return;
                }
                Navigator.pop(
                  dialogContext,
                  SnippetParameter.credential(
                    name: parameterName,
                    credentialId: selectedCredentialId,
                  ),
                );
              },
              child: Text(context.l10n.addParameter),
            ),
          ],
        ),
      );
    },
  );
  if (dialogTransitionFinished != null) await dialogTransitionFinished;
  name.dispose();
  return result;
}

List<Object?> _parseSnippetJsonArray(String input) {
  final decoded = jsonDecode(input);
  if (decoded is! List) {
    throw FormatException(currentL10n.expectedAJsonArray);
  }
  return decoded.cast<Object?>();
}
