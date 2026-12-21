// RemoteAccessController (design §4, §7.1-7.4, §7.12, §12, §21.4): one per
// AppController. Owns the scope files, the primary election, the control
// socket, the target dispatcher, the requester link pool and the directory,
// and implements the requester and settings APIs of §21.2.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app_update/release_tag.dart';
import '../../l10n/l10n.dart';
import '../contracts.dart';
import 'control_client.dart';
import 'control_socket.dart';
import 'inbound_dispatcher.dart';
import 'instance_registry.dart';
import 'link_connection.dart';
import 'link_frames.dart';
import 'link_pool.dart';
import 'lock_suspend.dart';
import 'owner_election.dart';
import 'remote_access_api.dart';
import 'remote_access_host.dart';
import 'remote_directory_impl.dart';
import 'remote_security_suite.dart';
import 'requester_policy.dart';
import 'server_grant_book.dart';
import 'settings_store.dart';

/// Platforms that can be a target (design §11). Web never is.
const remoteAccessTargetPlatforms = {
  'windows',
  'linux',
  'macos',
  'android',
  'ios',
};

class RemoteAccessController extends ChangeNotifier
    implements RemoteAccessRequester, RemoteAccessSettingsApi {
  RemoteAccessController({
    required this.host,
    RemoteSecuritySuiteFactory? securityFactory,
    RemoteAccessApi Function(RemoteAccessHost host)? apiFactory,
    RemoteSocketConnector? connector,
    Stream<void>? connectivity,
    String? instanceId,
    Random? random,
    this.settingsPollInterval = const Duration(milliseconds: 500),
    this.electionRetry = const Duration(seconds: 15),
    this.approvalTimeout = const Duration(seconds: 60),
    this.handshakeTimeout = const Duration(seconds: 120),
    this.aggregateInterval = const Duration(seconds: 1),
    this.stateCoalesce = const Duration(milliseconds: 250),
    this.requesterLinger = const Duration(seconds: 30),
    String? appVersion,
  }) : _securityFactory = securityFactory,
       _apiFactory = apiFactory,
       _connector = connector ?? connectRemoteSocket,
       _random = random ?? Random.secure(),
       appVersion =
           appVersion ??
           (atermiusReleaseTag.isEmpty ? 'dev' : atermiusReleaseTag),
       instanceId = instanceId ?? _newInstanceId(random ?? Random.secure()) {
    if (!isValidInstanceId(this.instanceId)) {
      throw ArgumentError.value(instanceId, 'instanceId');
    }
    _directory = RemoteDirectoryImpl(
      fetchDevices: () => _api().devices(),
      accountDevices: host.accountDevices,
      selfDeviceId: () => host.deviceId,
      security: () => _scope?.suite,
      labelKey: host.sessionLabelKey,
      onSubscribersChanged: (_) => _reconcile(),
    );
    _lastUnlocked = host.unlocked;
    _lastHostKey = _hostKey();
    host.workspaceUnlocked.addListener(_onHostChanged);
    // The background notification's Stop (Android, design §11) ends remote
    // access for the rest of this run; it may have happened before this
    // controller was created (another engine attachment).
    final keepAlive = _runKeepAlive = BackgroundKeepAliveRegistry.instance;
    _runStopped = _runStopSeen = keepAlive?.stoppedThisRun ?? false;
    keepAlive?.runStopped.addListener(_onRunStopped);
    _connectivity = (connectivity ?? remoteConnectivityChanges()).listen(
      (_) => notifyConnectivityChanged(),
    );
  }

  final RemoteAccessHost host;
  final RemoteSecuritySuiteFactory? _securityFactory;
  final RemoteAccessApi Function(RemoteAccessHost host)? _apiFactory;
  final RemoteSocketConnector _connector;
  final Random _random;
  final Duration settingsPollInterval;
  final Duration electionRetry;
  final Duration approvalTimeout;
  final Duration handshakeTimeout;
  final Duration aggregateInterval;
  final Duration stateCoalesce;

  /// How long the requester role outlives the last directory subscriber,
  /// so closing and reopening a remote-device UI reuses one socket.
  final Duration requesterLinger;
  final String appVersion;

  /// Random per process (protocol §5 `iid`): 16 bytes, b64url, 22 chars.
  final String instanceId;

  static const maxInboundLinks = 32;
  static const _eventRing = 100;

  late final RemoteDirectoryImpl _directory;
  late final StreamSubscription<void> _connectivity;
  _Scope? _scope;
  Future<void> _lifecycle = Future.value();
  final Map<String, RemoteChannelHandler> _handlers = {};
  RemoteSessionSource? _sessionSource;
  bool _suspended = false;
  int _suspending = 0;
  bool _keepAlive = false;
  BackgroundKeepAlive? _runKeepAlive;

  /// The background notification's Stop ended remote access for this run:
  /// not accepting, advertised off, settings.json untouched. Cleared only by
  /// turning Remote Access on again (or the next launch).
  bool _runStopped = false;

  /// The last [BackgroundKeepAlive.stoppedThisRun] seen: only its change to
  /// true stops remote access (it stays true for the run, and the user may
  /// turn Remote Access on again afterwards).
  bool _runStopSeen = false;
  bool _disposed = false;
  bool _lastUnlocked = false;
  String _lastHostKey = '';
  String? _scopeError;
  final List<String> _events = [];
  final List<(String, String, String)> _pendingSeeds = [];

  static String _newInstanceId(Random random) => base64Url
      .encode(List<int>.generate(16, (_) => random.nextInt(256)))
      .replaceAll('=', '');

  // ---------------------------------------------------------------------
  // Wiring surface (§21.4)

  /// True while the control socket is authenticated; AppController then
  /// skips its 15 s device-activity PUT (I25).
  bool get controlAuthenticated => _scope?.control.authenticated ?? false;

  /// The last inbound events of this instance (design §19), newest last.
  List<String> get events => List.unmodifiable(_events);

  /// Peer key pins of the current scope (C1). Seeds that arrive before the
  /// scope is open are applied when it opens.
  RemotePeerPins get peerPins => _PeerPinsForwarder(this);

  RemoteSessionSource? get sessionSource => _sessionSource;

  /// Set once by C4 (`SessionReporter`).
  set sessionSource(RemoteSessionSource? source) {
    if (identical(_sessionSource, source)) return;
    _sessionSource?.removeListener(_onSessionsChanged);
    _sessionSource = source;
    source?.addListener(_onSessionsChanged);
    _onSessionsChanged();
  }

  /// Registers a target-side channel handler (C3, C4, C5). The reserved
  /// `attach.files` kind is never registered (I33).
  void registerHandler(RemoteChannelHandler handler) {
    if (handler.kind == RemoteChannelKind.attachFilesReserved) return;
    _handlers[handler.kind] = handler;
    _scope?.dispatcher.registerHandler(handler);
    final scope = _scope;
    if (scope != null) _scheduleAdvertise(scope);
  }

  /// Opens (or re-opens for another account) the scope and reconciles the
  /// control socket. Idempotent; called on sign-in, capability changes and
  /// from the host listener.
  Future<void> start() => _serial(_evaluate);

  /// Sign-out or dispose: closes everything and forgets the scope.
  Future<void> stop() => _serial(() => _closeScope(RemoteErrorCode.linkClosed));

  /// Workspace lock (design §7.3b). Local steps run before the first await;
  /// the network part (advert `locked: true`, `state.clear`) is bounded to
  /// one second; then the control socket closes. Settings stay unchanged.
  Future<void> suspend(String code) async {
    if (_suspended) return;
    _suspended = true;
    _suspending++;
    try {
      final scope = _scope;
      if (scope != null) {
        _closeTargetLocally(scope, code);
        scope.pool.closeAll(code);
        scope.suite?.linkSecurity.forgetResumption();
      }
      _setKeepAlive(false);
      _event('suspended:$code');
      _notify();
      if (scope == null) return;
      final config = scope.control.config;
      final online = scope.control.authenticated && config != null;
      final target = online && config.roles.contains('target');
      final primary = target && config.primary;
      await runWithinBudget([
        if (primary) () => _advertiseNow(scope, locked: true, force: true),
        if (target) () => scope.control.request(const {'type': 'state.clear'}),
      ]);
      scope.reported = {};
      scope.targetRoleHeld = false;
      scope.subscribed = false;
      await scope.control.stop();
      await scope.election.stop();
      scope.registry.changed();
    } finally {
      _suspending--;
      // Unlocked again while the suspend was still running: resume() could
      // not reconcile then, so do it now.
      if (!_suspended && _suspending == 0) _reconcile();
      _notify();
    }
  }

  /// Workspace unlocked: elect, connect and advertise `locked: false`.
  Future<void> resume() async {
    if (!host.unlocked) return;
    _suspended = false;
    final scope = _scope;
    if (scope != null) {
      scope
        ..advertisedKey = null
        ..rejectedAdvertKey = null;
    }
    _reconcile();
    _notify();
  }

  /// The background notification's Stop (Android, design §11): remote
  /// access goes offline until the next launch. Same local steps as turning
  /// it off (§7.3), then the off advert and the target role dropped, but
  /// settings.json stays as it is. Requester links are not touched.
  void _onRunStopped() {
    if (_disposed) return;
    final stopped = _runKeepAlive?.stoppedThisRun ?? false;
    if (stopped == _runStopSeen) return;
    _runStopSeen = stopped;
    if (!stopped || _runStopped) return;
    _runStopped = true;
    _setKeepAlive(false);
    _event('run_stopped');
    final scope = _scope;
    if (scope != null && !scope.closed) {
      _closeTargetLocally(scope, RemoteErrorCode.remoteAccessOff);
      unawaited(_announceOff(scope));
    }
    _notify();
  }

  /// Connectivity came back: reconnect without waiting for the backoff.
  void notifyConnectivityChanged() => _scope?.control.reconnectNow();

  // ---------------------------------------------------------------------
  // Availability

  bool get _targetSupported =>
      !kIsWeb && remoteAccessTargetPlatforms.contains(host.platform);

  String? _requesterUnavailableReason() {
    if (!host.accountWorkspace ||
        host.accountId == null ||
        host.deviceId == null ||
        host.serverSpaceId == null ||
        host.api == null) {
      return RemoteErrorCode.noAccount;
    }
    if (!host.serverCapabilities.contains(RemoteAccessProtocol.capability)) {
      return RemoteErrorCode.disabled;
    }
    if (_securityFactory == null) return RemoteErrorCode.platformUnsupported;
    return null;
  }

  @override
  String? get unavailableReason {
    final reason = _requesterUnavailableReason();
    if (reason != null) return reason;
    if (!_targetSupported) return RemoteErrorCode.platformUnsupported;
    if (_scopeError != null) return _scopeError;
    return null;
  }

  @override
  bool get available => unavailableReason == null;

  /// Requester side works on Web too (design §11).
  bool get requesterAvailable =>
      _requesterUnavailableReason() == null && _scopeError == null;

  @override
  bool get foregroundOnly =>
      host.platform == 'ios' ||
      (host.platform == 'android' &&
          BackgroundKeepAliveRegistry.instance == null);

  String _hostKey() => [
    host.accountWorkspace,
    host.accountId,
    host.deviceId,
    host.serverSpaceId,
    host.api != null,
    host.serverCapabilities.contains(RemoteAccessProtocol.capability),
  ].join('|');

  void _onHostChanged() {
    if (_disposed) return;
    final unlocked = host.unlocked;
    if (unlocked != _lastUnlocked) {
      _lastUnlocked = unlocked;
      if (unlocked) {
        unawaited(resume());
      } else {
        unawaited(suspend(RemoteErrorCode.deviceLocked));
      }
    }
    final key = _hostKey();
    if (key != _lastHostKey) {
      _lastHostKey = key;
      unawaited(start());
    }
  }

  RemoteAccessApi _api() {
    final factory = _apiFactory;
    if (factory != null) return factory(host);
    final client = host.api;
    if (client == null) {
      throw const RemoteAccessException(RemoteErrorCode.noAccount);
    }
    return ApiClientRemoteAccessApi(client);
  }

  Future<void> _serial(Future<void> Function() action) {
    final next = _lifecycle.then((_) => action());
    _lifecycle = next.catchError((Object _) {});
    return next;
  }

  // ---------------------------------------------------------------------
  // Scope lifecycle

  String? _scopeKeyFor() {
    if (_requesterUnavailableReason() != null) return null;
    return '${host.serverSpaceId}|${host.accountId}|${host.deviceId}';
  }

  Future<void> _evaluate() async {
    if (_disposed) return;
    final key = _scopeKeyFor();
    final current = _scope;
    if (current != null && current.key != key) {
      await _closeScope(RemoteErrorCode.linkClosed);
    }
    if (key != null && _scope == null) {
      await _openScope(key);
    }
    _reconcile();
    _notify();
  }

  Future<void> _openScope(String key) async {
    final serverSpaceId = host.serverSpaceId!;
    final accountId = host.accountId!;
    final deviceId = host.deviceId!;
    final scopeName = remoteAccessScopeName(
      serverSpaceId: serverSpaceId,
      accountId: accountId,
      deviceId: deviceId,
    );
    RemoteScopeStore store;
    String? root;
    try {
      root = await host.storagePath();
      store = await openRemoteScopeStore(
        rootPath: root,
        scopeName: scopeName,
        deviceId: deviceId,
        pollInterval: settingsPollInterval,
      );
    } on Object {
      _scopeError = RemoteErrorCode.internal;
      return;
    }
    if (root != null) {
      unawaited(_excludeFromBackup(p.join(root, remoteAccessStorageDirectory)));
    }
    final settings = (await store.readSettings()).prune(clock.now());
    final scope = _Scope(
      key: key,
      name: scopeName,
      accountId: accountId,
      deviceId: deviceId,
      store: store,
      settings: settings,
    );
    try {
      scope.suite = await _securityFactory!(
        RemoteSecurityContext(
          scopeName: scopeName,
          scopeDirectory: store.directoryPath,
          serverSpaceId: serverSpaceId,
          accountId: accountId,
          deviceId: deviceId,
          platform: host.platform,
          identity: () => host.deviceIdentity,
          readDeviceSecret: host.readDeviceSecret,
          writeDeviceSecret: host.writeDeviceSecret,
          revocationEpoch: () => scope.settings.revocationEpoch,
          accountDevices: host.accountDevices,
          storageRoot: root,
          instanceId: instanceId,
        ),
      );
    } on Object {
      _scopeError = RemoteErrorCode.internal;
      await store.close();
      return;
    }
    _scopeError = null;
    final suite = scope.suite!;
    scope.serverGrants = RemoteServerGrantBook(random: _random);
    scope.policy = RemoteRequesterPolicy(
      read: store.readSettings,
      update: (change) => _updateSettings(scope, change),
      prompt: _askAllow,
      timeout: approvalTimeout,
      onDecided: (deviceId, allowed) =>
          _event(allowed ? 'allowed' : 'denied', deviceId),
    );
    scope.dispatcher = RemoteInboundDispatcher(
      policy: _DispatchPolicy(this, scope),
      serverGrants: scope.serverGrants,
      accountId: accountId,
      selfDeviceId: deviceId,
      selfPlatform: host.platform,
      handshakeTimeout: handshakeTimeout,
      onChanged: () => _inboundChanged(scope),
      onAuthenticated: (link) => _onInboundAuthenticated(scope, link),
      onEvent: _event,
      resolveHostLabel: (address, port, protocol) =>
          host.savedHostLabel(address: address, port: port, protocol: protocol),
    );
    for (final handler in _handlers.values) {
      scope.dispatcher.registerHandler(handler);
    }
    scope.pool = RemoteLinkPool(
      api: _api,
      connector: _connector,
      suite: () => scope.suite!,
      accountId: accountId,
      selfDeviceId: deviceId,
      selfPlatform: host.platform,
      instanceId: instanceId,
      expectation: _directory.expectation,
      refreshDirectory: _directory.refresh,
      onChanged: _notify,
    );
    scope.control = RemoteControlClient(
      api: _ScopeApi(this),
      connector: _connector,
      instanceId: instanceId,
      clientInfo: () => {'platform': host.platform, 'version': appVersion},
      deviceName: () => _deviceNameFor(scope),
      refreshSession: host.refreshSession,
      random: _random,
      onWelcome: (_) => _onWelcome(scope),
      onFrame: (frame) => _onFrame(scope, frame),
      onPhase: (_) => _notify(),
      onStopped: (code) => _event('control_stopped:$code'),
    );
    scope.election =
        createOwnerElection(
            scopeDirectory: store.directoryPath,
            scopeKey: '$scopeName|$deviceId',
            retry: electionRetry,
          )
          ..onChanged = (owner) {
            _event(owner ? 'primary' : 'secondary');
            _reconcile();
            _notify();
          };
    scope.registry = RemoteInstanceRegistry(
      store: store,
      instanceId: instanceId,
      links: () => _ownLinkViews(scope),
    );
    scope.subscriptions.add(
      store.watchSettings().listen((next) => _applySettings(scope, next)),
    );
    scope.subscriptions.add(
      suite.linkSecurity.grants.revoked.listen((grantId) {
        scope.serverGrants.revokeGrant(grantId);
        scope.dispatcher.grantEnded(grantId);
      }),
    );
    final authority = suite.pinAuthority;
    if (authority != null) {
      try {
        scope.pin = await authority.status();
      } on Object {
        scope.pin = const RemotePinStatus(state: RemotePinState.hardLocked);
      }
      scope.subscriptions.add(
        authority.changes.listen((status) => _applyPinStatus(scope, status)),
      );
      _schedulePinUnlock(scope);
    }
    _scope = scope;
    final seeds = List.of(_pendingSeeds);
    _pendingSeeds.clear();
    for (final (id, key, platform) in seeds) {
      try {
        await suite.peerPins.seedFromEnrollment(id, key, platform);
      } on Object {
        // A failed seed falls back to first-use pinning.
      }
    }
    _directory.serverSupported = true;
  }

  Future<void> _closeScope(String code) async {
    final scope = _scope;
    _scope = null;
    if (scope == null) return;
    scope.closed = true;
    _closeTargetLocally(scope, code);
    scope.pool.dispose(code);
    scope.suite?.linkSecurity.forgetResumption();
    _setKeepAlive(false);
    scope.stateTimer?.cancel();
    scope.requesterLingerTimer?.cancel();
    scope.pinUnlockTimer?.cancel();
    for (final subscription in scope.subscriptions) {
      unawaited(subscription.cancel());
    }
    await scope.control.stop();
    await scope.election.stop();
    await scope.registry.close();
    await scope.store.close();
    try {
      await scope.suite?.close();
    } on Object {
      // Closing is best effort.
    }
    _directory
      ..reset()
      ..serverSupported = false;
    _notify();
  }

  Future<void> _excludeFromBackup(String path) async {
    if (host.platform != 'ios' && host.platform != 'macos') return;
    try {
      await const MethodChannel(RemoteAccessProtocol.backupExclusionChannel)
          .invokeMethod<void>('exclude', path);
    } on Object {
      // Best effort (design §16): device scoping already protects the data.
    }
  }

  /// Remote Access on, unlocked and able to serve (I31).
  bool _accepting(_Scope scope) =>
      !scope.closed &&
      scope.suite != null &&
      _targetSupported &&
      scope.settings.remoteAccess &&
      !scope.offOverride &&
      !_runStopped &&
      host.unlocked &&
      !_suspended &&
      _suspending == 0 &&
      host.deviceIdentity != null &&
      host.serverCapabilities.contains(RemoteAccessProtocol.capability);

  /// Whether this instance needs the target role (I15): the elected
  /// primary advertises, serves egress and spawn requests and keeps the
  /// device online; a secondary window only reports and serves its own
  /// sessions, so it connects only while Session Sync is on and it has
  /// sessions to report.
  bool _servesTarget(_Scope scope) =>
      _accepting(scope) &&
      (scope.election.isOwner ||
          (scope.settings.sessionSync &&
              (_sessionSource?.sessions.isNotEmpty ?? false)));

  void _reconcile() {
    final scope = _scope;
    if (scope == null || scope.closed || _suspending > 0) return;
    final accepting = _accepting(scope);
    if (accepting) {
      _setKeepAlive(true);
      // May win at once and reconcile from its callback; the role below is
      // computed afterwards.
      scope.election.start();
    } else {
      _setKeepAlive(false);
      if (scope.draining == 0) unawaited(scope.election.stop());
      scope.aggregated = const [];
      scope.aggregatedAt = null;
    }
    final serves = scope.servesTarget = _servesTarget(scope);
    // Draining keeps a held target role for the off advert; it never
    // connects an instance that had none.
    final target = serves || (scope.draining > 0 && scope.targetRoleHeld);
    scope.targetRoleHeld = target;
    final requester = _requesterRole(scope);
    final roles = {if (target) 'target', if (requester) 'requester'};
    if (roles.isEmpty) {
      scope.subscribed = false;
      scope.targetRoleHeld = false;
      if (scope.control.config != null) unawaited(scope.control.stop());
      return;
    }
    // Only the primary flag and the target role reconnect; the requester
    // role is a subscription on the open socket.
    scope.control.configure(
      RemoteControlConfig(
        primary: target && scope.election.isOwner,
        roles: roles,
      ),
    );
    if (scope.control.authenticated) {
      _syncSubscription(scope);
      _scheduleAdvertise(scope);
    }
  }

  /// Whether this instance holds the requester role: while a remote-device
  /// UI holds the directory (I24), and [requesterLinger] after the last one
  /// let go.
  bool _requesterRole(_Scope scope) {
    if (!host.unlocked || _suspended) {
      scope.requesterLingerTimer?.cancel();
      scope.requesterLingerTimer = null;
      scope.requesterHeld = false;
      return false;
    }
    if (_directory.subscribers > 0) {
      scope.requesterLingerTimer?.cancel();
      scope.requesterLingerTimer = null;
      scope.requesterHeld = true;
      return true;
    }
    if (!scope.requesterHeld) return false;
    scope.requesterLingerTimer ??= Timer(requesterLinger, () {
      scope.requesterLingerTimer = null;
      scope.requesterHeld = false;
      if (!scope.closed) _reconcile();
    });
    return true;
  }

  /// Subscribes the authenticated socket to `device.changed` while the
  /// requester role is held, and unsubscribes when it is dropped, without
  /// reconnecting.
  void _syncSubscription(_Scope scope) {
    if (scope.closed || !scope.control.authenticated) return;
    final want = scope.control.config?.roles.contains('requester') ?? false;
    if (want == scope.subscribed) return;
    scope.subscribed = want;
    scope.control.send({
      'type': want ? 'subscribe' : 'unsubscribe',
      'topics': const ['devices'],
    });
    if (want) unawaited(_directory.refresh().catchError((Object _) {}));
  }

  void _setKeepAlive(bool active) {
    if (_keepAlive == active) return;
    _keepAlive = active;
    final registry = BackgroundKeepAliveRegistry.instance;
    if (active) {
      registry?.acquire('remote_access');
    } else {
      registry?.release('remote_access');
    }
  }

  // ---------------------------------------------------------------------
  // Settings files

  Future<RemoteSettingsData> _updateSettings(
    _Scope scope,
    RemoteSettingsData Function(RemoteSettingsData current) change,
  ) async {
    final stored = await scope.store.updateSettings(
      (current) => change(current.prune(clock.now())),
    );
    _applySettings(scope, stored);
    return stored;
  }

  /// Applies settings from this or another instance (I15, within 1 s).
  void _applySettings(_Scope scope, RemoteSettingsData incoming) {
    if (scope.closed) return;
    final now = clock.now();
    final next = incoming.prune(now);
    final previous = scope.settings;
    if (next == previous) return;
    scope.settings = next;
    if (previous.remoteAccess && !next.remoteAccess) {
      _closeTargetLocally(scope, RemoteErrorCode.remoteAccessOff);
      unawaited(_announceOff(scope));
    } else if (previous.sessionSync && !next.sessionSync) {
      _sessionSyncOffLocally(scope);
    }
    if (next.revocationEpoch != previous.revocationEpoch) {
      _revokeEverything(scope, RemoteErrorCode.grantRevoked);
    }
    for (final entry in next.requesters.entries) {
      final before = previous.requesters[entry.key]?.state;
      if (entry.value.state == RemoteRequesterStateName.denied &&
          before != RemoteRequesterStateName.denied) {
        _denyLocally(scope, entry.key);
      }
    }
    for (final entry in next.closeLinks) {
      if (entry.until.isAfter(now) && !previous.closeLinks.contains(entry)) {
        if (scope.dispatcher.disconnect(entry.linkId)) {
          _event('disconnected');
        }
      }
    }
    if (!previous.sessionSync && next.sessionSync) {
      scope.reported = null;
      _onSessionsChanged();
    }
    _reconcile();
    if (scope.control.authenticated) _scheduleAdvertise(scope);
    _notify();
  }

  /// §7.3 local part, synchronous: stop accepting, abort pairings and
  /// handshakes, close every inbound link, revoke grants and server grant
  /// tokens, clear the reported state.
  void _closeTargetLocally(_Scope scope, String code) {
    scope.offerEpoch++;
    scope.dispatcher.closeAll(code);
    scope.suite?.linkSecurity.grants.revokeAll();
    scope.serverGrants.clear();
    scope.stateTimer?.cancel();
    scope.stateTimer = null;
    final config = scope.control.config;
    if (scope.control.authenticated &&
        config != null &&
        config.roles.contains('target') &&
        scope.reported != const <String, String>{}) {
      scope.control.send(const {'type': 'state.clear'});
    }
    scope.reported = {};
    scope.registry.changed();
  }

  /// Sends the disabled advert while the target role is still held, then
  /// drops the role.
  Future<void> _announceOff(_Scope scope) async {
    scope.draining++;
    try {
      await _advertiseNow(scope).timeout(const Duration(seconds: 5));
    } on Object {
      // The next connection is non-accepting until an advert arrives.
    } finally {
      scope.draining--;
      _reconcile();
      _notify();
    }
  }

  void _sessionSyncOffLocally(_Scope scope) {
    scope.stateTimer?.cancel();
    scope.stateTimer = null;
    final config = scope.control.config;
    if (scope.control.authenticated &&
        config != null &&
        config.roles.contains('target')) {
      scope.control.send(const {'type': 'state.clear'});
    }
    scope.reported = {};
    for (final link in scope.dispatcher.links) {
      for (final channel in link.connection.mux.channels.toList()) {
        if (channel.kind == RemoteChannelKind.attachTerminal ||
            channel.kind == RemoteChannelKind.attachDesktop) {
          unawaited(channel.close(RemoteErrorCode.featureOff));
        }
      }
    }
  }

  void _revokeEverything(_Scope scope, String code) {
    scope.dispatcher.revokeWhere(
      (_) => true,
      code,
      RemoteErrorCode.grantRevoked,
    );
    scope.suite?.linkSecurity.grants.revokeAll();
    scope.serverGrants.clear();
    _event('revoked_all');
  }

  void _denyLocally(_Scope scope, String deviceId) {
    scope.dispatcher.revokeWhere(
      (link) => link.requesterDeviceId == deviceId,
      RemoteErrorCode.peerDenied,
      RemoteErrorCode.peerDenied,
    );
    scope.suite?.linkSecurity.grants.revokeDevice(deviceId);
    scope.serverGrants.revokeDevice(deviceId);
    _event('denied', deviceId);
  }

  void _applyPinStatus(_Scope scope, RemotePinStatus status) {
    if (scope.closed) return;
    final previous = scope.pin;
    scope.pin = status;
    if (previous.generation != status.generation) {
      // Any PIN change revokes every grant of every instance (§7.10).
      scope.dispatcher.revokeWhere(
        (_) => true,
        RemoteErrorCode.pinChanged,
        RemoteErrorCode.grantRevoked,
      );
      scope.suite?.linkSecurity.grants.revokeAll();
      scope.serverGrants.clear();
      _event('pin_changed');
    }
    if (previous.state != status.state) {
      final strings = currentL10n;
      if (status.state == RemotePinState.locked) {
        host.showNotice(strings.remoteAccessErrorPinLockedNotice, error: true);
      } else if (status.state == RemotePinState.hardLocked) {
        host.showNotice(
          strings.remoteAccessErrorPinHardLockedNotice,
          error: true,
        );
      }
    }
    _schedulePinUnlock(scope);
    if (scope.control.authenticated) _scheduleAdvertise(scope);
    _notify();
  }

  /// A temporary PIN lock ends without pin.json changing, so nothing reports
  /// it: the status is read again when it is over, which clears `locked` in
  /// Settings and `pin_locked` in the advert.
  void _schedulePinUnlock(_Scope scope) {
    scope.pinUnlockTimer?.cancel();
    scope.pinUnlockTimer = null;
    final authority = scope.suite?.pinAuthority;
    final until = scope.pin.lockedUntil;
    if (scope.closed ||
        authority == null ||
        scope.pin.state != RemotePinState.locked ||
        until == null) {
      return;
    }
    final left = until.difference(clock.now());
    // A little after the end, so the authority's own clock sees it passed.
    scope.pinUnlockTimer = Timer(
      (left.isNegative ? Duration.zero : left) +
          const Duration(milliseconds: 50),
      () {
        scope.pinUnlockTimer = null;
        if (scope.closed) return;
        unawaited(_refreshPin(scope, authority).catchError((Object _) {}));
      },
    );
  }

  /// Whether new PIN handshakes are refused now: during a temporary lockout
  /// and after a hard lock (advert `pin_locked`, design §7.11).
  bool _pinLockedNow(RemotePinStatus pin) {
    if (pin.state == RemotePinState.hardLocked) return true;
    if (pin.state != RemotePinState.locked) return false;
    final until = pin.lockedUntil;
    return until == null || until.isAfter(clock.now());
  }

  // ---------------------------------------------------------------------
  // Control socket

  void _onWelcome(_Scope scope) {
    if (scope.closed) return;
    final config = scope.control.config!;
    scope.advertisedKey = null;
    scope.rejectedAdvertKey = null;
    scope.reported = null;
    if (config.roles.contains('target')) {
      if (config.primary) _scheduleAdvertise(scope);
      _onSessionsChanged();
    }
    // A new connection starts unsubscribed.
    scope.subscribed = false;
    _syncSubscription(scope);
    _notify();
  }

  void _onFrame(_Scope scope, Map<String, Object?> frame) {
    if (scope.closed) return;
    switch (frame['type']) {
      case 'link.offer':
        _onOffer(scope, frame);
      case 'device.changed':
        final device = frame['device'];
        if (device is Map<String, Object?>) {
          unawaited(_directory.applyChanged(device).catchError((Object _) {}));
        }
      case 'device.removed':
        final id = frame['device_id'];
        if (id is String) _directory.applyRemoved(id);
      case 'peer.revoked':
        final id = frame['device_id'];
        if (id is String) _onPeerRevoked(scope, id);
      default:
        // link.closed (UI only), bye and unknown frames.
        break;
    }
  }

  void _onPeerRevoked(_Scope scope, String deviceId) {
    scope.dispatcher.revokeWhere(
      (link) => link.requesterDeviceId == deviceId,
      RemoteErrorCode.grantRevoked,
      RemoteErrorCode.grantRevoked,
    );
    scope.suite?.linkSecurity.grants.revokeDevice(deviceId);
    scope.serverGrants.revokeDevice(deviceId);
    _event('peer_revoked', deviceId);
  }

  bool _isDenied(_Scope scope, String deviceId) =>
      scope.settings.requesters[deviceId]?.state ==
      RemoteRequesterStateName.denied;

  void _onOffer(_Scope scope, Map<String, Object?> frame) {
    final linkId = frame['link_id'];
    final ticket = frame['ticket'];
    final requester = frame['requester'];
    final terminator = frame['terminator'];
    if (linkId is! String ||
        !isCanonicalUuid(linkId) ||
        ticket is! String ||
        !isRemoteTicket(ticket) ||
        requester is! Map ||
        requester['device_id'] is! String ||
        (terminator != 'device' && terminator != 'server')) {
      return;
    }
    final requesterId = requester['device_id'] as String;
    String? decline;
    if (!_accepting(scope)) {
      decline = !host.unlocked || _suspended || _suspending > 0
          ? RemoteErrorCode.deviceLocked
          : RemoteErrorCode.remoteAccessOff;
    } else if (_isDenied(scope, requesterId)) {
      decline = RemoteErrorCode.peerDenied;
    } else if (scope.dispatcher.links.length + scope.pairing >=
        maxInboundLinks) {
      decline = RemoteErrorCode.limit;
    }
    if (decline != null) {
      scope.control.send({
        'type': 'link.decline',
        'link_id': linkId,
        'code': decline,
      });
      _event('declined:$decline', requesterId);
      return;
    }
    unawaited(
      _acceptOffer(scope, linkId, ticket, requesterId, terminator as String),
    );
  }

  Future<void> _acceptOffer(
    _Scope scope,
    String linkId,
    String ticket,
    String requesterId,
    String terminator,
  ) async {
    final epoch = scope.offerEpoch;
    scope.pairing++;
    RemoteLinkConnection connection;
    try {
      final api = _api();
      connection = await RemoteLinkConnection.connect(
        connector: _connector,
        uri: api.webSocketUri(RemoteAccessProtocol.linkPath),
        insecure: api.insecure,
        ticket: ticket,
        role: RemoteLinkRole.target,
        linkId: linkId,
        expectedPeerDeviceId: requesterId,
        expectedTerminator: terminator,
      );
    } on Object {
      _event('pairing_failed', requesterId);
      return;
    } finally {
      scope.pairing--;
    }
    if (scope.closed || epoch != scope.offerEpoch || !_accepting(scope)) {
      connection.fail(
        !host.unlocked || _suspended
            ? RemoteErrorCode.deviceLocked
            : RemoteErrorCode.remoteAccessOff,
      );
      return;
    }
    await scope.dispatcher.serve(
      connection,
      security: scope.suite?.linkSecurity,
      gate: scope.policy,
    );
  }

  Future<bool?> _askAllow(RemoteAllowRequest request) async {
    _event('approval_asked', request.deviceId);
    if (!host.unlocked) return null;
    return host.askRemoteAllow(request);
  }

  void _onInboundAuthenticated(_Scope scope, RemoteInboundLink link) {
    final grantId = link.grantId;
    // A preview link only shows thumbnails; the Sessions list labels it.
    if (link.tier == RemoteRequesterTier.preview) return;
    if (grantId != null && scope.noticedGrants.add(grantId)) {
      final name = _describe(scope, link.requesterDeviceId).name;
      host.showNotice(currentL10n.remoteAccessErrorConnectedNotice(name));
    }
    if (scope.noticedGrants.length > 256) {
      scope.noticedGrants.remove(scope.noticedGrants.first);
    }
  }

  void _inboundChanged(_Scope scope) {
    if (scope.closed) return;
    scope.registry.changed();
    _notify();
  }

  List<RemoteInboundLinkView> _ownLinkViews(_Scope scope) => [
    for (final link in scope.dispatcher.links)
      if (link.authenticated)
        link.view(
          instanceId: instanceId,
          requester: _describe(scope, link.requesterDeviceId),
        ),
  ];

  void _demandAggregate(_Scope scope) {
    if (scope.closed || !_accepting(scope)) return;
    final now = clock.now();
    final last = scope.aggregatedAt;
    if (last != null && now.difference(last) < aggregateInterval) return;
    scope.aggregatedAt = now;
    unawaited(_refreshAggregate(scope));
  }

  Future<void> _refreshAggregate(_Scope scope) async {
    if (scope.closed || scope.aggregating) return;
    scope.aggregating = true;
    try {
      final views = await scope.registry.aggregate();
      if (scope.closed) return;
      final before = jsonEncode([for (final v in scope.aggregated) v.linkId]);
      scope.aggregated = views;
      final after = jsonEncode([for (final v in views) v.linkId]);
      if (before != after) _notify();
    } on Object {
      // Keep the last aggregate.
    } finally {
      scope.aggregating = false;
    }
  }

  RemoteRequesterDescription _describe(_Scope scope, String deviceId) {
    final record = scope.settings.requesters[deviceId];
    final view = _directory.device(deviceId);
    return (
      name: record != null && record.name.isNotEmpty
          ? record.name
          : view?.name ?? currentL10n.remoteAccessErrorUnknownDevice,
      platform: record?.platform ?? view?.platform ?? 'unknown',
      keyFingerprint: record != null && record.keyFingerprint.isNotEmpty
          ? record.keyFingerprint
          : view?.keyFingerprint ?? '',
    );
  }

  Set<String> _features() {
    final features = <String>{};
    final platform = host.platform;
    bool has(String kind) => _handlers.containsKey(kind);
    if (has(RemoteChannelKind.egressTcp)) {
      features.add(RemoteFeature.egress);
      if (host.serverCapabilities.contains(
        RemoteAccessProtocol.serverDesktopCapability,
      )) {
        features.add(RemoteFeature.serverDesktop);
      }
    }
    if (has(RemoteChannelKind.spawnConsole) &&
        const {'windows', 'linux', 'macos'}.contains(platform)) {
      features.add(RemoteFeature.console);
    }
    if ((has(RemoteChannelKind.spawnConsole) ||
            has(RemoteChannelKind.listSerialPorts)) &&
        const {'windows', 'linux', 'macos', 'android'}.contains(platform)) {
      features.add(RemoteFeature.serial);
    }
    if (has(RemoteChannelKind.attachTerminal)) {
      features.add(RemoteFeature.attachTerminal);
    }
    if (has(RemoteChannelKind.attachDesktop)) {
      features.add(RemoteFeature.attachDesktop);
    }
    if (has(RemoteChannelKind.spawnSession) && platform != 'web') {
      features.add(RemoteFeature.spawnSession);
    }
    if ((has(RemoteChannelKind.attachTerminal) ||
            has(RemoteChannelKind.attachDesktop)) &&
        platform != 'web') {
      // PIN-less, view-only thumbnails of the shared sessions (§7.8a).
      features.add(RemoteFeature.sessionPreview);
    }
    return features;
  }

  String _deviceNameFor(_Scope scope) =>
      sanitizeRemoteDeviceName(scope.settings.deviceName) ??
      sanitizeRemoteDeviceName(host.defaultDeviceName()) ??
      host.platform;

  Map<String, Object?> _advertContent(_Scope scope, {required bool locked}) {
    final settings = scope.settings;
    final remoteAccess =
        settings.remoteAccess && !scope.offOverride && !_runStopped;
    return {
      'format': 'atermius-remote-advert-v1',
      'account_id': scope.accountId,
      'device_id': scope.deviceId,
      'remote_access': remoteAccess,
      'locked': locked,
      'session_sync': remoteAccess && settings.sessionSync,
      'pin_required': scope.pin.enabled,
      'pin_locked': _pinLockedNow(scope.pin),
      'features': _features().toList()..sort(),
      'device_name': _deviceNameFor(scope),
      'platform': host.platform,
      'app_version': appVersion,
    };
  }

  void _scheduleAdvertise(_Scope scope) {
    final config = scope.control.config;
    if (config == null ||
        !config.primary ||
        !config.roles.contains('target') ||
        !scope.control.authenticated) {
      return;
    }
    final key = jsonEncode(_advertContent(scope, locked: false));
    // A rejected advert is not retried on this connection: each attempt
    // writes settings.json, whose watcher would schedule it again at once.
    if (key == scope.advertisedKey || key == scope.rejectedAdvertKey) {
      return;
    }
    scope.advertChain = scope.advertChain
        .then((_) => _advertiseNow(scope))
        .catchError((Object _) {});
  }

  /// Signs and sends the current advert with seq+1 (persisted), re-signing
  /// with `current_seq + 1` after STALE_ADVERT (protocol §6.3).
  Future<void> _advertiseNow(
    _Scope scope, {
    bool locked = false,
    bool force = false,
  }) async {
    final config = scope.control.config;
    final suite = scope.suite;
    if (suite == null ||
        config == null ||
        !config.primary ||
        !config.roles.contains('target') ||
        !scope.control.authenticated) {
      return;
    }
    final content = _advertContent(scope, locked: locked);
    final key = jsonEncode(content);
    if (!force && key == scope.advertisedKey) return;
    var floor = 0;
    for (var attempt = 0; attempt < 3; attempt++) {
      final stored = await scope.store.updateSettings(
        (current) =>
            current.copyWith(advertSeq: max(current.advertSeq, floor) + 1),
      );
      final advert = {
        ...content,
        'seq': stored.advertSeq,
        'issued_at': _timestamp(clock.now()),
      };
      final signed = await suite.signAdvert(advert);
      try {
        await scope.control.request({
          'type': 'advertise',
          'advert': signed.advert,
          'signature': signed.signature,
        });
        scope.advertisedKey = key;
        scope.rejectedAdvertKey = null;
        scope.lastAdvert = signed.advert;
        _event('advertised');
        return;
      } on RemoteControlError catch (error) {
        if (error.code == 'STALE_ADVERT' && error.currentSeq != null) {
          floor = error.currentSeq!;
          continue;
        }
        scope.rejectedAdvertKey = key;
        _event('advert_rejected:${error.code}');
        return;
      }
    }
  }

  static String _timestamp(DateTime value) =>
      '${value.toUtc().toIso8601String().split('.').first.replaceAll('Z', '')}Z';

  // ---------------------------------------------------------------------
  // Session state (§7.4)

  void _onSessionsChanged() {
    final scope = _scope;
    if (scope == null || scope.closed) return;
    // A secondary window connects when its first session appears and
    // leaves when its last one ends (I15).
    if (_suspending == 0 && _servesTarget(scope) != scope.servesTarget) {
      _reconcile();
    }
    final config = scope.control.config;
    if (!scope.control.authenticated ||
        config == null ||
        !config.roles.contains('target') ||
        !_accepting(scope) ||
        !scope.settings.sessionSync ||
        _sessionSource == null) {
      return;
    }
    scope.stateTimer ??= Timer(stateCoalesce, () {
      scope.stateTimer = null;
      unawaited(_flushState(scope));
    });
  }

  static const _stateFrameBudget = 30 * 1024;
  static const _maxReportedSessions = 64;

  Future<void> _flushState(_Scope scope) async {
    final source = _sessionSource;
    if (source == null ||
        scope.closed ||
        !scope.control.authenticated ||
        !scope.settings.sessionSync ||
        !_accepting(scope)) {
      return;
    }
    final current = <String, String>{};
    final entries = <String, Map<String, Object?>>{};
    for (final session in source.sessions.take(_maxReportedSessions)) {
      final json = session.toJson();
      current[session.sessionId] = jsonEncode(json);
      entries[session.sessionId] = json;
    }
    final reported = scope.reported;
    try {
      if (reported == null) {
        // New connection, or an earlier frame failed: send a snapshot.
        final ids = entries.keys.toList();
        final first = _takeBatch(ids, entries);
        await scope.control.request({
          'type': 'state.snapshot',
          'sessions': [for (final id in first) entries[id]],
        });
        var rest = ids.skip(first.length).toList();
        while (rest.isNotEmpty) {
          final batch = _takeBatch(rest, entries);
          await scope.control.request({
            'type': 'state.update',
            'upsert': [for (final id in batch) entries[id]],
            'remove': const <String>[],
          });
          rest = rest.skip(batch.length).toList();
        }
        scope.reported = current;
        return;
      }
      final upserts = [
        for (final entry in current.entries)
          if (reported[entry.key] != entry.value) entry.key,
      ];
      final removes = [
        for (final id in reported.keys)
          if (!current.containsKey(id)) id,
      ];
      if (upserts.isEmpty && removes.isEmpty) return;
      scope.reported = current;
      var pending = upserts;
      var removeSent = false;
      while (pending.isNotEmpty || !removeSent) {
        final batch = pending.isEmpty
            ? <String>[]
            : _takeBatch(pending, entries);
        await scope.control.request({
          'type': 'state.update',
          'upsert': [for (final id in batch) entries[id]],
          'remove': removeSent ? const <String>[] : removes,
        });
        removeSent = true;
        pending = pending.skip(batch.length).toList();
      }
    } on Object {
      // Resynchronize with a snapshot later (SESSION_SYNC_OFF while the
      // primary's advert is in flight, or a closed socket).
      scope.reported = null;
      if (!scope.closed && scope.control.authenticated) {
        scope.stateTimer ??= Timer(const Duration(seconds: 2), () {
          scope.stateTimer = null;
          unawaited(_flushState(scope));
        });
      }
    }
  }

  static List<String> _takeBatch(
    List<String> ids,
    Map<String, Map<String, Object?>> entries,
  ) {
    final batch = <String>[];
    var size = 0;
    for (final id in ids) {
      final length = utf8.encode(jsonEncode(entries[id])).length + 1;
      if (batch.isNotEmpty && size + length > _stateFrameBudget) break;
      batch.add(id);
      size += length;
    }
    return batch;
  }

  // ---------------------------------------------------------------------
  // Requester API

  @override
  RemoteDirectory get directory => _directory;

  _Scope _requireScope() {
    final scope = _scope;
    if (scope == null || scope.closed || scope.suite == null) {
      throw RemoteAccessException(
        _requesterUnavailableReason() ??
            _scopeError ??
            RemoteErrorCode.platformUnsupported,
      );
    }
    return scope;
  }

  Future<void> _checkAvailability(String deviceId) async {
    if (deviceId == host.deviceId) {
      throw RemoteAccessException(RemoteErrorCode.loop, deviceId: deviceId);
    }
    if (!host.unlocked) {
      throw const RemoteAccessException(RemoteErrorCode.deviceLocked);
    }
    var view = _directory.device(deviceId);
    final fetched = _directory.fetchedAt;
    if (view == null ||
        fetched == null ||
        clock.now().difference(fetched) > const Duration(seconds: 10)) {
      await _directory.refresh();
      view = _directory.device(deviceId);
    }
    if (view == null) {
      throw RemoteAccessException(
        RemoteErrorCode.deviceNotFound,
        deviceId: deviceId,
      );
    }
    final code = switch (view.availability) {
      RemoteDeviceAvailability.available => null,
      RemoteDeviceAvailability.offline => RemoteErrorCode.targetOffline,
      RemoteDeviceAvailability.remoteAccessOff =>
        RemoteErrorCode.remoteAccessOff,
      RemoteDeviceAvailability.locked => RemoteErrorCode.deviceLocked,
      // Temporary or hard, and a resumable grant still connects: the
      // handshake says which.
      RemoteDeviceAvailability.pinLocked => null,
      RemoteDeviceAvailability.unknownDevice => RemoteErrorCode.deviceNotFound,
    };
    if (code != null) throw RemoteAccessException(code, deviceId: deviceId);
  }

  RemotePinPrompt _prompt(RemotePinPrompt? pinPrompt) =>
      pinPrompt ?? (request) => host.askRemotePin(null, request);

  @override
  Future<RemoteChannel> openChannel(
    RemoteTargetRef target,
    Map<String, Object?> open, {
    RemotePinPrompt? pinPrompt,
    Future<void>? cancel,
  }) async {
    final scope = _requireScope();
    await _checkAvailability(target.deviceId);
    final channel = await scope.pool.openChannel(
      target,
      open,
      pinPrompt: _prompt(pinPrompt),
      cancel: cancel,
    );
    // An ordinary link authenticated in full: previews may work now.
    _previewRefusedAt.remove(target.deviceId);
    return channel;
  }

  /// When a target last refused a preview (PREVIEW_NOT_ALLOWED): asking again
  /// within [_previewRefusalMemory] only spends its handshake budget.
  final Map<String, DateTime> _previewRefusedAt = {};
  static const _previewRefusalMemory = Duration(minutes: 1);

  /// Opens a view-only `attach.*` channel on a preview link (design §7.8a):
  /// no PIN and no prompt, for thumbnails of another device's sessions.
  /// Throws [RemoteAccessException]: `FEATURE_UNAVAILABLE` when the target
  /// does not offer previews, `PREVIEW_NOT_ALLOWED` until this device
  /// authenticated there in full (PIN, approval or allowed).
  Future<RemoteChannel> openPreviewChannel(
    RemoteTargetRef target,
    Map<String, Object?> open, {
    Future<void>? cancel,
  }) async {
    final scope = _requireScope();
    if (host.platform == 'web') {
      throw const RemoteAccessException(RemoteErrorCode.platformUnsupported);
    }
    await _checkAvailability(target.deviceId);
    final features = _directory.device(target.deviceId)?.features;
    if (features == null ||
        !features.contains(RemoteFeature.sessionPreview)) {
      throw RemoteAccessException(
        RemoteErrorCode.featureUnavailable,
        deviceId: target.deviceId,
      );
    }
    final refused = _previewRefusedAt[target.deviceId];
    if (refused != null &&
        clock.now().difference(refused) < _previewRefusalMemory) {
      throw RemoteAccessException(
        RemoteErrorCode.previewNotAllowed,
        deviceId: target.deviceId,
      );
    }
    try {
      return await scope.pool.openChannel(
        target,
        {...open, 'mode': 'view'},
        cancel: cancel,
        preview: true,
      );
    } on RemoteAccessException catch (error) {
      if (error.code == RemoteErrorCode.previewNotAllowed) {
        _previewRefusedAt[target.deviceId] = clock.now();
      }
      rethrow;
    }
  }

  @override
  Future<String> requestServerGrant(
    RemoteTargetRef target, {
    required String protocol,
    required String host,
    required int port,
    RemotePinPrompt? pinPrompt,
  }) async {
    final scope = _requireScope();
    if (this.host.platform != 'web') {
      throw const RemoteAccessException(RemoteErrorCode.platformUnsupported);
    }
    await _checkAvailability(target.deviceId);
    return scope.pool.requestServerGrant(
      target,
      protocol: protocol,
      host: host,
      port: port,
      pinPrompt: _prompt(pinPrompt),
    );
  }

  // ---------------------------------------------------------------------
  // Settings API

  _Scope _requireTargetScope() {
    final reason = unavailableReason;
    final scope = _scope;
    if (reason != null || scope == null || scope.closed) {
      throw RemoteAccessException(reason ?? RemoteErrorCode.noAccount);
    }
    return scope;
  }

  @override
  bool get remoteAccessEnabled {
    final scope = _scope;
    return scope != null &&
        scope.settings.remoteAccess &&
        !scope.offOverride &&
        !_runStopped;
  }

  @override
  bool get sessionSyncEnabled =>
      remoteAccessEnabled && (_scope?.settings.sessionSync ?? false);

  @override
  RemoteAccessConnectionState get connectionState {
    final scope = _scope;
    if (!available || scope == null) {
      return RemoteAccessConnectionState.unavailable;
    }
    if (!remoteAccessEnabled) return RemoteAccessConnectionState.off;
    if (!host.unlocked || _suspended) return RemoteAccessConnectionState.locked;
    return switch (scope.control.phase) {
      RemoteControlPhase.online => RemoteAccessConnectionState.online,
      RemoteControlPhase.waiting ||
      RemoteControlPhase.stopped => RemoteAccessConnectionState.offline,
      _ => RemoteAccessConnectionState.connecting,
    };
  }

  @override
  RemotePinStatus get pinStatus =>
      _scope?.pin ?? const RemotePinStatus(state: RemotePinState.off);

  @override
  String get deviceName {
    final scope = _scope;
    if (scope != null) return _deviceNameFor(scope);
    return sanitizeRemoteDeviceName(host.defaultDeviceName()) ?? host.platform;
  }

  /// The name the device-activity report carries: [deviceName] while the
  /// account scope is open (the name the control `hello` records), null
  /// without one, when the OS name is reported (design §12, I25).
  String? get activityDeviceName {
    final scope = _scope;
    return scope == null ? null : _deviceNameFor(scope);
  }

  @override
  String get keyFingerprint {
    final identity = host.deviceIdentity;
    if (identity == null) return '';
    return remoteKeyFingerprint(identity.signing.publicKey);
  }

  /// This window's links plus those of every other window of the device.
  /// Reading it refreshes the other windows' records (instances/*.json) at
  /// most every [aggregateInterval] and notifies when they changed: the
  /// aggregate is read only while something shows it (Settings), never on
  /// a timer.
  @override
  List<RemoteInboundLinkView> get inboundLinks {
    final scope = _scope;
    if (scope == null || !remoteAccessEnabled) return const [];
    _demandAggregate(scope);
    final own = _ownLinkViews(scope);
    final ids = {for (final view in own) view.linkId};
    return [
      ...own,
      for (final view in scope.aggregated)
        if (view.instanceId != instanceId && ids.add(view.linkId)) view,
    ];
  }

  /// The name this device's requester list holds for [deviceId], or null.
  /// The handshake writes it from the account's device list (activity name,
  /// then enrollment name), so it also names requesters that never
  /// advertised, such as a device with Remote Access off (design §13).
  String? requesterName(String deviceId) {
    final name = _scope?.settings.requesters[deviceId]?.name.trim();
    return name == null || name.isEmpty || name == deviceId ? null : name;
  }

  @override
  List<RemoteRequesterView> get requesters {
    final scope = _scope;
    if (scope == null) return const [];
    return [
      for (final entry in scope.settings.requesters.entries)
        RemoteRequesterView(
          deviceId: entry.key,
          name: entry.value.name,
          platform: entry.value.platform,
          keyFingerprint: entry.value.keyFingerprint,
          state: switch (entry.value.state) {
            RemoteRequesterStateName.allowed => RemoteRequesterState.allowed,
            RemoteRequesterStateName.denied => RemoteRequesterState.denied,
            _ => RemoteRequesterState.known,
          },
          decidedAt: DateTime.tryParse(entry.value.decidedAt ?? ''),
        ),
    ];
  }

  @override
  Future<void> setRemoteAccessEnabled(bool enabled) async {
    final scope = _requireTargetScope();
    if (enabled) {
      if (!host.unlocked) {
        throw const RemoteAccessException(RemoteErrorCode.deviceLocked);
      }
      // The user turns it on again after the notification's Stop: an
      // explicit choice for this run (the stored value may not change).
      final resumeRun = _runStopped;
      _runStopped = false;
      await _updateSettings(scope, (s) => s.copyWith(remoteAccess: true));
      if (resumeRun) {
        _reconcile();
        _notify();
      }
      _event('enabled');
      return;
    }
    // §7.3: every local step before the first network await.
    scope.offOverride = true;
    _closeTargetLocally(scope, RemoteErrorCode.remoteAccessOff);
    _setKeepAlive(false);
    _event('disabled');
    _notify();
    try {
      await _updateSettings(
        scope,
        (s) => s.copyWith(remoteAccess: false, sessionSync: false),
      );
    } finally {
      scope.offOverride = false;
    }
    await _announceOff(scope);
  }

  @override
  Future<void> setSessionSyncEnabled(bool enabled) async {
    final scope = _requireTargetScope();
    if (enabled && !scope.settings.remoteAccess) {
      throw const RemoteAccessException(RemoteErrorCode.remoteAccessOff);
    }
    if (!enabled) _sessionSyncOffLocally(scope);
    await _updateSettings(scope, (s) => s.copyWith(sessionSync: enabled));
  }

  @override
  Future<void> setDeviceName(String name) async {
    final scope = _requireTargetScope();
    final cleaned = sanitizeRemoteDeviceName(name);
    if (cleaned == null || cleaned != name.trim()) {
      throw const FormatException('Device name');
    }
    await _updateSettings(scope, (s) => s.copyWith(deviceName: cleaned));
  }

  RemotePinAuthority _authority(_Scope scope) {
    final authority = scope.suite?.pinAuthority;
    if (authority == null) {
      throw const RemoteAccessException(RemoteErrorCode.platformUnsupported);
    }
    return authority;
  }

  Future<void> _refreshPin(_Scope scope, RemotePinAuthority authority) async {
    _applyPinStatus(scope, await authority.status());
  }

  @override
  Future<void> enablePin(String newPin) async {
    final scope = _requireTargetScope();
    final authority = _authority(scope);
    await authority.setPin(newPin);
    await _refreshPin(scope, authority);
  }

  @override
  Future<void> changePin(String currentPin, String newPin) async {
    final scope = _requireTargetScope();
    final authority = _authority(scope);
    if (!await authority.verify(currentPin)) {
      await _refreshPin(scope, authority);
      throw const RemoteAccessException(RemoteErrorCode.pinInvalid);
    }
    await authority.setPin(newPin);
    await _refreshPin(scope, authority);
  }

  @override
  Future<void> disablePin({String? currentPin, String? accountPassword}) async {
    if ((currentPin == null) == (accountPassword == null)) {
      throw ArgumentError('Exactly one of currentPin or accountPassword.');
    }
    final scope = _requireTargetScope();
    final authority = _authority(scope);
    if (currentPin != null) {
      if (!await authority.verify(currentPin)) {
        await _refreshPin(scope, authority);
        throw const RemoteAccessException(RemoteErrorCode.pinInvalid);
      }
    } else if (!await host.verifyAccountPasswordLocally(accountPassword!)) {
      throw const RemoteAccessException(RemoteErrorCode.passwordInvalid);
    }
    await authority.disable();
    await _refreshPin(scope, authority);
  }

  @override
  Future<void> resetPin({
    required String accountPassword,
    String? newPin,
  }) async {
    final scope = _requireTargetScope();
    final authority = _authority(scope);
    if (!await host.verifyAccountPasswordLocally(accountPassword)) {
      throw const RemoteAccessException(RemoteErrorCode.passwordInvalid);
    }
    await authority.reset();
    if (newPin != null) await authority.setPin(newPin);
    await _refreshPin(scope, authority);
  }

  @override
  Future<void> disconnectLink(String linkId) async {
    final scope = _requireTargetScope();
    if (!isCanonicalUuid(linkId)) throw ArgumentError.value(linkId, 'linkId');
    if (scope.dispatcher.disconnect(linkId)) return;
    final until = clock.now().add(RemoteSettingsData.closeLinkTtl);
    await _updateSettings(scope, (s) {
      final kept = [
        for (final entry in s.closeLinks)
          if (entry.linkId != linkId) entry,
      ];
      final next = [...kept, RemoteCloseLinkEntry(linkId, until.toUtc())];
      return s.copyWith(
        closeLinks: next.length > RemoteSettingsData.maxCloseLinks
            ? next.sublist(next.length - RemoteSettingsData.maxCloseLinks)
            : next,
      );
    });
    try {
      await _api().deleteLink(linkId);
    } on Object {
      // close_links is enforced by the owning instance anyway (§7.12).
    }
  }

  @override
  Future<void> revokeDevice(String deviceId) async {
    final scope = _requireTargetScope();
    _denyLocally(scope, deviceId);
    final view = _directory.device(deviceId);
    final decided = clock.now().toUtc().toIso8601String();
    await _updateSettings(scope, (s) {
      final previous = s.requesters[deviceId];
      final record = RemoteRequesterRecord(
        state: RemoteRequesterStateName.denied,
        name: previous?.name ?? view?.name ?? '',
        platform: previous?.platform ?? view?.platform ?? 'unknown',
        keyFingerprint: previous?.keyFingerprint ?? view?.keyFingerprint ?? '',
        decidedAt: decided,
      );
      return s.copyWith(requesters: {...s.requesters, deviceId: record});
    });
  }

  @override
  Future<void> allowDevice(String deviceId) async {
    final scope = _requireTargetScope();
    final view = _directory.device(deviceId);
    final decided = clock.now().toUtc().toIso8601String();
    await _updateSettings(scope, (s) {
      final previous = s.requesters[deviceId];
      final record = RemoteRequesterRecord(
        state: RemoteRequesterStateName.allowed,
        name: previous?.name ?? view?.name ?? '',
        platform: previous?.platform ?? view?.platform ?? 'unknown',
        keyFingerprint: previous?.keyFingerprint ?? view?.keyFingerprint ?? '',
        decidedAt: decided,
      );
      return s.copyWith(requesters: {...s.requesters, deviceId: record});
    });
  }

  @override
  Future<void> revokeAll() async {
    final scope = _requireTargetScope();
    _revokeEverything(scope, RemoteErrorCode.grantRevoked);
    final decided = clock.now().toUtc().toIso8601String();
    await _updateSettings(
      scope,
      (s) => s.copyWith(
        revocationEpoch: s.revocationEpoch + 1,
        requesters: {
          for (final entry in s.requesters.entries)
            entry.key: entry.value.copyWith(
              state: RemoteRequesterStateName.denied,
              decidedAt: decided,
            ),
        },
      ),
    );
  }

  // ---------------------------------------------------------------------

  void _event(String event, [String? deviceId]) {
    _events.add(
      '${clock.now().toUtc().toIso8601String()} $event'
      '${deviceId == null ? '' : ' $deviceId'}',
    );
    if (_events.length > _eventRing) _events.removeAt(0);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    host.workspaceUnlocked.removeListener(_onHostChanged);
    _runKeepAlive?.runStopped.removeListener(_onRunStopped);
    _sessionSource?.removeListener(_onSessionsChanged);
    unawaited(_connectivity.cancel());
    unawaited(stop());
    _disposed = true;
    _directory.dispose();
    super.dispose();
  }
}

