// Asking into a directly connected terminal (`terminal_join_v1`), both sides
// against an in-memory server that routes frames and input like the real one.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/terminal/terminal_join_guest.dart';
import 'package:aterm_client/terminal/terminal_join_host.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const _vault = '10000000-0000-4000-8000-000000000001';
const _hostUser = '20000000-0000-4000-8000-000000000001';
const _guestUser = '20000000-0000-4000-8000-000000000002';
const _viewerUser = '20000000-0000-4000-8000-000000000003';
const _strangerUser = '20000000-0000-4000-8000-000000000004';
const _hostRecord = '30000000-0000-4000-8000-000000000001';

String _id(int number) =>
    '40000000-0000-4000-8000-${'$number'.padLeft(12, '0')}';

void main() {
  late SodiumSumo sodium;
  late VaultCrypto crypto;

  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
    crypto = VaultCrypto(sodium);
  });

  _World world(FakeAsync async, {bool offered = true}) {
    final w = _World(sodium, crypto, async);
    w.sources = offered ? [w.terminal] : [];
    w.host.sync();
    w.pump();
    return w;
  }

  void run(void Function(FakeAsync async) body) => fakeAsync((async) {
    body(async);
    async.elapse(const Duration(seconds: 1));
  });

  test('open terminals are offered, renewed and taken back', () {
    run((async) {
      final w = world(async);
      expect(w.server.puts, hasLength(1));
      final offered = w.server.puts.single.single;
      expect(offered['host_id'], _hostRecord);
      expect(offered['columns'], 80);
      expect(offered['rows'], 24);

      w.pump(const Duration(seconds: 31));
      expect(w.server.puts, hasLength(2));
      expect(w.server.puts.last.single['session_id'], offered['session_id']);

      // Somebody asked: the push is answered at once.
      w.host.wake();
      w.pump();
      expect(w.server.puts, hasLength(3));

      w.sources = [];
      w.host.sync();
      w.pump();
      expect(w.server.puts.last, isEmpty);
      final count = w.server.puts.length;
      w.pump(const Duration(minutes: 2));
      expect(w.server.puts, hasLength(count));
      w.host.dispose();
    });
  });

  test('locking or signing out withdraws the offers', () {
    run((async) {
      final w = world(async);
      w.active = false;
      w.host.sync();
      w.pump();
      expect(w.server.puts.last, isEmpty);
      w.host.dispose();
    });
  });

  test('nothing is offered without open terminals', () {
    run((async) {
      final w = world(async, offered: false);
      w.pump(const Duration(minutes: 1));
      expect(w.server.puts, isEmpty);
      w.host.dispose();
    });
  });

  test('only allowing lets the asking device in, and it sees the screen', () {
    run((async) {
      final w = world(async);
      final guest = w.guest(_guestUser);
      final request = w.ask(guest);

      expect(w.roster!.requests.single.username, 'guest');
      expect(w.roster!.requests.single.wantsControl, isFalse);
      // Nothing of the session has left the device yet.
      expect(w.server.created, isNull);
      expect(w.server.frames, isEmpty);

      w.actions.decide(request, allow: true);
      w.pump();
      final created = w.server.created!;
      expect(created['protocol_version'], 3);
      final observers = created['observers'] as List;
      expect(observers, hasLength(1));
      expect((observers.single as Map)['user_id'], _guestUser);
      expect((observers.single as Map)['device_id'], guest.identity.deviceId);
      expect((observers.single as Map)['join_request_id'], request);
      expect(w.server.statuses[request], 'approved');

      final window = w.attach(guest);
      expect(window.text, contains('SCREEN'));
      expect((window.columns, window.rows), (80, 24));
      w.type('hello');
      expect(window.text, endsWith('hello'));
      expect(w.roster!.participants, hasLength(2));
      expect(window.attachment.roster.value!.youControl, isFalse);

      // The host closes the terminal: the guest sees the session end.
      w.sources = [];
      w.host.sync();
      w.pump();
      expect(window.attachment.remoteEnded, isTrue);
      expect(window.attachment.removed, isFalse);
      w.host.dispose();
    });
  });

  test('refusing answers the request and sends nothing', () {
    run((async) {
      final w = world(async);
      final request = w.ask(w.guest(_guestUser));
      w.actions.decide(request, allow: false);
      w.pump();
      expect(w.server.statuses[request], 'denied');
      expect(w.server.created, isNull);
      expect(w.roster, isNull);
      w.host.dispose();
    });
  });

  for (final (name, spoil) in <(String, void Function(_World, _Person))>[
    ('a key the chain does not name', (w, p) => p.userId = _strangerUser),
    ('a device missing from the directory', (w, p) => p.listed = false),
    ('a revoked device', (w, p) => p.status = 'revoked'),
  ]) {
    test('$name is refused and nothing is sealed to it', () {
      run((async) {
        final w = world(async);
        final guest = w.guest(_guestUser);
        spoil(w, guest);
        final request = w.ask(guest);
        w.actions.decide(request, allow: true);
        w.pump();
        expect(w.problems, [TerminalJoinProblem.untrusted]);
        expect(w.server.created, isNull);
        expect(w.server.statuses[request], 'denied');
        w.host.dispose();
      });
    });
  }

  test('a second guest is added to the same room', () {
    run((async) {
      final w = world(async);
      final first = w.join(_guestUser);
      final second = w.guest(_viewerUser);
      final request = w.ask(second);
      w.actions.decide(request, allow: true);
      w.pump();
      expect(w.server.added, hasLength(1));
      expect(w.server.added.single['join_request_id'], request);
      final window = w.attach(second);
      w.type('both');
      expect(first.text, endsWith('both'));
      expect(window.text, contains('SCREEN'));
      expect(window.text, endsWith('both'));
      expect(w.roster!.participants, hasLength(3));
      // One of several cannot be put out alone.
      expect(w.actions.canRemove(_guestUser), isFalse);
      w.host.dispose();
    });
  });

  test('the only guest can be removed', () {
    run((async) {
      final w = world(async);
      final window = w.join(_guestUser);
      final before = w.server.sessionId;
      expect(w.actions.canRemove(_guestUser), isTrue);
      w.actions.removeGuest(_guestUser);
      w.pump();
      expect(window.ended, isTrue);
      expect(w.roster, isNull);
      expect(w.server.puts.last.single['session_id'], isNot(before));
      w.host.dispose();
    });
  });

  test('a viewer only watches', () {
    run((async) {
      final w = world(async);
      final window = w.join(_viewerUser, canWrite: false);
      expect(window.attachment.roster.value!.youMayControl, isFalse);
      window.attachment.input('rm -rf\r');
      window.attachment.resize(100, 30);
      w.pump();
      expect(w.server.inputs, 0);
      expect(w.terminal.inputs, isEmpty);
      w.host.dispose();
    });
  });

  test('the keyboard is asked for, sized and taken back by typing', () {
    run((async) {
      final w = world(async);
      final window = w.join(_guestUser);
      window.attachment.input('too early');
      w.pump();
      expect(w.terminal.inputs, isEmpty);

      window.attachment.requestControl();
      w.pump();
      final ask = w.roster!.requests.single;
      expect(ask.wantsControl, isTrue);
      w.actions.decide(ask.id, allow: true);
      w.pump();
      expect(window.attachment.roster.value!.youControl, isTrue);
      expect(w.roster!.youControl, isFalse);

      window.attachment.input('ls\r');
      // A terminal's automatic reply is never sent.
      window.attachment.input('\x1b[1;1R', automatic: true);
      w.pump();
      expect(w.terminal.inputs, ['ls\r']);

      window.attachment.resize(120, 40);
      w.pump();
      expect(w.terminal.followed, (120, 40));
      expect(w.terminal.inputs, ['ls\r'], reason: 'a size is not typed');

      w.host.typed(w.terminal.key);
      w.pump();
      expect(w.terminal.followed, isNull);
      expect(window.attachment.roster.value!.youControl, isFalse);
      expect(w.roster!.youControl, isTrue);
      window.attachment.input('late');
      w.pump();
      expect(w.terminal.inputs, ['ls\r']);
      w.host.dispose();
    });
  });

  test('the guest gives the keyboard back', () {
    run((async) {
      final w = world(async);
      final window = w.join(_guestUser);
      window.attachment.requestControl();
      w.pump();
      w.actions.decide(w.roster!.requests.single.id, allow: true);
      w.pump();
      window.attachment.releaseControl();
      w.pump();
      expect(window.attachment.roster.value!.youControl, isFalse);
      expect(w.roster!.youControl, isTrue);
      w.host.dispose();
    });
  });

  test('a changed membership ends the room; the terminal goes on', () {
    run((async) {
      final w = world(async);
      final window = w.join(_guestUser);
      final before = w.server.sessionId!;
      w.server.endRoom();
      w.pump();
      expect(window.ended, isTrue);
      expect(window.attachment.remoteEnded, isTrue);
      expect(w.roster, isNull);
      expect(w.server.puts.last.single['session_id'], isNot(before));
      expect(w.terminal.listeners, isEmpty);
      w.host.dispose();
    });
  });

  test('a guest reconnects with the same key and sees the screen again', () {
    run((async) {
      final w = world(async);
      final guest = w.guest(_guestUser);
      final request = w.ask(guest);
      w.actions.decide(request, allow: true);
      w.pump();
      final first = w.attach(guest);
      w.type('one');
      unawaited(first.attachment.close());
      w.pump(const Duration(seconds: 5));
      expect(w.server.deleted, isEmpty, reason: 'the room waits a moment');
      w.terminal.painted = 'SCREEN one';
      // Sequence numbers of the same keybox go on: the new socket takes them
      // wherever they are.
      final again = w.attach(guest);
      expect(again.text, 'SCREEN one');
      w.type(' two');
      expect(again.text, 'SCREEN one two');
      w.host.dispose();
    });
  });

  test('allowing the same device again starts new sequence numbers', () {
    run((async) {
      final w = world(async);
      final guest = w.guest(_guestUser);
      w.actions.decide(w.ask(guest), allow: true);
      w.pump();
      final first = w.attach(guest);
      w.type('one');
      final sent = w.server.frames.length;
      w.actions.decide(w.ask(guest), allow: true);
      w.pump();
      expect(first.ended, isTrue);
      final again = w.attach(guest);
      expect(again.text, contains('SCREEN'));
      expect(
        w.server.frames.skip(sent).map((frame) => frame['sequence']).first,
        1,
      );
      w.host.dispose();
    });
  });

  test('a guest whose link died is told and can come back', () {
    run((async) {
      final w = world(async);
      final guest = w.guest(_guestUser);
      w.actions.decide(w.ask(guest), allow: true);
      w.pump();
      final first = w.attach(guest);
      w.pump(const Duration(minutes: 2));
      expect(first.ended, isFalse, reason: 'a quiet terminal is not a loss');
      w.server.cut('observer');
      w.type('one');
      w.pump(const Duration(seconds: 21));
      expect(first.ended, isTrue);
      expect(first.attachment.remoteEnded, isFalse);
      w.terminal.painted = 'SCREEN one';
      final again = w.attach(guest);
      expect(again.text, 'SCREEN one');
      w.host.dispose();
    });
  });

  test('a host whose link died offers the terminal anew', () {
    run((async) {
      final w = world(async);
      w.join(_guestUser);
      final session = w.server.puts.last.single['session_id'];
      w.server.cut('host');
      w.pump(const Duration(seconds: 21));
      expect(w.roster, isNull);
      expect(w.server.puts.last.single['session_id'], isNot(session));
      expect(w.server.deleted, [session]);
      w.host.dispose();
    });
  });

  test('an empty room closes after a moment', () {
    run((async) {
      final w = world(async);
      final window = w.join(_guestUser);
      final session = w.server.sessionId!;
      unawaited(window.attachment.close());
      w.pump(const Duration(seconds: 29));
      expect(w.server.deleted, isEmpty);
      w.pump(const Duration(seconds: 2));
      expect(w.server.deleted, [session]);
      expect(w.roster, isNull);
      w.host.dispose();
    });
  });

  test('both kinds of session are one list, newest first', () {
    CloudSshJoinable window(String id, int day, bool direct) =>
        CloudSshJoinable.fromJson({
          'session_id': id,
          'host_id': _hostRecord,
          'starter_username': 'host',
          'columns': 80,
          'rows': 24,
          'participants': 1,
          'created_at': '2026-01-0${day}T00:00:00Z',
        }, direct: direct);
    final merged = CloudSshJoinable.merged(
      [window('a', 3, false), window('b', 1, false)],
      [window('c', 2, true)],
    );
    expect(merged.map((w) => w.sessionId), ['a', 'c', 'b']);
    expect(merged.map((w) => w.direct), [false, true, false]);
  });
}

