// Shared fakes of the Hosts area review (hosts_review_test.dart and
// hosts_dialogs_review_test.dart).
import 'dart:async';
import 'dart:io';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/attachments/host_attachment_service.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/terminal/session_preview.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:sodium/sodium_sumo.dart';

import 'support.dart';

/// support.dart loads the CJK face under its own names only; the themes ask
/// for these, so without them ja and en screenshots show boxes.
Future<void> loadHostsFonts() async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  await loadUiFonts();
  final cjk = File(
    Platform.environment['ATERMIUS_UI_FONTS_CJK'] ??
        '${Platform.environment['HOME']}/.local/share/fonts/NotoSansSC-Regular.otf',
  );
  if (!cjk.existsSync()) return;
  for (final family in [
    'Yu Gothic UI',
    'Noto Sans CJK SC',
    'Noto Sans CJK JP',
    'Noto Sans',
  ]) {
    await (FontLoader(family)..addFont(
          Future.value(ByteData.sublistView(cjk.readAsBytesSync())),
        ))
        .load();
  }
}

/// The variants every dialog is looked at in.
final dialogVariants = [
  for (final variant in uiVariants)
    if (const {
      'desktop_dark_zh',
      'desktop_light_en',
      'phone_light_zh',
      'phone_narrow_ru_large',
    }.contains(variant.name))
      variant,
];

/// Menu text names no family, so the engine's box font would draw it here.
Widget menuFonts(Widget child) => Builder(
  builder: (context) {
    final theme = Theme.of(context);
    final base = theme.popupMenuTheme.labelTextStyle;
    return Theme(
      data: theme.copyWith(
        popupMenuTheme: theme.popupMenuTheme.copyWith(
          labelTextStyle: WidgetStateProperty.resolveWith(
            (states) => base?.resolve(states)?.copyWith(
              fontFamily: 'Roboto',
              fontFamilyFallback: const ['Noto Sans SC'],
            ),
          ),
        ),
      ),
      child: child,
    );
  },
);

class HostsReviewController extends AppController {
  HostsReviewController({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });

  List<HostAttachmentSummary> attachments = [];
  List<HostAttachmentTransferSummary> transfers = [];
  List<RecycleBinRecord> binned = [];

  @override
  SessionPreview previewDeviceSession(
    String deviceId,
    RemoteSessionInfo session,
  ) => SessionPreview.terminal((resize) async {
    resize(40, 10);
    return TerminalPreviewSource(
      output: Stream.value('root@db-primary:~# uptime\r\n'),
      done: Completer<void>().future,
      close: () async {},
    );
  });

  @override
  List<HostAttachmentSummary> hostAttachments(String hostId) => attachments;

  @override
  Future<List<HostAttachmentTransferSummary>> hostAttachmentTransfers(
    String hostId,
  ) async => transfers;

  @override
  Future<List<RecycleBinRecord>> loadRecycleBin() async => binned;
}

/// [reviewController]'s data on a [HostsReviewController].
Future<(HostsReviewController, ClientDatabase)> hostsController({
  bool canWrite = true,
  bool seed = true,
}) async {
  final (base, baseDatabase) = await reviewController(
    canWrite: canWrite,
    seed: seed,
  );
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final app =
      HostsReviewController(
          sodium: await SodiumSumoInit.init(),
          database: database,
          secureStore: ClientSecureStore(),
        )
        ..stage = base.stage
        ..page = base.page
        ..activeVault = base.activeVault;
  app.hosts.addAll(base.hosts);
  app.groups.addAll(base.groups);
  app.credentials.addAll(base.credentials);
  base.dispose();
  await baseDatabase.close();
  return (app, database);
}