/// 1-64 characters without control characters (protocol §7), or null.
String? sanitizeRemoteDeviceName(String? value) {
  if (value == null) return null;
  final cleaned = String.fromCharCodes(
    value.runes.where((rune) => rune >= 32 && (rune < 127 || rune > 159)),
  ).trim();
  if (cleaned.isEmpty) return null;
  final runes = cleaned.runes.toList();
  return runes.length <= 64 ? cleaned : String.fromCharCodes(runes.take(64));
}

class _Scope {
  _Scope({
    required this.key,
    required this.name,
    required this.accountId,
    required this.deviceId,
    required this.store,
    required this.settings,
  });

  final String key;
  final String name;
  final String accountId;
  final String deviceId;
  final RemoteScopeStore store;
  RemoteSettingsData settings;
  RemoteSecuritySuite? suite;
  RemotePinStatus pin = const RemotePinStatus(state: RemotePinState.off);
  late final RemoteServerGrantBook serverGrants;
  late final RemoteRequesterPolicy policy;
  late final RemoteInboundDispatcher dispatcher;
  late final RemoteLinkPool pool;
  late final RemoteControlClient control;
  late final RemoteOwnerElection election;
  late final RemoteInstanceRegistry registry;
  final List<StreamSubscription<Object?>> subscriptions = [];
  final Set<String> noticedGrants = {};
  List<RemoteInboundLinkView> aggregated = const [];

