// Screenshots and automatic findings of the native iPhone interface; see
// ios_review_fixture.dart. One walk per variant and group of pages.
import 'package:flutter/cupertino.dart' show CupertinoButton;
import 'package:flutter/foundation.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/ios_native/ios_large_title_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ios_review_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadIosFonts);

  void walk(
    String area,
    Future<void> Function(IosShoot s, IosFixture f) body, {
    bool seed = true,
    bool unlock = true,
    bool empty = false,
    List<IosVariant> variants = iosVariants,
  }) {
    for (final variant in variants) {
      testWidgets('$area ${variant.name}', (tester) async {
        final f = IosFixture();
        await tester.runAsync(() => f.setUp(seed: seed));
        if (empty) await tester.runAsync(f.forgetProfile);
        final s = IosShoot(tester, variant, area);
        try {
          await s.start(f.flow());
          if (unlock) await s.unlock();
          await body(s, f);
          await s.end();
        } finally {
          debugDefaultTargetPlatformOverride = null;
          debugDisableShadows = true;
          await tester.runAsync(f.tearDown);
        }
      });
    }
  }

  walk('lock', unlock: false, (s, f) async {
    await s.shot('unlock');
    await s.tester.enterText(
      s.key('local_profile_unlock_password'),
      'wrong password here',
    );
    await s.tapKey('local_profile_unlock_button');
    await s.shot('unlock_error');
  });

  walk('home', (s, f) async {
    await s.shot('hosts');
    await s.tapKey('ios_hosts_more_button');
    await s.shot('hosts_more_menu');
    await s.pop();
    await s.tapKey('ios_hosts_add_button');
    await s.shot('hosts_add_menu');
    await s.pop();
    await s.tapKey('ios_hosts_sort_button');
    await s.shot('hosts_sort_menu');
    await s.pop();
    await s.reveal(s.key('local_host_${f.hostIds[0]}'));
    await s.tester.drag(
      s.key('local_host_${f.hostIds[0]}'),
      const Offset(-220, 0),
    );
    await s.shot('hosts_swipe');
    await s.tester.drag(
      s.key('local_host_${f.hostIds[0]}'),
      const Offset(220, 0),
    );
    await s.idle();
    await s.tester.tapAt(const Offset(200, 60));
    await s.idle();
    await s.reveal(s.key('local_host_${f.hostIds[0]}'));
    final hold = await s.tester.startGesture(
      s.tester.getCenter(s.key('local_host_${f.hostIds[0]}')),
    );
    for (var i = 0; i < 24; i++) {
      await s.tester.pump(const Duration(milliseconds: 60));
    }
    await hold.up();
    await s.idle();
    if (f.ssh.sessions.isNotEmpty) debugPrint('HOLD CONNECTED');
    await s.shot('hosts_context');
    await s.tester.tapAt(const Offset(5, 60));
    await s.idle();
    await s.tester.drag(
      find.byType(Scrollable).first,
      const Offset(0, -3000),
      warnIfMissed: false,
    );
    await s.rest();
    await s.shot('hosts_bottom');
    s.tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(0);
    await s.idle();
    await s.search('local_home_search', 'web');
    await s.shot('hosts_search');
    await s.search('local_home_search', 'nothing-matches');
    await s.shot('hosts_no_match');
    await s.search('local_home_search', 'ssh root@10.1.1.1');
    await s.shot('hosts_quick_connect');
    await s.search('local_home_search', 'ssh -p');
    await s.shot('hosts_quick_error');
    await s.search('local_home_search', 'web');
    final cancel = find.byType(CupertinoButton);
    if (cancel.evaluate().isNotEmpty) await s.tap(cancel.last);
    await s.shot('hosts_search_cancelled');
    await s.search('local_home_search', '');
    final again = find.byType(CupertinoButton);
    if (again.evaluate().isNotEmpty) await s.tap(again.last);
    await s.tapKey('local_host_group_${f.groupId}');
    await s.shot('group');
    await s.tapKey('ios_group_more_${f.groupId}');
    await s.shot('group_menu');
    await s.pop();
    await s.tapKey('local_host_group_${f.subGroupId}');
    await s.shot('subgroup');
  });

  walk('tabs', (s, f) async {
    await s.tapKey('ios_tab_files');
    await s.shot('files');
    await s.tapKey('local_host_${f.hostIds[0]}');
    await s.shot('files_choose');
    await s.tester.tapAt(const Offset(5, 60));
    await s.idle();
    await s.tapKey('ios_tab_snippets');
    await s.shot('snippets');
    await s.tester.drag(
      find.text('df'),
      // Keep the gesture below the 60% destructive full-swipe threshold.
      Offset(-s.tester.getSize(s.key('local_snippet_list')).width * 0.42, 0),
      warnIfMissed: false,
    );
    await s.shot('snippets_swipe');
    await s.tapKey('ios_tab_settings');
    expect(await s.tapKey('settings_category_forwarding'), isTrue);
    expect(s.key('ssh-forwarding-page'), findsOneWidget);
    await s.shot('forwarding');
    await s.tap(find.byType(IosBackButton));
    await s.tapKey('ios_tab_keychain');
    await s.shot('keychain');
    await s.tapKey('ios_tab_settings');
    await s.shot('settings');
  });

  walk('empty', seed: false, (s, f) async {
    await s.shot('hosts');
    await s.tapKey('ios_tab_files');
    await s.shot('files');
    await s.tapKey('ios_tab_snippets');
    await s.shot('snippets');
    await s.tapKey('ios_tab_settings');
    expect(await s.tapKey('settings_category_forwarding'), isTrue);
    expect(s.key('ssh-forwarding-page'), findsOneWidget);
    await s.shot('forwarding');
    await s.tap(find.byType(IosBackButton));
    await s.tapKey('ios_tab_keychain');
    await s.shot('keychain');
  });

  walk('settings', (s, f) async {
    await s.tapKey('ios_tab_settings');
    await s.shot('root');
    await s.tester.drag(
      s.key('ios_settings_category_list'),
      const Offset(0, -2000),
    );
    await s.rest();
    await s.shot('root_bottom');
    final ids = <String>{
      for (final w in s.tester.allWidgets)
        if (w.key case final ValueKey<String> k
            when k.value.startsWith('settings_category_'))
          k.value.substring('settings_category_'.length),
    };
    await s.tester.drag(
      s.key('ios_settings_category_list'),
      const Offset(0, 2000),
    );
    await s.idle();
    // ignore: avoid_print
    print('SETTINGS $ids');
    for (final id in ids) {
      if (id == 'lock-profile') continue;
      // The list is lazy: rows below the fold are not built yet.
      if (s.key('settings_category_$id').evaluate().isEmpty) {
        await s.tester.scrollUntilVisible(
          s.key('settings_category_$id'),
          200,
          scrollable: find
              .descendant(
                of: s.key('ios_settings_category_list'),
                matching: find.byType(Scrollable),
              )
              .first,
        );
      }
      if (!await s.tapKey('settings_category_$id')) continue;
      await s.shot('page_$id');
      final scrollable = find.descendant(
        of: s.key('settings_page_$id'),
        matching: find.byType(CustomScrollView),
      );
      if (scrollable.evaluate().isNotEmpty) {
        await s.tester.drag(scrollable.last, const Offset(0, -5000));
        await s.rest();
        await s.shot('page_${id}_bottom');
      }
      final back = s.key('ios_settings_back_button');
      if (back.evaluate().isNotEmpty) {
        await s.tap(back);
      } else {
        await s.tap(find.byType(IosBackButton), what: 'back of $id');
      }
      if (s.key('ios_settings_category_list').evaluate().isEmpty) {
        await s.tapKey('ios_tab_settings');
      }
    }
  });

  walk('sheets', (s, f) async {
    await s.tapKey('ios_host_info_${f.hostIds[0]}');
    await s.shot('host_editor');
    final form = s.tester.state<ScrollableState>(
      find
          .ancestor(
            of: s.key('local_host_name'),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    if (s.key('local_host_ios_advanced_toggle').evaluate().isEmpty) {
      await s.tester.scrollUntilVisible(
        s.key('local_host_ios_advanced_toggle'),
        200,
        scrollable: find
            .ancestor(
              of: s.key('local_host_name'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await s.tapKey('local_host_ios_advanced_toggle');
    await s.shot('host_editor_advanced');
    // At the largest text the advanced rows push the name field out of the list.
    form.position.jumpTo(0);
    await s.rest();
    await s.tester.enterText(s.key('local_host_name'), 'changed');
    await s.tester.enterText(s.key('local_host_address'), '');
    await s.tapKey('local_host_save');
    await s.shot('host_editor_error');
  });

  walk('editors', (s, f) async {
    await s.tapKey('ios_hosts_add_button');
    await s.tapKey('ios_menu_local_host_add');
    await s.shot('host_new');
    await s.tapKey('local_host_save');
    await s.shot('host_new_error');
    await s.pop();
    await s.tapKey('ios_hosts_add_button');
    await s.tapKey('ios_menu_local_host_add_group');
    await s.shot('group_new');
    await s.tapKey('local_group_save');
    await s.shot('group_new_error');
    await s.pop();
    await s.tapKey('ios_tab_snippets');
    await s.tapKey('local_snippet_add');
    await s.shot('snippet_new');
    await s.tapKey('local_snippet_save');
    await s.shot('snippet_new_error');
    await s.pop();
    await s.tapKey('ios_tab_keychain');
    await s.tapKey('local_credential_add');
    await s.shot('credential_new');
    await s.tapKey('local_credential_save');
    await s.shot('credential_new_error');
  });

  walk('session', (s, f) async {
    await s.tapKey('local_host_${f.hostIds[0]}');
    await s.shot('host_key');
    await s.tapKey('local_ssh_host_key_approve');
    f.ssh.sessions.last.write_(
      'Last login: Tue Dec 22\r\nroot@db-primary:~# uptime\r\n 10:00 up 3 days\r\nroot@db-primary:~# ',
    );
    await s.shot('terminal');
    await s.tapKey('ios_session_bar_more');
    await s.shot('terminal_menu');
    // Ask to disconnect, photograph the question and leave the session be.
    await s.tapKey('ios_menu_ios_session_disconnect');
    await s.shot('disconnect_confirm');
    await s.tester.tapAt(const Offset(20, 40));
    await s.idle();
    await s.tapKey('ios_session_bar_title');
    await s.shot('switcher');
    await s.pop();
    await s.tapKey('ios_session_bar_back');
    await s.tester.pump(const Duration(seconds: 3));
    await s.shot('pill');
    await s.tapKey('local_host_${f.hostIds[1]}');
    if (s.key('local_ssh_host_key_approve').evaluate().isNotEmpty) {
      await s.tapKey('local_ssh_host_key_approve');
    }
    await s.tapKey('ios_session_bar_title');
    await s.shot('switcher_two');
    await s.pop();
    await s.tapKey('ios_session_bar_more');
    await s.shot('terminal_menu_two');
  });

  walk('start', unlock: false, (s, f) async {
    final create = find.text(
      lookupAppLocalizations(Locale(s.variant.language)).createNewProfile,
    );
    await s.tap(create, what: 'create profile');
    await s.shot('create_sheet');
  });

  walk('first', unlock: false, empty: true, (s, f) async {
    await s.shot('create');
  });

  walk('ipad', variants: iPadVariants, (s, f) async {
    await s.shot('home');
    await s.tap(
      find.text(lookupAppLocalizations(Locale(s.variant.language)).settings),
      what: 'sidebar settings',
    );
    await s.shot('settings');
    for (final id in ['workspace', 'remote-access', 'shortcuts']) {
      final category = s.key('settings_category_$id');
      // Not on iOS: the background service and start at login.
      expect(
        category,
        id == 'remote-access' ? findsNothing : findsOneWidget,
      );
      if (category.evaluate().isEmpty) continue;
      await s.tap(category);
      await s.shot('settings_$id');
    }
  });
}
