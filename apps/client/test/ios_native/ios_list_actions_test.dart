import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/cloud_workspace/host_card.dart';
import 'package:aterm_client/ui/ios_native/ios_group_detail_page.dart';
import 'package:aterm_client/ui/ios_native/ios_host_favorite.dart';
import 'package:aterm_client/ui/ios_native/ios_snippet_copy.dart';
import 'package:aterm_client/ui/ios_native/ios_snippets_tab.dart';
import 'package:aterm_client/ui/ios_native/ios_workspace_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _host = HostRecord(
  id: 'edge',
  name: 'Edge',
  address: 'example.test',
  groupId: 'folder',
  online: true,
);

Finder _key(String id) => find.byKey(ValueKey(id));

Future<void> _pump(
  WidgetTester tester,
  WidgetBuilder builder, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizationSetup.delegates,
      supportedLocales: AppLocalizationSetup.locales,
      theme: buildAppTheme(platform: TargetPlatform.iOS),
      home: Scaffold(body: Builder(builder: builder)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'folder row keeps SFTP and online status across both favorite actions',
    (tester) async {
      final search = TextEditingController();
      addTearDown(search.dispose);
      var host = _host;
      await _pump(
        tester,
        (_) => StatefulBuilder(
          builder: (context, update) => IosWorkspaceScope(
            data: IosWorkspaceData(
              hosts: [host],
              groups: const [GroupRecord(id: 'folder', name: 'Folder')],
              search: search,
              connect: (_) => fail('Unexpected connection'),
              openFiles: (_) => fail('Unexpected SFTP'),
              edit: (_) => fail('Unexpected editor'),
              delete: (_) => fail('Unexpected deletion'),
              hostActions: (shown) => [
                IosHostFavoriteAction(context, shown, () {
                  update(
                    () => host = shown.copyWith(isFavorite: !shown.isFavorite),
                  );
                }),
              ],
            ),
            child: const IosGroupDetailPage(groupId: 'folder'),
          ),
        ),
      );

      final row = _key('local_host_edge');
      final star = _key('ios_host_favorite_edge');
      expect(star, findsNothing);
      await tester.drag(row, const Offset(120, 0));
      await tester.pumpAndSettle();
      expect(_key('ios_host_swipe_sftp_edge'), findsOneWidget);
      expect(find.text('收藏'), findsOneWidget);
      await tester.tap(_key('ios_host_swipe_favorite_edge'));
      await tester.pumpAndSettle();
      expect(star, findsOneWidget);
      expect(_key('ios_host_online_edge'), findsOneWidget);

      // CupertinoContextMenu claims the gesture midway through its preview.
      final hold = await tester.startGesture(tester.getCenter(row));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      await hold.up();
      await tester.pumpAndSettle();
      expect(find.text('取消收藏'), findsOneWidget);
      await tester.tap(find.text('取消收藏'));
      await tester.pumpAndSettle();
      expect(star, findsNothing);
      expect(host.isFavorite, isFalse);
    },
  );

  testWidgets('wide iOS cards only offer favorites for a writable Vault', (
    tester,
  ) async {
    var toggles = 0;
    for (final writable in [false, true]) {
      await _pump(tester, (context) {
        final card = CloudHostCard(
          host: _host.copyWith(isFavorite: true),
          canWrite: writable,
          group: null,
          groupReferenceIssue: null,
          jumpHostName: null,
          jumpHostRouteIssue: null,
          onConnect: () {},
          onSftp: () {},
          onScp: () {},
          onEdit: () {},
          onDelete: () {},
          onFavorite: () => toggles++,
          onAttachments: () {},
        );
        return Center(child: SizedBox(width: 400, height: 90, child: card));
      }, size: const Size(900, 760));
      final cardFinder = find.byType(CloudHostCard);
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
      await tester.longPress(cardFinder);
      await tester.pumpAndSettle();
      expect(find.text('取消收藏'), writable ? findsOneWidget : findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.drag(cardFinder, const Offset(100, 0));
      await tester.pumpAndSettle();
      final swipe = _key('ios_host_swipe_favorite_edge');
      expect(swipe, writable ? findsOneWidget : findsNothing);
      if (writable) {
        await tester.tap(swipe);
        await tester.pumpAndSettle();
      }
    }
    expect(toggles, 1);
  });

  testWidgets(
    'copy uses the exact script, quotes arguments and masks credentials',
    (tester) async {
      const snippets = [
        SnippetRecord(id: 'script', title: 'Script', body: '  pwd\n  date\n'),
        SnippetRecord(
          id: 'cmd',
          title: 'Command',
          body: '',
          executionMode: SnippetExecutionMode.bashCommand,
          program: 'echo',
          parameters: [
            SnippetParameter.text(name: 'text', defaultValue: 'hello there'),
            SnippetParameter.text(name: 'name'),
            SnippetParameter.credential(
              name: 'token',
              credentialId: 'private-id',
            ),
          ],
          arguments: [
            SnippetArgument.reference('text'),
            SnippetArgument.reference('name'),
            SnippetArgument.reference('token'),
          ],
        ),
      ];
      final writes = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final search = TextEditingController();
      addTearDown(search.dispose);
      await _pump(
        tester,
        (context) => IosWorkspaceScope(
          data: IosWorkspaceData(
            hosts: const [],
            groups: const [],
            search: search,
            connect: (_) {},
            edit: (_) {},
            delete: (_) {},
            hostActions: (_) => const [],
            snippets: [
              for (final item in snippets)
                IosSnippetItem(
                  id: item.id,
                  title: item.title,
                  preview: 'bash',
                  tags: const ['a-very-long-tag'],
                ),
            ],
            editSnippet: (_) => fail('Unexpected editor'),
            runSnippet: (_) => fail('Unexpected execution'),
            copySnippet: (id) => copyIosSnippet(
              context,
              snippets.singleWhere((snippet) => snippet.id == id),
            ),
          ),
          child: const IosSnippetsTab(),
        ),
        size: const Size(320, 700),
      );
      for (final snippet in snippets) {
        final button = _key('ios_snippet_copy_${snippet.id}');
        expect(tester.getSize(button).width, greaterThanOrEqualTo(44));
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          find.text(snippet.id == 'script' ? '已复制' : '已复制 执行预览'),
          findsOneWidget,
        );
      }
      expect(writes, [
        snippets.first.body,
        "'echo' 'hello there' '{name}' '[Credential secret hidden: token]'",
      ]);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );
}