  /// When the other windows' links were last read (on demand).
  DateTime? aggregatedAt;
  bool aggregating = false;

  /// Whether [RemoteAccessController._servesTarget] held at the last
  /// reconcile, and whether the target role is configured now.
  bool servesTarget = false;
  bool targetRoleHeld = false;
  Timer? stateTimer;

  /// The requester role (I24) and its linger after the last subscriber.
  bool requesterHeld = false;
  Timer? requesterLingerTimer;

  /// Reads the PIN status again when a temporary lock ends.
  Timer? pinUnlockTimer;

  /// Whether the current control connection is subscribed to `devices`.
  bool subscribed = false;

  /// Session entries as last reported (id -> JSON); null forces a snapshot.
  Map<String, String>? reported;
  String? advertisedKey;

  /// The content of an advert the server rejected on this connection.
  String? rejectedAdvertKey;
  Map<String, Object?>? lastAdvert;
  Future<void> advertChain = Future.value();
  int offerEpoch = 0;
  int pairing = 0;
  int draining = 0;
  bool offOverride = false;
  bool closed = false;
}

class _DispatchPolicy implements RemoteDispatchPolicy {
  _DispatchPolicy(this._controller, this._scope);

  final RemoteAccessController _controller;
  final _Scope _scope;

  @override
  bool get accepting => _controller._accepting(_scope);

