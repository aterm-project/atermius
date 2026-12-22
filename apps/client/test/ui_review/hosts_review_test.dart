// States of the Home Hosts and Groups pages; see support.dart.
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hosts_review_common.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHostsFonts);

  void state(
    String name, {
    List<UiVariant>? variants,
    bool canWrite = true,
    bool seed = true,
    void Function(HostsReviewController app)? prepare,
    Future<void> Function(WidgetTester tester, UiVariant variant)? act,
  }) {
    for (final variant in variants ?? uiVariants) {
      testWidgets('$name ${variant.name}', (tester) async {
        final (app, database) = await hostsController(
          canWrite: canWrite,
          seed: seed,
        );
        prepare?.call(app);
        final found = await reviewUi(
          tester,
          name: name,
          variant: variant,
          home: () => menuFonts(AppShell(controller: app)),
          act: act == null ? null : () => act(tester, variant),
        );
        app.dispose();
        await database.close();
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
  }

  Finder overflow(String id) => find.descendant(
    of: find.byKey(ValueKey('host_connect_$id')),
    matching: find.byIcon(Icons.more_horiz),
  );

  state('home');
  state('empty', seed: false);
  state(
    'no_match',
    act: (tester, _) => tester.enterText(
      find.byKey(const ValueKey('cloud_home_search')),
      'nothing-is-called-this-anywhere',
    ),
  );
  state(
    'searching',
    variants: dialogVariants,
    act: (tester, _) => tester.enterText(
      find.byKey(const ValueKey('cloud_home_search')),
      'European',
    ),
  );
  state('readonly', canWrite: false);
  state(
    'many',
    variants: dialogVariants,
    prepare: (app) => app.hosts.addAll([
      for (var i = 100; i < 400; i++)
        HostRecord(
          id: 'm$i',
          name: 'node-$i',
          address: '198.51.100.${i % 250}',
          username: 'ubuntu',
          tags: i.isEven ? const ['kubernetes-worker', 'europe-west'] : const [],
        ),
    ]),
  );
  state(
    'card_menu',
    variants: dialogVariants,
    act: (tester, _) async {
      await tester.ensureVisible(overflow('h1'));
      await settleUi(tester);
      await tester.tap(overflow('h1'));
    },
  );
  state(
    'card_menu_readonly',
    variants: dialogVariants,
    canWrite: false,
    act: (tester, _) async {
      await tester.ensureVisible(overflow('h1'));
      await settleUi(tester);
      await tester.tap(overflow('h1'));
    },
  );
  state(
    'delete_confirm',
    variants: dialogVariants,
    act: (tester, _) async {
      await tester.ensureVisible(overflow('h3'));
      await settleUi(tester);
      await tester.tap(overflow('h3'));
      await settleUi(tester);
      final delete = find.byKey(const ValueKey('host-delete-h3'));
      await tester.ensureVisible(delete);
      await settleUi(tester);
      await tester.tap(delete);
    },
  );
  state(
    'group_menu',
    variants: dialogVariants,
    act: (tester, _) => tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('cloud_group_tile_g-eu')),
        matching: find.byIcon(Icons.more_horiz),
      ),
    ),
  );
  state(
    'add_menu',
    variants: dialogVariants,
    act: (tester, _) =>
        tester.tap(find.byKey(const ValueKey('cloud_home_add'))),
  );
  state(
    'sort_menu',
    variants: dialogVariants,
    act: (tester, _) => tester.tap(find.byIcon(Icons.sort_rounded).first),
  );
  state('groups', prepare: (app) => app.page = WorkspacePage.groups);
  state(
    'groups_empty',
    variants: dialogVariants,
    seed: false,
    prepare: (app) => app.page = WorkspacePage.groups,
  );
  state(
    'groups_readonly',
    variants: dialogVariants,
    canWrite: false,
    prepare: (app) => app.page = WorkspacePage.groups,
  );
  state('files', prepare: (app) => app.page = WorkspacePage.sftp);
}
