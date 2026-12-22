// Copied from app_update_banner_widget_test.dart for screenshots.
import 'dart:async';

import 'package:aterm_client/app_update/app_update_backend.dart';
import 'package:aterm_client/app_update/app_update_channel.dart';
import 'package:aterm_client/app_update/app_update_controller.dart';

const reviewCurrentTag = 'local-20261124.2-178e1a78f57b';
const reviewNextTag = 'local-20261124.3-0123456789ab';

AppUpdateRelease reviewRelease(String tag) => AppUpdateRelease(
  tag: tag,
  title: 'Atermius $tag',
  page: Uri.parse('https://example.invalid/$tag'),
  assetName: 'atermius-$tag.zip',
  assetUrl: Uri.parse('https://example.invalid/$tag.zip'),
  size: 100,
  sha256: 'a' * 64,
);

class ReviewChannel implements AppUpdateChannel {
  AppUpdateRelease? release;
  @override
  Future<AppUpdateRelease?> latest({
    required String currentTag,
    required AppUpdateTarget target,
    Set<String> excludedTags = const {},
  }) async => excludedTags.contains(release?.tag) ? null : release;
}

class ReviewBackend implements AppUpdateBackend {
  bool installable = true;
  AppUpdateStaged? stagedNow;
  AppUpdateResult? result;
  AppUpdateApplyProblem? applyProblem;
  int applied = 0;
  bool others = false;
  Completer<void>? downloadGate, prepareGate;
  final closedOthers = <bool>[];

  @override
  Future<bool> canInstall() async => installable;
  @override
  Future<AppUpdateStaged?> staged(String currentTag) async => stagedNow;
  @override
  Future<Set<String>> blockedTags() async => {};
  @override
  Future<AppUpdateResult?> takeResult() async => result;
  @override
  Future<bool> metered() async => false;
  @override
  Stream<AppUpdateApplyProblem> get problems => const Stream.empty();
  @override
  Future<AppUpdateStaged?> stage(
    AppUpdateRelease release, {
    required void Function(double fraction) onProgress,
  }) async {
    onProgress(.42);
    await downloadGate?.future;
    onProgress(1);
    await prepareGate?.future;
    return stagedNow = AppUpdateStaged(release: release, path: '/x');
  }

  @override
  Future<AppUpdateApplyProblem?> apply(
    AppUpdateStaged staged, {
    bool closeOthers = false,
  }) async {
    applied++;
    closedOthers.add(closeOthers);
    return applyProblem;
  }

  @override
  Future<bool> othersRunning() async => others;

  @override
  Stream<void> get closeRequests => const Stream.empty();

  @override
  Future<bool> applyOnExit() async => false;

  @override
  Future<void> cleanup(String currentTag) async {}
}

