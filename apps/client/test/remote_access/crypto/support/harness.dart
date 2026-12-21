// Test harness for the remote-access security core: in-memory devices,
// a HELLO pipe with interception, a scripted requester gate and fixed
// entropy. Shared by test/remote_access/crypto and test/remote_access/pin.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/crypto/jcs.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/crypto/codec.dart';
import 'package:aterm_client/remote_access/crypto/device_keys.dart';
import 'package:aterm_client/remote_access/crypto/grant_book.dart';
import 'package:aterm_client/remote_access/crypto/link_security.dart';
import 'package:aterm_client/remote_access/crypto/peer_key_pins.dart';
import 'package:aterm_client/remote_access/pin/pin_authority.dart';
import 'package:aterm_client/remote_access/pin/pin_store.dart';
import 'package:aterm_client/remote_access/pin/replay_guard.dart';
import 'package:aterm_client/remote_access/storage/scope.dart';
import 'package:aterm_client/remote_access/storage/scope_files.dart';
import 'package:sodium/sodium_sumo.dart';

const testAccountId = '00000000-0000-4000-8000-000000000001';
const testTargetId = '00000000-0000-4000-8000-000000000002';
const testRequesterId = '00000000-0000-4000-8000-000000000003';
const testServerSpace = 'test-space';

/// `count` bytes `start, start+1, …` (mod 256).
Uint8List fill(int start, [int count = 32]) =>
    Uint8List.fromList([for (var i = 0; i < count; i++) (start + i) & 0xff]);

String uuidN(int n) =>
    '00000000-0000-4000-8000-${n.toRadixString(16).padLeft(12, '0')}';

/// A mutable clock shared by the parties of a test.
final class TestClock {
  TestClock([DateTime? start]) : now = start ?? DateTime.utc(2026, 12, 4, 10);

  DateTime now;

  DateTime call() => now;

  void advance(Duration by) => now = now.add(by);
}

/// Entropy from queues; falls back to a counter pattern when a queue runs
/// dry so long tests never repeat a nonce by accident.
final class QueueEntropy implements RemoteHandshakeEntropy {
  QueueEntropy({
    List<Uint8List>? ephemeral,
    List<Uint8List>? nonces,
    List<Uint8List>? srp,
    int seed = 0,
  }) : _eph = [...?ephemeral],
       _nonces = [...?nonces],
       _srp = [...?srp],
       _counter = seed;

  final List<Uint8List> _eph;
  final List<Uint8List> _nonces;
  final List<Uint8List> _srp;
  int _counter;

  /// Every SRP private value handed out, in order.
  final List<Uint8List> srpIssued = [];

  Uint8List _next() {
    _counter++;
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = (_counter * 31 + i * 7 + (_counter >> 8)) & 0xff;
    }
    out[31] = _counter & 0xff;
    out[30] = (_counter >> 8) & 0xff;
    return out;
  }

  @override
  Uint8List ephemeralSecret() =>
      _eph.isNotEmpty ? Uint8List.fromList(_eph.removeAt(0)) : _next();

  @override
  Uint8List nonce() =>
      _nonces.isNotEmpty ? Uint8List.fromList(_nonces.removeAt(0)) : _next();

  @override
  Uint8List srpPrivate() {
    final value = _srp.isNotEmpty
        ? Uint8List.fromList(_srp.removeAt(0))
        : _next();
    srpIssued.add(Uint8List.fromList(value));
    return value;
  }
}

/// Deterministic random bytes from a queue, then a counter pattern.
final class QueueRandom {
  QueueRandom([List<Uint8List>? values]) : _values = [...?values];

  final List<Uint8List> _values;
  int _counter = 0;

  Uint8List call(int length) {
    if (_values.isNotEmpty && _values.first.length == length) {
      return Uint8List.fromList(_values.removeAt(0));
    }
    _counter++;
    return Uint8List.fromList([
      for (var i = 0; i < length; i++) (0x5a ^ (_counter * 13 + i)) & 0xff,
    ]);
  }
}

/// The account's device directory as `GET /api/v1/devices` returns it.
final class TestDirectory {
  final Map<String, Map<String, dynamic>> entries = {};
  int reads = 0;
  bool failing = false;

