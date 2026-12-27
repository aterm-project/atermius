import '../domain/models.dart';
import '../ssh/known_host_trust.dart' show KnownHostScope;
import 'terminal_tab_session.dart';

typedef CreateTransportTab = TerminalTabSession Function(
  HostRecord host, {
  required bool activate,
});

/// Desktop and Telnet bind the attempt to the signed-in account, device and
/// Vault. A tab can remain open while its workspace is no longer current.
class TransportTabs {
  const TransportTabs({
    required this.create,
    required this.isOpen,
    required this.scope,
    required this.workspaceActive,
    required this.changed,
    this.generation,
  });

  final CreateTransportTab create;
  final bool Function(TerminalTabSession) isOpen;
  final KnownHostScope Function() scope;
  final bool Function() workspaceActive;
  final void Function() changed;

  final Object Function()? generation;

  bool Function() capture(TerminalTabSession tab, KnownHostScope reviewed) {
    final started = generation?.call();
    return () =>
        isOpen(tab) &&
        workspaceActive() &&
        generation?.call() == started &&
        scope() == reviewed;
  }
}
