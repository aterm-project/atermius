import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api/api_client.dart';
import '../api/insecure_server.dart';
import '../api/server_transport.dart';
import '../domain/host_operating_system.dart';
import '../domain/models.dart';
import '../platform/local_clipboard.dart';
import '../ssh/ssh_service.dart';
import '../ssh/port_forward_runtime_contract.dart';
import '../ssh/ssh_transport.dart' as transport;
import 'audio/gateway_sound.dart';
import 'audio/pcm_player.dart';
import 'desktop_audio.dart';
import 'desktop_device_controller.dart';
import 'desktop_devices.dart';
import 'rdp_usb.dart';
import 'desktop_clipboard_sync.dart';
import 'desktop_display.dart';
import 'direct/connection.dart';
import 'direct/rfb.dart';
import 'direct/adb/mirror.dart';
import 'direct/adb/platform_tools.dart';
import 'direct/rdp.dart';
import 'guacamole_protocol.dart';
import 'desktop_resolution.dart';
import 'desktop_wheel.dart';
import 'local/local_desktop.dart';
import 'rdp_features.dart';
import 'rdp_local_drives.dart';
import 'rdp_permissions.dart';
import 'rdp_settings.dart';
import '../l10n/l10n.dart';
import '../remote_access/egress/server_desktop_via_remote.dart';

class RdpCertificateRequest {
  RdpCertificateRequest({required this.host, required this.sha256});
  final HostRecord host;
  final String sha256;
  bool get changed => host.rdpCertificateSha256 != null;
}

class DesktopSession extends ChangeNotifier {
  DesktopSession({
    this.onErrorForTesting,
    this.saveRdpCertificate,
    this.directConnectionForTesting,
    this.saveDisplaySettings,
    this.saveOperatingSystem,
    this.reconnectAllowed,
    this.onUserReconnect,
    this.latestHost,
    this.openSshTunnel,
    this.openRemoteRoute,
    this.adbIdentityScope = 'local',
    this.openAdbRoute,
    this.localDrives,
    this.permissions,
    this.permissionViewWait = const Duration(seconds: 2),
    this.localClipboard,
    this.serverSound,
    this.pcmPlayerForTesting,
  });

  /// Whether the server's desktop gateway carries sound (its instance
  /// capability `desktop_audio_v1`; older servers refuse the request).
  final bool Function()? serverSound;
  final String adbIdentityScope;
  final AdbConnector Function(
    HostRecord host,
    SshConnectCancellation cancellation,
  )?
  openAdbRoute;

  AdbConnection? get adbConnection =>
      _direct is AdbConnection ? _direct as AdbConnection : null;

  @visibleForTesting
  final PcmPlayer Function()? pcmPlayerForTesting;

  /// Sound of the current gateway connection; the built-in engine plays its
  /// own.
  GatewaySound? _sound;

  /// Prepares the sound of a gateway connection and returns what to ask the
  /// gateway for: `local` (play it here), `remote` (leave it on the remote
  /// computer) or null (no sound).
  String? _gatewaySound(HostRecord host, {required bool carried}) {
    _sound?.close();
    _sound = null;
    if (host.protocol != HostProtocol.rdp) {
      audio.state = DesktopSoundState.unsupported;
      return null;
    }
    final mode = RdpSettings.of(host).audio;
    if (mode != RdpAudioMode.local) {
      audio.state = DesktopSoundState.disabledByHost;
      return carried && mode == RdpAudioMode.remote ? 'remote' : null;
    }
    if (!carried) {
      audio.state = DesktopSoundState.unsupported;
      return null;
    }
    audio.state = DesktopSoundState.unknown;
    _sound = GatewaySound(
      audio: audio,
      send: send,
      createPlayer: pcmPlayerForTesting,
    );
    return 'local';
  }

  /// Mute, volume and why there may be no sound.
  final audio = DesktopAudio();

  /// Sound of the built-in RDP engine: what is known before it reports, and
  /// where mute and volume go. They apply before the server opens its channel.
  void _directSound(DirectDesktopConnection connection, RdpFeatures features) {
    _sound?.close();
    _sound = null;
    audio.state = _rdp.audio != RdpAudioMode.local
        ? DesktopSoundState.disabledByHost
        : features.has(RdpFeatures.audioOut)
        ? DesktopSoundState.unknown
        : DesktopSoundState.unsupported;
    var sent = 1000; // the engine starts at full
    audio.output = (gain) {
      final value = (gain * 1000).round();
      if (value != sent) connection.send(['audioGain', sent = value]);
    };
  }

  /// Local disks and USB devices of this session.
  final devices = DesktopDevices();

  /// Saves what an RDP session shares (microphone, camera, printers, smart
  /// cards) to its Host; null where the session cannot change its Host.
  Future<HostRecord> Function(HostRecord updated)? saveDeviceSettings;

  /// What the running connection was made with: a different choice applies
  /// only after a reconnect.
  RdpSettings? _connectedRdp;
  bool? _connectedLocalDisks;

  DesktopDeviceController? _deviceController;
  RdpDriveExpansion? _connectedDrives;

  /// What this connection lets change while running.
  bool _driveHotplug = false, _usbHotplug = false;

  @visibleForTesting
  RdpUsbSource? rdpUsbSourceForTesting;
  RdpUsbSource? get _usbSource =>
      rdpUsbSourceForTesting ?? platformRdpUsbSource();

  void _attachDevices() {
    final connection = _direct;
    if (connection is! DesktopDeviceConnection) return;
    if (!_driveHotplug && !_usbHotplug) return;
    final expansion = _connectedDrives, id = _host?.id;
    final drives = expansion?.drives ?? const [];
    final folderCount = drives.length - (expansion?.mapped.length ?? 0);
    final changes = platformRdpDeviceChanges();
    final controller = _deviceController = DesktopDeviceController(
      devices: devices,
      connection: connection as DesktopDeviceConnection,
      volumes: _driveHotplug ? _localDrives.source : null,
      automatic: () => _localDrives.enabled(id),
      folders: drives.sublist(0, folderCount),
      connected: drives.sublist(folderCount),
      switchChanges: _localDrives,
      usb: _usbHotplug ? _usbSource : null,
      savedUsb: _connectedRdp?.usbDevices ?? const [],
      askPermission: _userStarted,
    );
    unawaited(controller.start(changes: changes, poll: changes == null));
  }

  void _detachDevices() {
    _deviceController?.dispose();
    _deviceController = null;
  }

  /// What the RDP engine of this device can share.
  RdpFeatures get engineFeatures =>
      rdpFeaturesForTesting ?? rdpEngineFeatures();

  RdpLocalDrivesController get localDrivesController => _localDrives;

  /// The saved Host of this session.
  String? get savedHostId => _host?.id;

  bool get canChangeRdpDevices =>
      saveDeviceSettings != null && _host?.protocol == HostProtocol.rdp;

  bool get devicesPendingReconnect {
    final connected = _connectedRdp;
    if (connected == null) return false;
    final id = _host?.id;
    return connected.microphone != _rdp.microphone ||
        connected.cameras != _rdp.cameras ||
        connected.printers != _rdp.printers ||
        connected.smartCards != _rdp.smartCards ||
        (_connectedLocalDisks != null &&
            id != null &&
            _connectedLocalDisks != _localDrives.enabled(id));
  }