  void put(
    String deviceId,
    Uint8List publicKey, {
    String platform = 'linux',
    String name = 'Device',
    String status = 'active',
  }) {
    entries[deviceId] = {
      'device_id': deviceId,
      'name': name,
      'signing_public_key': RemoteCodec.b64u(publicKey),
      'status': status,
      'activity': {'platform': platform, 'device_name': name},
    };
  }

  Future<List<Map<String, dynamic>>> call() async {
    reads++;
    if (failing) throw StateError('directory unavailable');
    return [for (final e in entries.values) Map<String, dynamic>.from(e)];
  }
}

/// Target-side requester policy (C2's settings.json in production).
final class TestGate implements RemoteRequesterGate {
  final Map<String, RemoteRequesterDecision> decisions = {};
  final List<RemoteAllowRequest> remembered = [];
  final List<RemoteAllowRequest> asked = [];

  /// Answer for [approve]; a completer lets a test hold the answer.
  bool? answer = true;
  Completer<bool?>? hold;

  @override
  Future<RemoteRequesterDecision> decision(String deviceId) async =>
      decisions[deviceId] ?? RemoteRequesterDecision.unknown;

  @override
  Future<bool?> approve(RemoteAllowRequest request) async {
    asked.add(request);
    final value = hold != null ? await hold!.future : answer;
    if (value == true) {
      decisions[request.deviceId] = RemoteRequesterDecision.allowed;
    } else if (value == false) {
      decisions[request.deviceId] = RemoteRequesterDecision.denied;
    }
    return value;
  }

  @override
  Future<void> remember(RemoteAllowRequest request) async =>
      remembered.add(request);

  /// Full authentications: device -> (epoch, generation).
  final Map<String, (int, int)> previewTrust = {};

  @override
  Future<bool> previewTrusted(
    String deviceId, {
    required int epoch,
    required int generation,
  }) async =>
      decisions[deviceId] != RemoteRequesterDecision.denied &&
      previewTrust[deviceId] == (epoch, generation);

  @override
  Future<void> trustPreview(
    String deviceId, {
    required int epoch,
    required int generation,
  }) async => previewTrust[deviceId] = (epoch, generation);
}

/// One device with its security engine over in-memory scope files.
final class TestDevice {
  TestDevice._({
    required this.sodium,
    required this.deviceId,
    required this.platform,
    required this.seed,
    required this.clock,
    required this.directory,
    required this.store,
    required this.secrets,
    required this.entropy,
    required this.random,
    required this.instanceId,
    required this.grantRandom,
    required this.approvalTimeout,
    this.accountId = testAccountId,
  }) {
    signer = SeededRemoteSigner(sodium, deviceId, seed);
    final scope = RemoteAccessScope(
      serverSpaceId: testServerSpace,
      accountId: accountId,
      deviceId: deviceId,
    );
    files = MemoryRemoteScopeFiles(store);
    pins = RemotePeerKeyPins(
      files: files,
      selfDeviceId: deviceId,
      sodium: sodium,
      clock: clock.call,
    );
    pinStore = RemotePinStore(
      files: files,
      scope: scope,
      secrets: secrets,
      sodium: sodium,
    );
    authority = RemotePinAuthorityImpl(
      sodium: sodium,
      store: pinStore,
      accountId: accountId,
      clock: clock.call,
      randomBytes: random.call,
    );
    guard = RemoteReplayGuard(
      store: pinStore,
      instanceId: instanceId,
      clock: clock.call,
    );
    grants = RemoteGrantBookImpl(
      clock: clock.call,
      randomBytes: grantRandom.call,
    );
    security = RemoteLinkSecurityImpl(
      sodium: sodium,
      signer: signer,
      accountId: accountId,
      peerPins: pins,
      accountDevices: directory.call,
      pinAuthority: authority,
      replayGuard: guard,
      grants: grants,
      revocationEpoch: () async => epoch,
      clock: clock.call,
      entropy: entropy,
      approvalTimeout: approvalTimeout,
      rejectGrace: const Duration(seconds: 2),
    );
    directory.put(deviceId, signer.publicKey, platform: platform, name: name);
  }