  @override
  bool get sessionSync => _scope.settings.sessionSync;

  @override
  Set<String> get features => _controller._features();

  @override
  bool isDenied(String deviceId) => _controller._isDenied(_scope, deviceId);

  @override
  int get deviceChannelCount {
    var count = _scope.dispatcher.channelCount;
    for (final view in _scope.aggregated) {
      if (view.instanceId != _controller.instanceId) {
        count += view.channels.length;
      }
    }
    return count;
  }

  @override
  RemoteRequesterDescription describe(String deviceId) =>
      _controller._describe(_scope, deviceId);
}

/// Resolves the API on every call, so a refreshed ApiClient is picked up.
class _ScopeApi implements RemoteAccessApi {
  _ScopeApi(this._controller);

  final RemoteAccessController _controller;
  RemoteAccessApi get _api => _controller._api();

  @override
  get insecure => _api.insecure;

  @override
  Uri webSocketUri(String path) => _api.webSocketUri(path);

  @override
  Future<RemoteControlTicket> createControlTicket(String instanceId) =>
      _api.createControlTicket(instanceId);

  @override
  Future<RemoteLinkTicket> createLink({
    required String targetDeviceId,
    required String? targetInstanceId,
    required String? requesterInstanceId,
    required String requestId,
  }) => _api.createLink(
    targetDeviceId: targetDeviceId,
    targetInstanceId: targetInstanceId,
    requesterInstanceId: requesterInstanceId,
    requestId: requestId,
  );