class _Person {
  _Person(this.userId, this.name, this.identity);

  String userId;
  final String name;
  final DeviceIdentity identity;
  bool canWrite = true;
  bool listed = true;
  String status = 'active';
  late final ApiClient api;
}

class _Terminal implements TerminalJoinSource {
  String painted = 'SCREEN';
  final listeners = <void Function(String)>{};
  final inputs = <String>[];
  (int, int)? followed;
  CloudSshRoster? roster;

  @override
  String get key => 'tab:1';
  @override
  String get vaultId => _vault;
  @override
  String get hostId => _hostRecord;
  @override
  DateTime get startedAt => DateTime.utc(2026);
  @override
  int columns = 80;
  @override
  int rows = 24;
  @override
  String screen() => painted;
  @override
  void Function() listen(void Function(String text) onOutput) {
    listeners.add(onOutput);
    return () => listeners.remove(onOutput);
  }

  @override
  Future<void> input(Uint8List bytes) async => inputs.add(utf8.decode(bytes));
  @override
  void follow((int, int)? size) => followed = size;
  @override
  void show(CloudSshRoster? value) => roster = value;
}

class _Window {
  _Window(this.attachment) {
    attachment.output.listen(_text.write);
    attachment.done.then((_) => ended = true);
  }

  final TerminalJoinAttachment attachment;
  final _text = StringBuffer();
  bool ended = false;
  String get text => _text.toString();
  int get columns => attachment.columns;
  int get rows => attachment.rows;
}

