import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/remote_egress_socket.dart';
import 'package:aterm_client/remote_access/egress/source_dispatch_transport.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:flutter_test/flutter_test.dart';

import '../remote_access/attach/support/attach_fakes.dart' show TestChannel;
import '../remote_access/egress/support/egress_fakes.dart'
    show FakeSourceRequester;

void main() {
  const id = '22222222-2222-4222-8222-222222222222';
  final device = RemoteSourcePlan(
    source: HostConnectionSource.device(id),
    route: RemoteSourceRoute.device,
    deviceId: id,
  );
  late SourceDispatchTransport transport;
  late FakeSourceRequester requester;
  late int blocked;
  late List<RemoteEgressSocket> sockets;
  setUp(() {
    requester = FakeSourceRequester();
    blocked = 0;
    sockets = [];
    transport = SourceDispatchTransport(
      requester: () => requester,
      protocol: 'ssh',
      pinPrompt: (_) async => null,
      cancel: null,
      onSocket: sockets.add,
      blockAutomatic: () => blocked++,
    );
  });

  test('only a device connector binds an opened socket', () async {
    const local = RemoteSourcePlan(
      source: null,
      route: RemoteSourceRoute.local,
    );
    const server = RemoteSourcePlan(
      source: HostConnectionSource.server,
      route: RemoteSourceRoute.server,
    );
    expect(transport.connector(local), isNull);
    expect(transport.connector(server), isNull);
    expect(SourceDispatchTransport.useRelay(local), isNull);
    expect(SourceDispatchTransport.useRelay(server), isTrue);
    expect(SourceDispatchTransport.useRelay(device), isFalse);
    final channel = TestChannel(kind: RemoteChannelKind.egressTcp);
    requester.open = (_, _) async => channel;
    final socket = await transport.connector(device)!('host.test', 22);
    expect(sockets.single, same(socket));
    expect(requester.opens.single.$1, id);
    expect(
      requester.opens.single.$2,
      remoteEgressOpen(host: 'host.test', port: 22, protocol: 'ssh'),
    );
    await channel.close();
    await socket.done;
    expect(blocked, 0);
  });

  test(
    'temporary refusal retains retry metadata and fills the device id',
    () async {
      const wait = Duration(seconds: 10);
      requester.open = (_, _) async => throw const RemoteAccessException(
        RemoteErrorCode.pinLocked,
        retryAfter: wait,
        attemptsLeft: 2,
      );
      await expectLater(
        transport.open(id, 'host.test', 22),
        throwsA(
          isA<RemoteAccessException>()
              .having((error) => error.code, 'code', RemoteErrorCode.pinLocked)
              .having((error) => error.deviceId, 'device', id)
              .having((error) => error.retryAfter, 'wait', wait)
              .having((error) => error.attemptsLeft, 'attempts', 2),
        ),
      );
      expect(sockets, isEmpty);
      expect(blocked, 0);
    },
  );

  test(
    'final refusal blocks automatic retry and keeps the original error',
    () async {
      const denied = RemoteAccessException(
        RemoteErrorCode.peerDenied,
        deviceId: 'peer',
      );
      requester.open = (_, _) async => throw denied;
      await expectLater(
        transport.request(id, 'host.test', 22),
        throwsA(same(denied)),
      );
      expect(blocked, 1);
      expect(sockets, isEmpty);
    },
  );
}