  @override
  Future<void> deleteLink(String linkId) => _api.deleteLink(linkId);

  @override
  Future<List<Map<String, dynamic>>> listLinks() => _api.listLinks();

  @override
  Future<List<Map<String, dynamic>>> devices() => _api.devices();

  @override
  Future<RemoteDesktopTicket> createDesktopTicket({
    required String targetDeviceId,
    required String? targetInstanceId,
    required String serverGrant,
    required String protocol,
    required String requestId,
  }) => _api.createDesktopTicket(
    targetDeviceId: targetDeviceId,
    targetInstanceId: targetInstanceId,
    serverGrant: serverGrant,
    protocol: protocol,
    requestId: requestId,
  );
}

class _PeerPinsForwarder implements RemotePeerPins {
  _PeerPinsForwarder(this._controller);

  final RemoteAccessController _controller;

  RemotePeerPins? get _pins => _controller._scope?.suite?.peerPins;

  @override
  Future<void> seedFromEnrollment(
    String deviceId,
    String signingPublicKey,
    String platform,
  ) async {
    final pins = _pins;
    if (pins == null) {
      // Applied when the scope opens (same device and account only, since
      // the scope is keyed by them).
      _controller._pendingSeeds.add((deviceId, signingPublicKey, platform));
      if (_controller._pendingSeeds.length > 16) {
        _controller._pendingSeeds.removeAt(0);
      }
      return;
    }
    await pins.seedFromEnrollment(deviceId, signingPublicKey, platform);
  }

  @override
  Future<RemotePeerPinView> observeDirectoryKey(
    String deviceId,
    String signingPublicKey,
    String platform,
  ) {
    final pins = _pins;
    if (pins == null) {
      throw const RemoteAccessException(RemoteErrorCode.platformUnsupported);
    }
    return pins.observeDirectoryKey(deviceId, signingPublicKey, platform);
  }

  @override
  Future<RemotePeerPinView?> lookup(String deviceId) async =>
      _pins?.lookup(deviceId);

  @override
  Future<RemoteVerifiedAdvert?> acceptAdvert(
    String deviceId,
    Map<String, Object?> advert,
    String signature,
  ) async => _pins?.acceptAdvert(deviceId, advert, signature);
}