  factory TestDevice({
    required SodiumSumo sodium,
    required String deviceId,
    required Uint8List seed,
    required TestClock clock,
    required TestDirectory directory,
    String platform = 'linux',
    String accountId = testAccountId,
    MemoryRemoteScopeStore? store,
    MemoryRemoteDeviceSecrets? secrets,
    QueueEntropy? entropy,
    QueueRandom? random,
    QueueRandom? grantRandom,
    String instanceId = 'instance-1',
    Duration approvalTimeout = const Duration(seconds: 60),
  }) => TestDevice._(
    sodium: sodium,
    deviceId: deviceId,
    platform: platform,
    seed: seed,
    clock: clock,
    directory: directory,
    store: store ?? MemoryRemoteScopeStore(),
    secrets: secrets ?? MemoryRemoteDeviceSecrets(),
    entropy: entropy ?? QueueEntropy(seed: seed[0] * 1000),
    random: random ?? QueueRandom(),
    grantRandom: grantRandom ?? QueueRandom(),
    instanceId: instanceId,
    accountId: accountId,
    approvalTimeout: approvalTimeout,
  );

  final SodiumSumo sodium;
  final String deviceId;
  final String platform;
  final Uint8List seed;
  final TestClock clock;
  final TestDirectory directory;
  final MemoryRemoteScopeStore store;
  final MemoryRemoteDeviceSecrets secrets;
  final QueueEntropy entropy;
  final QueueRandom random;
  final QueueRandom grantRandom;
  final String instanceId;
  final String accountId;
  final Duration approvalTimeout;
  int epoch = 0;

  String get name => 'Device ${deviceId.substring(deviceId.length - 2)}';

  late final SeededRemoteSigner signer;
  late final MemoryRemoteScopeFiles files;
  late final RemotePeerKeyPins pins;
  late final RemotePinStore pinStore;
  late final RemotePinAuthorityImpl authority;
  late final RemoteReplayGuard guard;
  late final RemoteGrantBookImpl grants;
  late final RemoteLinkSecurityImpl security;

  void dispose() {
    security.dispose();
    authority.dispose();
    grants.dispose();
    signer.dispose();
  }
}

/// One direction-tagged HELLO body seen on the pipe.
typedef PipeRecord = ({bool fromRequester, Uint8List body});

/// A link's HELLO channel between two engines, recording every body and
/// letting a test rewrite or drop bodies in flight.
final class HelloPipe {
  HelloPipe() {
    requester = PipeEnd._(this, true);
    target = PipeEnd._(this, false);
  }

  late final PipeEnd requester;
  late final PipeEnd target;
  final List<PipeRecord> log = [];

  /// Returns the body to deliver (possibly changed), or null to drop it.
  Uint8List? Function(Uint8List body, bool fromRequester, int index)? intercept;
  int _index = 0;

  void _deliver(PipeEnd from, Uint8List body) {
    final index = _index++;
    final delivered = intercept == null
        ? body
        : intercept!(body, from.isRequester, index);
    if (delivered == null) return;
    log.add((fromRequester: from.isRequester, body: delivered));
    (from.isRequester ? target : requester)._push(delivered);
  }

  void close() {
    requester._close();
    target._close();
  }

  List<String> get messages => [
    for (final record in log)
      '${record.fromRequester ? 'R' : 'T'}:${jsonDecode(utf8.decode(record.body))['msg']}',
  ];
}

final class PipeEnd implements RemoteHandshakeTransport {
  PipeEnd._(this._pipe, this.isRequester);

  final HelloPipe _pipe;
  final bool isRequester;
  final List<Uint8List> _inbox = [];
  final List<Completer<Uint8List>> _waiters = [];
  bool _closed = false;

  void _push(Uint8List body) {
    if (_closed) return;
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete(body);
    } else {
      _inbox.add(body);
    }
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    for (final waiter in _waiters) {
      waiter.completeError(
        const RemoteAccessException(RemoteErrorCode.linkClosed),
      );
    }
    _waiters.clear();
  }

  @override
  Future<Uint8List> receiveHello() {
    if (_inbox.isNotEmpty) return Future.value(_inbox.removeAt(0));
    if (_closed) {
      return Future.error(
        const RemoteAccessException(RemoteErrorCode.linkClosed),
      );
    }
    final waiter = Completer<Uint8List>();
    _waiters.add(waiter);
    return waiter.future;
  }

  @override
  void sendHello(Uint8List body) {
    if (_closed) {
      throw const RemoteAccessException(RemoteErrorCode.linkClosed);
    }
    _pipe._deliver(this, Uint8List.fromList(body));
  }
}

