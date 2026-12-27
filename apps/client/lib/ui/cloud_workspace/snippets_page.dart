import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_menu.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../ios_native/ios_mode.dart';
import '../ios_native/ios_snippet_copy.dart';
import '../ios_native/ios_native.dart'
    show IosSnippetItem, IosSnippetLibrary, showIosDestructiveConfirm;
import '../ios_native/ios_snippets_tab.dart';
import '../workspace_controls.dart';
import '../page_kit.dart';
import '../record_history_dialog.dart';
import '../surfaces.dart';
import '../workspace_widgets.dart';
import 'library_cards.dart';
import 'page_widgets.dart';
import 'snippet_editor.dart';
import 'snippet_execution.dart';
import 'sync_status.dart';

class CloudSnippetsPage extends StatelessWidget {
  const CloudSnippetsPage({super.key, required this.app});
  final AppController app;

  Widget _iosLibrary(BuildContext context, bool canWrite, int targets) {
    final l10n = context.l10n;
    final generation = app.vaultSelectionGeneration;
    final auth = app.authScopeToken;
    final vault = app.currentVaultId;
    bool current() =>
        context.mounted &&
        app.authScopeToken == auth &&
        app.currentVaultId == vault &&
        app.vaultSelectionGeneration == generation &&
        !app.workspaceLocked;
    SnippetRecord? resolve(String id) =>
        current() ? app.snippets.where((s) => s.id == id).firstOrNull : null;

    Future<void> remove(String id) async {
      final snippet = resolve(id);
      if (snippet == null ||
          !await showIosDestructiveConfirm(
            context,
            title: snippet.title,
            action: l10n.deleteSnippet,
          )) {
        return;
      }
      if (!identical(resolve(id), snippet) ||
          app.activeVault?.canWrite != true) {
        return;
      }
      try {
        await app.deleteSnippet(snippet);
      } catch (error) {
        if (context.mounted) {
          showWorkspaceNotice(context, app.friendlyError(error), error: true);
        }
      }
    }

    return IosSnippetsTab(
      key: ValueKey(vault),
      footer: canWrite ? null : l10n.snippetsReadOnlyNotice,
      library: IosSnippetLibrary(
        snippets: [
          for (final snippet in app.snippets)
            IosSnippetItem(
              id: snippet.id,
              title: snippet.title,
              tags: snippet.tags,
              preview: snippet.executionMode == SnippetExecutionMode.script
                  ? l10n.scriptShell(snippet.shell)
                  : snippet.program,
              actions: [
                if (snippet.executionMode == SnippetExecutionMode.bashCommand &&
                    targets > 1)
                  WorkspaceAction(
                    'snippet-batch-run-${snippet.id}',
                    l10n.reviewOnCountConnectedHosts(targets),
                    Icons.dns_rounded,
                    () {
                      if (resolve(snippet.id) case final item?) {
                        return runSnippetBatch(context, app, item);
                      }
                    },
                  ),
                if (app.recordHistorySupported)
                  WorkspaceAction(
                    'snippet_history_${snippet.id}',
                    l10n.recordHistoryTitle,
                    Icons.history_rounded,
                    () {
                      if (current()) {
                        return showRecordHistoryDialog(
                          context,
                          app: app,
                          recordId: snippet.id,
                          recordName: snippet.title,
                        );
                      }
                    },
                  ),
              ],
            ),
        ],
        refresh: () => runSyncFromUi(app),
        addSnippet: canWrite ? () => editSnippet(context, app) : null,
        editSnippet: canWrite
            ? (id) {
                if (resolve(id) case final item?) {
                  unawaited(editSnippet(context, app, item));
                }
              }
            : null,
        deleteSnippet: canWrite ? remove : null,
        runSnippet: (id) {
          if (resolve(id) case final item?) {
            unawaited(runSnippet(context, app, item));
          }
        },
        copySnippet: (id) {
          if (resolve(id) case final item?) {
            unawaited(copyIosSnippet(context, item));
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = app.activeVault?.canWrite == true;
    final batchTargetCount = availableSnippetTargets(app).length;
    if (isIosPhone(context)) {
      return _iosLibrary(context, canWrite, batchTargetCount);
    }
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: context.l10n.r7NavSnippets,
            actions: [
              FilledButton.icon(
                onPressed: canWrite ? () => editSnippet(context, app) : null,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.newSnippet),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (app.activeVault != null && !canWrite) ...[
            PageNotice(
              icon: Icons.lock_outline_rounded,
              tone: context.palette.orange,
              message: context.l10n.snippetsReadOnlyNotice,
            ),
            const SizedBox(height: 14),
          ],
          if (app.snippets.isEmpty)
            LibraryEmptyState(
              icon: Icons.code_rounded,
              title: context.l10n.noSnippetsYet2,
              action: FilledButton.icon(
                onPressed: canWrite ? () => editSnippet(context, app) : null,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.createSnippet),
              ),
            )
          else
            LibraryCardGrid(
              itemCount: app.snippets.length,
              minCardWidth: 400,
              maxColumns: 3,
              compactBelow: 420,
              itemBuilder: (context, index, compact) => _SnippetCard(
                app: app,
                snippet: app.snippets[index],
                canWrite: canWrite,
                batchTargetCount: batchTargetCount,
                compact: compact,
              ),
            ),
        ],
      ),
    );
  }
}

enum _SnippetMenuAction { copy, history, edit, delete }

/// One snippet of the library: what it runs and in which shell, its tags,
/// and the actions that review, run, copy, edit or delete it.
class _SnippetCard extends StatelessWidget {
  const _SnippetCard({
    required this.app,
    required this.snippet,
    required this.canWrite,
    required this.batchTargetCount,
    required this.compact,
  });