  /// False when the Host could not be saved; nothing changed then.
  Future<bool> changeRdpDevices({
    bool? microphone,
    bool? cameras,
    bool? smartCards,
    RdpPrinterMode? printers,
  }) async {
    final host = _host, save = saveDeviceSettings;
    if (host == null || save == null || !canChangeRdpDevices) return false;
    final next = _rdp.copyWith(
      microphone: microphone,
      cameras: cameras,
      smartCards: smartCards,
      printers: printers,
    );
    final manifest = next.applyTo(host.manifest);
    try {
      final saved = await save(
        host.copyWith(manifest: manifest, clearManifest: manifest == null),
      );
      if (_disposed) return true;
      if (saved.id == _host?.id) _host = saved;
      _rdp = next;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The "Map local disks" choice of this device; applies on reconnect.
  Future<void> setMapLocalDisks(bool value) async {
    final id = _host?.id;
    if (id == null) return;
    await _localDrives.setEnabled(id, value);
    if (!_disposed) notifyListeners();
  }

  /// [reconnect] of a session that is still up, asked for by the user to
  /// apply a change.
  Future<void> reconnectNow() async {
    if (!canReconnect || _reconnecting) return;
    if (state != 'disconnected') {
      await close();
      if (_disposed) return;
      state = 'disconnected';
    }
    await reconnect();
  }

  /// Latest saved revision of a Host by id; null when it no longer exists or
  /// the caller cannot tell. "Restore connection" and recovery use it, so
  /// settings saved after the first connect (such as disk mappings) apply.
  final HostRecord? Function(String id)? latestHost;

  final Future<DesktopSshTunnel> Function(HostRecord, SshConnectCancellation)?
  openSshTunnel;

  /// The route through a remote client (design §7.6): a loopback listener
  /// whose connections are carried by `egress.tcp` channels. When set, a
  /// Host without a jump host connects through it like through a jump-host
  /// tunnel; a Host with one uses [openSshTunnel], whose first hop the
  /// owner dials through the same remote client.
  final Future<DesktopSshTunnel> Function(HostRecord, SshConnectCancellation)?
  openRemoteRoute;
  SshConnectCancellation? _tunnelCancellation;
  DesktopSshTunnel? _tunnel;

  /// Device-local "Map local disks" choices and this device's volumes;
  /// [RdpLocalDrivesController.instance] when null.
  final RdpLocalDrivesController? localDrives;
  RdpLocalDrivesController get _localDrives =>
      localDrives ?? RdpLocalDrivesController.instance;

  /// Android permissions asked when the user starts a connection;
  /// [RdpConnectPermissions.instance] when null.
  final RdpConnectPermissions? permissions;
  RdpConnectPermissions get _permissions =>
      permissions ?? RdpConnectPermissions.instance;

  /// How long a connect that needs to ask waits for its view: a new tab's
  /// view is built after its connect has started. Without a view nothing is
  /// asked and the notices explain what was skipped.
  final Duration permissionViewWait;
  RdpPermissionPrompter? _prompter;
  Completer<void>? _prompterAttached;

  /// The visible view, which asks before Android permission screens open.
  RdpPermissionPrompter? get permissionPrompter => _prompter;
  set permissionPrompter(RdpPermissionPrompter? value) {
    _prompter = value;
    if (value == null) return;
    final attached = _prompterAttached;
    _prompterAttached = null;
    if (attached != null && !attached.isCompleted) attached.complete();
  }

  Future<RdpPermissionPrompter?> _awaitPrompter() async {
    if (_prompter != null || _disposed) return _prompter;
    final attached = _prompterAttached ??= Completer<void>();
    try {
      await attached.future.timeout(permissionViewWait);
    } on TimeoutException {
      // No view: connect without what needs asking.
    }
    return _prompter;
  }

  /// True while a connect waits for the user to answer a permission prompt
  /// (shown as "waiting for you" on the connect surface).
  bool awaitingPermission = false;
  void _setAwaitingPermission(bool value) {
    if (awaitingPermission == value) return;
    awaitingPermission = value;
    if (!_disposed) notifyListeners();
  }

  /// This device's clipboard; [LocalClipboard.instance] when null.
  final LocalClipboard? localClipboard;
  LocalClipboard get deviceClipboard =>
      localClipboard ?? LocalClipboard.instance;

  /// Automatic text clipboard sync of this session. The session reports
  /// remote text and new connections; the view reports focus and resume.
  late final clipboardSync = DesktopClipboardSync(
    clipboard: deviceClipboard,
    active: () => clipboardSyncActive,
    send: offerClipboardText,
    notice: _notice,
    writesLocal: writesLocalClipboard,
    isSecret: clipboardSecretCheck,
  );

  /// Direct RDP and VNC sessions sync while connected with the Host's
  /// "Clipboard text" on. Gateway sessions (server relay, guest links) keep
  /// the manual session-menu items only.
  bool get clipboardSyncActive =>
      _direct != null && !_closed && state == 'connected' && _clipboardText;

  /// False where another process writes this device's clipboard for the
  /// session (a detached window).
  @protected
  bool get writesLocalClipboard => true;

  /// Which local text counts as a secret for [clipboardSync]; null for
  /// `SensitiveClipboard.isSecret`. A detached window, whose offers the
  /// main window's sync checks again, passes one that leaves this process's
  /// registry and the device-local marker alone.
  @protected
  bool Function(String text)? get clipboardSecretCheck => null;

  /// Sends local text chosen by [clipboardSync] to the remote.
  @protected
  void offerClipboardText(String text) => paste(text, automatic: true);

  /// Persists in-session display changes to the Host (optional). Must apply
  /// revision checks like certificate persistence; failures keep the change
  /// for this session only.
  final Future<HostRecord> Function(HostRecord updated)? saveDisplaySettings;
  final Future<HostRecord> Function(HostRecord host, String sha256)?
  saveRdpCertificate;

  /// Records the system an RDP server stated while authenticating, so the
  /// Host shows its icon (optional, best effort). Returns the saved Host, or
  /// null when nothing was written; servers that state no system never call
  /// it and the Host keeps what it showed before.
  final Future<HostRecord?> Function(
    HostRecord host,
    HostOperatingSystem system,
  )?
  saveOperatingSystem;
  @visibleForTesting
  final DirectDesktopConnection Function(HostRecord host)?
  directConnectionForTesting;

  /// Whether this client connects to [protocol] Hosts itself (no gateway).
  /// Android is direct-only: desktops never go through a local or server
  /// gateway there. RDP uses the engine packaged in the APK, and
  /// [connectLocal] reports plainly when an APK was built without it.
  static bool supportsDirect(HostProtocol protocol) =>
      !kIsWeb &&
      (protocol == HostProtocol.adb ||
          protocol == HostProtocol.vnc ||
          (protocol == HostProtocol.rdp &&
              (bundledRdpAvailable ||
                  defaultTargetPlatform == TargetPlatform.android ||
                  defaultTargetPlatform == TargetPlatform.iOS)));
  @visibleForTesting
  final void Function(Object)? onErrorForTesting;
  final display = DesktopDisplay();
  WebSocketChannel? _channel;
  void Function(List<int>)? _write;
  Future<void> Function()? _closeTransport;
  StreamSubscription<List<String>>? _subscription;
  Timer? _setupTimeout;

  /// Tells a gateway that this client is still here; see `nop` in
  /// [DesktopDisplay.instruction].
  Timer? _gatewayAlive;
  static const _gatewayAliveInterval = Duration(seconds: 5);
  bool _closed = false;
  bool _disposed = false, _reconnecting = false;
  Future<void>? _closing;
  Future<void> Function(HostRecord? latest)? _reconnect;
  String? _reconnectHostId;

  /// The protocol of [_reconnectHostId] this session uses: a multi-protocol
  /// Host's later revision is taken as its view for this protocol.
  HostProtocol? _reconnectProtocol;
  /// Direct and gateway connections to a saved endpoint, excluding guest
  /// shares and mirrors whose input belongs to a different controller.
  bool ownsEndpoint(String? hostId, HostProtocol? protocol) =>
      hostId != null && hostId == _reconnectHostId && protocol == _reconnectProtocol;

  final bool Function()? reconnectAllowed;

  /// Desktop recovery is manual; the owner records the user's request here.
  final VoidCallback? onUserReconnect;
  bool get canReconnect =>
      !_disposed && _reconnect != null && (reconnectAllowed?.call() ?? true);

  /// Opens the session again with the latest saved revision of its Host:
  /// [host] when the caller already resolved it, otherwise [latestHost].
  /// Without either it replays the Host of the previous connect. An
  /// in-session display choice of the same Host carries over. Desktop
  /// recovery is never automatic, so a reconnect is always the user's and may
  /// ask for Android permissions (at most once per Host per app process).
  Future<void> reconnect({HostRecord? host}) async {
    if (!canReconnect || _reconnecting || state != 'disconnected') return;
    _reconnecting = true;
    try {
      onUserReconnect?.call();
      await close();
      if (!canReconnect) return;
      _closed = false;
      _closing = null;
      error = null;
      state = 'connecting';
      displayGeneration++;
      notifyListeners();
      await _reconnect!(_latestRevision(host));
    } finally {
      _reconnecting = false;
    }
  }

  /// Only another revision of the same desktop Host replaces the one this
  /// session was opened with.
  HostRecord? _latestRevision(HostRecord? given) {
    final id = _reconnectHostId;
    if (id == null) return null;
    HostRecord? latest = given;
    if (latest == null) {
      try {
        latest = latestHost?.call(id);
      } on Object {
        latest = null;
      }
    }
    final protocol = _reconnectProtocol;
    if (latest != null && protocol != null) {
      latest = latest.tryForProtocol(protocol);
    }
    return latest != null && latest.id == id && !latest.protocol.isTerminal
        ? latest
        : null;
  }

  DirectDesktopConnection? _direct;
  StreamSubscription<DesktopEvent>? _directSubscription;
  final Queue<DesktopFrame> _pendingFrames = Queue();
  final _frameUpdates = StreamController<DesktopFrame>.broadcast(sync: true);
  bool _painting = false;

  /// Applied framebuffer updates, in order, after they reach [display].
  /// Detached windows mirror the session from this stream.
  Stream<DesktopFrame> get frameUpdates => _frameUpdates.stream;

  /// Native options used for the current RDP attempt (null for VNC/gateway).
  RdpNativeConfig? rdpConfig;

  /// Files the remote clipboard currently offers (empty when none).
  DesktopRemoteFiles? remoteFiles;

  /// Latest clipboard file download progress; null when idle.
  DesktopFileTransfer? transfer;

  /// Called with top-level paths after a download finishes.
  ValueChanged<List<String>>? onFilesSaved;
  bool _clipboardText = true;

  /// Whether the last text offered to the remote came from [clipboardSync]
  /// (decides how a refusal is reported).
  bool _lastPasteAutomatic = false;
  HostRecord? _host;
  RdpSettings _rdp = RdpSettings.defaults;
  VncSettings _vnc = VncSettings.defaults;

  /// Null until the server reports whether it can change resolution.
  bool? serverResize;
  bool nativeTouch = false;
  DesktopResizeResult? lastResize;

  /// Bumped when the resize policy changes so views re-send their size.
  int displayGeneration = 0;
  (int, int, int)? _lastRdpLayout;
  HostProtocol? get protocol => _host?.protocol;

  /// A VNC surface on Windows leaves pointer rendering to the operating system.
  bool useWindowsSystemCursor = false;
  RdpSettings get rdpSettings => _rdp;
  VncSettings get vncSettings => _vnc;
  DesktopLocalScaling get localScaling =>
      _host?.protocol == HostProtocol.vnc ? _vnc.scaling : _rdp.scaling;

  /// Whether the view should request the remote size to follow the window.
  bool get followsWindowSize => switch (_host?.protocol) {
    HostProtocol.rdp =>
      _rdp.resolution == RdpResolutionMode.fitWindow &&
          (rdpConfig?.monitors.isEmpty ?? true),
    HostProtocol.vnc =>
      _vnc.resolution == VncResolutionMode.fitWindow && serverResize == true,
    _ => _direct == null, // gateway sessions keep their original behavior
  };

  /// Change the resolution for this session, and persist it when possible.
  /// [width]/[height] null selects automatic (fit window); [server] selects
  /// the VNC server-chosen size.
  Future<void> changeResolution({
    int? width,
    int? height,
    bool server = false,
  }) async {
    final host = _host;
    if (host == null || _closed || host.protocol == HostProtocol.adb) return;
    final fixed = width != null && height != null;
    if (fixed) {
      final issue = validateDesktopSize(width, height);
      if (issue != null) throw FormatException(issue);
    }
    if (host.protocol == HostProtocol.rdp) {
      if ((rdpConfig?.monitors.length ?? 0) > 1) {
        _notice(currentL10n.inAMultiMonitorSessionThe);
        return;
      }
      _rdp = fixed
          ? _rdp.copyWith(
              resolution: RdpResolutionMode.fixed,
              width: width,
              height: height,
            )
          : _rdp.copyWith(resolution: RdpResolutionMode.fitWindow);
      if (fixed) {
        if (serverResize == true) {
          send(['size', width, height, true]);
        } else {
          _notice(currentL10n.theServerDoesntOfferDynamicResolution);
        }
      }
    } else {
      _vnc = server
          ? _vnc.copyWith(resolution: VncResolutionMode.server)
          : fixed
          ? _vnc.copyWith(
              resolution: VncResolutionMode.fixed,
              width: width,
              height: height,
            )
          : _vnc.copyWith(resolution: VncResolutionMode.fitWindow);
      if (serverResize != true && !server) {
        _notice(currentL10n.thisVncServerDoesntSupportResizing);
      } else if (fixed) {
        send(['size', width, height, true]);
      } else if (server) {
        _notice(currentL10n.stoppedRequestingAResizeTheServer);
      }
    }
    displayGeneration++;
    notifyListeners();
    await _persistDisplay();
  }

  Future<void> setLocalScaling(DesktopLocalScaling scaling) async {
    if (_host == null || _closed) return;
    if (_host!.protocol == HostProtocol.vnc) {
      _vnc = _vnc.copyWith(scaling: scaling);
    } else {
      _rdp = _rdp.copyWith(scaling: scaling);
    }
    notifyListeners();
    await _persistDisplay();
  }

  Future<void> _persistDisplay() async {
    final host = _host, save = saveDisplaySettings;
    if (host == null || save == null || host.protocol == HostProtocol.adb) {
      return;
    }
    final manifest = host.protocol == HostProtocol.vnc
        ? _vnc.applyTo(host.manifest)
        : _rdp.applyTo(host.manifest);
    try {
      final saved = await save(
        host.copyWith(manifest: manifest, clearManifest: manifest == null),
      );
      if (!_closed && saved.id == host.id) _host = saved;
    } catch (_) {
      _notice(currentL10n.theResolutionSettingAppliesToThis);
    }
  }

  bool get fileClipboardEnabled =>
      rdpConfig?.text.contains('\nclipboard_files=1\n') == true;
  bool get isDirect => _direct != null;

  /// True while a direct engine connection (RDP engine or RFB) drives the
  /// display; false for guacd paths (server gateway, local guacd, bridge).
  /// Only such sessions emit [frameUpdates] for desktop attach (C5).
  bool get directEngineActive =>
      _direct != null && !_closed && state != 'disconnected';

  /// Loopback port of the route the current RDP attempt was given as
  /// `ssh_tunnel_port` (jump host or remote client); null when direct.
  int? rdpTunnelPort;
  String state = 'connecting';
  String? error;
  ValueChanged<String>? _onNotice;
  final _pendingNotices = <String>[];
  bool _accessNoticeShown = false, _unreadableNoticeShown = false;
  final _permissionNoticesShown = <RdpDevicePermission>{};

  /// Shows a notice for this session. Notices raised before a view attaches
  /// (a connect starts before DesktopView.initState runs) are kept and
  /// replayed to the next handler once the current build has finished.
  ValueChanged<String>? get onNotice => _onNotice;
  set onNotice(ValueChanged<String>? value) {
    _onNotice = value;
    if (value == null || _pendingNotices.isEmpty) return;
    final pending = List.of(_pendingNotices);
    _pendingNotices.clear();
    scheduleMicrotask(() {
      for (final text in pending) {
        _notice(text);
      }
    });
  }

  /// Shows [text] over this session's view (kept until a view attaches).
  void showNotice(String text) => _notice(text);

  void _notice(String text) {
    final handler = _onNotice;
    if (handler != null) {
      handler(text);
      return;
    }
    if (_disposed) return;
    if (_pendingNotices.length >= 8) _pendingNotices.removeAt(0);
    _pendingNotices.add(text);
  }

  RdpCertificateRequest? certificateRequest;
  bool savingCertificate = false;
  int _directAttempt = 0;

  /// Whether the user started the current direct connection (see
  /// [connectLocal]); false for one an external AI (MCP) started.
  bool _userStarted = true;

  Future<bool> trustCertificate(RdpCertificateRequest request) async {
    if (_closed ||
        savingCertificate ||
        !identical(request, certificateRequest)) {
      return false;
    }
    savingCertificate = true;
    error = null;
    notifyListeners();
    try {
      final save = saveRdpCertificate;
      if (save == null)
        throw StateError(currentL10n.thisHostCantSaveCertificates);
      final saved = await save(request.host, request.sha256);
      if (_closed || !identical(request, certificateRequest)) return false;
      if (saved.id != request.host.id ||
          saved.address != request.host.address ||
          saved.port != request.host.port ||
          saved.jumpHostId != request.host.jumpHostId ||
          saved.protocol != HostProtocol.rdp ||
          saved.rdpCertificateSha256 != request.sha256) {
        throw StateError(currentL10n.theHostSettingsChangedReconnect);
      }
      _directAttempt++;
      final subscription = _directSubscription, connection = _direct;
      _directSubscription = null;
      _direct = null;
      await subscription?.cancel();
      await connection?.close();
      if (_closed) return false;
      certificateRequest = null;
      state = 'connecting';
      // Trusting the certificate continues the same connection: one an
      // external AI started still asks for no Android permissions.
      await connectLocal(saved, userStarted: _userStarted);
      return true;
    } catch (_) {
      if (!_closed) error = currentL10n.theCertificateCouldntBeSavedThe;
      return false;
    } finally {
      savingCertificate = false;
      if (!_closed) notifyListeners();
    }
  }

  void rejectCertificate(RdpCertificateRequest request) {
    if (_closed || savingCertificate || !identical(request, certificateRequest))
      return;
    certificateRequest = null;
    _fail(currentL10n.thisRdpCertificateWasntTrustedThe);
  }

  Future<void> connect(ApiClient api, String deviceId, HostRecord host) async {
    useWindowsSystemCursor = host.protocol == HostProtocol.vnc;
    _reconnectHostId = host.id;
    _reconnectProtocol = host.protocol;
    _reconnect = (latest) => connect(api, deviceId, latest ?? host);
    if (host.protocol == HostProtocol.adb && host.jumpHostId == null) {
      await connectLocal(
        host,
        adbRelay: (target) async {
          final ticket = await api.createRelayTicket(
            deviceId: deviceId,
            targetHost: target.address,
            targetPort: target.port,
          );
          if (_closed) throw StateError(currentL10n.theWorkspaceChanged);
          return transport.connectRelaySocket(
            api.relayUri(),
            ticket.value,
            insecure: api.insecureServer,
          );
        },
      );
      return;
    }
    if (host.jumpHostId != null) {
      if (kIsWeb) {
        _fail(currentL10n.desktopJumpNativeRequired);
        return;
      }
      await connectLocal(host);
      return;
    }
    try {
      if (host.protocol.isTerminal || host.validate() != null)
        throw const FormatException('Invalid desktop Host');
      final ticket = await api.createRelayTicket(
        deviceId: deviceId,
        targetHost: host.address,
        targetPort: host.port,
      );
      if (_closed) return;
      final relay = api.relayUri();
      final segments = relay.pathSegments.toList();
      segments[segments.length - 3] = 'desktop';
      await _openServerDesktop(
        relay.replace(pathSegments: segments),
        ticket.value,
        host,
        // Same development-only, origin-scoped permission as the API.
        insecure: api.insecureServer,
      );
    } catch (_) {
      _fail(currentL10n.unableToConnectCheckTheDesktop);
    }
  }

  /// Browser RDP/VNC through a remote client (design §7.9b): [openBridge]
  /// obtains a one-use server grant from the device and a desktop ticket;
  /// the server's guacd then dials through that device. Every reconnect
  /// asks for a new grant. [describeError] turns a failure into the text
  /// shown (it knows the device's name).
  Future<void> connectViaRemoteServer(
    HostRecord host, {
    required Future<RemoteDesktopBridgeTicket> Function(HostRecord host)
    openBridge,
    required String Function(Object error) describeError,
  }) async {
    useWindowsSystemCursor = host.protocol == HostProtocol.vnc;
    _reconnectHostId = host.id;
    _reconnectProtocol = host.protocol;
    _reconnect = (latest) => connectViaRemoteServer(
      latest ?? host,
      openBridge: openBridge,
      describeError: describeError,
    );
    if (_closed) return;
    if (host.jumpHostId != null) {
      _fail(currentL10n.desktopJumpNativeRequired);
      return;
    }
    if (host.protocol.isTerminal || host.validate() != null) {
      _fail(currentL10n.invalidRemoteDesktopHostSettings);
      return;
    }
    final RemoteDesktopBridgeTicket bridge;
    try {
      bridge = await openBridge(host);
    } catch (error) {
      _fail(describeError(error));
      return;
    }
    if (_closed) return;
    try {
      await _openServerDesktop(
        bridge.socketUri,
        bridge.ticket,
        host,
        insecure: bridge.insecure,
      );
    } catch (_) {
      _fail(currentL10n.unableToConnectCheckTheDesktop);
    }
  }

  /// The server desktop socket (`/desktop/v1/connect` or
  /// `/remote/v1/desktop`): frame 1 the ticket, frame 2 the DesktopHello,
  /// then the Guacamole stream.
  Future<void> _openServerDesktop(
    Uri uri,
    String ticket,
    HostRecord host, {
    InsecureServerPermission? insecure,
  }) async {
    final channel = connectServerWebSocket(uri, insecure: insecure);
    _channel = channel;
    await channel.ready.timeout(const Duration(seconds: 15));
    if (_closed) {
      await channel.sink.close();
      return;
    }
    channel.sink.add(ticket);
    final sound = _gatewaySound(host, carried: serverSound?.call() ?? false);
    channel.sink.add(
      jsonEncode({
        'audio': ?sound,
        'protocol': host.protocol.name,
        if (host.rdpCertificateSha256 != null)
          'certificate_sha256': host.rdpCertificateSha256,
        'username': host.username,
        'password': host.login?.password ?? '',
        'width': 1280,
        'height': 800,
      }),
    );
    _write = channel.sink.add;
    _closeTransport = () => channel.sink.close();
    _listen(
      channel.stream.map((event) {
        if (event is! List<int>)
          throw const FormatException('Invalid desktop frame');
        return event;
      }),
    );
  }

  /// Close code/reason of a gateway connection (e.g. 4403 revoked).
  int? gatewayCloseCode;
  String? gatewayCloseReason;

  /// Guest connection through the server's trusted share gateway. The
  /// gateway (not this client) chooses the target and holds the login; this
  /// session only renders the Guacamole stream and sends input, which the
  /// gateway filters by the link's permissions.
  Future<void> connectGateway({
    required Uri socketUri,
    required String ticket,
    int width = 1280,
    int height = 800,
    void Function(Map<String, dynamic> frame)? onControl,
  }) async {
    // Links are silent on purpose (docs/CLOUD-SHARING.md).
    audio.state = DesktopSoundState.unsupported;
    try {
      final channel = WebSocketChannel.connect(socketUri);
      _channel = channel;
      await channel.ready.timeout(const Duration(seconds: 15));
      if (_closed) {
        await channel.sink.close();
        return;
      }
      channel.sink.add(jsonEncode({'type': 'authenticate', 'ticket': ticket}));
      var opened = false;
      _write = channel.sink.add;
      _closeTransport = () => channel.sink.close();
      final stream = channel.stream.transform(
        StreamTransformer<dynamic, dynamic>.fromHandlers(
          handleDone: (sink) {
            gatewayCloseCode = channel.closeCode;
            gatewayCloseReason = channel.closeReason;
            sink.close();
          },
        ),
      );
      _listen(
        stream
            .where((event) {
              if (event is String) {
                final frame = jsonDecode(event);
                if (frame is Map<String, dynamic>) {
                  if (frame['type'] == 'authenticated' && !opened) {
                    opened = true;
                    channel.sink.add(
                      jsonEncode({
                        'type': 'open',
                        'width': width,
                        'height': height,
                      }),
                    );
                  }
                  onControl?.call(frame);
                }
                return false;
              }
              return true;
            })
            .map((event) {
              if (event is! List<int>) {
                throw const FormatException('Invalid gateway frame');
              }
              return event;
            }),
      );
    } catch (_) {
      _fail(currentL10n.unableToConnectCheckTheDesktop);
    }
  }

  /// Connects directly (or through a local guacd on [guacdPort]). On Android
  /// a [userStarted] RDP connect first asks for the storage, microphone and
  /// camera access its Host needs (see [RdpConnectPermissions]); a connect
  /// started by an external AI (MCP) passes false and only connects without
  /// what is missing. Only a [userStarted] connection offers the local
  /// clipboard text as soon as it is up; for the other one local text goes
  /// over once the user focuses the desktop or returns to the app.
  Future<void> connectLocal(
    HostRecord host, {
    int? guacdPort,
    bool userStarted = true,
    AdbRelay? adbRelay,
  }) async {
    useWindowsSystemCursor = host.protocol == HostProtocol.vnc;
    _userStarted = userStarted;
    _reconnectHostId = host.id;
    _reconnectProtocol = host.protocol;
    // A reconnect uses the latest saved revision when one is known; an
    // in-session display change of the same Host still carries over below.
    // The user starts every reconnect (see [reconnect]), so it is
    // userStarted whoever opened the session.
    _reconnect = (latest) => connectLocal(
      latest ?? _host ?? host,
      guacdPort: guacdPort,
      adbRelay: adbRelay,
    );
    if (_closed) return;
    if (host.protocol.isTerminal || host.validate() != null) {
      _fail(currentL10n.invalidRemoteDesktopHostSettings);
      return;
    }
    final attempt = ++_directAttempt;
    try {
      await _startLocal(host, attempt, guacdPort, adbRelay: adbRelay);
    } catch (_) {
      if (!_closed && attempt == _directAttempt) {
        _fail(currentL10n.theRemoteDesktopConnectionFailed);
      }
    }
  }

  Future<void> _startLocal(
    HostRecord host,
    int attempt,
    int? gatewayPort, {
    AdbRelay? adbRelay,
  }) async {
    if (host.protocol == HostProtocol.adb) {
      gatewayPort = null;
      if (kIsWeb && adbRelay == null && openAdbRoute == null) {
        _fail(currentL10n.remoteDesktopRequiresASignIn);
        return;
      }
    }
    _detachDevices();
    _connectedDrives = null;
    _driveHotplug = _usbHotplug = false;
    devices.unsupported = false;
    if (directConnectionForTesting == null &&
        gatewayPort == null &&
        host.protocol == HostProtocol.rdp &&
        !bundledRdpAvailable) {
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)) {
        _fail(currentL10n.couldntStartTheRdpEngineCheck);
        return;
      }
      gatewayPort = 4822;
    }
    var endpoint = host;
    // A jump host, or a remote client (design §7.6): the engine dials a
    // loopback listener that carries the connection.
    final viaJump = host.jumpHostId != null;
    final routed = viaJump || openRemoteRoute != null;
    rdpTunnelPort = null;
    if (routed) {
      final open = viaJump ? openSshTunnel : openRemoteRoute;
      if (open == null || kIsWeb) {
        _fail(currentL10n.desktopJumpNativeRequired);
        return;
      }
      if (host.protocol == HostProtocol.rdp &&
          gatewayPort == null &&
          directConnectionForTesting == null &&
          !rdpEngineFeatures().has(RdpFeatures.sshTunnel)) {
        _fail(currentL10n.desktopJumpUpdateEngine);
        return;
      }
      // Certificate approval reconnects the same target through the existing
      // listener. A full session reconnect has already disposed of the route.
      var tunnel = _tunnel;
      if (tunnel == null) {
        final cancellation = _tunnelCancellation = SshConnectCancellation();
        try {
          tunnel = await open(host, cancellation);
          if (_closed ||
              attempt != _directAttempt ||
              cancellation.isCancelled) {
            await tunnel.close();
            return;
          }
          _tunnel = tunnel;
          final opened = tunnel;
          unawaited(
            opened.ended.then((reason) {
              if (!_closed && identical(_tunnel, opened)) {
                _fail(
                  reason ??
                      (viaJump
                          ? currentL10n.desktopJumpFailed
                          : currentL10n.theRemoteDesktopConnectionFailed),
                );
              }
            }),
          );
        } catch (e) {
          if (!_closed && attempt == _directAttempt) {
            _fail(
              sshConnectionFriendlyError(e) ??
                  (e is StateError
                      ? e.message
                      : e is SshPortForwardException
                      ? e.message
                      : viaJump
                      ? currentL10n.desktopJumpFailed
                      : currentL10n.theRemoteDesktopConnectionFailed),
            );
          }
          return;
        }
      }
      endpoint = host.copyWith(address: '127.0.0.1', port: tunnel.port);
    }
    if (gatewayPort == null) {
      // Redirection/security settings always come from the Host being
      // connected (the latest saved revision). Only an in-session display
      // choice survives a reconnect of the same Host (for example after
      // certificate approval).
      final sameHost = _host?.id == host.id && _host?.protocol == host.protocol;
      final rdp = host.protocol == HostProtocol.rdp
          ? RdpSettings.of(host)
          : RdpSettings.defaults;
      _rdp = sameHost
          ? rdp.copyWith(
              resolution: _rdp.resolution,
              width: _rdp.width,
              height: _rdp.height,
              scaling: _rdp.scaling,
            )
          : rdp;
      final vnc = host.protocol == HostProtocol.vnc
          ? VncSettings.of(host)
          : VncSettings.defaults;
      _vnc = sameHost
          ? vnc.copyWith(
              resolution: _vnc.resolution,
              width: _vnc.width,
              height: _vnc.height,
              scaling: _vnc.scaling,
            )
          : vnc;
      _clipboardText = switch (host.protocol) {
        HostProtocol.adb => false,
        HostProtocol.vnc => _vnc.clipboardText,
        _ => _rdp.clipboardText,
      };
      _host = host;
      serverResize = null;
      _lastRdpLayout = null;
      nativeTouch = false;
      lastResize = null;
      String config = '';
      if (host.protocol == HostProtocol.rdp) {
        final testing = directConnectionForTesting != null;
        try {
          final built = await _rdpConfigFor(
            host,
            attempt,
            features: testing ? rdpFeaturesForTesting : null,
            userStarted: _userStarted,
          );
          // Closed or superseded while local disks were listed.
          if (built == null) return;
          // The engine dials the route's listener; the certificate pin
          // still checks the real host name.
          if (routed) rdpTunnelPort = endpoint.port;
          if (!testing) {
            config = routed
                ? '${built}ssh_tunnel_port=${endpoint.port}\n'
                : built;
          }
        } on FormatException catch (e) {
          _fail(currentL10n.invalidRdpOptionsMessage(e.message));
          return;
        }
      }
      AdbConnection openAndroid() {
        final local = !routed && adbRelay == null && openAdbRoute == null
            ? localAdbSerial(host.address, host.port)
            : null;
        final AdbConnector dial;
        if (local != null) {
          dial = () => transport.connectDirect('127.0.0.1', 5037);
        } else if (!viaJump && openAdbRoute != null) {
          dial = openAdbRoute!(
            host,
            _tunnelCancellation = SshConnectCancellation(),
          );
        } else if (!viaJump && adbRelay != null) {
          dial = () => adbRelay(host);
        } else {
          dial = () => transport.connectDirect(endpoint.address, endpoint.port);
        }
        return AdbConnection.connect(
          dial,
          platformSerial: local,
          identityScope: jsonEncode([
            adbIdentityScope,
            host.id,
            host.address,
            host.port,
            host.jumpHostId,
          ]),
        );
      }

      _direct =
          directConnectionForTesting?.call(endpoint) ??
          switch (host.protocol) {
            HostProtocol.adb => openAndroid(),
            HostProtocol.vnc => RfbConnection.connect(
              endpoint.address,
              endpoint.port,
              host.login?.password ?? '',
            ),
            HostProtocol.rdp => RdpConnection.connect(
              host.address,
              host.port,
              host.username,
              host.login?.password ?? '',
              host.rdpCertificateSha256 ?? '',
              config: config,
            ),
            _ => throw const FormatException('Not a desktop protocol'),
          };
      _setupTimeout = Timer(
        Duration(seconds: host.protocol == HostProtocol.adb ? 75 : 35),
        () => _fail(currentL10n.theRemoteDesktopConnectionTimedOut),
      );
      if (host.protocol == HostProtocol.rdp) {
        _directSound(
          _direct!,
          directConnectionForTesting == null
              ? rdpEngineFeatures()
              : rdpFeaturesForTesting ?? rdpEngineFeatures(),
        );
      } else {
        audio.state = DesktopSoundState.unsupported;
      }
      _directSubscription = _direct!.events.listen(
        (event) {
          if (_closed || attempt != _directAttempt) {
            if (event is DesktopFrame) event.onConsumed?.call();
            return;
          }
          if (event is DesktopFrame) {
            if (event.full) {
              // A full frame supersedes every queued update.
              for (final frame in _pendingFrames) {
                frame.onConsumed?.call();
              }
              _pendingFrames.clear();
            }
            _pendingFrames.add(event);
            unawaited(_paintDirect());
          } else if (event is DesktopCursor) {
            unawaited(
              display
                  .updateCursor(
                    event,
                    () => !_closed && attempt == _directAttempt,
                  )
                  .catchError((Object error) {
                    if (!_closed && attempt == _directAttempt) _fail('$error');
                  }),
            );
          } else if (event is DesktopPointerPosition) {
            display.movePointer(Offset(event.x.toDouble(), event.y.toDouble()));
          } else if (event is DesktopClipboard) {
            if (_clipboardText) {
              display.clipboard = event.text;
              unawaited(clipboardSync.remoteChanged(event.text));
              // Detached windows mirror it (DesktopWindowBroker).
              notifyListeners();
            }
          } else if (event is DesktopClipboardRefused) {
            final message = currentL10n.theTargetRdpSessionDoesntHave2;
            // Automatic offers report it once; an explicit paste every time.
            if (_lastPasteAutomatic) {
              clipboardSync.refused(message);
            } else {
              _notice(message);
            }
          } else if (event is DesktopServerSystem) {
            final save = saveOperatingSystem, connected = _host;
            if (save == null || connected == null) return;
            unawaited(
              () async {
                final saved = await save(
                  connected,
                  HostOperatingSystem(
                    family: HostOperatingSystemFamily.windows,
                    displayName: 'Windows',
                    version: '${event.major}.${event.minor}.${event.build}',
                    detectedAt: DateTime.now().toUtc(),
                  ),
                );
                // Later saves of this session build on the new revision.
                if (saved != null &&
                    !_closed &&
                    attempt == _directAttempt &&
                    identical(_host, connected)) {
                  _host = saved;
                }
              }().catchError((Object _) {}),
            );
          } else if (event is DesktopGeometryReset) {
            displayGeneration++;
            notifyListeners();
          } else if (event is DesktopTouchSupport) {
            if (nativeTouch != event.available) {
              nativeTouch = event.available;
              notifyListeners();
            }
          } else if (event is DesktopResizeStatus) {
            final capabilityChanged = serverResize != event.serverResize;
            final first = serverResize != true && event.serverResize;
            serverResize = event.serverResize;
            if (event.result != null) {
              lastResize = event.result;
              final message = switch (event.result!) {
                DesktopResizeResult.applied => null,
                DesktopResizeResult.prohibited =>
                  currentL10n.theServerRefusedTheResize,
                DesktopResizeResult.outOfResources =>
                  currentL10n.theServerLacksTheResourcesFor,
                DesktopResizeResult.invalidLayout =>
                  currentL10n.theServerDoesntAcceptThisResolution,
                DesktopResizeResult.unsupported =>
                  currentL10n.theServerDoesntSupportResizingOnly2,
              };
              if (message != null) _notice(message);
            }
            if (first &&
                host.protocol == HostProtocol.vnc &&
                _vnc.resolution == VncResolutionMode.fixed) {
              send(['size', _vnc.width, _vnc.height, true]);
            }
            // A resize acknowledgement must not invalidate the sent viewport:
            // doing so requests the same size again on every server response.
            if (capabilityChanged) displayGeneration++;
            notifyListeners();
          } else if (event is DesktopRemoteFiles) {
            remoteFiles = event.names.isEmpty ? null : event;
            notifyListeners();
          } else if (event is DesktopFileTransfer) {
            transfer = event.finished ? null : event;
            if (event.error != null)
              _notice(
                currentL10n.couldntSaveRemoteFilesError('${event.error}'),
              );
            final saved = event.savedPaths;
            if (saved != null) onFilesSaved?.call(saved);
            notifyListeners();
          } else if (event is DesktopAudioState) {
            audio.state = event.state;
          } else if (event is DesktopNotice) {
            _notice(event.text);
          }
        },
        onError: (Object error) {
          if (_closed || attempt != _directAttempt) return;
          onErrorForTesting?.call(error);
          if (error is RdpCertificateException &&
              host.protocol == HostProtocol.rdp) {
            _setupTimeout?.cancel();
            certificateRequest = RdpCertificateRequest(
              host: host,
              sha256: error.sha256,
            );
            state = 'certificate';
            this.error = null;
            notifyListeners();
            return;
          }
          _fail(
            error is FormatException
                ? error.message
                : error is StateError
                ? error.message.toString()
                : currentL10n.theRemoteDesktopConnectionFailed,
          );
        },
        onDone: () {
          if (attempt == _directAttempt && certificateRequest == null) {
            _fail(currentL10n.theRemoteDesktopConnectionClosed);
          }
        },
      );
      return;
    }
    await _connectLocalGateway(endpoint, gatewayPort);
  }

