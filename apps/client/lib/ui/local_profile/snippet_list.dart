import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../storage/local_host_repository.dart';
import '../app_menu.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import 'record_page.dart';

/// Only display metadata is retained by the unlocked local Snippet list. The
/// script body and structured parameter values are fetched on edit or copy.
class LocalSnippetSummary {
  const LocalSnippetSummary({
    required this.id,
    required this.title,
    required this.shell,
    required this.executionMode,
    required this.tags,
    required this.revisionId,
  });

  final String id;
  final String title;
  final String shell;
  final SnippetExecutionMode executionMode;
  final List<String> tags;
  final String revisionId;
}

List<LocalSnippetSummary> localSnippetSummaries(
  List<LocalSnippetRecord> records,
) => records
    .map(
      (record) => LocalSnippetSummary(
        id: record.id,
        title: record.title,
        shell: record.snippet.shell,
        executionMode: record.snippet.executionMode,
        tags: List.unmodifiable(record.snippet.tags),
        revisionId: record.revisionId,
      ),
    )
    .toList(growable: false);

class LocalSnippetList extends StatelessWidget {
  const LocalSnippetList({
    super.key,
    required this.snippets,
    required this.busy,
    this.onCopy,
    required this.onEdit,
    required this.onDelete,
  });

  final List<LocalSnippetSummary> snippets;
  final bool busy;
  final ValueChanged<LocalSnippetSummary>? onCopy;
  final ValueChanged<LocalSnippetSummary> onEdit;
  final ValueChanged<LocalSnippetSummary> onDelete;

  @override
  Widget build(BuildContext context) => snippets.isEmpty
      ? LocalEmptyState(
          icon: Icons.code_rounded,
          title: context.l10n.noSnippetsYet,
          description: context.l10n.addAScriptOrAStructured,
        )
      : ListView.separated(
          key: const ValueKey('local_snippet_list'),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          itemCount: snippets.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final snippet = snippets[index];
            final modeLabel =
                snippet.executionMode == SnippetExecutionMode.script
                ? context.l10n.scriptShell(snippet.shell)
                : context.l10n.structuredBashCommand;
            final tags = snippet.tags.isEmpty
                ? ''
                : ' · ${snippet.tags.join(', ')}';
            return Card(
              child: ListTile(
                key: ValueKey('local_snippet_${snippet.id}'),
                leading: const CircleAvatar(child: Icon(Icons.code_rounded)),
                title: Text(snippet.title),
                subtitle: Text('$modeLabel$tags'),
                onTap: busy ? null : () => onEdit(snippet),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onCopy != null)
                      IconButton(
                        key: ValueKey('ios_snippet_copy_${snippet.id}'),
                        tooltip: context.l10n.copy,
                        icon: const Icon(Icons.content_copy_rounded),
                        onPressed: busy ? null : () => onCopy!(snippet),
                      ),
                    PopupMenuButton<String>(
                      popUpAnimationStyle: AppMotion.menuStyle(context),
                      enabled: !busy,
                      tooltip: context.l10n.snippetActionsTitle(snippet.title),
                      icon: Icon(appMoreIcon(context)),
                      onSelected: (value) {
                        if (value == 'edit') {
                          onEdit(snippet);
                        }
                        if (value == 'delete') {
                          onDelete(snippet);
                        }
                      },
                      itemBuilder: (_) => [
                        appMenuItem(
                          context,
                          value: 'edit',
                          child: Text(context.l10n.editSnippet),
                        ),
                        appMenuItem(
                          context,
                          value: 'delete',
                          child: Text(context.l10n.deleteSnippet),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
}
