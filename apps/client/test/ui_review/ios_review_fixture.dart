// Fixture of the iPhone UI review: variants, a seeded local profile behind the
// real LocalProfileFlow, a fake SSH server, and a capture that can be taken
// many times in one walk. See ios_review_test.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/platform/native_coordination.dart';
import 'package:aterm_client/ssh/local_profile_ssh_controller.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/sync/known_host_decision_lock.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/local_profile_flow.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart' show CupertinoSearchTextField;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:uuid/uuid.dart';

import 'support.dart';

const iosPassword = 'correct horse battery staple';

class IosVariant {
  const IosVariant(
    this.name,
    this.size, {
    this.brightness = Brightness.light,
    this.language = 'zh',
    this.textScale = 1,
  });
  final String name;
  final Size size;
  final Brightness brightness;
  final String language;
  final double textScale;
}

const iosVariants = [
  IosVariant('p390_light_zh', Size(390, 844)),
  IosVariant('p390_dark_zh', Size(390, 844), brightness: Brightness.dark),
  IosVariant('p390_light_en', Size(390, 844), language: 'en'),
  IosVariant(
    'p390_dark_ru_large',
    Size(390, 844),
    brightness: Brightness.dark,
    language: 'ru',
    textScale: 1.3,
  ),
  IosVariant('p320_light_ru_large', Size(320, 568), language: 'ru', textScale: 1.3),
  IosVariant('p320_dark_en', Size(320, 568), brightness: Brightness.dark, language: 'en'),
];

const iPadVariants = [
  IosVariant('ipad_light_zh', Size(820, 1180)),
  IosVariant('ipad_dark_ru', Size(1180, 820), brightness: Brightness.dark, language: 'ru'),
];

Future<void> loadIosFonts() async {
  await loadUiFonts();
  final material =
      '${Platform.environment['FLUTTER_ROOT'] ?? '/root/.cache/atermius/flutter'}'
      '/bin/cache/artifacts/material_fonts';
  final cjk =
      Platform.environment['ATERMIUS_UI_FONTS_CJK'] ??
      '/root/.local/share/fonts/NotoSansSC-Regular.otf';
  // iOS has its own CJK fallback; one face with Latin, Cyrillic and CJK
  // stands in for San Francisco in the navigation bars.
  for (final family in [
    'CupertinoSystemText',
    'CupertinoSystemDisplay',
    '.SF Pro Text',
    '.SF Pro Display',
    '.SF UI Text',
    '.SF UI Display',
    '.AppleSystemUIFont',
  ]) {
    final loader = FontLoader(family);
    loader.addFont(
      Future.value(ByteData.sublistView(File(cjk).readAsBytesSync())),
    );
    await loader.load();
  }
  // Menlo draws Latin; anything else falls back to Courier, which stands for
  // the system's CJK face here.
  for (final (family, path) in [
    ('Menlo', '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf'),
    ('Courier', cjk),
  ]) {
    final loader = FontLoader(family);
    loader.addFont(
      Future.value(ByteData.sublistView(File(path).readAsBytesSync())),
    );
    await loader.load();
  }
}

/// A local profile with ordinary synthetic data behind the real flow.
class IosFixture {
  late VaultCrypto crypto;
  late Directory directory;
  late LocalProfileCatalog catalog;
  late LocalProfileRecord record;
  late UnlockedLocalProfile unlocked;
  final opened = <LocalVaultDatabase>[];
  final ssh = FakeSshHarness();
  final hostIds = <String>[];
  String groupId = '';
  String subGroupId = '';

  Future<void> setUp({bool seed = true}) async {
    crypto = VaultCrypto(await SodiumSumoInit.init());
    directory = await Directory.systemTemp.createTemp('aterm-ios-review-');
    coordinationDirectory = () async =>
        Directory('${directory.path}/coordination');
    catalog = LocalProfileCatalog.forTesting(
      NativeDatabase(File('${directory.path}/catalog.sqlite')),
    );
    final service = LocalProfileService(catalog: catalog, crypto: crypto);
    final seeded = await service.create(password: iosPassword);
    record = seeded.record;
    unlocked = seeded;
    final db = await LocalVaultDatabase.openForTesting(
      executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
      profileId: record.profileId,
      localDataDomainId: record.localDataDomainId,
      localVaultId: record.localVaultId,
    );
    if (seed) await _seed(LocalHostRepository(database: db, profile: seeded, crypto: crypto));
    await db.close();
  }

