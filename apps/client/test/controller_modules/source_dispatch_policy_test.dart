import 'dart:async';

import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/egress/server_source_ack.dart';
import 'package:aterm_client/remote_access/egress/server_source_ack_queue.dart';
import 'package:aterm_client/remote_access/egress/source_dispatch.dart';
import 'package:aterm_client/remote_access/egress/source_router.dart';
import 'package:flutter_test/flutter_test.dart';

import '../remote_access/egress/support/egress_fakes.dart'
    show FakeDirectory, deviceView;

const _host = HostRecord(id: 'host', name: 'Host', address: 'host.test');
const _id = '22222222-2222-4222-8222-222222222222';
final _device = HostConnectionSource.device(_id);
const _server = HostConnectionSource.server;

void main() {
  late FakeDirectory directory;
  late SourceDispatch dispatch;
  late int generation;
  late String? account;
  late ServerSourcePrompt? ask;
  late List<bool> syncOptions;

  setUp(() {
    directory = FakeDirectory();
    addTearDown(directory.dispose);
    final queue = ServerSourceAckQueue(ServerSourceAckStore.memory());
    addTearDown(queue.close);
    generation = 1;
    account = 'account';
    ask = null;
    syncOptions = [];
    dispatch = SourceDispatch(
      acknowledgements: queue,
      scope: () => (
        owner: 'window',
        selection: generation,
        vaultId: 'vault',
        serverSpaceId: 'space',
        accountId: account,
        deviceId: 'self',
      ),
      directory: () => directory,
      prompt: () => ask,
      plan: (host, {sourceOverride, required allowServerSync}) {
        syncOptions.add(allowServerSync);
        return SourceRouter.plan(
          host,
          RemoteSourceContext(
            web: false,
            selfDeviceId: 'self',
            serverCapabilities: const {
              'relay',
              'cloud_ssh',
              RemoteAccessProtocol.capability,
            },
            cloudSshStartable: true,
            requesterUnavailable: null,
            device: directory.device,
            allowServerSync: allowServerSync,
          ),
          override: sourceOverride,
        );
      },
    );
  });

  FutureOr<RemoteSourcePlan?> prepare(
    HostConnectionSource source, {
    bool Function()? current,
    bool userStarted = true,
    bool allowServerSync = true,
  }) => dispatch.prepare(
    _host,
    sourceOverride: source,
    current: current ?? () => true,
    userStarted: userStarted,
    allowServerSync: allowServerSync,
  );

  test('fresh and local routes are synchronous, including refusals', () {
    directory.views[_id] = deviceView(_id, online: false);
    expect(prepare(HostConnectionSource.local), isA<RemoteSourcePlan>());
    expect(
      prepare(_device),
      isA<RemoteSourcePlan>().having(
        (plan) => plan.errorCode,
        'refusal',
        RemoteErrorCode.targetOffline,
      ),
    );
    expect(directory.refreshes, 0);
  });

  test(
    'refresh replans a temporary device without enabling Server Sync',
    () async {
      directory.views[_id] = deviceView(_id, online: false);
      directory.fetchedAt = DateTime.now().subtract(
        const Duration(seconds: 11),
      );
      directory.onRefresh = () => directory.views[_id] = deviceView(_id);
      final plan = await prepare(_device, allowServerSync: false);
      expect(plan?.source, _device);
      expect(plan?.available, isTrue);
      expect(syncOptions, [false, false]);
      expect(directory.refreshes, 1);
    },
  );

  test(
    'refresh error keeps the unknown-device refusal without fallback',
    () async {
      directory.onRefresh = () => throw StateError('refresh failed');
      final plan = await prepare(_device);
      expect(plan?.errorCode, RemoteErrorCode.deviceNotFound);
      expect(plan?.deviceId, _id);
      expect(syncOptions, hasLength(2));
    },
  );

  test('a stale retry cannot replan after refresh', () async {
    var active = true;
    directory.onRefresh = () => active = false;
    expect(await prepare(_device, current: () => active), isNull);
    expect(syncOptions, hasLength(1));
  });

  test('shared dialog checks each retry before recording consent', () async {
    var active = true;
    var prompts = 0;
    final answer = Completer<bool>();
    ask = (_) {
      prompts++;
      return answer.future;
    };
    final first = prepare(_server, current: () => active);
    final second = prepare(_server, allowServerSync: false);
    await pumpEventQueue();
    expect(prompts, 1);
    active = false;
    answer.complete(true);
    expect(await first, isNull);
    expect((await second)?.serverSync, isFalse);
    expect(await dispatch.isAcknowledged(_host), isTrue);
  });

  test(
    'a new selection gets its own dialog and ignores stale consent',
    () async {
      final answers = <Completer<bool>>[];
      ask = (_) {
        final answer = Completer<bool>();
        answers.add(answer);
        return answer.future;
      };
      final old = prepare(_server);
      await pumpEventQueue();
      generation++;
      final latest = prepare(_server);
      await pumpEventQueue();
      expect(answers, hasLength(2));
      answers.first.complete(true);
      answers.last.complete(false);
      expect(await old, isNull);
      expect(await latest, isNull);
      expect(await dispatch.isAcknowledged(_host), isFalse);
    },
  );

  test(
    'a thrown prompt is removed so the next attempt can ask again',
    () async {
      ask = (_) => throw StateError('prompt failed');
      await expectLater(prepare(_server), throwsStateError);
      ask = (_) async => true;
      expect((await prepare(_server))?.serverSync, isTrue);
    },
  );

  test(
    'automation, missing scope and cache-only reconnect never prompt',
    () async {
      ask = (_) => fail('unexpected prompt');
      const denied = RemoteErrorCode.serverSourceUnconfirmed;
      expect((await prepare(_server, userStarted: false))?.errorCode, denied);
      expect(
        dispatch.checked(_host, sourceOverride: _server).errorCode,
        denied,
      );
      await dispatch.acknowledge(_host);
      final relay = dispatch.checked(_host, sourceOverride: _server);
      expect(relay.available, isTrue);
      expect(relay.serverSync, isFalse);
      account = null;
      expect((await prepare(_server))?.errorCode, denied);
      expect(
        dispatch.checked(_host, sourceOverride: _server).errorCode,
        denied,
      );
    },
  );
}