  Future<void> _paintDirect() async {
    if (_painting) return;
    _painting = true;
    try {
      while (!_closed && _pendingFrames.isNotEmpty) {
        final frame = _pendingFrames.removeFirst();
        final frameAttempt = _directAttempt;
        try {
          DesktopFrame? update = frame;
          if (frame.jpeg != null) {
            update = await display.jpegFrame(
              frame,
              current: () => !_closed && frameAttempt == _directAttempt,
              mirror: () => _frameUpdates.hasListener,
            );
          } else {
            await display.frame(
              frame.width,
              frame.height,
              frame.bgra,
              x: frame.x,
              y: frame.y,
              regionWidth: frame.regionWidth,
              regionHeight: frame.regionHeight,
            );
          }
          if (_closed || frameAttempt != _directAttempt) continue;
          display.setTexture(frame.textureId);
          if (!_closed && update != null) _frameUpdates.add(update);
          if (!_closed && state != 'connected') {
            _setupTimeout?.cancel();
            state = 'connected';
            _attachDevices();
            notifyListeners();
            // Like mstsc, each connection starts with the local text; remote
            // text from before this point never replaces it. A connection
            // an external AI started never reads the local clipboard on its
            // own: the view offers it on the user's focus or resume.
            clipboardSync.reset();
            if (_userStarted) unawaited(clipboardSync.localMayHaveChanged());
          }
        } catch (_) {
          if (frameAttempt == _directAttempt) rethrow;
        } finally {
          frame.onConsumed?.call();
        }
      }
    } catch (_) {
      _fail(currentL10n.invalidRemoteDesktopImage);
    } finally {
      _painting = false;
    }
  }

