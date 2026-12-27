import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../domain/vault_wallpaper.dart' show WallpaperSyncAvailability;
import '../storage/wallpaper_store.dart';
import '../sync/wallpaper_sync.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'apple_hig.dart';
import 'ios_native/ios_native.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';
import 'wallpaper.dart';

/// Returns the picked image content, or null when the user cancelled.
typedef WallpaperImagePicker = Future<Uint8List?> Function();

/// Opens the platform picker for PNG/JPEG/WebP. Only the content is used and
/// the path is never stored or logged. Nothing is loaded eagerly: browsers
/// hand over a lazy blob-slice stream, native platforms a path.
Future<Uint8List?> pickWallpaperImageBytes() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: wallpaperAllowedExtensions,
    allowMultiple: false,
    withData: false,
    withReadStream: kIsWeb,
  );
  final files = result?.files ?? const <PlatformFile>[];
  if (files.isEmpty) return null;
  if (files.length != 1) {
    throw const WallpaperImageException(WallpaperImageError.unsupported);
  }
  return readPickedWallpaperFile(files.single);
}

/// Reads a picked file within [maxBytes]: the reported size is checked
/// before any content is requested, and the content read itself stops at
/// the bound (a source that grows or under-reports its size is cut off).
@visibleForTesting
Future<Uint8List> readPickedWallpaperFile(
  PlatformFile file, {
  int maxBytes = wallpaperMaxEncodedBytes,
}) async {
  const tooLarge = WallpaperImageException(WallpaperImageError.tooLarge);
  if (file.size > maxBytes) throw tooLarge;
  try {
    if (file.readStream case final stream?) {
      return await readBoundedWallpaperBytes(stream, maxBytes: maxBytes);
    }
    if (file.bytes case final bytes?) {
      if (bytes.length > maxBytes) throw tooLarge;
      return bytes;
    }
    final path = kIsWeb ? null : file.path;
    if (path == null) {
      throw const WallpaperImageException(WallpaperImageError.corrupt);
    }
    return await readWallpaperSourceFile(path, maxBytes: maxBytes);
  } on WallpaperSourceTooLargeException {
    throw tooLarge;
  } on WallpaperImageException {
    rethrow;
  } on Object {
    throw const WallpaperImageException(WallpaperImageError.storage);
  }
}

String wallpaperErrorText(AppLocalizations l10n, WallpaperImageError error) =>
    switch (error) {
      WallpaperImageError.tooLarge => l10n.wallpaperErrorTooLarge(
        wallpaperMaxEncodedBytes ~/ (1024 * 1024),
      ),
      WallpaperImageError.unsupported => l10n.wallpaperErrorUnsupported,
      WallpaperImageError.corrupt => l10n.wallpaperErrorCorrupt,
      WallpaperImageError.dimensions => l10n.wallpaperErrorDimensions(
        wallpaperMaxSourceSide,
      ),
      WallpaperImageError.storage => l10n.wallpaperErrorStorage,
    };

/// Theme settings card: preview, choose/replace, remove, layout mode, blur and
/// color overlay opacity.
class WallpaperSettings extends StatefulWidget with IosFlushSettingsChild {
  const WallpaperSettings({this.controller, this.pickImage, super.key});

  final WallpaperController? controller;
  final WallpaperImagePicker? pickImage;

  @override
  State<WallpaperSettings> createState() => _WallpaperSettingsState();
}

class _WallpaperSettingsState extends State<WallpaperSettings> {
  WallpaperImageError? _pickError;
  bool _picking = false;

  WallpaperController get _wallpapers =>
      widget.controller ?? WallpaperController.of(context);

