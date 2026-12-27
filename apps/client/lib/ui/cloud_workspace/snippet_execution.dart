import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../domain/snippet_invocation.dart';
import '../../l10n/l10n.dart';
import '../../ssh/ssh_service.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../workspace_widgets.dart';

class _SnippetRunConfirmation {
  const _SnippetRunConfirmation({required this.values, required this.preview});

  final Map<String, String> values;
  final SnippetInvocationPreview preview;
}

class _SnippetBatchConfirmation {
  const _SnippetBatchConfirmation({
    required this.targets,
    required this.values,
    required this.preview,
  });

  final List<PreparedSnippetExecution> targets;
  final Map<String, String> values;
  final SnippetInvocationPreview preview;
}

List<TerminalTabSession> availableSnippetTargets(AppController app) {
  final activeId = app.activeTerminalTabId;
  final tabs = app.terminalTabs
      .where(
        (tab) =>
            !tab.closed &&
            tab.state == 'connected' &&
            tab.connection != null &&
            tab.host != null &&
            app.hosts.any((host) => host.id == tab.host!.id),
      )
      .toList();
  tabs.sort((left, right) {
    if (left.id == activeId) return -1;
    if (right.id == activeId) return 1;
    return 0;
  });
  final seenHostIds = <String>{};
  return tabs
      .where((tab) => seenHostIds.add(tab.host!.id))
      .toList(growable: false);
}