  Future<void> _seed(LocalHostRepository repo) async {
    String id() => const Uuid().v4();
    final cred = id();
    groupId = id();
    subGroupId = id();
    await repo.createCredential(
      CredentialRecord(
        id: cred,
        name: 'Operations deploy key for every production cluster',
        username: 'deploy',
        kind: AuthKind.password,
        secret: 'synthetic-password',
      ),
    );
    await repo.createCredential(
      CredentialRecord(
        id: id(),
        name: 'Windows',
        username: 'Administrator',
        kind: AuthKind.password,
        secret: 'synthetic-password',
      ),
    );
    await repo.createGroup(
      GroupRecord(
        id: groupId,
        name: 'Production',
        color: 0x4FC3F7,
        defaultCredentialId: cred,
      ),
    );
    await repo.createGroup(
      GroupRecord(
        id: subGroupId,
        name: 'European customer databases and their read replicas',
        color: 0x81C784,
        parentId: groupId,
      ),
    );
    await repo.createGroup(GroupRecord(id: id(), name: '空分组', color: 0));
    final hosts = [
      HostRecord(
        id: id(),
        name: 'db-primary',
        address: '10.0.1.21',
        username: 'root',
        groupId: groupId,
        tags: const ['postgres', 'critical'],
      ),
      HostRecord(
        id: id(),
        name: 'a-very-long-host-name-that-people-really-type.internal.example',
        address: '2001:db8:85a3::8a2e:370:7334',
        port: 22022,
        username: 'operations-team',
      ),
      HostRecord(
        id: id(),
        name: 'build-windows-runner',
        address: '10.0.3.40',
        port: 3389,
        username: 'Administrator',
        protocol: HostProtocol.rdp,
        groupId: subGroupId,
      ),
      HostRecord(id: id(), name: '网关', address: '192.0.2.1', username: 'root'),
      for (var i = 5; i < 12; i++)
        HostRecord(
          id: id(),
          name: 'web-${'$i'.padLeft(2, '0')}',
          address: '192.0.2.$i',
          username: 'root',
        ),
    ];
    for (final host in hosts) {
      hostIds.add((await repo.createHost(host)).id);
    }
    for (final (title, tags) in [
      ('查看容器负载', ['ops']),
      (
        'Restart every service of the European customer platform and wait',
        ['production', 'maintenance-window', 'careful'],
      ),
      ('df', <String>[]),
    ]) {
      await repo.createSnippet(
        SnippetRecord(
          id: id(),
          title: title,
          body: 'docker stats --no-stream',
          shell: 'bash',
          executionMode: SnippetExecutionMode.script,
          program: '',
          parameters: const [],
          arguments: const [],
          tags: tags,
        ),
      );
    }
  }

  /// A first start: no local profile yet.
  Future<void> forgetProfile() async {
    await catalog.close();
    catalog = LocalProfileCatalog.forTesting(
      NativeDatabase(File('${directory.path}/empty-catalog.sqlite')),
    );
  }

  Future<void> tearDown() async {
    for (final db in opened.reversed) {
      try {
        await db.close();
      } on Object {
        // The flow may already have closed it.
      }
    }
    await unlocked.lock();
    await catalog.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  Widget flow() => LocalProfileFlow(
    catalog: catalog,
    service: _Service(record: record, unlocked: unlocked),
    crypto: crypto,
    persistentMode: true,
    onExit: () {},
    quarantineRegistry: DatabaseQuarantineRegistry(),
    databaseFactory: (profile, {required mode}) async {
      final r = profile.record;
      final db = await LocalVaultDatabase.openForTesting(
        executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
        profileId: r.profileId,
        localDataDomainId: r.localDataDomainId,
        localVaultId: r.localVaultId,
        mode: mode,
      );
      opened.add(db);
      return db;
    },
    sshControllerFactory: (repository) => LocalProfileSshController(
      repository: repository,
      serviceForTesting: ssh.createService(
        knownHostDecisionLock: repository.knownHostDecisionLock,
      ),
    ),
  );
}

/// One app on one iPhone, photographed as often as the walk asks.
class IosShoot {
  IosShoot(this.tester, this.variant, this.area);

  final WidgetTester tester;
  final IosVariant variant;
  final String area;
  final _key = GlobalKey();