  Future<void> _connectLocalGateway(HostRecord host, int guacdPort) async {
    try {
      if (host.protocol.isTerminal || host.validate() != null)
        throw const FormatException('Invalid desktop Host');
      final socket = await transport
          .connectDirect('127.0.0.1', guacdPort)
          .timeout(const Duration(seconds: 10));
      if (_closed) {
        await socket.close();
        return;
      }
      _write = socket.sink.add;
      _closeTransport = socket.close;
      _listen(socket.stream, localHost: host);
      send(['select', host.protocol.name]);
    } catch (_) {
      _fail(currentL10n.couldntConnectToTheLocalGuacd);
    }
  }

  void _listen(Stream<List<int>> bytes, {HostRecord? localHost}) {
    // A gateway carries no disks or USB devices.
    devices.unsupported = true;
    display.send = send;
    _setupTimeout = Timer(
      const Duration(seconds: 30),
      () => _fail(currentL10n.remoteDesktopSetupTimedOutCheck),
    );
    var handshakePending = localHost != null;
    final localSound = localHost == null
        ? null
        : _gatewaySound(localHost, carried: true);
    var instructions = decodeGuacamole(bytes);
    final sound = _sound;
    if (sound != null) instructions = separateSound(instructions, sound.take);
    _subscription = instructions
        .asyncMap((v) async {
          if (handshakePending) {
            if (v.first != 'args')
              throw const FormatException('Invalid guacd handshake');
            if (localHost!.rdpCertificateSha256 != null &&
                !v.contains('cert-fingerprints'))
              throw const FormatException(
                'guacd does not support certificate pinning',
              );
            handshakePending = false;
            send(['size', 1280, 800, 96]);
            send(['audio', if (localSound == 'local') 'audio/L16']);
            send(['video']);
            send(['image', 'image/png', 'image/jpeg']);
            final options = <String, String>{
              'hostname': localHost.address,
              'port': '${localHost.port}',
              'username': localHost.username,
              'password': localHost.login?.password ?? '',
              'width': '1280',
              'height': '800',
              'dpi': '96',
              'security': 'any',
              'resize-method': 'display-update',
              'force-lossless': 'true',
              'disable-audio': localSound == 'local' ? 'false' : 'true',
              'console-audio': localSound == 'remote' ? 'true' : 'false',
              'disable-gfx': 'true',
              'ignore-cert': 'false',
              if (localHost.rdpCertificateSha256 != null)
                'cert-fingerprints':
                    'sha256:${RegExp(r"..").allMatches(localHost.rdpCertificateSha256!).map((m) => m[0]).join(":")}',
              'enable-drive': 'false',
              'enable-printing': 'false',
              'enable-sftp': 'false',
            };
            send([
              'connect',
              ...v
                  .skip(1)
                  .map(
                    (key) => key.startsWith('VERSION_')
                        ? 'VERSION_1_0_0'
                        : options[key] ?? '',
                  ),
            ]);
            options.clear();
          } else {
            await display.instruction(v);
          }
          if (v.first == 'sync' &&
              display.size.width > 1 &&
              display.size.height > 1 &&
              !_closed &&
              state != 'connected') {
            _setupTimeout?.cancel();
            state = 'connected';
            _gatewayAlive ??= Timer.periodic(
              _gatewayAliveInterval,
              (_) => send(const ['nop']),
            );
            notifyListeners();
          }
          return v;
        })
        .listen(
          (_) {},
          onError: (Object e) {
            onErrorForTesting?.call(e);
            _fail(
              e is StateError
                  ? e.message.toString()
                  : currentL10n.remoteDesktopStreamFailed,
            );
          },
          onDone: () => _fail(currentL10n.remoteDesktopConnectionClosed),
        );
  }