class _World {
  _World(this.sodium, this.crypto, this.async) {
    server = _Server(this);
    hostPerson = _person(_hostUser, 'host');
    host = TerminalJoinHost(
      scope: () => TerminalJoinScope(
        key: 'scope',
        active: active,
        sources: active ? sources : const [],
      ),
      context: (_) => _context(hostPerson),
      api: () => hostPerson.api,
      onProblem: problems.add,
      channelFactory: server.connect,
      newId: () => _id(++_next),
      clientId: _id(900),
    );
  }

  final SodiumSumo sodium;
  final VaultCrypto crypto;
  final FakeAsync async;
  late final _Server server;
  late final _Person hostPerson;
  late final TerminalJoinHost host;
  final terminal = _Terminal();
  List<TerminalJoinSource> sources = [];
  bool active = true;
  final problems = <TerminalJoinProblem>[];
  final people = <_Person>[];
  int _next = 0;
  List<Map<String, Object?>>? _chain;

  CloudSshRoster? get roster => terminal.roster;
  SharedWindowActions get actions => host.actionsFor(terminal.key)!;

  _Person _person(String userId, String name) {
    final identity = DeviceIdentity.create(sodium);
    final person = _Person(userId, name, identity);
    person.api = ApiClient(
      baseUrl: 'https://join.test',
      client: MockClient((request) => server.answer(person, request)),
    )..accessToken = 'test';
    people.add(person);
    return person;
  }