/// Outcome of one side of a link.
final class SideResult {
  SideResult(this.link, this.error);

  final RemoteSecuredLink? link;
  final Object? error;

  String? get code => error is RemoteAccessException
      ? (error! as RemoteAccessException).code
      : null;

  RemoteAccessException get exception => error! as RemoteAccessException;

  @override
  String toString() => link != null ? 'ok(${link!.auth})' : 'error($error)';
}

final class LinkResult {
  LinkResult(this.requester, this.target, this.pipe);

  final SideResult requester;
  final SideResult target;
  final HelloPipe pipe;
}

/// Prompt answers for the requester, recording every request.
final class TestPrompt {
  TestPrompt({this.pins = const [], this.confirm = true});

  /// PINs returned in order for `pin` prompts (null cancels).
  List<String?> pins;
  bool confirm;
  final List<RemotePinRequest> requests = [];

  /// Runs before a `pin` prompt is answered (simulates other activity).
  Future<void> Function(RemotePinRequest request)? beforePin;
  int _pinIndex = 0;

  Future<String?> call(RemotePinRequest request) async {
    requests.add(request);
    switch (request.kind) {
      case RemotePromptKind.pin:
        await beforePin?.call(request);
        if (_pinIndex >= pins.length) return null;
        return pins[_pinIndex++];
      case RemotePromptKind.unverifiedDevice:
      case RemotePromptKind.pinTurnedOff:
        return confirm ? 'yes' : null;
      case RemotePromptKind.awaitingApproval:
        return null;
    }
  }

  List<RemotePromptKind> get kinds => [for (final r in requests) r.kind];
}

/// Runs a requester and a target engine against each other over [pipe].
Future<LinkResult> runLink({
  required TestDevice requester,
  required TestDevice target,
  required TestGate gate,
  String? linkId,
  HelloPipe? pipe,
  TestPrompt? prompt,
  bool advertPinRequired = false,
  String? requesterLinkId,
  String? peerInstanceId,
  bool preview = false,
}) async {
  final link = pipe ?? HelloPipe();
  final id = linkId ?? uuidN(0x100 + _linkCounter++);
  Future<SideResult> side(Future<RemoteSecuredLink> run) async {
    try {
      return SideResult(await run, null);
    } on Object catch (error) {
      return SideResult(null, error);
    } finally {
      // A real link closes when either side gives up.
      scheduleMicrotask(link.close);
    }
  }

  final targetRun = side(
    target.security.target(
      context: RemoteLinkContext(
        linkId: id,
        accountId: target.accountId,
        selfDeviceId: target.deviceId,
        selfPlatform: target.platform,
        peerDeviceId: requester.deviceId,
      ),
      transport: link.target,
      gate: gate,
    ),
  );
  final requesterRun = side(
    requester.security.requester(
      context: RemoteLinkContext(
        linkId: requesterLinkId ?? id,
        accountId: requester.accountId,
        selfDeviceId: requester.deviceId,
        selfPlatform: requester.platform,
        peerDeviceId: target.deviceId,
        peerInstanceId: peerInstanceId,
        preview: preview,
      ),
      transport: link.requester,
      expectation: RemotePeerExpectation(
        peerName: target.name,
        advertPinRequired: advertPinRequired,
      ),
      pinPrompt: prompt?.call,
    ),
  );
  final results = await Future.wait([requesterRun, targetRun]);
  return LinkResult(results[0], results[1], link);
}

int _linkCounter = 0;

/// Decodes a HELLO body.
Map<String, Object?> helloJson(Uint8List body) =>
    Map<String, Object?>.from(jsonDecode(utf8.decode(body)) as Map);

/// Re-encodes a HELLO object in JCS.
Uint8List helloBytes(Map<String, Object?> json) =>
    Uint8List.fromList(utf8.encode(canonicalJson(json)));

/// Delivers the requester's grant CTRL as C2 would after a full handshake.
void deliverGrant(LinkResult result) {
  final target = result.target.link!;
  final accept = result.requester.link!.acceptGrant;
  accept?.call({
    't': 'grant',
    'grant_id': target.grantId,
    'expires_at': RemoteCodec.timestamp(target.grantExpiresAt!),
    'idle_ttl': 1800,
  });
}