  /// Detect another source taking control between two remote input events.
  int _inputRevision = 0;
  int get inputRevision => _inputRevision;

  void send(List<Object> values) {
    if (const {'key', 'mouse', 'wheel', 'touch'}.contains(values.first)) {
      _inputRevision++;
    }
    if (_direct != null) {
      if (_closed) return;
      if (values case ['size', final int width, final int height, ...]
          when _host?.protocol == HostProtocol.rdp) {
        // A remounted view uses the same session framebuffer. Repeating the
        // layout can make the server repaint it black before sending pixels.
        // FreeRDP rounds the monitor width down to an even number.
        final layout = (displayGeneration, width & ~1, height);
        if (values.length == 3 && _lastRdpLayout == layout) return;
        _lastRdpLayout = layout;
      }
      _direct!.send(values);
      return;
    }
    if (_closed) return;
    if (values[0] == 'wheel') {
      // Guacamole knows whole vertical notches only: a press and release of
      // its scroll buttons. Sideways units are dropped.
      final x = values[1], y = values[2];
      final notches = _gatewayWheel.add(values[3] as int, values[4] as int);
      for (final bit in notches) {
        _instruction(['mouse', x, y, _gatewayButtons | bit]);
        _instruction(['mouse', x, y, _gatewayButtons]);
      }
      return;
    }
    if (values[0] == 'mouse') {
      final buttons = values[3];
      if (buttons is int) _gatewayButtons = buttons & 7;
    }
    _instruction(values);
  }

