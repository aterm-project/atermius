import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/desktop/desktop_display.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/direct/adb/identity.dart';
import 'package:aterm_client/desktop/direct/adb/mirror.dart';
import 'package:aterm_client/desktop/direct/adb/wire.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/quick_connect.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/remote_access/attach/remote_session_host_protocol.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:dartssh2/dartssh2.dart' show SSHSocket;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';

import 'support/l10n_fixture.dart';

// Finite protocol bytes only. Split every header across stream boundaries.
class _Bytes implements SSHSocket {
  _Bytes(List<int> data)
    : stream = Stream.fromIterable([
        for (int i = 0; i < data.length; i += 3)
          Uint8List.fromList(data.sublist(i, (i + 3).clamp(0, data.length))),
      ]) {
    _output.stream.listen(sent.add);
  }
  final _output = StreamController<List<int>>(sync: true);
  final sent = <List<int>>[];
  @override
  final Stream<Uint8List> stream;
  @override
  StreamSink<List<int>> get sink => _output.sink;
  @override
  Future<void> get done => _output.done;
  @override
  Future<void> close() => _output.close();
  @override
  void destroy() {
    unawaited(close());
  }

  @override
  Future<void> flush() async {}
}

Uint8List _packet(String command, int a, int b, [List<int> data = const []]) {
  final raw = Uint8List(24 + data.length);
  raw.setRange(0, 4, ascii.encode(command));
  final h = ByteData.sublistView(raw);
  h.setUint32(4, a, Endian.little);
  h.setUint32(8, b, Endian.little);
  h.setUint32(12, data.length, Endian.little);
  h.setUint32(16, data.fold<int>(0, (a, b) => a + b), Endian.little);
  h.setUint32(20, 0xffffffff - h.getUint32(0, Endian.little), Endian.little);
  raw.setRange(24, raw.length, data);
  return raw;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');

  test(
    'ADB endpoint round trips as a desktop and cannot inherit passwords',
    () {
      const host = HostRecord(
        id: 'h',
        name: 'phone',
        address: 'android.example',
        protocol: HostProtocol.adb,
      );
      expect(host.port, 5555);
      expect(host.validate(), isNull);
      expect(host.protocol.isTerminal, isFalse);
      expect(host.protocol.acceptsLogin, isFalse);
      expect(DesktopSession.supportsDirect(HostProtocol.adb), isTrue);
      expect(HostRecord.fromJson(host.toJson()).protocol, HostProtocol.adb);
      expect(mcpHostProtocols, contains('adb'));
      expect(
        remoteSessionProtocolOfHost(host.protocol),
        RemoteSessionProtocol.adb,
      );
      expect(
        hostProtocolOfRemoteSession(RemoteSessionProtocol.adb),
        HostProtocol.adb,
      );
      expect(host.copyWith(username: 'root').validate(), isNotNull);
      expect(
        host
            .copyWith(
              login: const HostLogin(
                kind: AuthKind.password,
                password: 'not-saved',
              ),
            )
            .validate(),
        isNotNull,
      );
      expect(host.copyWith(credentialId: 'key').validate(), isNotNull);
      final multi = host.withEndpoint(
        const HostEndpoint(protocol: HostProtocol.ssh, username: 'dev'),
      );
      expect(multi.forProtocol(HostProtocol.ssh).port, 22);
      expect(multi.forProtocol(HostProtocol.adb).username, isEmpty);
      expect(multi.withoutProtocol(HostProtocol.ssh).protocols, [
        HostProtocol.adb,
      ]);
    },
  );

  test(
    'ADB cards and screen readers use the protocol instead of an empty user',
    () {
      const phone = HostRecord(
        id: 'a',
        name: 'Phone',
        address: '2001:db8::4',
        protocol: HostProtocol.adb,
      );
      expect(phone.endpointLabel, 'ADB · [2001:db8::4]:5555');
      expect(
        currentL10n.hostCardLabel(phone.name, phone.endpointLabel, ''),
        'Host: Phone; ADB · [2001:db8::4]:5555',
      );
      final ssh = phone
          .withEndpoint(
            const HostEndpoint(
              protocol: HostProtocol.ssh,
              username: 'developer',
            ),
          )
          .forProtocol(HostProtocol.ssh);
      expect(ssh.endpointLabel, 'developer@[2001:db8::4]:22');
    },
  );

  test(
    'ADB quick connections have no username and match by address and port',
    () {
      final request = QuickConnectRequest.parse('adb phone.example')!;
      expect(request.protocol, HostProtocol.adb);
      expect(request.port, 5555);
      expect(
        QuickConnectRequest.parse('adb connect phone.example:5557')!.port,
        5557,
      );
      expect(request.draft('test').validate(), isNull);
      expect(QuickConnectRequest.parse('adb [2001:db8::1]:5558')!.port, 5558);
      expect(
        () => QuickConnectRequest.parse('adb root@phone.example'),
        throwsFormatException,
      );
      expect(
        () => QuickConnectRequest.parse('adb phone.example:5555 -p 5556'),
        throwsFormatException,
      );
    },
  );

  test(
    'identity is an Android public key and signs the supplied ADB digest once',
    () {
      final encoded = AdbIdentity.generate(null);
      final key = AdbIdentity.decode(encoded);
      final pub = key.publicBytes;
      expect(pub.length, 524);
      final view = ByteData.sublistView(pub);
      expect(view.getUint32(0, Endian.little), 64);
      expect(view.getUint32(520, Endian.little), 65537);
      expect(key.fingerprint.split(':'), hasLength(16));
      var modulus = BigInt.zero;
      for (int i = 263; i >= 8; i--) {
        modulus = (modulus << 8) + BigInt.from(pub[i]);
      }
      final verifier = RSASigner(SHA1Digest(), '06052b0e03021a')
        ..init(
          false,
          PublicKeyParameter<RSAPublicKey>(
            RSAPublicKey(modulus, BigInt.from(65537)),
          ),
        );
      final msg = Uint8List.fromList(
        utf8.encode('ADB handshake interoperability'),
      );
      final token = Uint8List.fromList(crypto.sha1.convert(msg).bytes);
      final sig = key.signToken(token);
      expect(verifier.verifySignature(msg, RSASignature(sig)), isTrue);
      expect(() => key.signToken(Uint8List(21)), throwsFormatException);
      expect(() => AdbIdentity.decode('[]'), throwsFormatException);
    },
  );

  test('concurrent ADB identity loads finish, reuse storage and recover from errors', () async {
    final values = <String, String>{};
    FlutterSecureStorage.setMockInitialValues(values);
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
    const scope = 'test/account/device/phone';
    const limit = Duration(seconds: 10);
    final first = AdbIdentity.load(scope);
    expect(AdbIdentity.load(scope), same(first));
    final key = await first.timeout(limit);
    expect(values, hasLength(1));
    final stored = values.entries.single;
    final next = AdbIdentity.load(scope);
    expect(next, isNot(same(first)));
    expect((await next.timeout(limit)).publicBytes, key.publicBytes);

    values[stored.key] = 'invalid';
    await expectLater(AdbIdentity.load(scope).timeout(limit), throwsStateError);
    values[stored.key] = stored.value;
    expect(
      (await AdbIdentity.load(scope).timeout(limit)).publicBytes,
      key.publicBytes,
    );
  });

  test(
    'a new ADB identity answers challenges and waits for device approval',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      final stream = _Bytes([
        ..._packet('AUTH', 1, 0, Uint8List(20)),
        ..._packet('AUTH', 1, 0, List.filled(20, 1)),
        ..._packet('CLSE', 0, 0),
      ]);
      final wire = AdbWire(stream);
      addTearDown(wire.close);
      final notices = <String>[];
      await expectLater(
        wire
            .open(
              identity: () => AdbIdentity.load('new-android'),
              onApproval: notices.add,
              bundle: Uint8List(1),
            )
            .timeout(const Duration(seconds: 10)),
        throwsFormatException,
      );
      final key = await AdbIdentity.load('new-android');
      expect(notices, [key.fingerprint]);
      expect(stream.sent.map((packet) => ascii.decode(packet.sublist(0, 4))), [
        'CNXN',
        'AUTH',
        'AUTH',
      ]);
      expect(stream.sent[1][4], 2);
      expect(stream.sent[1].sublist(24), key.signToken(Uint8List(20)));
      expect(stream.sent[2][4], 3);
      expect(
        ascii.decode(stream.sent[2].sublist(24)),
        '${base64Encode(key.publicBytes)} Atermius@client\x00',
      );
    },
  );

  test(
    'embedded helper is the sole exec service and all chunks are acknowledged',
    () async {
      final bytes = await rootBundle.load('assets/adb/mirror.jar');
      final bundle = Uint8List.sublistView(bytes);
      expect(bundle.take(2), [80, 75]);
      final stream = _Bytes([
        ..._packet('CNXN', 0x01000001, 4096, ascii.encode('device::\x00')),
        ..._packet('OKAY', 17, 1),
        for (int i = 0; i < bundle.length; i += 4096) ..._packet('OKAY', 17, 1),
        ..._packet('WRTE', 17, 1, [1, 2, 3]),
        ..._packet('WRTE', 17, 1, [4, 5]),
      ]);
      final wire = AdbWire(stream);
      addTearDown(wire.close);
      await wire.open(
        identity: () => throw StateError('unexpected auth'),
        onApproval: (_) => fail('unexpected approval'),
        bundle: bundle,
      );
      expect(
        utf8.decode(stream.sent[1].sublist(24)),
        '${adbMirrorService(bundle)}\x00',
      );
      expect(stream.sent.skip(2).expand((packet) => packet.skip(24)), bundle);
      expect(await wire.read(4), [1, 2, 3, 4]);
      expect(await wire.read(1), [5]);
      expect(ascii.decode(stream.sent.last.take(4).toList()), 'OKAY');
    },
  );

  test('unknown or malformed handshakes never open a display', () async {
    for (final packet in [
      _packet('AUTH', 1, 0, [1, 2]),
      _packet('CNXN', 0x01000001, 4096, ascii.encode('bootloader::')),
      _packet('CNXN', 0x01000001, 4096)..[20] ^= 1,
      _packet('CNXN', 0x01000001, 4096)..[15] = 1,
      _packet('STLS', 1, 0),
    ]) {
      final stream = _Bytes(packet);
      final wire = AdbWire(stream);
      await expectLater(
        wire.open(
          identity: () => throw StateError('not requested'),
          onApproval: (_) => fail('unexpected approval'),
          bundle: Uint8List(1),
        ),
        throwsA(anyOf(isFormatException, isStateError)),
      );
      expect(stream.sent, hasLength(1));
      wire.close();
    }
  });

  test(
    'Android tree is bounded and carries no extra fields or edit values',
    () {
      const row = {
        'id': 0,
        'parent': -1,
        'name': '设置',
        'role': 'Button',
        'clickable': true,
        'x': 100,
        'y': 70,
      };
      AndroidTree read(Map v) =>
          AndroidTree.parse(utf8.encode(jsonEncode([v])), 200, 100, 100, 50);
      final scaled = read({...row, 'extra': 'ignored'}).rows.single;
      expect(scaled, {...row, 'x': 50, 'y': 35});
      for (final invalid in [
        {'name': 'text', 'role': 'EditText'},
        {'parent': 0},
        {'x': 200},
        {'y': -1},
        {'clickable': 'yes'},
      ]) {
        expect(() => read({...row, ...invalid}), throwsFormatException);
      }
    },
  );

  test(
    'Android rasters are decoded once and mirrored as BGRA only when requested',
    () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      final jpeg = base64Decode(
        '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAACAAQDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAb/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABgf/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCLAGVxf//Z',
      );
      final frame = DesktopFrame.jpeg(4, 2, jpeg);
      expect(
        await display.jpegFrame(
          frame,
          current: () => true,
          mirror: () => false,
        ),
        isNull,
      );
      expect(display.frameRevision, 1);
      final raw = await display.jpegFrame(
        frame,
        current: () => true,
        mirror: () => true,
      );
      expect(raw!.bgra.length, 32);
      expect(raw.bgra[2], greaterThan(220));
      expect(raw.bgra[0], lessThan(20));
      expect(raw.bgra[3], 255);
      expect(
        await display.jpegFrame(
          frame,
          current: () => false,
          mirror: () => true,
        ),
        isNull,
      );
      expect(display.frameRevision, 2);
      await expectLater(
        display.jpegFrame(
          DesktopFrame.jpeg(4, 3, jpeg),
          current: () => true,
          mirror: () => false,
        ),
        throwsFormatException,
      );
    },
  );
}
