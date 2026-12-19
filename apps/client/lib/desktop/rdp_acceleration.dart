import 'package:flutter/foundation.dart';

import '../storage/rdp_acceleration_stub.dart'
    if (dart.library.io) '../storage/rdp_acceleration_io.dart'
    as store;

/// Freeze the effective value before any connections start. Only a fresh
/// application process should pick up changes to the device preference.
class RdpAcceleration extends ChangeNotifier {
  RdpAcceleration(this._read, this._write);

  static final instance = RdpAcceleration(store.read, store.write);
  static bool get supported => store.supported;
  final Future<bool> Function() _read;
  final Future<void> Function(bool) _write;

  bool _active = true;
  bool get active => _active;
  bool _selected = true;
  bool get selected => _selected;
  bool _saving = false;
  bool get saving => _saving;
  bool _failed = false;
  bool get failed => _failed;

  late final Future<void> initialized = _load();

  Future<void> _load() async {
    try {
      _active = _selected = await _read().timeout(const Duration(seconds: 2));
    } on Exception {
      // An unavailable preferences directory must not block startup.
    }
  }

  Future<void> save(bool value) async {
    if (_saving || value == _selected) return;
    _saving = true;
    _failed = false;
    notifyListeners();
    try {
      await _write(value);
      _selected = value;
    } on Exception {
      _failed = true;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }
}
