import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/terminal/terminal_tab_io.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:aterm_client/terminal/terminal_tabs.dart';
import 'package:flutter_test/flutter_test.dart';

class _Transport extends Fake implements SshConnection {
  final inputLog = <String>[];
  final sizes = <(int, int)>[];

  @override
  void input(String text) => inputLog.add(text);

  @override
  void resize(int columns, int rows) => sizes.add((columns, rows));
}

void main() {
  late TerminalTabSession tab;
  late TerminalTabs tabs;
  late TerminalTabIo io;
  late _Transport ssh;
  late bool locked, disposed, tmux;
  late List<String> events;

  setUp(() {
    locked = disposed = tmux = false;
    events = [];
    ssh = _Transport();
    tab = TerminalTabSession(id: 'a', host: null)..connection = ssh;
    tabs = TerminalTabs()..add(tab);
    io = TerminalTabIo(
      tabs: tabs,
      disposed: () => disposed,
      locked: () => locked,
      tmuxInput: (id, text) {
        if (tmux) events.add('tmux input $text');
        return tmux;
      },
      tmuxResize: (id, columns, rows) {
        if (tmux) events.add('tmux resize');
        return tmux;
      },
      resized: (id, session, columns, rows) =>
          events.add('size $columns $rows'),
      localTookSize: (id) => events.add('local $id'),
      oversizedPaste: () => fail('unexpected paste'),
      requestCloudSize: (_, _, _) => fail('unexpected cloud resize'),
      sendCloudSize: (_, _, _) => fail('unexpected cloud size'),
      cloudTypedIn: (_) => fail('unexpected cloud input'),
      changed: () => events.add('change'),
    );
    tab.terminal.onResize = (columns, rows, _, _) =>
        io.resize(tab.id, columns, rows);
  });
  tearDown(() => tab.terminal.closeMirror());

  test('lock and disposal gate SSH and tmux input and size propagation', () {
    locked = true;
    tmux = true;
    io.input('a', 'locked');
    io.resize('a', 90, 30);
    io.gridChanged('a', 90, 30);
    expect(tab.viewGrid, (90, 30));
    expect(events, isEmpty);
    locked = false;
    io.input('a', 'key');
    io.resize('a', 100, 40);
    expect(events, ['tmux input key', 'tmux resize', 'size 100 40']);
    tmux = false;
    io.input('a', 'SSH');
    io.resize('a', 110, 35);
    disposed = true;
    io.input('a', 'disposed');
    io.resize('a', 120, 42);
    io.gridChanged('a', 120, 42);
    expect(ssh.inputLog, ['SSH']);
    expect(ssh.sizes, [(110, 35)]);
    expect(tab.viewGrid, (90, 30));
    expect(events.last, 'size 110 35');
  });

  test('applying a mirrored size cannot echo a resize to SSH', () {
    io.applySize(tab, 109, 41);
    expect(events, ['size 109 41']);
    expect(ssh.sizes, isEmpty);
    expect(tab.applyingFollowedSize, isFalse);
    io.applySize(tab, 109, 41);
    expect(events, hasLength(1));
    io.gridChanged(tab.id, 95, 28);
    io.followViewer(tab, 75, 20);
    expect(tab.viewerOwnsSize, isTrue);
    io.typedIn(tab);
    expect(ssh.sizes, [(75, 20), (95, 28)]);
    expect(tab.viewerOwnsSize, isFalse);
    expect(tab.sizeFollow.value, isNull);
    expect(events, contains('local a'));
    tabs.remove(tab);
    io.followViewer(tab, 99, 40);
    expect(tab.viewerOwnsSize, isFalse);
  });
}
