// Dialogs and panels opened from the Home hosts page; see support.dart.
import 'dart:async';

import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ui/device_host_windows.dart';
import 'package:aterm_client/ui/host_session_chooser.dart';
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/attachments/host_attachment_service.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/host_activity.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:aterm_client/ui/home_add_sharing_row.dart';
import 'package:aterm_client/ui/host_activity_ui.dart';
import 'package:aterm_client/ui/host_attachments_dialog.dart';
import 'package:aterm_client/ui/host_editor_panel.dart';
import 'package:aterm_client/ui/jump_host_picker.dart';
import 'package:aterm_client/ui/multi_protocol_dialogs.dart';
import 'package:aterm_client/ui/record_history_dialog.dart';
import 'package:aterm_client/ui/record_version_compare.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hosts_review_common.dart';
import 'support.dart';

const _longName =
    'a-very-long-host-name-that-people-really-type.internal.example';

const _full = HostRecord(
  id: 'h1',
  name: _longName,
  address: '2001:db8:85a3::8a2e:370:7334',
  port: 22022,
  username: 'operations-team-with-a-long-account-name',
  groupId: 'g-eu',
  credentialId: 'c-key',
  jumpHostId: 'h5',
  tags: [
    'postgres',
    'critical',
    'kubernetes-worker',
    'europe-west-3',
    'owned-by-the-data-platform-team',
  ],
);

