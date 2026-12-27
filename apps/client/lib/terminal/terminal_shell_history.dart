import '../domain/models.dart';
import '../domain/shell_history_record.dart';
import '../l10n/l10n.dart';
import 'encrypted_shell_history_repository.dart';
import 'shell_history_completion.dart';
import 'shell_history_storage.dart';
import 'shell_integration_protocol.dart';
import 'terminal_tab_session.dart';

/// The UI, restore and persistence paths share the same tab ownership check.
/// Tab disposal still drains previously accepted writes for the current user.
class TerminalShellHistory {
  TerminalShellHistory({
    required this.storage,
    required this.tabFor,
    required this.activeTabId,
    required this.vaultId,
    required this.records,
    required this.snippets,
    required this.sendInput,
    required this.changed,
    required this.recorded,
  });

  final ShellHistoryStorage storage;
  final TerminalTabSession? Function(String id) tabFor;
  final String? Function() activeTabId;
  final String? Function() vaultId;
  final Iterable<ShellHistoryRecord> records;
  final Iterable<SnippetRecord> snippets;
  final void Function(String id, String input) sendInput;
  final void Function() changed;
  final Future<void> Function(String vaultId, DecryptedShellHistoryEntry entry)
  recorded;

  final _owners = Expando<ShellHistoryScope>();

  bool _owns(TerminalTabSession tab) =>
      storage.available() && _owners[tab] == storage.scope();

  bool _live(TerminalTabSession tab) =>
      !tab.closed && identical(tabFor(tab.id), tab) && _owns(tab);

  void bind(TerminalTabSession tab) {
    _owners[tab] = storage.scope();
    final repository = tab.shellHistoryRepository = storage.open();
    tab.onShellHistoryChanged = () {
      if (_live(tab)) changed();
    };
    if (repository == null) return;
    tab.onShellCommandsCompleted = (commands) {
      final hostId = tab.host?.id;
      if (hostId == null || !_live(tab)) return;
      tab.shellHistoryPersistenceQueue = tab.shellHistoryPersistenceQueue
          .then((_) => _persist(tab, repository, hostId, commands))
          .catchError((Object _) {});
    };
  }

  Future<void> _persist(
    TerminalTabSession tab,
    EncryptedShellHistoryRepository repository,
    String hostId,
    List<ShellIntegrationCompletedCommand> commands,
  ) async {
    bool current() =>
        _owns(tab) && identical(tab.shellHistoryRepository, repository);
    for (final command in commands) {
      if (!current()) return;
      try {
        final entryId = await repository.record(
          hostId: hostId,
          command: command,
        );
        if (!current()) return;
        final target = tab.shellHistoryVaultId;
        if (target != null && vaultId() == target) {
          await recorded(
            target,
            DecryptedShellHistoryEntry(
              entryId: entryId,
              hostId: hostId,
              command: command.command,
              exitStatus: command.exitStatus,
              startedAt: command.startedAt,
              completedAt: command.completedAt,
            ),
          );
        }
      } on Object {
        // Keep live history usable. Never log command text or ciphertext.
      }
    }
  }

  Future<void> restore(TerminalTabSession tab) async {
    final repository = tab.shellHistoryRepository;
    final hostId = tab.host?.id;
    if (repository == null || hostId == null || !_live(tab)) return;
    final generation = tab.shellHistoryRestorationGeneration;
    try {
      final persisted = await repository.load(hostId: hostId);
      if (!_live(tab) ||
          !identical(tab.shellHistoryRepository, repository) ||
          tab.host?.id != hostId ||
          tab.shellHistoryRestorationGeneration != generation) {
        return;
      }
      tab.replaceShellIntegrationHistory(
        _merge(
          persisted.map((entry) => entry.commandEvent),
          tab.shellIntegrationHistory,
        ),
      );
    } on Object {
      // An unreadable local row must not block an SSH connection.
    }
  }

  Future<void> clear(String tabId) async {
    final tab = tabFor(tabId);
    if (tab == null || !_live(tab)) return;
    tab.shellHistoryRestorationGeneration++;
    final repository = tab.shellHistoryRepository;
    final hostId = tab.host?.id;
    if (repository != null && hostId != null) {
      await tab.shellHistoryPersistenceQueue;
      if (!_owns(tab) || !identical(tab.shellHistoryRepository, repository)) {
        return;
      }
      await repository.clear(hostId: hostId);
    }
    if (_live(tab) && tab.host?.id == hostId) {
      tab.clearShellIntegrationHistory();
    }
  }

