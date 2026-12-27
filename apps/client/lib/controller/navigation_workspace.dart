import 'package:flutter/foundation.dart';

import 'workspace_types.dart';

/// The browser address bar only observes navigation state. It never needs
/// to see the connections inside the open terminal tabs.
abstract interface class NavigationWorkspace implements Listenable {
  ClientStage get stage;
  WorkspacePage get page;
  bool get workspaceLocked;
  bool get hasVisibleTerminal;
  String? get activeSavedWorkspaceId;
  bool canShowWorkspacePage(WorkspacePage value);
  void showWorkspacePage(WorkspacePage value);
}