  Future<void> _choose() async {
    if (_picking || _wallpapers.busy) return;
    setState(() {
      _picking = true;
      _pickError = null;
    });
    try {
      final bytes = await (widget.pickImage ?? pickWallpaperImageBytes)();
      if (bytes == null || !mounted) return;
      await _wallpapers.setImageBytes(bytes);
    } on WallpaperImageException catch (error) {
      if (mounted) setState(() => _pickError = error.error);
    } on Object {
      if (mounted) setState(() => _pickError = WallpaperImageError.storage);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  /// The color overlay opacity in percent: the user's value, or the automatic
  /// one, which depends on the theme, the image and the layout.
  int _overlayPercent(BuildContext context, WallpaperController wallpapers) =>
      (wallpaperOverlayAlpha(
                wallpaperDarkPaletteOf(context),
                wallpapers.luminance,
                pane: wallpapers.mode == WallpaperLayoutMode.panes,
                overlay: wallpapers.overlay,
              ) *
              100)
          .round()
          .clamp(0, 100);

  Widget _buildIos(BuildContext context, WallpaperController wallpapers) {
    final l10n = context.l10n;
    final colors = IosColors.of(context);
    final hairline = IosMetrics.hairline(context);
    final overlayPercent = _overlayPercent(context, wallpapers);
    final busy = _picking || wallpapers.busy;
    final error = _pickError ?? wallpapers.lastError;
    final missing =
        wallpapers.status == WallpaperStatus.missing ||
        wallpapers.status == WallpaperStatus.failed;
    return Column(
      key: const ValueKey('wallpaper_settings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            IosMetrics.rowPaddingH,
            14,
            IosMetrics.rowPaddingH,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IosIconTile(
                    icon: Icons.wallpaper_rounded,
                    color: colors.cyan,
                    size: 28,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      l10n.wallpaperSettingTitle,
                      style: IosType.headline.copyWith(color: colors.label),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _Preview(
                controller: wallpapers,
                radius: 14,
                ios: true,
                label: wallpapers.active
                    ? null
                    : wallpapers.status == WallpaperStatus.loading
                    ? l10n.wallpaperLoading
                    : l10n.wallpaperNoImage,
              ),
              if (error != null || missing) ...[
                const SizedBox(height: 8),
                Text(
                  error != null
                      ? wallpaperErrorText(l10n, error)
                      : l10n.wallpaperMissing,
                  key: const ValueKey('wallpaper_error'),
                  style: IosType.footnote.copyWith(color: colors.destructive),
                ),
              ],
            ],
          ),
        ),
        SizedBox(
          height: hairline,
          child: ColoredBox(color: colors.separator),
        ),
        IosListRow(
          key: const ValueKey('wallpaper_choose'),
          tinted: true,
          enabled: !busy,
          leading: Icon(
            Icons.photo_library_rounded,
            size: 22,
            color: colors.tint,
          ),
          title: Text(
            wallpapers.hasImage
                ? l10n.wallpaperReplaceImage
                : l10n.wallpaperChooseImage,
          ),
          trailing: busy ? const CupertinoActivityIndicator(radius: 9) : null,
          onTap: busy ? null : () => unawaited(_choose()),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: IosMetrics.rowPaddingH,
          ),
          child: SizedBox(
            height: hairline,
            child: ColoredBox(color: colors.separator),
          ),
        ),
        IosListActionRow(
          key: const ValueKey('wallpaper_reset'),
          label: l10n.wallpaperReset,
          icon: Icons.delete_outline_rounded,
          destructive: true,
          onTap: busy || !wallpapers.hasImage
              ? null
              : () {
                  setState(() => _pickError = null);
                  unawaited(wallpapers.reset());
                },
        ),
        if (wallpapers.hasImage) ...[
          SizedBox(
            height: hairline,
            child: ColoredBox(color: colors.separator),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.rowPaddingH,
              12,
              IosMetrics.rowPaddingH,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.wallpaperModeTitle,
                  style: IosType.subheadline.copyWith(
                    color: colors.label,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Semantics(
                  container: true,
                  label: l10n.wallpaperModeTitle,
                  child: SizedBox(
                    width: double.infinity,
                    child:
                        CupertinoSlidingSegmentedControl<WallpaperLayoutMode>(
                          groupValue: wallpapers.mode,
                          backgroundColor: colors.fill,
                          thumbColor: colors.isDark
                              ? const Color(0xFF636366)
                              : Colors.white,
                          onValueChanged: (mode) {
                            if (mode == null || mode == wallpapers.mode) return;
                            AppleHaptics.selection(context);
                            wallpapers.setMode(mode);
                          },
                          children: {
                            for (final mode in WallpaperLayoutMode.values)
                              mode: KeyedSubtree(
                                key: ValueKey('wallpaper_mode_${mode.code}'),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 7,
                                  ),
                                  child: Text(
                                    mode == WallpaperLayoutMode.window
                                        ? l10n.wallpaperModeWindow
                                        : l10n.wallpaperModePanes,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: IosType.footnote.copyWith(
                                      color: colors.label,
                                      fontWeight: mode == wallpapers.mode
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                          },
                        ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  l10n.wallpaperBlurValue(wallpapers.blur.toStringAsFixed(1)),
                  key: const ValueKey('wallpaper_blur_value'),
                  style: IosType.subheadline.copyWith(
                    color: colors.label,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: CupertinoSlider(
                    key: const ValueKey('wallpaper_blur'),
                    value: wallpapers.blur,
                    max: wallpaperMaxBlur,
                    divisions: (wallpaperMaxBlur * 2).round(),
                    activeColor: colors.tint,
                    onChanged: (value) =>
                        wallpapers.setBlur(value, persist: false),
                    onChangeEnd: (value) => wallpapers.setBlur(value),
                  ),
                ),
                const SizedBox(height: 6),
                // Color overlay: the same value, automatic choice and range as
                // the shared settings card. It also sets the terminal's
                // background opacity.
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        wallpapers.overlay == null
                            ? l10n.wallpaperOverlayAutoValue('$overlayPercent')
                            : l10n.wallpaperOverlayValue('$overlayPercent'),
                        key: const ValueKey('wallpaper_overlay_value'),
                        style: IosType.subheadline.copyWith(
                          color: colors.label,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    CupertinoButton(
                      key: const ValueKey('wallpaper_overlay_auto'),
                      padding: const EdgeInsetsDirectional.only(start: 12),
                      minimumSize: const Size(44, 36),
                      onPressed: wallpapers.overlay == null
                          ? null
                          : () {
                              AppleHaptics.selection(context);
                              wallpapers.setOverlay(null);
                            },
                      child: Text(
                        l10n.wallpaperOverlayAuto,
                        style: IosType.subheadline.copyWith(
                          color: wallpapers.overlay == null
                              ? colors.tertiaryLabel
                              : colors.tint,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(
                  width: double.infinity,
                  child: CupertinoSlider(
                    key: const ValueKey('wallpaper_overlay'),
                    value: overlayPercent.toDouble(),
                    max: 100,
                    divisions: 100,
                    activeColor: colors.tint,
                    onChanged: (value) =>
                        wallpapers.setOverlay(value / 100, persist: false),
                    onChangeEnd: (value) => wallpapers.setOverlay(value / 100),
                  ),
                ),
                const SizedBox(height: 4),
              ],
            ),
          ),
        ],
        if (wallpapers.writeFailed)
          Padding(
            padding: const EdgeInsets.all(IosMetrics.rowPaddingH),
            child: Text(
              l10n.wallpaperSaveFailed,
              key: const ValueKey('wallpaper_storage_note'),
              style: IosType.footnote.copyWith(color: colors.warning),
            ),
          ),
        _WallpaperSyncSection(wallpapers: wallpapers, ios: true),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final wallpapers = _wallpapers;
    return ListenableBuilder(
      listenable: wallpapers,
      builder: (context, _) {
        if (isIosPhone(context)) {
          return _buildIos(context, wallpapers);
        }
        final l10n = context.l10n;
        final palette = context.palette;
        final density = AppDensity.of(context);
        final busy = _picking || wallpapers.busy;
        final error = _pickError ?? wallpapers.lastError;
        final missing =
            wallpapers.status == WallpaperStatus.missing ||
            wallpapers.status == WallpaperStatus.failed;
        final overlayPercent = _overlayPercent(context, wallpapers);
        return Column(
          key: const ValueKey('wallpaper_settings'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.wallpaperSettingTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: _Preview(
                  controller: wallpapers,
                  radius: density.radiusMd,
                  label: wallpapers.active
                      ? null
                      : wallpapers.status == WallpaperStatus.loading
                      ? l10n.wallpaperLoading
                      : l10n.wallpaperNoImage,
                ),
              ),
            ),
            const SizedBox(height: 10),
            SettingsActions(
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('wallpaper_choose'),
                  onPressed: busy ? null : () => unawaited(_choose()),
                  icon: busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.image_outlined, size: 18),
                  label: Text(
                    wallpapers.hasImage
                        ? l10n.wallpaperReplaceImage
                        : l10n.wallpaperChooseImage,
                  ),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('wallpaper_reset'),
                  onPressed: busy || !wallpapers.hasImage
                      ? null
                      : () {
                          setState(() => _pickError = null);
                          unawaited(wallpapers.reset());
                        },
                  icon: const Icon(Icons.hide_image_outlined, size: 18),
                  label: Text(l10n.wallpaperReset),
                ),
              ],
            ),
            if (error != null || missing) ...[
              const SizedBox(height: 8),
              Text(
                error != null
                    ? wallpaperErrorText(l10n, error)
                    : l10n.wallpaperMissing,
                key: const ValueKey('wallpaper_error'),
                style: TextStyle(color: palette.red, fontSize: 12),
              ),
            ],
            if (wallpapers.hasImage) ...[
              const SizedBox(height: 12),
              Text(
                l10n.wallpaperModeTitle,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Semantics(
                container: true,
                label: l10n.wallpaperModeTitle,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final mode in WallpaperLayoutMode.values)
                      _ModeOption(
                        mode: mode,
                        selected: wallpapers.mode == mode,
                        onSelected: () => wallpapers.setMode(mode),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.wallpaperBlurValue(wallpapers.blur.toStringAsFixed(1)),
                key: const ValueKey('wallpaper_blur_value'),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Slider(
                key: const ValueKey('wallpaper_blur'),
                value: wallpapers.blur,
                max: wallpaperMaxBlur,
                divisions: (wallpaperMaxBlur * 2).round(),
                label: wallpapers.blur.toStringAsFixed(1),
                onChanged: (value) => wallpapers.setBlur(value, persist: false),
                onChangeEnd: (value) => wallpapers.setBlur(value),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      wallpapers.overlay == null
                          ? l10n.wallpaperOverlayAutoValue('$overlayPercent')
                          : l10n.wallpaperOverlayValue('$overlayPercent'),
                      key: const ValueKey('wallpaper_overlay_value'),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('wallpaper_overlay_auto'),
                    onPressed: wallpapers.overlay == null
                        ? null
                        : () => wallpapers.setOverlay(null),
                    child: Text(l10n.wallpaperOverlayAuto),
                  ),
                ],
              ),
              Slider(
                key: const ValueKey('wallpaper_overlay'),
                value: overlayPercent.toDouble(),
                max: 100,
                divisions: 100,
                label: '$overlayPercent%',
                onChanged: (value) =>
                    wallpapers.setOverlay(value / 100, persist: false),
                onChangeEnd: (value) => wallpapers.setOverlay(value / 100),
              ),
            ],
            if (wallpapers.writeFailed) ...[
              const SizedBox(height: 8),
              Text(
                l10n.wallpaperSaveFailed,
                key: const ValueKey('wallpaper_storage_note'),
                style: TextStyle(color: palette.orange, fontSize: 12),
              ),
            ],
            _WallpaperSyncSection(wallpapers: wallpapers, ios: false),
          ],
        );
      },
    );
  }
}

/// Status line of the account wallpaper sync.
String wallpaperSyncStatusText(
  AppLocalizations l10n,
  WallpaperSyncCoordinator sync, {
  required bool enabled,
}) {
  if (!enabled) return l10n.wallpaperSyncOff;
  return switch (sync.state) {
    WallpaperSyncState.off => l10n.wallpaperSyncOff,
    WallpaperSyncState.synced => l10n.wallpaperSyncSynced,
    WallpaperSyncState.uploading => l10n.wallpaperSyncUploading,
    WallpaperSyncState.downloading => l10n.wallpaperSyncDownloading,
    WallpaperSyncState.failed => l10n.wallpaperSyncFailed,
    WallpaperSyncState.unavailable => switch (sync.availability) {
      WallpaperSyncAvailability.sharedVault => l10n.wallpaperSyncSharedVault,
      WallpaperSyncAvailability.readOnly => l10n.wallpaperSyncReadOnly,
      _ => l10n.wallpaperSyncWaiting,
    },
  };
}

/// "Sync across my devices" switch and status; only shown while an account
/// workspace runs the sync (never in local profiles).
class _WallpaperSyncSection extends StatelessWidget {
  const _WallpaperSyncSection({required this.wallpapers, required this.ios});

  final WallpaperController wallpapers;
  final bool ios;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<WallpaperSyncCoordinator?>(
        valueListenable: WallpaperSyncCoordinator.current,
        builder: (context, sync, _) {
          if (sync == null) return const SizedBox.shrink();
          return ListenableBuilder(
            listenable: sync,
            builder: (context, _) =>
                ios ? _buildIos(context, sync) : _buildMaterial(context, sync),
          );
        },
      );

  Widget _buildMaterial(BuildContext context, WallpaperSyncCoordinator sync) {
    final l10n = context.l10n;
    final palette = context.palette;
    final failed =
        wallpapers.syncEnabled && sync.state == WallpaperSyncState.failed;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.sync_rounded, size: 18, color: palette.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.wallpaperSyncTitle,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              Switch(
                key: const ValueKey('wallpaper_sync_switch'),
                value: wallpapers.syncEnabled,
                onChanged: wallpapers.setSyncEnabled,
              ),
            ],
          ),
          Text(
            wallpaperSyncStatusText(
              l10n,
              sync,
              enabled: wallpapers.syncEnabled,
            ),
            key: const ValueKey('wallpaper_sync_status'),
            style: TextStyle(
              color: failed ? palette.orange : palette.muted,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIos(BuildContext context, WallpaperSyncCoordinator sync) {
    final l10n = context.l10n;
    final colors = IosColors.of(context);
    final hairline = IosMetrics.hairline(context);
    final failed =
        wallpapers.syncEnabled && sync.state == WallpaperSyncState.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: hairline,
          child: ColoredBox(color: colors.separator),
        ),
        IosListRow(
          leading: Icon(Icons.sync_rounded, size: 22, color: colors.tint),
          title: Text(l10n.wallpaperSyncTitle),
          trailing: CupertinoSwitch(
            key: const ValueKey('wallpaper_sync_switch'),
            value: wallpapers.syncEnabled,
            onChanged: wallpapers.setSyncEnabled,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            IosMetrics.rowPaddingH,
            0,
            IosMetrics.rowPaddingH,
            12,
          ),
          child: Text(
            wallpaperSyncStatusText(
              l10n,
              sync,
              enabled: wallpapers.syncEnabled,
            ),
            key: const ValueKey('wallpaper_sync_status'),
            style: IosType.footnote.copyWith(
              color: failed ? colors.warning : colors.secondaryLabel,
            ),
          ),
        ),
      ],
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({
    required this.controller,
    required this.radius,
    required this.label,
    this.ios = false,
  });

  final WallpaperController controller;
  final double radius;
  final String? label;
  final bool ios;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final content = label == null
        ? WallpaperImageLayer.terminal(
            controller: controller,
            pane: controller.mode == WallpaperLayoutMode.panes,
          )
        : Center(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                label!,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ios
                    ? IosType.subheadline.copyWith(
                        color: IosColors.of(context).secondaryLabel,
                      )
                    : TextStyle(color: palette.muted),
              ),
            ),
          );
    if (ios) {
      final colors = IosColors.of(context);
      return Semantics(
        key: const ValueKey('wallpaper_preview'),
        image: true,
        label: context.l10n.wallpaperPreviewLabel,
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(radius),
            child: ColoredBox(color: colors.fill, child: content),
          ),
        ),
      );
    }
    return Semantics(
      key: const ValueKey('wallpaper_preview'),
      image: true,
      label: context.l10n.wallpaperPreviewLabel,
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.surfaceSoft,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: content,
          ),
        ),
      ),
    );
  }
}

class _ModeOption extends StatelessWidget {
  const _ModeOption({
    required this.mode,
    required this.selected,
    required this.onSelected,
  });

  final WallpaperLayoutMode mode;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final (title, icon) = switch (mode) {
      WallpaperLayoutMode.window => (
        l10n.wallpaperModeWindow,
        Icons.crop_landscape_outlined,
      ),
      WallpaperLayoutMode.panes => (
        l10n.wallpaperModePanes,
        Icons.vertical_split_outlined,
      ),
    };
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: ListTile(
        key: ValueKey('wallpaper_mode_${mode.code}'),
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
        ),
        selected: selected,
        selectedColor: palette.accentText,
        selectedTileColor: palette.accent.withValues(alpha: 0.12),
        leading: Icon(
          selected ? Icons.radio_button_checked : Icons.radio_button_off,
          color: selected ? palette.accentText : palette.muted,
          size: 20,
        ),
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: Icon(icon, size: 18, color: palette.muted),
        onTap: onSelected,
      ),
    );
  }
}