  void _instruction(List<Object> values) => _write?.call(
    Uint8List.fromList(utf8.encode(guacamoleInstruction(values))),
  );

  /// Gateway sessions: the buttons held by the last `mouse` command, and
  /// wheel units counted into whole notches.
  int _gatewayButtons = 0;
  final _gatewayWheel = DesktopWheelNotches(horizontal: false);

  @visibleForTesting
  RdpFeatures? rdpFeaturesForTesting;

  /// Native options for this attempt, or null when the attempt was closed or
  /// superseded meanwhile.
  Future<String?> _rdpConfigFor(
    HostRecord host,
    int attempt, {
    RdpFeatures? features,
    bool userStarted = true,
  }) async {
    final settings = _rdp;
    final engine = features ?? rdpEngineFeatures();
    if (!engine.has(RdpFeatures.configV1)) {
      rdpConfig = null;
      if (settings != RdpSettings.defaults || RdpSettings.unreadable(host)) {
        _notice(currentL10n.theInstalledRdpEngineDoesntSupport);
      }
      return '';
    }
    var effective = settings;
    RdpDriveExpansion? expansion;
    bool current() => !_closed && attempt == _directAttempt;
    // Without the engine's drive channel no drive= line is sent at all (the
    // native parser would reject the whole configuration).
    final drives = engine.has(RdpFeatures.drive);
    // The device-local switch is read again for every connect and reconnect.
    final local = _localDrives;
    var automatic = false, unreadable = false;
    if (drives && local.offered) {
      await local.refresh();
      automatic = local.enabled(host.id);
      // Fails closed: stored choices that cannot be read map nothing.
      unreadable = !automatic && local.unreadable;
    }
    // Android: what this attempt needs is asked before the handshake (only
    // when the user started it). Anything not granted is left out of this
    // attempt's native options only; [_rdp] and the Host stay unchanged.
    final grants = await _permissions.prepare(
      host: host,
      settings: settings,
      engine: engine,
      localDrives: local,
      mapLocalDisks: automatic,
      userStarted: userStarted,
      prompter: _awaitPrompter,
      current: current,
      asking: _setAwaitingPermission,
    );
    if (!current()) return null;
    automatic = automatic && grants.mapLocalDisks;
    effective = effective.copyWith(
      microphone: settings.microphone && grants.microphone,
      cameras: settings.cameras && grants.camera,
    );
    if (drives) {
      // Local disks become explicit drive= lines for this attempt only. They
      // never enter [_rdp], which in-session display changes save back to
      // the synchronized Host.
      expansion = await expandRdpDrives(
        explicit: settings.drives,
        automatic: automatic,
        source: local.source,
      );
      if (!current()) return null;
      effective = effective.copyWith(drives: expansion.drives);
      if (unreadable && !_unreadableNoticeShown) {
        _unreadableNoticeShown = true;
        _notice(currentL10n.rdpMapLocalDisksUnreadable);
      }
    }
    _driveHotplug =
        drives && local.offered && engine.has(RdpFeatures.driveHotplug);
    _usbHotplug = engine.has(RdpFeatures.usb) && _usbSource != null;
    _connectedDrives = expansion;
    final config = effective.toNativeConfig(
      driveHotplug: _driveHotplug,
      usbHotplug: _usbHotplug,
      features: engine,
      initialWidth: 1280,
      initialHeight: 800,
      monitorLayout: settings.multiMonitor ? localMonitorLayout() : const [],
      defaultPrinterName: settings.printers == RdpPrinterMode.defaultPrinter
          ? localDefaultPrinterName()
          : null,
    );
    rdpConfig = config;
    _connectedRdp = settings;
    // With hot-plug the switch applies at once, not after a reconnect.
    _connectedLocalDisks = drives && local.offered && !_driveHotplug
        ? local.enabled(host.id)
        : null;
    if (expansion != null) _driveNotices(host, expansion);
    _permissionNotices(grants);
    if (config.unavailable.isNotEmpty) {
      _notice(
        currentL10n.thisClientCantProvideJoinThe(config.unavailable.join('、')),
      );
    }
    return config.text;
  }