const _multi = HostRecord(
  id: 'h9',
  name: 'windows-jump',
  address: '192.0.2.9',
  username: 'Administrator',
  otherEndpoints: [
    HostEndpoint(protocol: HostProtocol.rdp, username: 'Administrator'),
    HostEndpoint(protocol: HostProtocol.vnc),
    HostEndpoint(protocol: HostProtocol.telnet),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHostsFonts);

  /// Opens something over an empty page and looks at it. [scrolled] adds a
  /// second picture from the bottom of the dialog's scroll view.
  void dialog(
    String name,
    FutureOr<void> Function(BuildContext context, HostsReviewController app)
    open, {
    List<UiVariant>? variants,
    void Function(HostsReviewController app)? prepare,
    Future<void> Function(WidgetTester tester)? then,
    bool scrolled = false,
  }) {
    for (final variant in variants ?? dialogVariants) {
      for (final bottom in [false, if (scrolled) true]) {
        final full = bottom ? '${name}_bottom' : name;
        testWidgets('$full ${variant.name}', (tester) async {
          final (app, database) = await hostsController();
          prepare?.call(app);
          final found = await reviewUi(
            tester,
            name: full,
            variant: variant,
            home: () => menuFonts(const Scaffold(body: SizedBox.expand())),
            act: () async {
              unawaited(
                Future.sync(
                  () => open(tester.element(find.byType(SizedBox).first), app),
                ),
              );
              await settleUi(tester);
              await then?.call(tester);
              if (bottom) {
                await settleUi(tester);
                for (final state in tester.stateList<ScrollableState>(
                  find.byType(Scrollable),
                )) {
                  if (state.position.axis == Axis.vertical) {
                    state.position.jumpTo(state.position.maxScrollExtent);
                  }
                }
              }
            },
          );
          app.dispose();
          await database.close();
          expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
        });
      }
    }
  }

  Future<HostRecord?> editor(
    BuildContext context,
    HostsReviewController app, {
    HostRecord? existing,
    HostProtocol protocol = HostProtocol.ssh,
    bool canEdit = true,
    ValueNotifier<String>? vault,
  }) => showHostEditorPanel(
    context,
    existing: existing,
    initialProtocol: protocol,
    groups: app.groups,
    hosts: app.hosts,
    canEdit: canEdit,
    keychain: const [
      HostKeychainChoice(id: 'c-key', label: 'Operations deploy key'),
      HostKeychainChoice(id: 'c-pw', label: 'Windows'),
    ],
    saveVault: vault,
    saveVaultChoices: vault == null
        ? const []
        : const [
            HostSaveVaultChoice(id: 'personal', label: 'Personal'),
            HostSaveVaultChoice(
              id: 'team',
              label: 'Infrastructure team production credentials',
            ),
          ],
    onShowHistory: existing == null ? null : () {},
  );

  dialog(
    'editor_new',
    (context, app) => editor(context, app, vault: ValueNotifier('team')),
    variants: uiVariants,
    scrolled: true,
  );
  dialog(
    'editor_invalid',
    (context, app) => editor(context, app),
    then: (tester) async {
      await tester.tap(find.byKey(const ValueKey('host_editor_save')));
    },
  );
  dialog(
    'editor_full',
    (context, app) => editor(context, app, existing: _full),
    scrolled: true,
  );
  dialog(
    'editor_multi',
    (context, app) => editor(context, app, existing: _multi),
    scrolled: true,
  );
  dialog(
    'editor_readonly',
    (context, app) => editor(context, app, existing: _full, canEdit: false),
  );
  for (final protocol in [
    HostProtocol.rdp,
    HostProtocol.vnc,
    HostProtocol.telnet,
  ]) {
    dialog(
      'editor_${protocol.name}',
      (context, app) => editor(context, app, protocol: protocol),
      scrolled: true,
    );
  }

  dialog(
    'jump_picker',
    (context, app) => showJumpHostPicker(
      context,
      candidates: app.hosts,
      keyPrefix: 'host_editor_jump',
      selectedId: 'h5',
      groups: app.groups,
    ),
  );
  dialog(
    'same_address',
    (context, app) => showSameAddressHostPrompt(
      context,
      draft: const HostRecord(
        id: 'new',
        name: 'gateway-desktop',
        address: '10.0.1.21',
        username: 'Administrator',
        protocol: HostProtocol.rdp,
        port: 3389,
      ),
      existing: app.hosts,
    ),
  );
  dialog(
    'merge_hosts',
    (context, app) => showMergeHostsDialog(context, hosts: app.hosts),
    prepare: (app) => app.hosts.addAll(const [
      HostRecord(
        id: 'r1',
        name: '$_longName (RDP)',
        address: '10.0.1.21',
        username: 'Administrator',
        protocol: HostProtocol.rdp,
        port: 3389,
      ),
      HostRecord(
        id: 'r2',
        name: 'db-primary-console',
        address: '10.0.1.21',
        protocol: HostProtocol.vnc,
        port: 5900,
      ),
    ]),
  );
  dialog(
    'properties',
    (context, app) =>
        showHostProperties(context, _full, state: 'Connected', onEdit: () {}),
  );
  dialog(
    'maintenance_confirm',
    (context, app) => confirmHostMaintenance(
      context,
      _full,
      HostMaintenance(
        hostId: 'h1',
        setBy: 'u',
        until: DateTime(2026, 12, 22, 18, 30),
        note:
            'Replacing the disks of the storage array. Please do not restart '
            'any service until the rebuild has finished.',
      ),
    ),
  );
  dialog(
    'maintenance',
    (context, app) => showHostMaintenanceDialog(context, app, _full),
  );
  dialog(
    'serial',
    (context, app) => showHomeSerialConsoleDialog(
      context,
      listPorts: () async => ['COM1', 'COM3'],
    ),
  );
  dialog(
    'serial_no_ports',
    (context, app) =>
        showHomeSerialConsoleDialog(context, listPorts: () async => []),
  );
  dialog(
    'attachments',
    (context, app) =>
        showHostAttachmentsDialog(context, app: app, host: app.hosts.first),
    prepare: (app) {
      app.attachments = [
        for (var i = 0; i < 6; i++)
          HostAttachmentSummary(
            blobId: 'blob-$i',
            fileName: i == 0
                ? 'network-diagram-of-the-whole-european-region-final-v12.pdf'
                : 'notes-$i.txt',
            mediaType: i == 0
                ? 'application/vnd.openxmlformats-officedocument.document'
                : 'text/plain',
            totalSize: 2048 * (i + 1),
          ),
      ];
      app.transfers = const [
        HostAttachmentTransferSummary(
          blobId: 'blob-1',
          direction: 'upload',
          state: 'failed',
          completedObjects: 0,
          totalObjects: 1,
          transferredBytes: 17,
          totalBytes: 4096,
          canResume: true,
        ),
      ];
    },
  );
  dialog(
    'attachments_empty',
    (context, app) =>
        showHostAttachmentsDialog(context, app: app, host: app.hosts.first),
  );

  RecordHistory history() => RecordHistory(
    recordId: 'h1',
    historyLimit: 20,
    entries: [
      for (var i = 0; i < 6; i++)
        RecordHistoryEntry(
          revisionId: 'aaaaaaaa-0000-4000-8000-00000000001$i',
          commitSeq: '${6 - i}',
          createdAt: DateTime(2026, 12, 20 - i, 9, 30),
          verified: i != 4,
          isCurrent: i == 0,
          deviceId: 'local-device',
          operation: i == 5 ? 'create' : 'update',
          plaintext: i == 4
              ? null
              : {
                  'name': 'db-primary',
                  'type': 'host',
                  'address': 'host-$i.example',
                  'port': 22,
                  'username': 'root',
                },
        ),
    ],
  );
  for (final (name, load) in <(String, Future<RecordHistory> Function())>[
    ('history', () async => history()),
    (
      'history_empty',
      () async =>
          RecordHistory(recordId: 'h1', historyLimit: 20, entries: const []),
    ),
    (
      'history_error',
      () async => throw const ApiException(
        statusCode: 500,
        code: 'INTERNAL',
        message: 'internal error',
      ),
    ),
  ]) {
    dialog(
      name,
      (context, app) => showAppDialog<void>(
        context: context,
        builder: (_) => RecordHistoryDialog(
          app: app,
          recordId: 'h1',
          recordName: _longName,
          loadHistoryForTesting: load,
        ),
      ),
    );
  }
  dialog(
    'version_compare',
    (context, app) => showRecordVersionCompareDialog(
      context,
      versionTime: '2026-12-19 09:30',
      intro: 'The version is saved as a new one.',
      rows: recordVersionCompareRows(
        l10n: context.l10n,
        current: {
          'type': 'host',
          'name': _longName,
          'address': '2001:db8:85a3::8a2e:370:7334',
          'port': 22022,
          'username': 'root',
          'tags': ['prod', 'critical'],
          'password': 'x',
        },
        version: {
          'type': 'host',
          'name': 'db-primary',
          'address': '10.0.1.21',
          'port': 22,
          'username': 'root',
          'tags': ['prod'],
          'password': 'y',
        },
        referenceName: (kind, id) => null,
      ),
    ),
  );

  // Group editor and recycle bin are reached through the pages themselves.
  void page(
    String name,
    Future<void> Function(WidgetTester tester) act, {
    void Function(HostsReviewController app)? prepare,
  }) {
    for (final variant in dialogVariants) {
      testWidgets('$name ${variant.name}', (tester) async {
        final (app, database) = await hostsController();
        prepare?.call(app);
        final found = await reviewUi(
          tester,
          name: name,
          variant: variant,
          home: () => menuFonts(AppShell(controller: app)),
          act: () => act(tester),
        );
        app.dispose();
        await database.close();
        expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
      });
    }
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await settleUi(tester);
    await tester.tap(finder);
    await settleUi(tester);
  }

  page(
    'group_new',
    (tester) => tapKey(tester, 'server_group_create'),
    prepare: (app) => app.page = WorkspacePage.groups,
  );
  page('group_new_invalid', (tester) async {
    await tapKey(tester, 'server_group_create');
    await tapKey(tester, 'server_group_save');
  }, prepare: (app) => app.page = WorkspacePage.groups);
  page('group_edit', (tester) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('cloud_group_tile_g-eu')),
        matching: find.byIcon(Icons.more_horiz),
      ),
    );
    await settleUi(tester);
    await tapKey(tester, 'cloud-group-edit-g-eu');
  });

  RecycleBinRecord binned(
    int i,
    String type,
    String name, {
    bool canRestore = true,
  }) => RecycleBinRecord(
    recordId: '2222222$i-2222-4222-8222-222222222222',
    tombstoneRevisionId: 't$i',
    previousRevisionId: 'p$i',
    deletedSeq: '$i',
    recordType: type,
    displayName: name,
    deletedAt: DateTime(2026, 12, 20, 9, 30),
    restoreUntil: DateTime(2027, 1, 20, 9, 30),
    canRestore: canRestore,
    restorePending: false,
    autoPurgeEnabled: i == 1,
  );
  for (final empty in [false, true]) {
    page(
      empty ? 'recycle_empty' : 'recycle',
      (tester) async {
        await tapKey(tester, 'workspace_host_menu');
        await tapKey(tester, 'recycle_bin_open');
      },
      prepare: (app) => app.binned = empty
          ? []
          : [
              binned(1, 'host', _longName),
              binned(2, 'group', 'Production'),
              binned(3, 'credential', 'Operations deploy key', canRestore: false),
              for (var i = 4; i < 9; i++) binned(i, 'snippet', 'snippet $i'),
            ],
    );
  }
  dialog('session_chooser', (context, app) {
    showHostSessionChooser(
      context,
      app,
      HostRecord(
        id: 'h1',
        name: _longName,
        address: '10.0.1.21',
        port: 22,
        username: 'root',
      ),
      windows: const [],
      deviceWindows: [
        for (var i = 0; i < 2; i++)
          DeviceHostWindow(
            RemoteDeviceView(
              deviceId: 'd$i',
              name: 'Operations workstation in the Berlin office $i',
              platform: i == 0 ? 'windows' : 'android',
              online: true,
              remoteAccessEnabled: true,
              locked: false,
              sessionSync: true,
              pinRequired: i == 1,
              pinLocked: false,
              features: const {},
              sessions: const [],
              isSelf: false,
              keyFingerprint: 'SHA256:x',
            ),
            RemoteSessionInfo(
              sessionId: 's$i',
              protocol: RemoteSessionProtocol.ssh,
              kind: RemoteSessionKind.host,
              state: RemoteSessionState.connected,
              attachable: true,
              via: RemoteSessionVia.device,
              startedAt: DateTime.utc(2026, 12, 5, 10),
              hostId: 'h1',
            ),
          ),
      ],
      offerNew: true,
      cloudLabels: true,
      joinable: const [
        CloudSshJoinable(
          sessionId: 'j1',
          hostId: 'h1',
          starter: 'operations-team-member-with-a-long-name',
          columns: 80,
          rows: 24,
          participants: 1,
        ),
      ],
    );
  });

}