  _Person guest(String userId) =>
      _person(userId, userId == _viewerUser ? 'viewer' : 'guest');

  TerminalJoinContext _context(_Person person) => TerminalJoinContext(
    api: person.api,
    crypto: crypto,
    identity: person.identity,
    accountId: person.userId,
    username: person.name,
    vaultId: _vault,
    membershipVersion: 1,
  );

  /// One signed membership version, by the host's device.
  List<Map<String, Object?>> get chain => _chain ??= [
    {
      ...crypto.createMembershipGrant(
        vaultId: _vault,
        membershipVersion: 1,
        previousDigest: null,
        manifest: {
          'key_epoch': 1,
          'members': [
            {'user_id': _hostUser, 'role': 'owner', 'state': 'active'},
            {'user_id': _guestUser, 'role': 'editor', 'state': 'active'},
            {'user_id': _viewerUser, 'role': 'viewer', 'state': 'active'},
          ],
          'signer_device_id': hostPerson.identity.deviceId,
        },
        signer: hostPerson.identity,
      ),
      'signer_device_id': hostPerson.identity.deviceId,
    },
  ];

  void pump([Duration duration = const Duration(milliseconds: 500)]) =>
      async.elapse(duration);

  /// [person] asks; the host hears of it through the push.
  String ask(_Person person) {
    final id = _id(++_next + 500);
    server.requests[id] = person;
    server.statuses[id] = 'pending';
    host.wake();
    pump();
    return id;
  }