Future<void> runSnippetBatch(
  BuildContext context,
  AppController app,
  SnippetRecord snippet,
) async {
  if (snippet.executionMode != SnippetExecutionMode.bashCommand) return;
  final targets = availableSnippetTargets(app);
  if (targets.length < 2) return;
  final initiallySelected = <String>{
    if (targets.any((tab) => tab.id == app.activeTerminalTabId))
      app.activeTerminalTabId!,
  };
  final selectedIds = await showAppDialog<Set<String>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: Text(context.l10n.chooseConnectedHosts),
        content: SizedBox(
          width: appDialogWidth(context, 520),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(context.l10n.onlyAlreadyConnectedSshSessionsAre),
                ),
                const SizedBox(height: 10),
                for (final tab in targets)
                  CheckboxListTile(
                    key: ValueKey('snippet-batch-target-${tab.host!.id}'),
                    value: initiallySelected.contains(tab.id),
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(tab.host!.name),
                    subtitle: Text(tab.host!.endpoint),
                    onChanged: (selected) => setDialogState(() {
                      if (selected == true) {
                        initiallySelected.add(tab.id);
                      } else {
                        initiallySelected.remove(tab.id);
                      }
                    }),
                  ),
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
            key: const ValueKey('snippet-batch-choose-targets'),
            onPressed: initiallySelected.length < 2
                ? null
                : () => Navigator.pop(
                    dialogContext,
                    Set<String>.unmodifiable(initiallySelected),
                  ),
            child: Text(
              context.l10n.reviewCountHosts(initiallySelected.length),
            ),
          ),
        ],
      ),
    ),
  );
  if (selectedIds == null || !context.mounted) return;
  final selectedTabs = targets
      .where((tab) => selectedIds.contains(tab.id))
      .toList(growable: false);
  if (selectedTabs.length < 2) return;

  final preparedTargets = <PreparedSnippetExecution>[];
  try {
    for (final tab in selectedTabs) {
      preparedTargets.add(
        app.prepareSnippetExecution(snippet, terminalTabId: tab.id),
      );
    }
  } catch (error) {
    for (final prepared in preparedTargets) {
      prepared.discard();
    }
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
    return;
  }

  final controllers = <String, TextEditingController>{
    for (final parameter in snippet.parameters)
      if (parameter.type == SnippetParameterType.text)
        parameter.name: TextEditingController(
          text: parameter.defaultValue ?? '',
        ),
  };
  _SnippetBatchConfirmation? confirmation;
  Future<void>? dialogTransitionFinished;
  try {
    confirmation = await showAppDialog<_SnippetBatchConfirmation>(
      context: context,
      builder: (dialogContext) {
        dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
            .then<void>((_) {});
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final values = {
              for (final entry in controllers.entries)
                entry.key: entry.value.text,
            };
            SnippetInvocationPreview? preview;
            String? previewError;
            try {
              preview = app.previewSnippetExecution(snippet, values: values);
            } on FormatException catch (error) {
              previewError = error.message.toString();
            }
            final previewText = formatSnippetPreviewText(
              preview?.command ??
                  previewError ??
                  context.l10n.enterRequiredValuesToPreview,
            );
            final hasCredentials = snippet.parameters.any(
              (item) => item.type == SnippetParameterType.credentialSecret,
            );
            final executionBlockedMessage = preview?.blockedReason;
            return AlertDialog(
              title: Text(context.l10n.reviewBatchCommand),
              content: SizedBox(
                width: appDialogWidth(context, 680),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(context.l10n.targetsRunSequentiallyNoTargetStarts),
                      for (final parameter in snippet.parameters)
                        if (parameter.type == SnippetParameterType.text) ...[
                          const SizedBox(height: 12),
                          TextField(
                            key: ValueKey(
                              'snippet-batch-param-${parameter.name}',
                            ),
                            controller: controllers[parameter.name],
                            maxLines: 1,
                            onChanged: (_) => setDialogState(() {}),
                            decoration: InputDecoration(
                              labelText: parameter.name,
                              hintText: parameter.defaultValue == null
                                  ? context.l10n.requiredTextValue
                                  : context.l10n.defaultDefaultvalue(
                                      '${parameter.defaultValue}',
                                    ),
                            ),
                          ),
                        ],
                      for (final parameter in snippet.parameters)
                        if (parameter.type ==
                            SnippetParameterType.credentialSecret) ...[
                          const SizedBox(height: 12),
                          Text(
                            context.l10n
                                .nameValuevaluePasswordHiddenFromPreview(
                                  parameter.name,
                                  app.credentials
                                          .where(
                                            (item) =>
                                                item.id ==
                                                parameter.credentialId,
                                          )
                                          .firstOrNull
                                          ?.name ??
                                      context.l10n.unavailableCredential2,
                                ),
                          ),
                        ],
                      if (hasCredentials) ...[
                        const SizedBox(height: 8),
                        Text(
                          context
                              .l10n
                              .eachSelectedHostReceivesReferencedCredential,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      if (executionBlockedMessage != null) ...[
                        const SizedBox(height: 14),
                        Text(
                          executionBlockedMessage,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      for (
                        var index = 0;
                        index < preparedTargets.length;
                        index++
                      ) ...[
                        const SizedBox(height: 16),
                        Text(
                          context.l10n.targetValuevalueHostnameEndpoint(
                            index + 1,
                            preparedTargets[index].hostName,
                            preparedTargets[index].endpoint,
                          ),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 7),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: context.palette.codeBackground,
                            borderRadius: BorderRadius.circular(
                              AppDensity.of(context).radiusMd,
                            ),
                          ),
                          child: Semantics(
                            key: ValueKey('snippet-batch-preview-$index'),
                            container: true,
                            label: previewText,
                            child: ExcludeSemantics(
                              child: SelectableText(
                                previewText,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                  color: context.palette.codeText,
                                ),
                              ),
                            ),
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
                  key: const ValueKey('snippet-batch-confirm'),
                  onPressed: preview == null || !preview.canExecute
                      ? null
                      : () => Navigator.pop(
                          dialogContext,
                          _SnippetBatchConfirmation(
                            targets: List.unmodifiable(preparedTargets),
                            values: Map.unmodifiable(values),
                            preview: preview!,
                          ),
                        ),
                  child: Text(
                    executionBlockedMessage == null
                        ? context.l10n.confirmAndRunOnCountHosts(
                            preparedTargets.length,
                          )
                        : context.l10n.previewOnly,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (dialogTransitionFinished != null) {
      await dialogTransitionFinished;
    }
  } finally {
    for (final controller in controllers.values) {
      controller.dispose();
    }
  }
  final confirmed = confirmation;
  if (confirmed == null || !context.mounted) {
    for (final prepared in preparedTargets) {
      prepared.discard();
    }
    return;
  }

  final cancellation = SshExecCancellation();
  Future<List<SnippetBatchTargetOutcome>>? execution;
  try {
    await showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        var cancelRequested = false;
        var currentIndex = -1;
        String? currentHostName;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            if (execution == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!dialogContext.mounted || execution != null) return;
                execution = app.executeSnippetBatch(
                  snippet: snippet,
                  targets: confirmed.targets,
                  confirmedPreview: confirmed.preview,
                  values: confirmed.values,
                  cancellation: cancellation,
                  onTargetStarted: (index, target) {
                    if (!dialogContext.mounted) return;
                    setDialogState(() {
                      currentIndex = index;
                      currentHostName = target.hostName;
                    });
                  },
                );
                setDialogState(() {});
              });
            }
            return FutureBuilder<List<SnippetBatchTargetOutcome>>(
              future: execution,
              builder: (dialogContext, snapshot) {
                final complete = snapshot.hasData || snapshot.hasError;
                final outcomes = snapshot.data ?? const [];
                return PopScope(
                  canPop: complete,
                  child: AlertDialog(
                    title: Text(context.l10n.batchCommandExecution),
                    content: SizedBox(
                      width: appDialogWidth(context, 680),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!complete) ...[
                              const LinearProgressIndicator(),
                              const SizedBox(height: 12),
                              Text(
                                cancelRequested
                                    ? context
                                          .l10n
                                          .cancellationRequestedTheActiveCommandMay
                                    : currentIndex < 0
                                    ? context
                                          .l10n
                                          .validatingAllSelectedHostsBeforeSending
                                    : context.l10n
                                          .targetValuevalueOfCountValuevalue2(
                                            currentIndex + 1,
                                            confirmed.targets.length,
                                            currentHostName ?? 'connected Host',
                                          ),
                              ),
                              const SizedBox(height: 8),
                              Text(context.l10n.commandsRunOneAtATime),
                            ] else if (snapshot.hasError) ...[
                              Text(
                                app.friendlyError(snapshot.error!),
                                style: TextStyle(color: context.palette.red),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                context
                                    .l10n
                                    .preflightFailedBeforeAnyTargetReceived,
                              ),
                            ] else ...[
                              Text(
                                context.l10n.countTargetSReportedAKnown(
                                  outcomes
                                      .where(
                                        (item) =>
                                            item.result != null &&
                                            !_snippetBatchResultCompletionUnknown(
                                              item.result!,
                                            ),
                                      )
                                      .length,
                                  outcomes
                                      .where(
                                        (item) =>
                                            item.completionUnknown ||
                                            (item.result != null &&
                                                _snippetBatchResultCompletionUnknown(
                                                  item.result!,
                                                )),
                                      )
                                      .length,
                                  outcomes
                                      .where(
                                        (item) =>
                                            item.error != null &&
                                            !item.skipped &&
                                            !item.completionUnknown,
                                      )
                                      .length,
                                  outcomes.where((item) => item.skipped).length,
                                ),
                              ),
                              const SizedBox(height: 8),
                              for (final outcome in outcomes)
                                _snippetBatchOutcomeTile(context, outcome),
                            ],
                          ],
                        ),
                      ),
                    ),
                    actions: [
                      if (complete)
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: Text(context.l10n.close),
                        )
                      else
                        TextButton(
                          onPressed: cancelRequested
                              ? null
                              : () {
                                  setDialogState(() => cancelRequested = true);
                                  cancellation.cancel();
                                },
                          child: Text(
                            cancelRequested
                                ? 'Canceling…'
                                : context.l10n.cancelBatch,
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  } finally {
    cancellation.cancel();
    for (final prepared in preparedTargets) {
      prepared.discard();
    }
  }
}

Widget _snippetBatchOutcomeTile(
  BuildContext context,
  SnippetBatchTargetOutcome outcome,
) {
  final result = outcome.result;
  final icon = outcome.skipped
      ? Icons.skip_next_outlined
      : outcome.error != null ||
            (result != null && !_snippetBatchResultSucceeded(result))
      ? Icons.error_outline
      : Icons.check_circle_outline;
  final title = '${outcome.hostName} · ${outcome.endpoint}';
  final status = outcome.skipped
      ? currentL10n.notStarted
      : outcome.completionUnknown ||
            (result != null && _snippetBatchResultCompletionUnknown(result))
      ? currentL10n.remoteCompletionUnknownNotRetried
      : outcome.error ??
            (result == null
                ? currentL10n.noResult
                : result.exitCode == null
                ? currentL10n.completionStatusUnknown
                : currentL10n.exitCodeExitcode('${result.exitCode}'));
  return Card(
    key: ValueKey('snippet-batch-outcome-${outcome.hostId}'),
    child: ExpansionTile(
      leading: Icon(
        icon,
        color: outcome.skipped ? context.palette.orange : null,
      ),
      title: Text(title),
      subtitle: Text(status),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        if (result != null) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: _snippetExecutionStatus(context, result),
          ),
          const SizedBox(height: 8),
          _snippetExecutionOutput(context, result),
        ] else if (outcome.error != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (outcome.completionUnknown)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    currentL10n.sshExecFailedAfterDispatchThe,
                    style: TextStyle(color: context.palette.orange),
                  ),
                ),
              Text(
                outcome.error!,
                style: TextStyle(color: context.palette.orange),
              ),
            ],
          ),
      ],
    ),
  );
}

bool _snippetBatchResultSucceeded(SshExecResult result) =>
    result.exitCode == 0 &&
    result.exitSignal == null &&
    !result.cancelled &&
    !result.timedOut &&
    !result.outputTruncated &&
    !result.bashUnavailable &&
    !result.execOpenPending;

bool _snippetBatchResultCompletionUnknown(SshExecResult result) =>
    !result.bashUnavailable &&
    (result.cancelled ||
        result.timedOut ||
        result.outputTruncated ||
        result.execOpenPending ||
        result.exitSignal != null ||
        result.exitCode == null);

Future<void> runSnippet(
  BuildContext context,
  AppController app,
  SnippetRecord snippet,
) async {
  PreparedSnippetExecution prepared;
  try {
    prepared = app.prepareSnippetExecution(snippet);
  } catch (error) {
    showWorkspaceNotice(context, app.friendlyError(error), error: true);
    return;
  }

  final controllers = <String, TextEditingController>{
    for (final parameter in snippet.parameters)
      if (parameter.type == SnippetParameterType.text)
        parameter.name: TextEditingController(
          text: parameter.defaultValue ?? '',
        ),
  };
  _SnippetRunConfirmation? confirmation;
  Future<void>? dialogTransitionFinished;
  try {
    confirmation = await showAppDialog<_SnippetRunConfirmation>(
      context: context,
      builder: (dialogContext) {
        dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
            .then<void>((_) {});
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final values = {
              for (final entry in controllers.entries)
                entry.key: entry.value.text,
            };
            SnippetInvocationPreview? preview;
            String? previewError;
            try {
              preview = app.previewSnippetExecution(snippet, values: values);
            } on FormatException catch (error) {
              previewError = error.message.toString();
            }
            final hasCredentials = snippet.parameters.any(
              (item) => item.type == SnippetParameterType.credentialSecret,
            );
            final executionBlockedMessage = preview?.blockedReason;
            final previewText = formatSnippetPreviewText(
              preview?.command ??
                  previewError ??
                  context.l10n.enterRequiredValuesToPreview,
            );
            return AlertDialog(
              title: Text(context.l10n.reviewCommandExecution),
              content: SizedBox(
                width: appDialogWidth(context, 600),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.l10n.targetHostnameEndpoint(
                          prepared.hostName,
                          prepared.endpoint,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        snippet.executionMode ==
                                SnippetExecutionMode.bashCommand
                            ? context.l10n.bashNonInteractiveExecutionRequiresA
                            : context.l10n.shellLabelShellSentToThe(
                                prepared.shell,
                              ),
                      ),
                      for (final parameter in snippet.parameters)
                        if (parameter.type == SnippetParameterType.text) ...[
                          const SizedBox(height: 12),
                          TextField(
                            key: ValueKey('snippet-param-${parameter.name}'),
                            controller: controllers[parameter.name],
                            maxLines: 1,
                            onChanged: (_) => setDialogState(() {}),
                            decoration: InputDecoration(
                              labelText: parameter.name,
                              hintText: parameter.defaultValue == null
                                  ? context.l10n.requiredTextValue
                                  : context.l10n.defaultDefaultvalue(
                                      '${parameter.defaultValue}',
                                    ),
                            ),
                          ),
                        ],
                      for (final parameter in snippet.parameters)
                        if (parameter.type ==
                            SnippetParameterType.credentialSecret) ...[
                          const SizedBox(height: 12),
                          Text(
                            context.l10n
                                .nameValuevaluePasswordHiddenFromPreview(
                                  parameter.name,
                                  app.credentials
                                          .where(
                                            (item) =>
                                                item.id ==
                                                parameter.credentialId,
                                          )
                                          .firstOrNull
                                          ?.name ??
                                      context.l10n.unavailableCredential2,
                                ),
                          ),
                        ],
                      if (hasCredentials) ...[
                        const SizedBox(height: 8),
                        Text(
                          context.l10n.credentialValuesAreSentOnlyThrough,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      if (executionBlockedMessage != null) ...[
                        const SizedBox(height: 14),
                        Text(
                          executionBlockedMessage,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Text(
                        context.l10n.executionPreview,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 7),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: context.palette.codeBackground,
                          borderRadius: BorderRadius.circular(
                            AppDensity.of(context).radiusMd,
                          ),
                        ),
                        child: Semantics(
                          key: const ValueKey('snippet_execution_preview'),
                          container: true,
                          label: previewText,
                          child: ExcludeSemantics(
                            child: SelectableText(
                              previewText,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                color: context.palette.codeText,
                              ),
                            ),
                          ),
                        ),
                      ),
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
                  onPressed: preview == null || !preview.canExecute
                      ? null
                      : () => Navigator.pop(
                          dialogContext,
                          _SnippetRunConfirmation(
                            values: Map.unmodifiable(values),
                            preview: preview!,
                          ),
                        ),
                  child: Text(
                    executionBlockedMessage == null
                        ? context.l10n.confirmAndRun
                        : context.l10n.previewOnly,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (dialogTransitionFinished != null) {
      await dialogTransitionFinished;
    }
  } finally {
    for (final controller in controllers.values) {
      controller.dispose();
    }
  }
  final confirmed = confirmation;
  if (confirmed == null || !context.mounted) {
    prepared.discard();
    return;
  }
  if (snippet.executionMode == SnippetExecutionMode.bashCommand) {
    final cancellation = SshExecCancellation();
    Future<SshExecResult?>? execution;
    try {
      await showAppDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          var cancelRequested = false;
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              // Start after this result route mounts. executeSnippet notifies
              // the host page synchronously before awaiting SSH; starting it
              // before showDialog could unmount this caller's BuildContext.
              if (execution == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!dialogContext.mounted || execution != null) return;
                  execution = app.executeSnippet(
                    snippet,
                    prepared: prepared,
                    confirmedPreview: confirmed.preview,
                    values: confirmed.values,
                    cancellation: cancellation,
                  );
                  setDialogState(() {});
                });
              }
              return FutureBuilder<SshExecResult?>(
                future: execution,
                builder: (dialogContext, snapshot) {
                  final complete = snapshot.hasData || snapshot.hasError;
                  return PopScope(
                    canPop: complete,
                    child: AlertDialog(
                      title: Text(context.l10n.bashNonInteractiveExecution),
                      content: SizedBox(
                        width: appDialogWidth(context, 620),
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                context.l10n.targetHostnameEndpoint(
                                  prepared.hostName,
                                  prepared.endpoint,
                                ),
                              ),
                              const SizedBox(height: 12),
                              if (!complete) ...[
                                const LinearProgressIndicator(),
                                const SizedBox(height: 12),
                                Text(
                                  cancelRequested
                                      ? context
                                            .l10n
                                            .cancellationRequestedTheCommandMayAlready
                                      : context.l10n.runningOnceThroughANonPty,
                                ),
                              ] else if (snapshot.hasError) ...[
                                Text(
                                  app.friendlyError(snapshot.error!),
                                  style: TextStyle(color: context.palette.red),
                                ),
                              ] else ...[
                                _snippetExecutionStatus(
                                  context,
                                  snapshot.data!,
                                ),
                                const SizedBox(height: 10),
                                _snippetExecutionOutput(
                                  context,
                                  snapshot.data!,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      actions: [
                        if (complete)
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext),
                            child: Text(context.l10n.close),
                          )
                        else
                          TextButton(
                            onPressed: cancelRequested
                                ? null
                                : () {
                                    setDialogState(
                                      () => cancelRequested = true,
                                    );
                                    cancellation.cancel();
                                  },
                            child: Text(
                              cancelRequested
                                  ? 'Canceling…'
                                  : context.l10n.cancelExecution,
                            ),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      );
    } catch (error) {
      if (context.mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    } finally {
      // If navigation removed the dialog while the operation was pending,
      // close its exec channel. A finished token has already been unbound.
      cancellation.cancel();
      prepared.discard();
    }
    return;
  }
  try {
    await app.executeSnippet(
      snippet,
      prepared: prepared,
      confirmedPreview: confirmed.preview,
      values: confirmed.values,
    );
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  } finally {
    prepared.discard();
  }
}

Widget _snippetExecutionStatus(BuildContext context, SshExecResult result) {
  final (text, color) = switch (result) {
    SshExecResult(cancelled: true, execOpenPending: true) => (
      'Canceled. The SSH exec request has not replied; disconnect and reconnect before retrying. Remote completion is unknown.',
      context.palette.orange,
    ),
    SshExecResult(cancelled: true) => (
      currentL10n.execCancelledUnknown,
      context.palette.orange,
    ),
    SshExecResult(timedOut: true, execOpenPending: true) => (
      currentL10n.execOpenTimedOut,
      context.palette.orange,
    ),
    SshExecResult(timedOut: true) => (
      currentL10n.execTimedOutUnknown,
      context.palette.orange,
    ),
    SshExecResult(outputTruncated: true) => (
      currentL10n.execOutputTruncated,
      context.palette.orange,
    ),
    SshExecResult(bashUnavailable: true) => (
      currentL10n.execBashUnavailable,
      context.palette.red,
    ),
    SshExecResult(exitCode: final int code) => (
      'Exit code: $code',
      code == 0 ? context.palette.teal : context.palette.red,
    ),
    _ => (
      result.exitSignal == null
          ? 'SSH ended without reporting an exit status.'
          : 'SSH process ended by signal ${result.exitSignal}.',
      context.palette.orange,
    ),
  };
  return Text(text, style: TextStyle(color: color));
}

Widget _snippetExecutionOutput(BuildContext context, SshExecResult result) {
  final sections = <String>[
    if (result.stdout.isNotEmpty) 'stdout:\n${result.stdout}',
    if (result.stderr.isNotEmpty) 'stderr:\n${result.stderr}',
  ];
  final output = sections.isEmpty ? '(no output)' : sections.join('\n\n');
  final outputText = formatSnippetPreviewText(output);
  return Container(
    width: double.infinity,
    constraints: const BoxConstraints(maxHeight: 300),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: context.palette.codeBackground,
      borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
    ),
    child: SingleChildScrollView(
      child: Semantics(
        key: const ValueKey('snippet_execution_output'),
        container: true,
        label: outputText,
        child: ExcludeSemantics(
          child: SelectableText(
            outputText,
            key: const ValueKey('snippet_execution_output_text'),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: context.palette.codeText,
            ),
          ),
        ),
      ),
    ),
  );
}
