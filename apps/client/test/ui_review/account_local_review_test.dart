// Screenshots of local mode: the profile screen, its pages and its dialogs;
// see support.dart.
import 'dart:io';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/ui/local_profile_flow.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/settings_navigation.dart';
import '../support/workspace_menu_driver.dart';
import 'support.dart';

const _password = 'correct horse battery staple';
const _uuid = '00000000-0000-4000-8000-0000000000';

class _FailingCatalog implements LocalProfileCatalog {
  @override
  Future<List<LocalProfileRecord>> list() async => throw StateError('disk');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

late VaultCrypto _crypto;

/// Lets real database work and the fake clock both advance.
Future<void> _idle(WidgetTester tester) async {
  var idle = 0;
  for (var i = 0; i < 160 && idle < 5; i++) {
    await tester.pump(const Duration(milliseconds: 60));
    final waiting =
        find.byType(LinearProgressIndicator).evaluate().isNotEmpty ||
        find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
    idle = waiting ? 0 : idle + 1;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
  }
}

Future<void> _case(
  WidgetTester tester,
  String name,
  UiVariant variant, {
  bool profile = true,
  bool data = true,
  bool unlock = true,
  LocalProfileCatalog? broken,
  Future<void> Function()? act,
  double keyboard = 0,
}) async {
  late Directory directory;
  late LocalProfileCatalog catalog;
  final opened = <LocalVaultDatabase>[];
  Future<LocalVaultDatabase> open(
    LocalProfileRecord record,
    LocalVaultOpenMode mode,
  ) async {
    final database = await LocalVaultDatabase.openForTesting(
      executor: NativeDatabase(
        File('${directory.path}/vault-${record.profileId}.sqlite'),
      ),
      profileId: record.profileId,
      localDataDomainId: record.localDataDomainId,
      localVaultId: record.localVaultId,
      mode: mode,
    );
    opened.add(database);
    return database;
  }

  await tester.runAsync(() async {
    directory = await Directory.systemTemp.createTemp('atermius-ui-local-');
    catalog = LocalProfileCatalog.forTesting(
      NativeDatabase(File('${directory.path}/catalog.sqlite')),
    );
    if (!profile) return;
    final service = LocalProfileService(catalog: catalog, crypto: _crypto);
    final unlocked = await service.create(password: _password);
    final database = await open(unlocked.record, LocalVaultOpenMode.createNew);
    final repository = LocalHostRepository(
      database: database,
      profile: unlocked,
      crypto: _crypto,
    );
    if (data) {
      await repository.createCredential(
        const CredentialRecord(
          id: '${_uuid}c1',
          name: 'Operations deploy key for the European customer databases',
          username: 'deploy-operations',
          secret: 'secret-value',
        ),
      );
      await repository.createGroup(
        const GroupRecord(id: '${_uuid}a1', name: 'Production', color: 0x4FC3F7),
      );
      await repository.createGroup(
        const GroupRecord(
          id: '${_uuid}a2',
          name: 'European customer databases and their read replicas',
          color: 0x81C784,
          parentId: '${_uuid}a1',
          defaultCredentialId: '${_uuid}c1',
        ),
      );
      await repository.createSnippet(
        const SnippetRecord(
          id: '${_uuid}b1',
          title: 'Restart the web servers one after another',
          body: 'sudo systemctl restart nginx',
          shell: 'bash',
          tags: ['web', 'maintenance'],
        ),
      );
      await repository.createHost(
        const HostRecord(
          id: '',
          name: 'db-primary',
          address: '10.0.1.21',
          username: 'root',
        ),
        recordId: '${_uuid}d1',
      );
    }
    await database.close();
    await unlocked.lock();
  });
  if (keyboard > 0 && variant.platform == TargetPlatform.android) {
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  }
  final found = await reviewUi(
    tester,
    name: name,
    variant: variant,
    home: () => LocalProfileFlow(
      catalog: broken ?? catalog,
      service: LocalProfileService(catalog: broken ?? catalog, crypto: _crypto),
      crypto: _crypto,
      onExit: () {},
      quarantineRegistry: DatabaseQuarantineRegistry(),
      databaseFactory: (unlocked, {required mode}) =>
          open(unlocked.record, mode),
    ),
    act: () async {
      final report = FlutterError.onError;
      FlutterError.onError = (details) {
        final text = details.toString();
        if (text.contains('overflowed')) {
          debugPrint(text.split('\n').take(40).join('\n'));
        }
        report?.call(details);
      };
      addTearDown(() {});
      await _idle(tester);
      if (profile && unlock) {
        final field = find.byKey(
          const ValueKey('local_profile_unlock_password'),
        );
        // Below the fold on the narrowest phone.
        await _reveal(tester, field);
        if (field.evaluate().isNotEmpty) {
          await tester.ensureVisible(field);
          await tester.enterText(field, _password);
          await _tap(
            tester,
            find.byKey(const ValueKey('local_profile_unlock_button')),
          );
        }
      }
      await act?.call();
      await _idle(tester);
      FlutterError.onError = report;
    },
  );
  tester.view.resetViewInsets();
  await tester.runAsync(() async {
    for (final database in opened.reversed) {
      try {
        await database.close();
      } on Object {
        // Already closed by the flow.
      }
    }
    await catalog.close();
    await directory.delete(recursive: true);
  });
  expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
}

/// Scrolls the lists on screen until [finder] is built, as a person would.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isNotEmpty) return;
  final lists = find.byType(Scrollable);
  for (var list = 0; list < lists.evaluate().length; list++) {
    for (var step = 0; step < 12 && finder.evaluate().isEmpty; step++) {
      await tester.drag(lists.at(list), const Offset(0, -120), warnIfMissed: false);
      await tester.pump();
    }
    if (finder.evaluate().isNotEmpty) return;
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _reveal(tester, finder);
  await tester.ensureVisible(finder.first);
  await _idle(tester);
  await tester.tap(finder.first);
  await _idle(tester);
}

Future<void> _key(WidgetTester tester, String key) =>
    _tap(tester, find.byKey(ValueKey(key)));

/// The soft keyboard comes up once a field of the dialog is in use.
Future<void> _keyboard(WidgetTester tester, UiVariant variant) async {
  if (variant.platform != TargetPlatform.android) return;
  tester.view.viewInsets = const FakeViewPadding(bottom: 300);
  addTearDown(tester.view.resetViewInsets);
  await _idle(tester);
}

Future<void> _nav(WidgetTester tester, String id) =>
    _key(tester, 'home_nav_$id');

Future<void> _menu(WidgetTester tester, String id) async {
  await revealWorkspaceMenuItem(tester, id);
  await _key(tester, id);
}

Future<void> _settings(WidgetTester tester, String section) async {
  await _menu(tester, 'local_profile_preferences_toggle');
  // Phones pick the category from a menu that a test tap does not reliably
  // reach at 320 px, so choose it directly there.
  final picker = find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButton<String> &&
        (widget.items?.any((item) => item.value == section) ?? false),
  );
  if (picker.evaluate().isNotEmpty) {
    tester.widget<DropdownButton<String>>(picker.first).onChanged!(section);
  } else {
    await openSettingsCategory(tester, section, ifAvailable: true);
  }
  await _idle(tester);
}