  final AppController app;
  final SnippetRecord snippet;
  final bool canWrite;

  /// Connected terminal tabs a structured command can be reviewed on at once.
  final int batchTargetCount;

  /// A narrow (phone) card: copy, edit and delete move into one menu and the
  /// run buttons take the full width.
  final bool compact;

  /// Script lines the preview shows; the rest is counted below it.
  static const _previewLines = 4;

  bool get _isScript => snippet.executionMode == SnippetExecutionMode.script;

  Future<void> _copy() => Clipboard.setData(ClipboardData(text: snippet.body));

  Future<void> _edit(BuildContext context) =>
      editSnippet(context, app, snippet);

  Future<void> _history(BuildContext context) => showRecordHistoryDialog(
    context,
    app: app,
    recordId: snippet.id,
    recordName: snippet.title,
  );

  Future<void> _delete(BuildContext context) async {
    if (await confirmRecordDeletion(context, snippet.title) == true) {
      await app.deleteSnippet(snippet);
    }
  }

  /// The command as the card shows it, and how many script lines it leaves
  /// out: the first lines of a script, or the structured program with its
  /// arguments, parameters as `{name}`.
  (InlineSpan, int) _preview(BuildContext context) {
    final palette = context.palette;
    if (_isScript) {
      final lines = snippet.body.trimRight().split('\n');
      final hidden = lines.length > _previewLines
          ? lines.length - _previewLines
          : 0;
      return (TextSpan(text: lines.take(_previewLines).join('\n')), hidden);
    }
    final spans = <InlineSpan>[
      TextSpan(
        text: snippet.program,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ];
    for (final argument in snippet.arguments) {
      spans.add(const TextSpan(text: ' '));
      final name = argument.parameter;
      if (name == null) {
        spans.add(TextSpan(text: _snippetDisplayWord(argument.value ?? '')));
        continue;
      }
      final secret = snippet.parameters.any(
        (parameter) =>
            parameter.name == name &&
            parameter.type == SnippetParameterType.credentialSecret,
      );
      spans.add(
        TextSpan(
          text: '{$name}',
          style: TextStyle(
            color: secret ? palette.orange : palette.hostBlue,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    return (TextSpan(children: spans), 0);
  }

  Widget _iconAction(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) => IconButton(
    key: key,
    tooltip: tooltip,
    onPressed: onPressed,
    visualDensity: VisualDensity.compact,
    color: context.palette.muted,
    icon: Icon(icon, size: 18),
  );

  Widget _menu(BuildContext context) {
    final l10n = context.l10n;
    return PopupMenuButton<_SnippetMenuAction>(
      popUpAnimationStyle: AppMotion.menuStyle(context),
      tooltip: l10n.snippetsMoreActions,
      icon: Icon(appMoreIcon(context)),
      iconColor: context.palette.muted,
      onSelected: (action) => switch (action) {
        _SnippetMenuAction.copy => _copy(),
        _SnippetMenuAction.history => _history(context),
        _SnippetMenuAction.edit => _edit(context),
        _SnippetMenuAction.delete => _delete(context),
      },
      itemBuilder: (menuContext) => [
        if (_isScript && !isIosWorkspace(context))
          appMenuItem(
            menuContext,
            value: _SnippetMenuAction.copy,
            child: AppMenuLabel(Icons.copy_rounded, l10n.copy),
          ),
        if (app.recordHistorySupported)
          appMenuItem(
            menuContext,
            key: ValueKey('snippet_history_${snippet.id}'),
            value: _SnippetMenuAction.history,
            child: AppMenuLabel(Icons.history_rounded, l10n.recordHistoryTitle),
          ),
        appMenuItem(
          menuContext,
          value: _SnippetMenuAction.edit,
          enabled: canWrite,
          child: AppMenuLabel(Icons.edit_outlined, l10n.edit2),
        ),
        appMenuItem(
          menuContext,
          value: _SnippetMenuAction.delete,
          enabled: canWrite,
          child: AppMenuLabel(
            Icons.delete_outline,
            l10n.delete2,
            color: canWrite ? context.palette.red : null,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final density = AppDensity.of(context);
    final structured = !_isScript;
    final tone = structured ? palette.hostBlue : palette.teal;
    final (preview, hiddenLines) = _preview(context);

    final title = Text(
      snippet.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 14,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
    );
    final chips = Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        LibraryChip(label: snippet.shell, tone: tone, monospace: true),
        LibraryChip(
          label: structured
              ? l10n.snippetsKindStructured
              : l10n.snippetsKindScript,
        ),
        if (structured && snippet.parameters.isNotEmpty)
          LibraryChip(
            icon: Icons.tune_rounded,
            label: l10n.snippetsParameterCount(snippet.parameters.length),
          ),
        for (final tag in snippet.tags) LibraryChip(label: '#$tag'),
      ],
    );
    // On a narrow card the chips take the card's full width under the title
    // instead of a column beside the icon.
    final header = Row(
      crossAxisAlignment: compact
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: tone.withValues(alpha: .13),
            // 14px in from the card's corner.
            borderRadius: BorderRadius.circular(
              concentricRadius(
                workspaceBlockRadius(context),
                14,
                floor: density.radiusSm,
              ),
            ),
          ),
          child: Icon(
            structured ? Icons.data_object_rounded : Icons.code_rounded,
            size: 19,
            color: tone,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: compact
              ? title
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [title, const SizedBox(height: 6), chips],
                ),
        ),
        const SizedBox(width: 4),
        if (isIosWorkspace(context))
          IconButton(
            key: ValueKey('ios_snippet_copy_${snippet.id}'),
            tooltip: l10n.copy,
            icon: const Icon(Icons.content_copy_rounded, size: 20),
            onPressed: () => copyIosSnippet(context, snippet),
          ),
        if (compact)
          _menu(context)
        else ...[
          if (_isScript && !isIosWorkspace(context))
            _iconAction(
              context,
              icon: Icons.copy_rounded,
              tooltip: l10n.copy,
              onPressed: _copy,
            ),
          if (app.recordHistorySupported)
            _iconAction(
              context,
              key: ValueKey('snippet_history_${snippet.id}'),
              icon: Icons.history_rounded,
              tooltip: l10n.recordHistoryTitle,
              onPressed: () => _history(context),
            ),
          _iconAction(
            context,
            icon: Icons.edit_outlined,
            tooltip: l10n.edit2,
            onPressed: canWrite ? () => _edit(context) : null,
          ),
          _iconAction(
            context,
            icon: Icons.delete_outline,
            tooltip: l10n.delete2,
            onPressed: canWrite ? () => _delete(context) : null,
          ),
        ],
      ],
    );

    final code = Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: palette.codeBackground,
        borderRadius: BorderRadius.circular(density.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectionArea(
            child: Text.rich(
              preview,
              maxLines: _previewLines,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                height: 1.55,
                color: palette.codeText,
              ),
            ),
          ),
          if (hiddenLines > 0) ...[
            const SizedBox(height: 4),
            Text(
              l10n.snippetsMoreLines(hiddenLines),
              style: TextStyle(fontSize: 11, color: palette.hint),
            ),
          ],
        ],
      ),
    );

    final runButtons = <Widget>[
      if (snippet.executionMode == SnippetExecutionMode.bashCommand &&
          batchTargetCount > 1)
        OutlinedButton.icon(
          key: ValueKey('snippet-batch-run-${snippet.id}'),
          onPressed: () => runSnippetBatch(context, app, snippet),
          icon: const Icon(Icons.dns_outlined, size: 16),
          label: Text(l10n.reviewOnCountConnectedHosts(batchTargetCount)),
        ),
      FilledButton.tonalIcon(
        onPressed: () => runSnippet(context, app, snippet),
        icon: const Icon(Icons.play_arrow_rounded, size: 18),
        label: Text(l10n.reviewAndRun),
      ),
    ];
    final footer = compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < runButtons.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                runButtons[i],
              ],
            ],
          )
        : Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: runButtons,
          );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.snippetTitle3(snippet.title),
      child: Material(
        color: workspaceBlockFill(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 14, compact ? 8 : 10, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            // In a grid row the card is as tall as its tallest neighbour;
            // the run buttons stay at the bottom so the rows line up.
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  header,
                  if (compact) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: chips,
                    ),
                  ],
                  const SizedBox(height: 12),
                  Padding(
                    padding: EdgeInsets.only(right: compact ? 8 : 6),
                    child: code,
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsets.only(top: 14, right: compact ? 8 : 6),
                child: footer,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows a literal argument the way it would be typed in a shell, quoted
/// when it has spaces or shell characters. Display only: the command that
/// runs is built and reviewed in the run dialog.
String _snippetDisplayWord(String value) {
  if (value.isNotEmpty &&
      !RegExp(r'''[\s'"\\$`!*?&|;<>(){}\[\]#~]''').hasMatch(value)) {
    return value;
  }
  return "'${value.replaceAll("'", r"'\''")}'";
}
