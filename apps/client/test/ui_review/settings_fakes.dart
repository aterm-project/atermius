// Copied from mcp_settings_panel_test.dart for screenshots.
// ignore_for_file: annotate_overrides
import 'dart:async';
import 'dart:convert';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy.dart';
import 'package:aterm_client/mcp/mcp_bind.dart';
import 'package:aterm_client/mcp/mcp_service.dart';
import 'package:flutter/foundation.dart';

class ReviewMcpService extends ChangeNotifier implements McpService {
  ReviewMcpService({List<HostRecord>? hosts}) : hosts = hosts ?? _hosts(3);

  List<HostRecord> hosts;
  bool isRunning = true;
  bool available = true;
  int starts = 0;
  int port = 8765;
  bool loading = false;
  bool ready = true;
  bool failWrites = false;
  bool localDevice = true;
  @override
  bool passwordExportSupported = false;
  @override
  bool passwordExportEnabled = false;
  final passwordExportChanges = <bool>[];

  @override
  Future<void> setPasswordExport(
    bool allowed, {
    required Future<bool> Function() confirm,
  }) async {
    if (allowed && !await confirm()) return;
    passwordExportChanges.add(allowed);
    passwordExportEnabled = allowed;
    notifyListeners();
  }
  Completer<void>? writeGate;
  McpAccessMode mode = McpAccessMode.readOnly;
  final overrides = <String, McpAccessMode>{};
  final defaultCalls = <McpAccessMode>[];
  final hostCalls = <(String, McpAccessMode?)>[];
  var stopCalls = 0;
  var configurationReads = 0;

  /// What the device has saved (port, bind, enabled, resident, login).
  McpListenSettings settings = const McpListenSettings();
  bool loaded = true;
  bool unlocked = true;
  bool failReconfigure = false;
  final reconfigureCalls = <(int, McpBind)>[];
  bool autoFailed = false;
  String? currentToken = 'A' * 43;
  bool saved = true;
  bool failReset = false;
  var resets = 0;

  void changed() => notifyListeners();

  @override
  bool get supported => available;
  @override
  bool get running => isRunning;
  @override
  bool get starting => false;
  @override
  bool get workspaceReady => unlocked;
  @override
  String? get plannerScope => unlocked ? 'review' : null;
  @override
  McpListenSettings get listenSettings => settings;
  @override
  bool get settingsLoaded => loaded;
  @override
  bool get enabled => settings.enabled;
  @override
  Future<void> loadSettings() async {}

  @override
  Future<void> reconfigure({required int port, required McpBind bind}) async {
    reconfigureCalls.add((port, bind));
    if (failReconfigure) throw StateError('port taken');
    await start(port: port, bind: bind);
    settings = settings.copyWith(port: port, bind: bind);
    notifyListeners();
  }

  McpBind currentBind = const McpBind.loopback();
  List<String> hostsServed = const ['127.0.0.1'];
  @override
  McpBind get bind => currentBind;
  @override
  List<Uri> get endpoints => isRunning
      ? [for (final host in hostsServed) Uri.parse('http://$host:$port/mcp')]
      : const [];
  @override
  Uri? get endpoint => isRunning ? endpoints.first : null;
  @override
  String connectionConfiguration({Uri? endpoint}) {
    configurationReads++;
    return jsonEncode({
      'url': (endpoint ?? this.endpoint).toString(),
      'headers': {'Authorization': 'Bearer test-secret-token'},
    });
  }

  List<McpAuditEntry> auditEntries = const [];
  @override
  List<McpAuditEntry> get audit => auditEntries;
  @override
  bool get permissionsLoading => loading;
  @override
  bool get permissionsReady => ready;
  @override
  bool get localDeviceAccessApplicable => localDevice;
  @override
  McpAccessMode get defaultAccess => mode;
  @override
  List<HostRecord> get permissionHosts => hosts;
  @override
  McpAccessMode? accessOverrideForHost(String hostId) => overrides[hostId];
  @override
  McpAccessMode effectiveAccessForHost(String hostId) =>
      overrides[hostId] ?? mode;

  @override
  Future<void> setDefaultAccess(McpAccessMode value) async {
    defaultCalls.add(value);
    await writeGate?.future;
    if (failWrites) throw StateError('store unavailable');
    mode = value;
    notifyListeners();
  }

  @override
  Future<void> setHostAccess(String hostId, McpAccessMode? value) async {
    hostCalls.add((hostId, value));
    await writeGate?.future;
    if (failWrites) throw StateError('store unavailable');
    if (value == null) {
      overrides.remove(hostId);
    } else {
      overrides[hostId] = value;
    }
    notifyListeners();
  }

  @override
  Future<void> start({
    int port = 8765,
    McpBind bind = const McpBind.loopback(),
  }) async {
    starts++;
    this.port = port;
    currentBind = bind;
    hostsServed = switch (bind.mode) {
      McpBindMode.loopback => const ['127.0.0.1'],
      McpBindMode.lan => const ['192.168.1.20', '10.8.0.2', '127.0.0.1'],
      McpBindMode.custom => [bind.address!],
    };
    isRunning = true;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    isRunning = false;
    notifyListeners();
  }

  @override
  bool get autoStartFailed => autoFailed;

  @override
  Future<void> enable({
    int port = 8765,
    McpBind bind = const McpBind.loopback(),
  }) async {
    await start(port: port, bind: bind);
    autoFailed = false;
    settings = settings.copyWith(port: port, bind: bind, enabled: true);
    notifyListeners();
  }

  @override
  Future<void> disable() async {
    autoFailed = false;
    settings = settings.copyWith(enabled: false);
    await stop();
  }

  @override
  String? get token => currentToken;
  @override
  bool get tokenSaved => saved;

  @override
  Future<void> resetToken() async {
    resets++;
    if (failReset) throw StateError('store unavailable');
    currentToken = 'B' * 43;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

List<HostRecord> _hosts(int count) => [
  for (var i = 0; i < count; i++)
    HostRecord(
      id: 'host-$i',
      // Long, unbreakable names are what overflow phone rows in practice.
      name: i == 0
          ? 'production-database-primary-eu-west-replica-$i'
          : 'server-$i',
      address: '10.0.0.${i + 1}',
      username: 'admin',
    ),
];