  void _driveNotices(HostRecord host, RdpDriveExpansion expansion) {
    final l10n = currentL10n;
    String names(List<String> list) => list.join(l10n.rdpListSeparator);
    if (expansion.otherDevice.isNotEmpty) {
      _notice(l10n.rdpDrivesFromOtherDevice(names(expansion.otherDevice)));
    }
    if (expansion.tooLong.isNotEmpty) {
      _notice(l10n.rdpDrivesPathTooLong(names(expansion.tooLong)));
    }
    final local = _localDrives;
    if (expansion.mapped.isNotEmpty && !local.noticeShown(host.id)) {
      _notice(l10n.rdpLocalDisksMapped(names(expansion.mapped)));
      unawaited(local.markNoticeShown(host.id));
    }
    // Once per tab: every reconnect would otherwise repeat them.
    if ((expansion.accessRequired || expansion.needAccess.isNotEmpty) &&
        !_accessNoticeShown) {
      _accessNoticeShown = true;
      if (expansion.needAccess.isNotEmpty) {
        _notice(l10n.rdpFoldersNeedAccess(names(expansion.needAccess)));
      }
      if (expansion.accessRequired) _notice(l10n.rdpLocalDisksNeedAccess);
    }
    if (expansion.unavailable.isNotEmpty) {
      _notice(l10n.rdpLocalDisksUnavailable(names(expansion.unavailable)));
    }
    if (expansion.leftOut.isNotEmpty) {
      _notice(
        l10n.rdpDrivesLeftOut(
          RdpSettings.maxConnectionDrives,
          names(expansion.leftOut),
        ),
      );
    }
  }

