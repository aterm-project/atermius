import 'dart:async';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/shell_history_record.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/terminal/shell_history_storage.dart';
import 'package:aterm_client/terminal/shell_integration_protocol.dart';
import 'package:aterm_client/terminal/terminal_shell_history.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _host = HostRecord(
  id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  name: 'A',
  address: 'a.invalid',
);
const _other = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

class _Connection extends Fake implements SshConnection {}

ShellIntegrationCompletedCommand _command(String text, [int when = 1]) =>
    ShellIntegrationCompletedCommand(
      commandId: when,
      command: text,
      exitStatus: 0,
      startedAt: DateTime.fromMillisecondsSinceEpoch(when, isUtc: true),
      completedAt: DateTime.fromMillisecondsSinceEpoch(when + 10, isUtc: true),
    );

ShellHistoryRecord _record(String text, {String? host}) => ShellHistoryRecord(
  id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  hostRecordId: host ?? _host.id,
  command: text,
  exitStatus: 0,
  startedAtMs: 1,
  completedAtMs: 11,
  sourceDeviceId: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
);

void main() {
  late SodiumSumo sodium;
  late DeviceIdentity device;
  late ClientDatabase database;
  late TerminalShellHistory history;
  late TerminalTabSession tab;
  final records = <ShellHistoryRecord>[];
  final snippets = <SnippetRecord>[];
  final typed = <String>[], recorded = <String>[];
  String? account, active;
  var vault = 'vault', login = 1, changes = 0;
  var unlocked = true;

  setUpAll(() async => sodium = await SodiumSumoInit.init());
  setUp(() {
    device = DeviceIdentity.create(sodium);
    database = ClientDatabase.forTesting(NativeDatabase.memory());
    unlocked = true;
    account = 'account';
    active = 'tab';
    vault = 'vault';
    changes = 0;
    records.clear();
    snippets.clear();
    typed.clear();
    recorded.clear();
    history = TerminalShellHistory(
      storage: ShellHistoryStorage(
        database: database,
        crypto: VaultCrypto(sodium),
        scope: () => (
          login: login,
          baseUrl: 'https://history.invalid',
          accountId: account,
          identity: device,
        ),
        available: () => unlocked,
      ),
      tabFor: (id) => id == tab.id ? tab : null,
      activeTabId: () => active,
      vaultId: () => vault,
      records: records,
      snippets: snippets,
      sendInput: (_, input) => typed.add(input),
      changed: () => changes++,
      recorded: (vaultId, entry) async => recorded.add(entry.command),
    );
  });
  tearDown(() async {
    tab.shellHistoryRepository?.close();
    device.dispose();
    await database.close();
  });

  void open() {
    tab = TerminalTabSession(id: 'tab', host: _host, shellHistoryVaultId: vault)
      ..connection = _Connection();
    history.bind(tab);
  }

  test('offline tab is memory-only and bootstrap is never submitted', () async {
    account = null;
    open();
    expect(tab.shellHistoryRepository, isNull);
    expect(history.enable(tab.id), isNotEmpty);
    expect(history.active(tab.id), isTrue);
    tab.appendShellIntegrationHistory([_command('echo local')]);
    expect(history.suggestions(tab.id, 'echo local'), ['echo local']);
    history.disable(tab.id);
    expect(history.active(tab.id), isFalse);
    expect(typed, isEmpty);
    await history.clear(tab.id);
    expect(history.history(tab.id), isEmpty);
    expect(recorded, isEmpty);
  });

  test(
    'merge filters vault and host, deduplicates and retains the newest events',
    () {
      open();
      tab.replaceShellIntegrationHistory([
        _command('echo a'),
        _command('echo c'),
      ]);
      records.addAll([
        _record('echo a'),
        _record('echo b'),
        _record('echo hidden', host: _other),
      ]);
      expect(history.history(tab.id).map((e) => e.command), [
        'echo a',
        'echo b',
        'echo c',
      ]);
      vault = 'switched';
      expect(history.history(tab.id).map((e) => e.command), [
        'echo a',
        'echo c',
      ]);
      vault = 'vault';
      tab.replaceShellIntegrationHistory(
        List.generate(
          maxShellIntegrationHistoryCommands,
          (i) => _command('echo $i', i + 2),
        ),
      );
      final result = history.history(tab.id);
      expect(result, hasLength(maxShellIntegrationHistoryCommands));
      expect(result.first.command, 'echo 0');
      expect(result.clear, throwsUnsupportedError);
    },
  );

  test('suggestions require safe plain text and active tab revalidation', () {
    open();
    tab.replaceShellIntegrationHistory([
      _command('safe local'),
      _command('safe\nsubmitted'),
      _command('safe\x1b[2J'),
      _command('safe\x9b'),
    ]);
    snippets.addAll(const [
      SnippetRecord(id: 'plain', title: '', body: 'safe saved'),
      SnippetRecord(id: 'other', title: '', body: 'safe zsh', shell: 'zsh'),
      SnippetRecord(id: 'script', title: '', body: 'safe\rscript'),
      SnippetRecord(
        id: 'args',
        title: '',
        body: 'safe args',
        executionMode: SnippetExecutionMode.bashCommand,
      ),
      SnippetRecord(
        id: 'secret',
        title: '',
        body: 'safe credential',
        parameters: [
          SnippetParameter.credential(
            name: 'secret',
            credentialId: 'credential',
          ),
        ],
      ),
    ]);
    expect(history.suggestions(tab.id, 'safe'), ['safe local', 'safe saved']);
    expect(history.insert(tab.id, 'safe local\n'), isFalse);
    active = null;
    expect(history.insert(tab.id, 'safe local'), isFalse);
    active = tab.id;
    expect(history.insert(tab.id, '  safe local  '), isTrue);
    snippets.clear();
    expect(history.insert(tab.id, 'safe saved'), isFalse);
    tab.connection = null;
    expect(history.insert(tab.id, 'safe local'), isFalse);
    expect(typed, ['safe local']);
  });

  test(
    'clear cancels pending restore and leaves vault history alone',
    () async {
      open();
      tab.appendShellIntegrationHistory([_command('saved')]);
      await tab.shellHistoryPersistenceQueue;
      expect(recorded, ['saved']);
      tab.clearShellIntegrationHistory();
      records.add(_record('synced'));
      final restoring = history.restore(tab);
      await history.clear(tab.id);
      await restoring;
      expect(tab.shellIntegrationHistory, isEmpty);
      expect(await tab.shellHistoryRepository!.load(), isEmpty);
      expect(history.history(tab.id).single.command, 'synced');
    },
  );

  test(
    'a retired login cannot publish, queue, restore or clear old history',
    () async {
      open();
      tab.appendShellIntegrationHistory([_command('original')]);
      await tab.shellHistoryPersistenceQueue;
      tab.clearShellIntegrationHistory();
      final pending = history.restore(tab);
      final gate = Completer<void>();
      tab.shellHistoryPersistenceQueue = gate.future;
      tab.appendShellIntegrationHistory([_command('late')]);
      final previous = changes;
      account = 'second-account';
      gate.complete();
      await tab.shellHistoryPersistenceQueue;
      await pending;
      await history.clear(tab.id);
      expect(tab.shellIntegrationHistory.single.command, 'late');
      expect(history.history(tab.id), isEmpty);
      expect(history.suggestions(tab.id, ''), isEmpty);
      expect(await tab.shellHistoryRepository!.load(), hasLength(1));
      account = 'account';
      login++;
      tab.onShellHistoryChanged!();
      expect(changes, previous);
      expect(history.insert(tab.id, 'late'), isFalse);
      expect(recorded, ['original']);
    },
  );

  test(
    'lock suppresses a queued batch and all interaction with the tab',
    () async {
      open();
      tab.appendShellIntegrationHistory([_command('private')]);
      unlocked = false;
      await tab.shellHistoryPersistenceQueue;
      expect(recorded, isEmpty);
      expect(await tab.shellHistoryRepository!.load(), isEmpty);
      expect(history.history(tab.id), isEmpty);
      expect(history.insert(tab.id, 'private'), isFalse);
      expect(() => history.enable(tab.id), throwsStateError);
    },
  );
}
