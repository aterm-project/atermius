import '../domain/models.dart';
import '../terminal/terminal_tab_session.dart';
import 'workspace_types.dart';

/// The authenticated terminal operations used by the device-local MCP adapter.
/// It receives an opaque policy scope and no bearer credentials.
abstract interface class TerminalWorkspace {
  String? get terminalPolicyScope;
  String get currentVaultId;
  WorkspacePage get page;
  List<HostRecord> get hosts;
  List<GroupRecord> get groups;
  List<TerminalTabSession> get terminalTabs;
  String? get activeTerminalTabId;
  void sendTerminalInputFor(String? id, String input);
  void activateTerminalTab(String id);
  void showWorkspacePage(WorkspacePage value);
  Future<void> closeTerminalTab(String id);
  Future<void> openTerminalTab(
    HostRecord host, {
    bool userStarted = true,
    bool remoteSpawn = true,
  });
  Future<void> openConsoleTab({String? serialPort, int baudRate = 115200});
}