  /// Names the devices this attempt connected without, once per tab each.
  void _permissionNotices(RdpConnectGrants grants) {
    final l10n = currentL10n;
    final dropped = [
      for (final permission in grants.dropped)
        if (_permissionNoticesShown.add(permission))
          switch (permission) {
            RdpDevicePermission.microphone => l10n.desktopMicrophone,
            RdpDevicePermission.camera => l10n.desktopCameras,
          },
    ];
    if (dropped.isNotEmpty) {
      _notice(
        l10n.rdpDevicesNeedPermission(dropped.join(l10n.rdpListSeparator)),
      );
    }
  }

  /// Offer local files/folders on the remote clipboard (user action).
  void offerLocalFiles(List<String> paths) {
    if (_direct == null || paths.isEmpty || !fileClipboardEnabled) return;
    send(['offerFiles', List<String>.of(paths)]);
  }

  /// Download the remote clipboard files into [folder] (user action).
  void saveRemoteFiles(String folder) {
    if (_direct == null || remoteFiles == null || transfer != null) return;
    send(['downloadFiles', folder]);
  }

  void cancelFileTransfer() {
    if (_direct != null) send(['cancelDownload']);
  }

  /// Offers [text] on the remote clipboard. [automatic] marks offers of
  /// [clipboardSync]; anything else is the user's explicit paste. Throws
  /// [FormatException] with a message for the user when it cannot be sent.
  void paste(String text, {bool automatic = false}) {
    if (_direct != null && !_clipboardText) {
      throw FormatException(currentL10n.clipboardTextIsTurnedOffFor);
    }
    final bytes = utf8.encode(text);
    if (bytes.length > desktopClipboardMaxBytes) {
      throw FormatException(currentL10n.clipboardIsLimitedTo64Kib);
    }
    if (_direct != null) {
      _lastPasteAutomatic = automatic;
      _direct!.paste(text);
    } else {
      send(['clipboard', 0, 'text/plain']);
      for (var i = 0; i < bytes.length; i += 12000) {
        send([
          'blob',
          0,
          base64Encode(bytes.sublist(i, (i + 12000).clamp(0, bytes.length))),
        ]);
      }
      send(['end', 0]);
    }
    // Sent by hand: automatic sync does not offer it again.
    if (!automatic) clipboardSync.sent(text);
  }

  void _fail(String message) {
    if (_closed) return;
    state = 'disconnected';
    error = message;
    notifyListeners();
    unawaited(close());
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    if (_closed) return;
    try {
      send(['disconnect']);
    } catch (_) {}
    _closed = true;
    clipboardSync.reset();
    _directAttempt++;
    // The view closes an explanation still open for this attempt.
    _setAwaitingPermission(false);
    certificateRequest = null;
    nativeTouch = false;
    for (final frame in _pendingFrames) {
      frame.onConsumed?.call();
    }
    _pendingFrames.clear();
    remoteFiles = null;
    transfer = null;
    final tunnel = _tunnel;
    final cancellation = _tunnelCancellation;
    _tunnel = null;
    _tunnelCancellation = null;
    _detachDevices();
    await _settle(tunnel?.close());
    await _settle(cancellation?.cancel());
    await _settle(_directSubscription?.cancel());
    await _settle(_direct?.close());
    _setupTimeout?.cancel();
    _gatewayAlive?.cancel();
    _gatewayAlive = null;
    _sound?.close();
    _sound = null;
    audio.output = null;
    audio.state = DesktopSoundState.unknown;
    display.send = null;
    display.resetCursor();
    await _settle(_subscription?.cancel());
    try {
      await _closeTransport?.call().timeout(const Duration(seconds: 2));
      await _channel?.sink.close().timeout(const Duration(seconds: 2));
    } catch (_) {}
    _channel = null;
    _write = null;
    _closeTransport = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _prompter = null;
    onNotice = null;
    _pendingNotices.clear();
    onFilesSaved = null;
    unawaited(_frameUpdates.close());
    unawaited(close());
    display.dispose();
    audio.dispose();
    devices.dispose();
    super.dispose();
  }
}

/// Waits for [step] of a close and drops its error. A stream cancelled while
/// its connection resets completes the cancel with that reset; a close must
/// not stop there and leave the rest open.
Future<void> _settle(Future<void>? step) async {
  try {
    await step;
  } catch (_) {}
}