  _Window attach(_Person person) {
    _Window? window;
    Object? failure;
    TerminalJoinAttachment.attach(
      join: _context(person),
      sessionId: server.sessionId!,
      columns: 40,
      rows: 10,
      onResize: (_, _) {},
      channelFactory: server.connect,
    ).then(
      (attachment) => window = _Window(attachment),
      onError: (Object error) {
        failure = error;
      },
    );
    pump();
    expect(failure, isNull);
    return window!;
  }

  _Window join(String userId, {bool canWrite = true}) {
    final person = guest(userId)..canWrite = canWrite;
    actions.decide(ask(person), allow: true);
    pump();
    return attach(person);
  }

  void type(String text) {
    for (final listener in terminal.listeners.toList()) {
      listener(text);
    }
    pump();
  }
}

/// What the server does with offers, rooms, tickets, frames and input.
class _Server {
  _Server(this.world);

  final _World world;
  final puts = <List<Map<String, dynamic>>>[];
  final requests = <String, _Person>{};
  final statuses = <String, String>{};
  Map<String, dynamic>? created;
  final added = <Map<String, dynamic>>[];
  final deleted = <String>[];
  final frames = <Map<String, dynamic>>[];
  int inputs = 0;
  String? sessionId;

  final _keyboxes = <String, Map<String, dynamic>>{};
  final _tickets = <String, (String, _Person)>{};
  final _sockets = <_Channel>[];
  Map<String, dynamic>? _lease;
  String? _controlRequest;
  _Person? _controlAsker;
  int _count = 0;