  String enable(String tabId) {
    final tab = tabFor(tabId);
    if (tab == null || !_live(tab) || tab.connection == null) {
      throw StateError(currentL10n.connectThisTerminalBeforeEnablingShell);
    }
    return tab.enableShellIntegration();
  }

  void disable(String tabId) => tabFor(tabId)?.disableShellIntegration();

  bool active(String tabId) {
    final tab = tabFor(tabId);
    return tab != null && _live(tab) && tab.shellIntegration?.isActive == true;
  }

  List<ShellIntegrationCompletedCommand> history(String tabId) {
    final tab = tabFor(tabId);
    if (tab == null || !_live(tab)) return const [];
    final target = tab.shellHistoryVaultId;
    if (target == null || target != vaultId()) {
      return _merge(tab.shellIntegrationHistory, const []);
    }
    return _merge(
      tab.shellIntegrationHistory,
      records
          .where((record) => record.hostRecordId == tab.host?.id)
          .map(
            (record) => ShellIntegrationCompletedCommand(
              commandId: 0,
              command: record.command,
              exitStatus: record.exitStatus,
              startedAt: DateTime.fromMillisecondsSinceEpoch(
                record.startedAtMs,
                isUtc: true,
              ),
              completedAt: DateTime.fromMillisecondsSinceEpoch(
                record.completedAtMs,
                isUtc: true,
              ),
            ),
          ),
    );
  }

  // The persisted formats have millisecond precision and no live command ID.
  static List<ShellIntegrationCompletedCommand> _merge(
    Iterable<ShellIntegrationCompletedCommand> first,
    Iterable<ShellIntegrationCompletedCommand> second,
  ) {
    final combined =
        <(String, int, int, int), ShellIntegrationCompletedCommand>{};
    for (final event in first.followedBy(second)) {
      final key = (
        event.command,
        event.exitStatus,
        event.startedAt.millisecondsSinceEpoch,
        event.completedAt.millisecondsSinceEpoch,
      );
      combined[key] = event;
    }
    final ordered = combined.values.toList()
      ..sort((left, right) {
        final time = left.completedAt.compareTo(right.completedAt);
        return time == 0 ? left.command.compareTo(right.command) : time;
      });
    final overflow = ordered.length - maxShellIntegrationHistoryCommands;
    return List.unmodifiable(overflow > 0 ? ordered.skip(overflow) : ordered);
  }

  List<String> suggestions(String tabId, String query) {
    final tab = tabFor(tabId);
    if (tab == null ||
        !_live(tab) ||
        tab.connection == null ||
        tab.host == null) {
      return const <String>[];
    }
    final entries = history(tabId)
        .where((command) => _safe(command.command))
        .map(
          (command) => ShellHistoryCompletionEntry(
            id: 'history:${command.commandId}:${command.completedAt.toUtc().microsecondsSinceEpoch}',
            command: command.command,
            completedAt: command.completedAt,
          ),
        );
    final snippetPreviews = snippets
        .where(
          (snippet) =>
              snippet.shell == 'bash' &&
              snippet.executionMode == SnippetExecutionMode.script &&
              snippet.parameters.isEmpty &&
              _safe(snippet.body),
        )
        .map(
          (snippet) =>
              ShellHistorySnippetPreview(id: snippet.id, command: snippet.body),
        );
    return const ShellHistoryCompletionProvider().suggest(
      history: entries,
      snippets: snippetPreviews,
      query: query,
      limit: 10,
    );
  }

  /// Inserts a still-valid suggestion into the active connected terminal.
  /// The input contains no line terminator; the user must explicitly press
  /// Enter to execute it.
  bool insert(String tabId, String command) {
    if (activeTabId() != tabId ||
        !_safe(command) ||
        !suggestions(tabId, command).contains(command.trim())) {
      return false;
    }
    sendInput(tabId, command.trim());
    return true;
  }

  static bool _safe(String command) {
    if (command.trim().isEmpty) return false;
    for (final rune in command.runes) {
      if (rune < 0x20 || (rune >= 0x7f && rune <= 0x9f)) return false;
    }
    return true;
  }
}
