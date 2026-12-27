import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../api/api_client.dart';
import '../platform/device_name.dart';

typedef ActivitySession = ({ApiClient client, AuthSession auth});

/// Reports the current device while the Remote Access control socket is
/// offline. A rename is always sent, after any in-flight heartbeat.
class DeviceActivity {
  DeviceActivity({
    required this.current,
    required this.controlAuthenticated,
    required this.deviceName,
    required this.refreshSession,
    this.payload = deviceActivityPayload,
  });

  final ActivitySession? Function() current;
  final bool Function() controlAuthenticated;
  final String? Function() deviceName;
  final Future<bool> Function() refreshSession;
  final Future<Map<String, Object?>> Function() payload;

  Timer? _timer;
  ApiClient? _client;
  Future<void>? _pending;
  String? _lastName;
  int _generation = 0;

  Future<void>? get pending => _pending;

  void start() {
    final live = current();
    if (live == null) {
      stop();
      return;
    }
    if (identical(_client, live.client)) return;
    stop();
    _client = live.client;
    _enqueue();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _enqueue());
  }

  void nameChanged() {
    final name = deviceName();
    final previous = _lastName;
    _lastName = name;
    if (previous != null && name != null && name != previous) {
      _enqueue(rename: true);
    }
  }

  void _enqueue({bool rename = false}) {
    final previous = _pending;
    if (_client == null || (previous != null && !rename)) return;
    final live = current();
    if (live == null || !identical(_client, live.client)) {
      stop();
      return;
    }
    final generation = _generation;
    final flight = _report(live, generation, rename ? previous : null, rename);
    _pending = flight;
    unawaited(
      flight.whenComplete(() {
        if (identical(_pending, flight)) _pending = null;
      }),
    );
  }

  Future<void> _report(
    ActivitySession live,
    int generation,
    Future<void>? previous,
    bool rename,
  ) async {
    bool valid() {
      final now = current();
      return generation == _generation &&
          identical(now?.client, live.client) &&
          identical(now?.auth, live.auth);
    }

    try {
      if (previous != null) await previous;
      if (!valid() || (!rename && controlAuthenticated())) return;
      final reported = await payload();
      if (!valid()) return;
      final name = kIsWeb ? null : deviceName();
      await live.client.reportDeviceActivity({
        ...reported,
        'device_name': ?name,
      });
    } on ApiException catch (e) {
      if (valid() && e.rejectsSession) {
        // Ordinary token expiry uses the same coordinated refresh as sync.
        try {
          await refreshSession();
        } catch (_) {
          // Best effort. A later heartbeat can retry.
        }
      }
    } catch (_) {
      // A network failure must not prevent the user opening the device list.
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _client = null;
    _pending = null;
  }
}