  Future<http.Response> answer(_Person person, http.Request request) async {
    final path = request.url.path.replaceFirst('/api/v1', '');
    final body = request.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    return http.Response(
      jsonEncode(_route(person, request.method, path, body)),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  Object _route(
    _Person person,
    String method,
    String path,
    Map<String, dynamic> body,
  ) {
    Map<String, Object?> device(_Person p) => {
      'device_id': p.identity.deviceId,
      'user_id': p.userId,
      'status': p.status,
      'signing_public_key': encodeBase64Url(p.identity.signing.publicKey),
      'encryption_public_key': encodeBase64Url(p.identity.encryption.publicKey),
    };
    final last = path.split('/').last;
    if (path == '/devices')
      return {
        'devices': [device(person)],
      };
    if (path.endsWith('/devices')) {
      return {
        'devices': [
          for (final p in world.people)
            if (p.listed) device(p),
        ],
      };
    }
    if (path.endsWith('/membership')) return {'manifests': world.chain};
    if (path.endsWith('/terminal-offers') && method == 'PUT') {
      puts.add([
        for (final item in body['sessions'] as List)
          Map<String, dynamic>.from(item as Map),
      ]);
      final offered = puts.last.firstOrNull?['session_id'];
      return {
        'requests': [
          for (final entry in requests.entries)
            if (statuses[entry.key] == 'pending' && offered != null)
              {
                'session_id': offered,
                'request_id': entry.key,
                'user_id': entry.value.userId,
                'device_id': entry.value.identity.deviceId,
                'username': entry.value.name,
                'expires_at': DateTime.now()
                    .add(const Duration(seconds: 60))
                    .toUtc()
                    .toIso8601String(),
              },
        ],
      };
    }
    if (path.contains('/join-requests/') && last == 'deny') {
      final id = path.split('/')[path.split('/').length - 2];
      statuses[id] = 'denied';
      return {'denied': true};
    }
    if (path.endsWith('/terminal-sessions') && method == 'POST') {
      created = body;
      sessionId = body['session_id'] as String;
      _admit((body['observers'] as List).single as Map);
      return {
        'connect_path': '/collaboration/v1/connect',
        'host_ticket': _ticket('host', person),
      };
    }
    if (path.endsWith('/observers')) {
      added.add(body);
      _admit(body);
      return {};
    }
    if (path.endsWith('/controller-lease/ticket')) {
      return {
        'connect_path': '/collaboration/v1/connect',
        'ticket': _ticket('controller', person),
        'control_keybox': _lease!['keybox'],
      };
    }
    if (path.endsWith('/ticket')) {
      return {
        'connect_path': '/collaboration/v1/connect',
        'ticket': _ticket('observer', person),
        'keybox': _keyboxes[person.identity.deviceId],
      };
    }
    if (path.endsWith('/control-requests')) {
      _controlRequest = _id(++_count + 700);
      _controlAsker = person;
      _toHost({
        'type': 'control_request',
        'request_id': _controlRequest,
        'user_id': person.userId,
        'device_id': person.identity.deviceId,
        'username': person.name,
        'expires_at': DateTime.now()
            .add(const Duration(seconds: 60))
            .toUtc()
            .toIso8601String(),
      });
      return {'request_id': _controlRequest};
    }
    if (path.endsWith('/controller-lease') && method == 'POST') {
      _lease = body;
      for (final socket in _observers(_controlAsker!.identity.deviceId)) {
        socket.deliver({
          'type': 'controller_lease_granted',
          'lease_id': body['lease_id'],
          'control_epoch': body['control_epoch'],
        });
      }
      return {};
    }
    if (path.endsWith('/controller-lease')) {
      _endLease();
      return {};
    }
    if (method == 'DELETE' && path.contains('/terminal-sessions/')) {
      deleted.add(last);
      endRoom();
      return {};
    }
    throw StateError('$method $path');
  }

  /// A new keybox closes the device's old observer socket.
  void _admit(Map observer) {
    final device = observer['device_id'] as String;
    _keyboxes[device] = Map<String, dynamic>.from(observer['keybox'] as Map);
    statuses[observer['join_request_id'] as String] = 'approved';
    for (final socket in _observers(device).toList()) {
      socket.end('SESSION_ENDED');
    }
  }

  Iterable<_Channel> _observers(String device) => _sockets.where(
    (s) => s.role == 'observer' && s.person!.identity.deviceId == device,
  );

  String _ticket(String role, _Person person) {
    final ticket = '${++_count}'.padLeft(43, 'T');
    _tickets[ticket] = (role, person);
    return ticket;
  }

  WebSocketChannel connect(Uri uri) => _Channel(this);

  void _toHost(Map<String, Object?> message) {
    for (final socket in _sockets.where((s) => s.role == 'host')) {
      socket.deliver(message);
    }
  }

  void _endLease() {
    final lease = _lease;
    if (lease == null) return;
    _lease = null;
    for (final socket in _sockets.toList()) {
      if (socket.role == 'controller') {
        socket.end('SESSION_ENDED');
      } else {
        socket.deliver({
          'type': 'controller_lease_ended',
          'lease_id': lease['lease_id'],
        });
      }
    }
    _roster();
  }

  /// The room is over: membership changed, it expired, or the host deleted it.
  void endRoom() {
    _keyboxes.clear();
    _lease = null;
    for (final socket in _sockets.toList()) {
      socket.end('SESSION_ENDED');
    }
  }

  void _roster() {
    final controller = _lease?['controller_user_id'] ?? _hostUser;
    final guests = {
      for (final s in _sockets)
        if (s.role == 'observer') s.person!.userId: s.person!,
    };
    final message = {
      'type': 'roster',
      'participants': [
        {
          'user_id': _hostUser,
          'username': 'host',
          'role': 'starter',
          'can_write': true,
          'controller': controller == _hostUser,
        },
        for (final guest in guests.values)
          {
            'user_id': guest.userId,
            'username': guest.name,
            'role': 'guest',
            'can_write': guest.canWrite,
            'controller': controller == guest.userId,
          },
      ],
    };
    for (final socket in _sockets.toList()) {
      if (socket.role != 'controller') socket.deliver(message);
    }
  }

  void _received(_Channel socket, Map<String, dynamic> message) {
    switch (message['type']) {
      case 'authenticate':
        final (role, person) = _tickets.remove(message['ticket'])!;
        socket
          ..role = role
          ..person = person;
        _sockets.add(socket);
        socket.alive = Timer.periodic(
          const Duration(seconds: 5),
          (_) => socket.deliver({'type': 'alive'}),
        );
        socket.deliver({
          'type': 'authenticated',
          'role': role,
          'session_id': sessionId,
          if (role == 'controller') 'lease_id': _lease!['lease_id'],
          if (role == 'controller') 'control_epoch': _lease!['control_epoch'],
        });
        scheduleMicrotask(_roster);
      case 'frame':
        final frame = Map<String, dynamic>.from(message['frame'] as Map);
        frames.add(frame);
        for (final target in _observers(
          frame['recipient_device_id'] as String,
        )) {
          target.deliver({'type': 'frame', 'frame': frame});
        }
      case 'input':
        inputs++;
        _toHost(message);
    }
  }

  /// The link of every [role] socket dies: nothing arrives in either
  /// direction and nobody is told.
  void cut(String role) {
    for (final socket in _sockets.where((s) => s.role == role)) {
      socket.dead = true;
    }
  }

  void _left(_Channel socket) {
    socket.alive?.cancel();
    if (!_sockets.remove(socket)) return;
    // The controller gives the keyboard back by closing its socket.
    if (socket.role == 'controller') {
      _endLease();
    } else if (socket.role == 'observer') {
      _roster();
    }
  }
}

class _Channel extends StreamChannelMixin<dynamic> implements WebSocketChannel {
  _Channel(this.server) {
    sink = _Sink(this);
  }

  final _Server server;
  final incoming = StreamController<dynamic>();
  Timer? alive;
  bool dead = false;
  String role = '';
  _Person? person;

  @override
  late final _Sink sink;
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  Future<void> get ready => Future<void>.value();
  @override
  String? get protocol => null;
  @override
  int? closeCode;
  @override
  String? closeReason;

  void deliver(Map<String, Object?> message) {
    if (!dead && !incoming.isClosed) incoming.add(jsonEncode(message));
  }

  /// Closed by the server.
  void end(String reason) {
    if (incoming.isClosed) return;
    closeReason = reason;
    alive?.cancel();
    server._sockets.remove(this);
    unawaited(incoming.close());
  }
}

class _Sink implements WebSocketSink {
  _Sink(this.channel);

  final _Channel channel;
  final _done = Completer<void>();

  @override
  Future<void> get done => _done.future;
  @override
  void add(data) {
    if (channel.dead) return;
    channel.server._received(
      channel,
      jsonDecode(data as String) as Map<String, dynamic>,
    );
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream stream) => stream.forEach(add);
  @override
  Future<void> close([int? code, String? reason]) async {
    channel.closeCode ??= code;
    channel.server._left(channel);
    if (!channel.incoming.isClosed) unawaited(channel.incoming.close());
    if (!_done.isCompleted) _done.complete();
  }
}