  Future<void> start(Widget home) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    debugDisableShadows = false;
    tester.view.physicalSize = variant.size;
    tester.view.devicePixelRatio = 1;
    const insets = FakeViewPadding(top: 47, bottom: 34);
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    tester.platformDispatcher.textScaleFactorTestValue = variant.textScale;
    final locale = Locale(variant.language);
    debugCurrentL10n = lookupAppLocalizations(locale);
    ThemeData theme() {
      final base = buildAppTheme(
        locale: locale,
        platform: TargetPlatform.iOS,
        brightness: variant.brightness,
      );
      return base.copyWith(
        textTheme: base.textTheme.apply(
          fontFamily: 'Roboto',
          fontFamilyFallback: const ['Noto Sans SC'],
        ),
        primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'Roboto'),
      );
    }

    await tester.pumpWidget(
      RepaintBoundary(
        key: _key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: theme(),
          home: home,
        ),
      ),
    );
    await idle();
  }

  Future<void> idle() async {
    var calm = 0;
    for (var i = 0; i < 120 && calm < 6; i++) {
      await tester.pump(const Duration(milliseconds: 60));
      final busy = find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
      calm = busy ? 0 : calm + 1;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
    }
  }

  /// Lets a bounce or a fling end.
  Future<void> rest() async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> shot(String name, {bool audit = true}) async {
    await idle();
    final found = <String>[];
    for (
      Object? error = tester.takeException();
      error != null;
      error = tester.takeException()
    ) {
      found.add('EXCEPTION: ${'$error'.split('\n').first}');
    }
    if (audit) {
      found.addAll(_cut());
      for (final MapEntry(key: what, value: guideline) in {
        'SMALL TARGET': iOSTapTargetGuideline,
        'NO NAME': labeledTapTargetGuideline,
        'CONTRAST': textContrastGuideline,
      }.entries) {
        final result = await guideline.evaluate(tester);
        if (!result.passed) {
          found.addAll(
            '${result.reason}'
                .split('\n')
                .where(
                  (line) =>
                      line.trim().isNotEmpty &&
                      !line.startsWith('See also') &&
                      !line.startsWith('The computed colors') &&
                      !line.startsWith('light - '),
                )
                .map((line) => '$what ${line.trim()}'),
          );
        }
      }
    }
    final dir = uiCaptureDir;
    if (dir == null || dir.isEmpty) return;
    await tester.runAsync(() async {
      final boundary =
          _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      Directory(dir).createSync(recursive: true);
      final base = '$dir/${area}_${name}__${variant.name}';
      File('$base.png').writeAsBytesSync(png!.buffer.asUint8List());
      File('$base.txt').writeAsStringSync(
        found.isEmpty ? 'nothing found\n' : '${found.join('\n')}\n',
      );
    });
  }

  List<String> _cut() {
    final screen = Offset.zero & variant.size;
    final found = <String>[];
    void visit(RenderObject object) {
      if (object is RenderParagraph &&
          object.attached &&
          object.hasSize &&
          object.didExceedMaxLines) {
        final at = MatrixUtils.transformRect(
          object.getTransformTo(null),
          Offset.zero & object.size,
        );
        if (at.overlaps(screen)) {
          final text = object.text.toPlainText();
          found.add(
            'CUT "${text.length > 70 ? '${text.substring(0, 70)}…' : text}" at '
            '${at.left.round()},${at.top.round()} '
            '${at.width.round()}x${at.height.round()}',
          );
        }
      }
      object.visitChildrenForSemantics(visit);
    }

    visit(RendererBinding.instance.renderViews.first);
    return found;
  }

  Future<void> end() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(seconds: 6));
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.view.resetPadding();
    tester.view.resetViewPadding();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    debugDefaultTargetPlatformOverride = null;
    debugDisableShadows = true;
  }

  Future<void> reveal(Finder finder) async {
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        finder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.4);
    await idle();
  }

  Finder key(String value) => find.byKey(ValueKey(value));

  /// Taps [finder] if it is there, scrolling to it first.
  Future<bool> tap(Finder finder, {String? what}) async {
    if (finder.evaluate().isEmpty) {
      // ignore: avoid_print
      print('MISSING ${what ?? finder} (${variant.name})');
      return false;
    }
    await Scrollable.ensureVisible(
      tester.element(finder.first),
      alignment: 0.5,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(finder.first, warnIfMissed: false);
    await idle();
    return true;
  }

  Future<bool> tapKey(String value) => tap(key(value), what: value);

  Future<void> pop() async {
    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    navigator.pop();
    await idle();
  }

  /// The search field of a large title is activated by a tap first.
  Future<void> search(String field, String text) async {
    if (find.byType(CupertinoSearchTextField).evaluate().isNotEmpty) {
      await tester.tap(key(field), warnIfMissed: false);
      await idle();
    }
    await tester.enterText(key(field).last, text);
    await idle();
  }

  Future<void> unlock() async {
    await tester.enterText(key('local_profile_unlock_password'), iosPassword);
    await tester.tap(key('local_profile_unlock_button'));
    for (var i = 0; i < 100 && key('ios_glass_tab_bar').evaluate().isEmpty; i++) {
      await idle();
    }
    // The "unlocked" toast goes away on its own.
    await tester.pump(const Duration(seconds: 3));
    await idle();
  }
}

