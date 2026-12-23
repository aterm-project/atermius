import 'dart:typed_data';

import '../ssh/cloud_ssh.dart';
import 'terminal_join_host.dart';

/// A tab of this window as a [TerminalJoinSource]; the app supplies the parts.
class TerminalJoinTab implements TerminalJoinSource {
  TerminalJoinTab({
    required this.key,
    required this.vaultId,
    required this.hostId,
    required this.startedAt,
    required this._size,
    required this._screen,
    required this._listen,
    required this._input,
    required this._follow,
    required this._show,
  });

  @override
  final String key;
  @override
  final String vaultId;
  @override
  final String hostId;
  @override
  final DateTime startedAt;

  final (int, int) Function() _size;
  final String Function() _screen;
  final void Function() Function(void Function(String text)) _listen;
  final Future<void> Function(Uint8List bytes) _input;
  final void Function((int, int)? size) _follow;
  final void Function(CloudSshRoster? roster) _show;

  @override
  int get columns => _size().$1;
  @override
  int get rows => _size().$2;
  @override
  String screen() => _screen();
  @override
  void Function() listen(void Function(String text) onOutput) =>
      _listen(onOutput);
  @override
  Future<void> input(Uint8List bytes) => _input(bytes);
  @override
  void follow((int, int)? size) => _follow(size);
  @override
  void show(CloudSshRoster? roster) => _show(roster);
}
