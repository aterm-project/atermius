part of '../local_profile_flow.dart';

extension _IosLocalSnippetActions on _LocalProfileFlowState {
  LocalTerminalSession? get _iosSnippetTarget => _visibleSessions
      .where(
        (s) =>
            s.id == _layout.selectedId &&
            !s.isClosed &&
            s.connected.value &&
            !s.isTelnet &&
            s.console == null &&
            s.desktop == null &&
            s.connection != null,
      )
      .firstOrNull;

  Future<void> _reviewIosSnippet(String id) async {
    final repository = _repository;
    final summary = _snippets.where((s) => s.id == id).firstOrNull;
    if (repository == null || summary == null || _disposing) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    final session = _iosSnippetTarget;
    final connection = session?.connection;
    final attempt = session?.connectionGeneration;
    bool current() =>
        _isCurrentOperation(generation) &&
        !_disposing &&
        !_storageRecoveryRequired &&
        identical(repository, _repository);
    try {
      final record = await repository.getSnippet(id);
      if (!mounted || !current()) return;
      if (record == null || record.revisionId != summary.revisionId) {
        _showError(context.l10n.theSnippetWasChangedByAnother);
        await _reloadSnippets(generation);
        return;
      }
      final action = await showIosFormSheet<_IosSnippetAction>(
        context,
        builder: (_) => _IosSnippetReviewSheet(
          snippet: record.snippet,
          target: session == null
              ? null
              : '${session.host.name} · ${formatIosHostEndpoint(session.host)}',
        ),
      );
      if (action == null || !current()) return;
      final latest = await repository.getSnippet(id);
      if (!mounted || !current()) return;
      if (latest == null || latest.revisionId != record.revisionId) {
        _showError(context.l10n.snippetDefinitionChangedAfterPreviewReview);
        await _reloadSnippets(generation);
        return;
      }
      // No credential lookup on this path. Never paste a secret into a PTY
      // (which may echo it or retain it in history) or the clipboard.
      final command = buildSnippetCommand(
        latest.snippet,
        values: action.values,
      );
      if (command != action.command) {
        _showError(context.l10n.snippetArgumentsChangedAfterPreviewReview);
        return;
      }
      if (!action.send) {
        try {
          await Clipboard.setData(ClipboardData(text: command));
          if (current()) _showMessage(currentL10n.copied);
        } on Object {
          if (current()) {
            _showError(currentL10n.copyFailedSelectTheValueManually);
          }
        }
        return;
      }
      if (session == null ||
          connection == null ||
          !identical(_iosSnippetTarget, session) ||
          !identical(session.connection, connection) ||
          session.connectionGeneration != attempt) {
        _showError(context.l10n.sshConnectionOrHostChangedAfter);
        return;
      }
      connection.input(command.endsWith('\n') ? command : '$command\n');
      _selectTerminalTab(session.id);
    } on Object {
      if (current()) {
        _showError(currentL10n.commandExecutionIsUnavailableNoCommand);
      }
    } finally {
      _finishOperation(generation);
    }
  }
}

typedef _IosSnippetAction = ({
  bool send,
  Map<String, String> values,
  String command,
});

class _IosSnippetReviewSheet extends StatefulWidget {
  const _IosSnippetReviewSheet({required this.snippet, required this.target});
  final SnippetRecord snippet;
  final String? target;
  @override
  State<_IosSnippetReviewSheet> createState() => _IosSnippetReviewSheetState();
}

class _IosSnippetReviewSheetState extends State<_IosSnippetReviewSheet> {
  late final _inputs = {
    for (final parameter in widget.snippet.parameters)
      if (parameter.type == SnippetParameterType.text)
        parameter.name: TextEditingController(text: parameter.defaultValue),
  };

  @override
  void dispose() {
    for (final field in _inputs.values) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final snippet = widget.snippet;
    final values = {
      for (final entry in _inputs.entries)
        if (entry.value.text.isNotEmpty ||
            snippet.parameters.any(
              (p) => p.name == entry.key && p.defaultValue != null,
            ))
          entry.key: entry.value.text,
    };
    SnippetInvocationPreview? preview;
    String? error;
    if (values.length < _inputs.length) {
      error = l10n.enterRequiredValuesToPreview;
    } else {
      try {
        preview = previewSnippetInvocation(snippet, values: values);
        if (preview.hasCredentialReference) {
          error = context._iosLocalText(
            '含密码凭据的命令不能复制或发送到交互式终端。',
            'Commands with password credentials cannot be copied or sent to an interactive terminal.',
            'パスワード認証情報を含むコマンドはコピーや対話端末への送信ができません。',
            'Команду с паролем нельзя скопировать или отправить в интерактивный терминал.',
          );
        } else if (!preview.canExecute) {
          error = l10n.commandExecutionIsUnavailableNoCommand;
        }
      } on FormatException catch (e) {
        error = e.message;
      }
    }
    final command = preview?.command;
    final canCopy = command != null && preview?.hasCredentialReference == false;
    final canSend =
        canCopy && preview?.canExecute == true && widget.target != null;
    void finish(bool send) => Navigator.of(
      context,
    ).pop<_IosSnippetAction>((send: send, values: values, command: command!));
    return IosSheetScaffold(
      title: snippet.title,
      children: [
        if (_inputs.isNotEmpty)
          IosListSection(
            header: l10n.parameterDefinitions,
            children: [
              for (final entry in _inputs.entries)
                IosTextFieldRow(
                  fieldKey: ValueKey('ios_snippet_value_${entry.key}'),
                  label: entry.key,
                  controller: entry.value,
                  mono: true,
                  placeholder: l10n.requiredTextValue,
                  onChanged: (_) => setState(() {}),
                ),
            ],
          ),
        IosListSection(
          header: l10n.executionPreview,
          footer: error,
          children: [
            if (command != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    formatSnippetPreviewText(command),
                    key: const ValueKey('ios_snippet_preview'),
                    style: IosType.mono.copyWith(
                      color: IosColors.of(context).label,
                    ),
                  ),
                ),
              ),
            IosListActionRow(
              key: const ValueKey('ios_snippet_copy_command'),
              label: l10n.copy,
              icon: IosIcons.copy,
              onTap: canCopy ? () => finish(false) : null,
            ),
          ],
        ),
        IosListSection(
          header: l10n.sshTerminal,
          children: [
            IosListRow(
              title: Text(widget.target ?? l10n.connectToAnSshHostFirst),
            ),
            IosListActionRow(
              key: const ValueKey('ios_snippet_send'),
              label: l10n.confirmAndRun,
              icon: IosIcons.terminal,
              onTap: canSend ? () => finish(true) : null,
            ),
          ],
        ),
      ],
    );
  }
}
