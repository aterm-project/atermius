import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../desktop/window/desktop_window_contract.dart';
import '../terminal/live_terminal_window.dart';
import '../terminal/moved_tab.dart';
import 'window_geometry.dart';
import 'window_tab_merge.dart';
import 'window_tab_transfer_contract.dart';
import 'files_window_launch.dart';
import 'window_chrome.dart';

const _origin = 'atermius://workspace-tab-transfer';
String _nonce() =>
    base64UrlEncode(List.generate(32, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');

const _challengeHeader = 'x-atermius-challenge';
const _proofHeader = 'x-atermius-proof';
final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');

String _mac(String key, String message) => base64UrlEncode(
  Hmac(sha256, utf8.encode(key)).convert(utf8.encode(message)).bytes,
).replaceAll('=', '');

/// What an endpoint answers to prove it holds the key of its discovery
/// entry. After a window dies without removing its entry, another process
/// that takes over the port cannot answer it, so it never receives an offer.
String _proof(String key, String challenge) =>
    _mac(key, 'atermius-tab-transfer-v1|proof|$challenge');

/// The workspace scope as sent to one endpoint: keyed with that endpoint's
/// key, so server, account and vault ids never travel in clear.
String _scopeTag(String key, String scope) =>
    _mac(key, 'atermius-tab-transfer-v1|scope|$scope');

bool _sameSecret(String a, String b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return difference == 0;
}

/// Discovers other workspace windows belonging to this OS user. Each endpoint
/// checks the currently unlocked profile/vault on every request. Discovery only
/// carries a random endpoint key; session capabilities travel in POST bodies.
class WindowTabTransfer {
  WindowTabTransfer({
    Future<Directory> Function()? directory,
    WindowGeometry? geometry,
    bool? supported,
    Future<void> Function()? activate,
  }) : _directory = directory ?? _defaultDirectory,
       _geometry = geometry ?? WindowGeometry.instance,
       _supported = supported ?? supportsLiveTerminalWindows,
       _activate = activate ?? WindowChromeController.instance.show;

  static final instance = WindowTabTransfer();
  /// Entries name loopback ports of this machine: keep them out of a roaming
  /// Windows profile (another machine would probe, and prune, them).
  static Future<Directory> _defaultDirectory() async {
    final local = Platform.isWindows
        ? Platform.environment['LOCALAPPDATA']
        : Platform.isLinux
        ? Platform.environment['XDG_RUNTIME_DIR']
        : null;
    if (local != null && local.isNotEmpty) {
      return Directory('$local/Atermius/window-tabs');
    }
    return Directory(
      '${(await getApplicationSupportDirectory()).path}/window-tabs',
    );
  }
  final Future<Directory> Function() _directory;
  final WindowGeometry _geometry;
  final bool _supported;
  final Future<void> Function() _activate;
  final _registrations = <Object, _Registration>{};
  final _hovered = <Object, List<(_Endpoint, String, String)>>{};
  final _hovering = <Object>{};
  final _hoverSerial = <Object, int>{};
  final _lastHover = <Object, DateTime>{};
  final _offers = <String, Future<bool>>{};
  final _id = _nonce(), _secret = _nonce();
  @visibleForTesting
  Future<void> get ready => _ensureStarted();
  HttpServer? _server;
  File? _file;
  Directory? _folder;
  Future<void>? _starting;
  Future<void>? _stopping;
  Timer? _markerExpiry;
  String? _markerDrag;
  int _requests = 0;

  VoidCallback register({
    required Object owner,
    required String? Function() scope,
    required Future<String?> Function(MovedTab) receive,
    WindowFilesReceiver? receiveFiles,
  }) {
    final registration = _Registration(scope, receive, receiveFiles);
    _registrations[owner] = registration;
    if (_supported) unawaited(_ensureStarted());
    return () {
      if (!identical(_registrations[owner], registration)) return;
      clear(owner);
      _hoverSerial.remove(owner);
      _lastHover.remove(owner);
      _registrations.remove(owner);
      if (_registrations.isEmpty) unawaited(_stop());
    };
  }

  Future<void> _ensureStarted() async {
    await _stopping;
    if (_server != null) return;
    await (_starting ??= _start());
  }

  @visibleForTesting
  Future<void> close() async {
    for (final owner in _registrations.keys.toList()) {
      clear(owner);
    }
    _registrations.clear();
    await _stop();
  }

  Future<void> _start() async {
    if (!_supported || _registrations.isEmpty) return;
    HttpServer? server;
    File? file;
    try {
      final folder = await _directory();
      await folder.create(recursive: true);
      if (!Platform.isWindows) {
        final mode = await Process.run('chmod', ['700', folder.path]);
        if (mode.exitCode != 0) return;
      }
      if (_registrations.isEmpty) return;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      file = File('${folder.path}/$_id.json');
      await file.create();
      if (!Platform.isWindows) {
        final mode = await Process.run('chmod', ['600', file.path]);
        if (mode.exitCode != 0) throw const FileSystemException();
      }
      await file.writeAsString(
        jsonEncode({'port': server.port, 'key': _secret}),
      );
      if (_registrations.isEmpty) {
        await server.close(force: true);
        await file.delete();
        return;
      }
      _folder = folder;
      _file = file;
      _server = server;
      server.listen((request) => unawaited(_handle(request)));
    } on Object {
      await server?.close(force: true);
      if (file != null && await file.exists()) await file.delete();
    }
  }

  Future<void> _stop() =>
      _stopping ??= _stopNow().whenComplete(() => _stopping = null);

  Future<void> _stopNow() async {
    await _starting;
    if (_registrations.isNotEmpty) return;
    _markerExpiry?.cancel();
    final server = _server, file = _file;
    _server = null;
    _file = null;
    await server?.close(force: true);
    try {
      await file?.delete();
    } on FileSystemException {
      // The process may already have removed its discovery entry.
    }
    _starting = null;
  }

  Future<List<_Endpoint>> _endpoints() async {
    await _ensureStarted();
    final folder = _folder;
    if (folder == null) return const [];
    final endpoints = <_Endpoint>[];
    try {
      await for (final entity in folder.list(followLinks: false).take(256)) {
        if (entity is! File ||
            entity.path == _file?.path ||
            !entity.path.endsWith('.json')) {
          continue;
        }
        try {
          if (await entity.length() > 256) continue;
          final data = jsonDecode(await entity.readAsString());
          if (data is! Map ||
              data.length != 2 ||
              data['port'] is! int ||
              data['key'] is! String) {
            continue;
          }
          final port = data['port'] as int, key = data['key'] as String;
          if (port > 0 &&
              port <= 65535 &&
              RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(key)) {
            endpoints.add(_Endpoint(port, key, entity));
          }
        } on Object {
          // A closing window can remove its entry while discovery runs.
        }
      }
    } on FileSystemException {
      return const [];
    }
    return endpoints;
  }

  Future<Map<String, dynamic>?> _post(
    _Endpoint endpoint,
    Map<String, Object?> data,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 250)
      ..findProxy = (_) => 'DIRECT';
    final challenge = _nonce();
    final body = {
      ...data,
      if (data['scope'] case final String scope)
        'scope': _scopeTag(endpoint.key, scope),
    };
    try {
      return await (() async {
        final request = await client.postUrl(
          Uri.http('127.0.0.1:${endpoint.port}', '/tab'),
        );
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${endpoint.key}',
        );
        request.headers.set('origin', _origin);
        request.headers.set(_challengeHeader, challenge);
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) return null;
        if (!_sameSecret(
          response.headers.value(_proofHeader) ?? '',
          _proof(endpoint.key, challenge),
        )) {
          // Not the window that wrote this entry: that one is gone and
          // another process has its port. Forget the entry.
          await _forget(endpoint);
          return null;
        }
        final bytes = await response.fold<List<int>>([], (all, chunk) {
          if (all.length + chunk.length > 1024) throw const FormatException();
          return all..addAll(chunk);
        });
        final decoded = jsonDecode(utf8.decode(bytes));
        return decoded is Map<String, dynamic> ? decoded : null;
      })().timeout(Duration(seconds: data['action'] == 'offer' ? 12 : 1));
    } on SocketException {
      // An abruptly terminated process cannot remove its own entry.
      await _forget(endpoint);
      return null;
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _forget(_Endpoint endpoint) async {
    try {
      await endpoint.file.delete();
    } on FileSystemException {
      /* Gone. */
    }
  }

  bool _inScope(_Registration registration, String tag) {
    final scope = registration.scope();
    return scope != null && _sameSecret(_scopeTag(_secret, scope), tag);
  }

  /// Screen coordinates are native desktop coordinates, so mixed DPI windows
  /// use the target's own scale and hit testing (including occlusion).
  Future<WindowTabReceiver?> destination(
    Object owner,
    Offset screenPoint,
  ) async {
    if (!_supported || !screenPoint.isFinite) return null;
    final registration = _registrations[owner],
        scope = _registrations[owner]?.scope();
    if (registration == null || scope == null) return null;
    final endpoints = await _endpoints();
    if (!identical(_registrations[owner], registration) ||
        registration.scope() != scope) {
      return null;
    }
    final message = <String, Object?>{
      'action': 'probe',
      'scope': scope,
      'drag': registration.id,
      'x': screenPoint.dx.round(),
      'y': screenPoint.dy.round(),
    };
    final replies = await Future.wait([
      for (final endpoint in endpoints) _post(endpoint, message),
    ]);
    if (!identical(_registrations[owner], registration) ||
        registration.scope() != scope) {
      for (final endpoint in endpoints) {
        unawaited(
          _post(endpoint, {
            'action': 'leave',
            'scope': scope,
            'drag': registration.id,
          }),
        );
      }
      return null;
    }
    _hovered[owner] = [
      for (final endpoint in endpoints) (endpoint, scope, registration.id),
    ];
    final index = replies.indexWhere((reply) => reply?['accepted'] == true);
    if (index < 0) return null;
    final endpoint = endpoints[index], offerId = _nonce();
    return (launch) async {
      if (!identical(_registrations[owner], registration) ||
          registration.scope() != scope) {
        return false;
      }
      final terminal = launch.terminal,
          desktop = launch.desktop,
          files = launch.files;
      if ([terminal, desktop, files].where((value) => value != null).length !=
          1) {
        return false;
      }
      final reply = await _post(endpoint, {
        ...message,
        'action': 'offer',
        'offer': offerId,
        'launch': files != null
            ? {'kind': 'files', 'request': files.toJson()}
            : {
                'kind': terminal != null ? 'terminal' : 'desktop',
                'port': terminal?.port ?? desktop!.port,
                'session': terminal?.sessionId ?? desktop!.sessionId,
                'capability': terminal?.capability ?? desktop!.capability,
              },
      });
      clear(owner);
      return reply?['accepted'] == true;
    };
  }

  Future<void> hover(Object owner, Offset? viewPosition) async {
    if (viewPosition == null) {
      clear(owner);
      return;
    }
    final now = DateTime.now(), last = _lastHover[owner];
    if (_hovering.contains(owner) ||
        last != null && now.difference(last).inMilliseconds < 80) {
      return;
    }
    _lastHover[owner] = now;
    _hovering.add(owner);
    final serial = _hoverSerial[owner] ?? 0;
    try {
      final point = await _geometry.screenPositionForTabDrop(viewPosition);
      if (point != null && serial == (_hoverSerial[owner] ?? 0)) {
        await destination(owner, point);
      }
      if (serial != (_hoverSerial[owner] ?? 0)) clear(owner);
    } finally {
      _hovering.remove(owner);
    }
  }

  void clear(Object owner) {
    _hoverSerial[owner] = (_hoverSerial[owner] ?? 0) + 1;
    for (final (endpoint, scope, drag)
        in _hovered.remove(owner) ?? const <(_Endpoint, String, String)>[]) {
      unawaited(
        _post(endpoint, {'action': 'leave', 'scope': scope, 'drag': drag}),
      );
    }
  }

  Future<void> _handle(HttpRequest request) async {
    _requests++;
    try {
      if (_requests > 16 ||
          request.method != 'POST' ||
          request.uri.path != '/tab' ||
          request.uri.hasQuery ||
          request.connectionInfo?.remoteAddress.isLoopback != true ||
          request.headers.value(HttpHeaders.hostHeader) !=
              '127.0.0.1:${_server?.port}' ||
          request.headers.value('origin') != _origin ||
          !_sameSecret(
            request.headers.value(HttpHeaders.authorizationHeader) ?? '',
            'Bearer $_secret',
          ) ||
          !_token.hasMatch(request.headers.value(_challengeHeader) ?? '')) {
        request.response.statusCode = HttpStatus.forbidden;
        return;
      }
      request.response.headers.set(
        _proofHeader,
        _proof(_secret, request.headers.value(_challengeHeader)!),
      );
      final bytes = await request
          .fold<List<int>>([], (all, chunk) {
            if (all.length + chunk.length > 8192) throw const FormatException();
            return all..addAll(chunk);
          })
          .timeout(const Duration(seconds: 2));
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map<String, dynamic> ||
          data['scope'] is! String ||
          data['drag'] is! String ||
          (data['drag'] as String).length != 43) {
        throw const FormatException();
      }
      if (data['action'] == 'leave' && data.length == 3) {
        if (_markerDrag == data['drag']) _clearMarkers();
        request.response.write('{"accepted":true}');
        return;
      }
      final x = data['x'], y = data['y'];
      if (x is! int || y is! int || x.abs() > 1000000 || y.abs() > 1000000) {
        throw const FormatException();
      }
      final point = Offset(x.toDouble(), y.toDouble());
      var accepted = false;
      if (data['action'] == 'probe' && data.length == 5) {
        accepted = await _probe(
          data['scope'] as String,
          data['drag'] as String,
          point,
        );
      } else if (data['action'] == 'offer' &&
          data.length == 7 &&
          data['offer'] is String &&
          RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(data['offer'] as String)) {
        // Retries of a committed offer must never create a second tab.
        final offer = data['offer'] as String;
        if (!_offers.containsKey(offer)) {
          if (_offers.length >= 128) _offers.remove(_offers.keys.first);
          _offers[offer] = _accept(data, point);
        }
        accepted = await _offers[offer]!;
      } else {
        throw const FormatException();
      }
      request.response.write(jsonEncode({'accepted': accepted}));
    } on Object {
      request.response.statusCode = HttpStatus.badRequest;
    } finally {
      _requests--;
      try {
        await request.response.close();
      } on Object {
        /* Peer left. */
      }
    }
  }

  Future<bool> _probe(String scope, String drag, Offset point) async {
    for (final entry in _registrations.entries.toList()) {
      if (!_inScope(entry.value, scope)) continue;
      final target = WindowTabMergeTarget.forOwner(entry.key);
      if (await target?.hitTest('__incoming_tab__', point) == null ||
          !identical(_registrations[entry.key], entry.value) ||
          !_inScope(entry.value, scope)) {
        continue;
      }
      _markerDrag = drag;
      _markerExpiry?.cancel();
      _markerExpiry = Timer(const Duration(milliseconds: 600), _clearMarkers);
      return true;
    }
    return false;
  }

  Future<bool> _accept(Map<String, dynamic> data, Offset point) async {
    final raw = data['launch'];
    if (raw is Map &&
        raw.length == 2 &&
        raw['kind'] == 'files' &&
        raw['request'] is Map) {
      final launch = FilesWindowLaunch.fromJson(
        Map<String, Object?>.from(raw['request'] as Map),
      );
      for (final entry in _registrations.entries.toList()) {
        final scope = data['scope'] as String;
        if (!_inScope(entry.value, scope) || entry.value.receiveFiles == null) {
          continue;
        }
        final target = WindowTabMergeTarget.forOwner(entry.key);
        final insert = await target?.prepare(point);
        if (insert == null ||
            !identical(_registrations[entry.key], entry.value) ||
            !_inScope(entry.value, scope)) {
          continue;
        }
        final deadline = DateTime.now().add(const Duration(seconds: 8));
        bool current() =>
            identical(_registrations[entry.key], entry.value) &&
            _inScope(entry.value, scope) &&
            DateTime.now().isBefore(deadline);
        final id = await entry.value.receiveFiles!(launch, current);
        if (id == null || !current()) return false;
        await insert(id);
        _clearMarkers();
        await _activate();
        return true;
      }
      return false;
    }
    if (raw is! Map ||
        raw.length != 4 ||
        raw['port'] is! int ||
        (raw['port'] as int) < 1 ||
        (raw['port'] as int) > 65535 ||
        raw['session'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(raw['session'] as String) ||
        raw['capability'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(raw['capability'] as String) ||
        !{'terminal', 'desktop'}.contains(raw['kind'])) {
      throw const FormatException();
    }
    for (final entry in _registrations.entries.toList()) {
      final scope = data['scope'] as String;
      if (!_inScope(entry.value, scope)) continue;
      final target = WindowTabMergeTarget.forOwner(entry.key);
      final insert = await target?.prepare(point);
      if (insert == null ||
          !identical(_registrations[entry.key], entry.value) ||
          !_inScope(entry.value, scope)) {
        continue;
      }
      final moved = MovedTab.start(
        terminal: raw['kind'] == 'terminal'
            ? LiveTerminalWindowLaunch(
                port: raw['port'] as int,
                sessionId: raw['session'] as String,
                capability: raw['capability'] as String,
              )
            : null,
        desktop: raw['kind'] == 'desktop'
            ? DesktopWindowLaunch(
                port: raw['port'] as int,
                sessionId: raw['session'] as String,
                capability: raw['capability'] as String,
                tab: true,
              )
            : null,
      )!;
      final id = await entry.value.receive(moved);
      if (id == null ||
          !identical(_registrations[entry.key], entry.value) ||
          !_inScope(entry.value, scope)) {
        return false;
      }
      await insert(id);
      _clearMarkers();
      await _activate();
      return true;
    }
    return false;
  }

  void _clearMarkers() {
    _markerExpiry?.cancel();
    _markerDrag = null;
    for (final owner in _registrations.keys) {
      WindowTabMergeTarget.forOwner(owner)?.clear();
    }
  }
}

class _Registration {
  _Registration(this.scope, this.receive, this.receiveFiles);
  final String? Function() scope;
  final Future<String?> Function(MovedTab) receive;
  final WindowFilesReceiver? receiveFiles;
  final id = _nonce();
}

class _Endpoint {
  const _Endpoint(this.port, this.key, this.file);
  final int port;
  final String key;
  final File file;
}