class _Service implements LocalProfileService {
  _Service({required this.record, required this.unlocked});

  final LocalProfileRecord record;
  final UnlockedLocalProfile unlocked;

  @override
  Future<bool> isDeviceManaged(String profileId) async => false;

  @override
  Future<UnlockedLocalProfile?> tryResume() async => null;

  @override
  Future<void> remember(UnlockedLocalProfile profile) async {}

  @override
  Future<void> forgetResume() async {}

  @override
  Future<UnlockedLocalProfile> unlock({
    required String profileId,
    required String password,
  }) async {
    if (password != iosPassword) throw const FormatException('Invalid password');
    return unlocked;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeSshHarness {
  final sessions = <FakeSession>[];

  SshService createService({
    required KnownHostDecisionLock knownHostDecisionLock,
  }) => SshService(
    api: null,
    deviceId: 'ios-review-device',
    useRelay: false,
    knownHostDecisionLock: knownHostDecisionLock,
    directSocketConnector: (_, _) async => _FakeSocket(),
    sshClientFactory:
        ({
          required socket,
          required username,
          required identities,
          required onPasswordRequest,
          required onUserInfoRequest,
          required onVerifyHostKey,
          required handshakeTimeout,
          required authTimeout,
        }) {
          final session = FakeSession();
          sessions.add(session);
          return _FakeClient(
            session: session,
            authenticate: () async {
              final approved = await onVerifyHostKey(
                'ssh-ed25519',
                Uint8List.fromList(
                  utf8.encode('SHA256:${'A' * 43}'),
                ),
              );
              if (!approved) throw SSHAuthFailError('untrusted key');
            },
          );
        },
  );
}

class _FakeClient implements SSHClient {
  _FakeClient({
    required this.session,
    required Future<void> Function() authenticate,
  }) : _authenticated = authenticate();

  final SSHSession session;
  final Future<void> _authenticated;
  final Completer<void> _done = Completer<void>();

  @override
  Future<void> get authenticated => _authenticated;

  @override
  Future<void> get done => _done.future;

  @override
  Future<SSHSession> shell({
    SSHPtyConfig? pty = const SSHPtyConfig(),
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) async => session;

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeSession implements SSHSession {
  final _stdout = StreamController<Uint8List>(sync: true);
  final _stderr = StreamController<Uint8List>(sync: true);

  void write_(String text) => _stdout.add(Uint8List.fromList(utf8.encode(text)));

  @override
  Stream<Uint8List> get stdout => _stdout.stream;

  @override
  Stream<Uint8List> get stderr => _stderr.stream;

  @override
  void close() {
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }

  @override
  void write(Uint8List data) {}

  @override
  void resizeTerminal(
    int width,
    int height, [
    int pixelWidth = 0,
    int pixelHeight = 0,
  ]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSocket implements SSHSocket {
  _FakeSocket() {
    _outgoing.stream.listen((_) {});
  }

  final _closed = Completer<void>();
  final _outgoing = StreamController<List<int>>();

  @override
  Stream<Uint8List> get stream => const Stream<Uint8List>.empty();

  @override
  StreamSink<List<int>> get sink => _outgoing.sink;

  @override
  Future<void> get done => _closed.future;

  @override
  Future<void> close() async {
    if (!_outgoing.isClosed) await _outgoing.close();
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  void destroy() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> flush() async {}
}