const _small = [
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(() async {
    await loadUiFonts();
    _crypto = VaultCrypto(await SodiumSumoInit.init());
  });

  for (final v in uiVariants) {
    testWidgets('start empty ${v.name}', (tester) async {
      await _case(tester, 'local_start', v, profile: false);
    });
    testWidgets('start profile ${v.name}', (tester) async {
      await _case(tester, 'local_unlock', v, unlock: false);
    });
    testWidgets('hosts ${v.name}', (tester) async {
      await _case(tester, 'local_hosts', v);
    });
    testWidgets('groups ${v.name}', (tester) async {
      await _case(tester, 'local_groups', v, act: () => _nav(tester, 'groups'));
    });
    testWidgets('snippets ${v.name}', (tester) async {
      await _case(
        tester,
        'local_snippets',
        v,
        act: () => _nav(tester, 'snippets'),
      );
    });
    testWidgets('credentials ${v.name}', (tester) async {
      await _case(
        tester,
        'local_credentials',
        v,
        act: () => _nav(tester, 'keychain'),
      );
    });
    testWidgets('settings account ${v.name}', (tester) async {
      await _case(
        tester,
        'local_account',
        v,
        act: () => _settings(tester, 'account'),
      );
    });
    testWidgets('settings security ${v.name}', (tester) async {
      await _case(
        tester,
        'local_security',
        v,
        act: () => _settings(tester, 'security'),
      );
    });
    testWidgets('settings data ${v.name}', (tester) async {
      await _case(tester, 'local_data', v, act: () => _settings(tester, 'data'));
    });
  }

  for (final v in uiVariants.where((v) => _small.contains(v.name))) {
    testWidgets('start errors ${v.name}', (tester) async {
      await _case(
        tester,
        'local_create_error',
        v,
        profile: false,
        keyboard: 300,
        act: () async {
          final field = find.byKey(
            const ValueKey('local_profile_create_password'),
          );
          await _reveal(tester, field);
          await tester.ensureVisible(field);
          await tester.enterText(field, 'short');
          await _key(tester, 'local_profile_create_button');
        },
      );
    });
    testWidgets('unlock error ${v.name}', (tester) async {
      await _case(
        tester,
        'local_unlock_error',
        v,
        unlock: false,
        keyboard: 300,
        act: () async {
          final field = find.byKey(
            const ValueKey('local_profile_unlock_password'),
          );
          await _reveal(tester, field);
          await tester.ensureVisible(field);
          await tester.enterText(field, 'wrong password here');
          await _key(tester, 'local_profile_unlock_button');
        },
      );
    });
    testWidgets('catalog error ${v.name}', (tester) async {
      await _case(
        tester,
        'local_catalog_error',
        v,
        profile: false,
        broken: _FailingCatalog(),
      );
    });
    testWidgets('empty pages ${v.name}', (tester) async {
      await _case(tester, 'local_hosts_empty', v, data: false);
    });
    for (final page in ['groups', 'snippets', 'keychain']) {
      testWidgets('empty $page ${v.name}', (tester) async {
        await _case(
          tester,
          'local_${page}_empty',
          v,
          data: false,
          act: () => _nav(tester, page),
        );
      });
    }
    for (final (name, page, add) in [
      ('group', 'groups', 'local_group_add'),
      ('snippet', 'snippets', 'local_snippet_add'),
      ('credential', 'keychain', 'local_credential_add'),
    ]) {
      testWidgets('$name dialog ${v.name}', (tester) async {
        await _case(
          tester,
          'local_${name}_dialog',
          v,
          act: () async {
            await _nav(tester, page);
            await _key(tester, add);
            await _keyboard(tester, v);
            await _key(tester, 'local_${name}_save');
          },
        );
      });
    }
    testWidgets('password dialog ${v.name}', (tester) async {
      await _case(
        tester,
        'local_password_dialog',
        v,
        keyboard: 300,
        act: () async {
          await _settings(tester, 'security');
          await _key(tester, 'local_profile_change_password');
          await _keyboard(tester, v);
          await _key(tester, 'local_profile_save_password');
        },
      );
    });
    testWidgets('archive dialog ${v.name}', (tester) async {
      await _case(
        tester,
        'local_archive_dialog',
        v,
        keyboard: 300,
        act: () async {
          await _settings(tester, 'data');
          await _tap(tester, find.byIcon(Icons.download_outlined));
          await _keyboard(tester, v);
          final go = find.byKey(
            const ValueKey('local_archive_password_continue'),
          );
          if (go.evaluate().isNotEmpty) await _tap(tester, go);
        },
      );
    });
  }
}
