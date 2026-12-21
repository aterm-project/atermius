// Requester authorization on the target (design §7.13, I32): the persisted
// allow/deny/known list in settings.json and the Allow/Deny prompt (60 s, one
// open prompt per requester, refused when there is no UI).
import 'dart:async';

import 'package:clock/clock.dart';

import '../contracts.dart';
import 'settings_store.dart';

typedef RemoteSettingsReader = Future<RemoteSettingsData> Function();
typedef RemoteSettingsUpdater = Future<RemoteSettingsData> Function(
  RemoteSettingsData Function(RemoteSettingsData current) change,
);

class RemoteRequesterPolicy implements RemoteRequesterGate {
  RemoteRequesterPolicy({
    required RemoteSettingsReader read,
    required RemoteSettingsUpdater update,
    required Future<bool?> Function(RemoteAllowRequest request) prompt,
    this.timeout = const Duration(seconds: 60),
    this.onDecided,
  }) : _read = read,
       _update = update,
       _prompt = prompt;

  final RemoteSettingsReader _read;
  final RemoteSettingsUpdater _update;
  final Future<bool?> Function(RemoteAllowRequest request) _prompt;
  final Duration timeout;

  /// Called after the user allowed (true) or denied (false) a requester.
  final void Function(String deviceId, bool allowed)? onDecided;

  final Map<String, Future<bool?>> _open = {};

  /// Number of approval prompts currently shown.
  int get openPrompts => _open.length;

  @override
  Future<RemoteRequesterDecision> decision(String deviceId) async {
    final record = (await _read()).requesters[deviceId];
    return switch (record?.state) {
      RemoteRequesterStateName.denied => RemoteRequesterDecision.denied,
      RemoteRequesterStateName.allowed => RemoteRequesterDecision.allowed,
      _ => RemoteRequesterDecision.unknown,
    };
  }

  @override
  Future<bool?> approve(RemoteAllowRequest request) {
    // Others for the same requester wait for the open prompt and share its
    // answer.
    final open = _open[request.deviceId];
    if (open != null) return open;
    final future = _ask(request);
    _open[request.deviceId] = future;
    return future.whenComplete(() => _open.remove(request.deviceId));
  }

  Future<bool?> _ask(RemoteAllowRequest request) async {
    bool? answer;
    try {
      // Re-wrapped so a prompt future of a narrower type (or a prompt that
      // throws synchronously) cannot escape the timeout.
      final pending = _prompt(request).then<bool?>((value) => value);
      answer = await pending.timeout(timeout, onTimeout: () => null);
    } on Object {
      answer = null;
    }
    if (answer == null) return null;
    await _decide(request, answer);
    onDecided?.call(request.deviceId, answer);
    return answer;
  }

  Future<void> _decide(RemoteAllowRequest request, bool allowed) => _update((
    current,
  ) {
    final previous = current.requesters[request.deviceId];
    final record = RemoteRequesterRecord(
      state: allowed
          ? RemoteRequesterStateName.allowed
          : RemoteRequesterStateName.denied,
      name: _clip(request.deviceName, previous?.name),
      platform: request.platform,
      keyFingerprint: request.keyFingerprint,
      decidedAt: _now(),
    );
    return current.copyWith(
      requesters: _bounded({...current.requesters, request.deviceId: record}),
    );
  });

  @override
  Future<void> remember(RemoteAllowRequest request) => _update((current) {
    final previous = current.requesters[request.deviceId];
    final record = previous == null
        ? RemoteRequesterRecord(
            state: RemoteRequesterStateName.known,
            name: _clip(request.deviceName, null),
            platform: request.platform,
            keyFingerprint: request.keyFingerprint,
          )
        : previous.copyWith(
            name: _clip(request.deviceName, previous.name),
            platform: request.platform,
            keyFingerprint: request.keyFingerprint,
          );
    if (record == previous) return current;
    return current.copyWith(
      requesters: _bounded({...current.requesters, request.deviceId: record}),
    );
  });

  @override
  Future<bool> previewTrusted(
    String deviceId, {
    required int epoch,
    required int generation,
  }) async =>
      (await _read()).requesters[deviceId]?.previewTrusted(epoch, generation) ??
      false;

  @override
  Future<void> trustPreview(
    String deviceId, {
    required int epoch,
    required int generation,
  }) => _update((current) {
    final previous = current.requesters[deviceId];
    // A denied device is never trusted; an unknown one is remembered first
    // by the handshake, so a missing record means it was dropped meanwhile.
    if (previous == null ||
        previous.state == RemoteRequesterStateName.denied ||
        previous.previewTrusted(epoch, generation)) {
      return current;
    }
    return current.copyWith(
      requesters: {
        ...current.requesters,
        deviceId: previous.copyWith(
          previewEpoch: epoch,
          previewGeneration: generation,
        ),
      },
    );
  });

  static String _clip(String name, String? fallback) {
    final cleaned = String.fromCharCodes(
      name.runes.where((rune) => rune >= 32 && (rune < 127 || rune > 159)),
    ).trim();
    if (cleaned.isEmpty) return fallback ?? '';
    return cleaned.length <= 120 ? cleaned : cleaned.substring(0, 120);
  }

  static String _now() => clock.now().toUtc().toIso8601String();

  /// Keeps the list within [RemoteSettingsData.maxRequesters]; `known`
  /// entries without a decision go first.
  static Map<String, RemoteRequesterRecord> _bounded(
    Map<String, RemoteRequesterRecord> value,
  ) {
    if (value.length <= RemoteSettingsData.maxRequesters) return value;
    final result = Map<String, RemoteRequesterRecord>.of(value);
    for (final entry in value.entries) {
      if (result.length <= RemoteSettingsData.maxRequesters) break;
      if (entry.value.state == RemoteRequesterStateName.known) {
        result.remove(entry.key);
      }
    }
    return result;
  }
}
