import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../storage/app_theme_store.dart' show publishBrowserTopSurface;
import '../storage/wallpaper_store.dart';
import 'app_theme.dart';
import 'visual_platform.dart';

// ---------------------------------------------------------------------------
// Limits. The image is user content from the local device; it is bounded
// before decoding and decoded at a bounded size once, then shared by every
// window/pane layer.

/// Largest accepted encoded image (bytes copied into app-owned storage).
const wallpaperMaxEncodedBytes = 16 * 1024 * 1024;

/// Largest accepted source side and pixel count, checked from the header
/// before any decode (decompression-bomb guard).
const wallpaperMaxSourceSide = 12000;
const wallpaperMaxSourcePixels = 40000000;

/// Longest side of the decoded image kept in memory.
const wallpaperMaxDecodedSide = 2560;

/// Blur slider range (logical pixels at a 1280 px reference width).
const wallpaperMaxBlur = 24.0;
const wallpaperDefaultBlur = 8.0;

/// Terminal background opacity while a wallpaper is shown behind it. Only the
/// default background cell fill becomes translucent; ANSI/custom foreground
/// and explicit cell background colors are unchanged. Combined with the
/// automatic wallpaper scrim, this keeps the built-in palettes readable.
const wallpaperTerminalOpacity = 0.80;

const wallpaperAllowedExtensions = ['png', 'jpg', 'jpeg', 'webp'];

/// Whole window: one image spans the window. Panes: each terminal pane (and
/// the standalone terminal window) paints its own cover-fitted image.
enum WallpaperLayoutMode {
  window('window'),
  panes('panes');

  const WallpaperLayoutMode(this.code);
  final String code;

  static WallpaperLayoutMode parse(Object? value) {
    for (final mode in values) {
      if (mode.code == value) return mode;
    }
    return WallpaperLayoutMode.window;
  }
}

double sanitizeWallpaperBlur(Object? value) {
  if (value is! num || !value.isFinite) return wallpaperDefaultBlur;
  final clamped = value.toDouble().clamp(0.0, wallpaperMaxBlur);
  return (clamped * 2).roundToDouble() / 2;
}

/// Opacity (0..1, whole percent) of the color overlay drawn over the
/// wallpaper, or null for the automatic, contrast-driven value.
double? sanitizeWallpaperOverlay(Object? value) {
  if (value is! num || !value.isFinite) return null;
  return (value.toDouble().clamp(0.0, 1.0) * 100).roundToDouble() / 100;
}

@immutable
class WallpaperPreferences {
  const WallpaperPreferences({
    this.imageId,
    this.mode = WallpaperLayoutMode.window,
    this.blur = wallpaperDefaultBlur,
    this.overlay,
    this.updatedAtMs = 0,
    this.syncedBlobId,
    this.syncEnabled = true,
  });

  /// Random id of the app-owned image copy; never a path or file name.
  final String? imageId;
  final WallpaperLayoutMode mode;
  final double blur;

  /// User-chosen opacity of the color overlay; null keeps it automatic.
  final double? overlay;

  /// When the user last changed the wallpaper on any device (milliseconds
  /// since the epoch; 0 for a record written before account sync existed).
  /// The newer of this and the account wallpaper wins.
  final int updatedAtMs;

  /// ID of the account (encrypted Vault) image the local copy is, or null
  /// when the local image has not been synchronized.
  final String? syncedBlobId;

  /// Device-local choice to follow and publish the account wallpaper.
  final bool syncEnabled;

  /// Strict, sanitizing parse. Anything invalid falls back field by field.
  static WallpaperPreferences parse(String? raw) {
    if (raw == null || raw.length > wallpaperSettingsMaxLength) {
      return const WallpaperPreferences();
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const WallpaperPreferences();
    }
    if (decoded is! Map || decoded['v'] != 1) {
      return const WallpaperPreferences();
    }
    final image = decoded['image'];
    final updatedAt = decoded['t'];
    final remote = decoded['remote'];
    return WallpaperPreferences(
      imageId: image is String && isValidWallpaperImageId(image) ? image : null,
      mode: WallpaperLayoutMode.parse(decoded['mode']),
      blur: sanitizeWallpaperBlur(decoded['blur'] ?? wallpaperDefaultBlur),
      overlay: sanitizeWallpaperOverlay(decoded['overlay']),
      updatedAtMs: updatedAt is int && updatedAt >= 0 ? updatedAt : 0,
      syncedBlobId: remote is String && _blobIdPattern.hasMatch(remote)
          ? remote
          : null,
      syncEnabled: decoded['sync'] != false,
    );
  }

  static final _blobIdPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  /// Whether [raw] is a well-formed v1 record whose image reference is known
  /// (absent or a valid id). Only then may stale image copies be cleaned.
  static bool isTrusted(String raw) {
    if (raw.length > wallpaperSettingsMaxLength) return false;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return false;
    }
    if (decoded is! Map || decoded['v'] != 1) return false;
    final image = decoded['image'];
    return image == null || (image is String && isValidWallpaperImageId(image));
  }

  String encode() => jsonEncode({
    'v': 1,
    'image': ?imageId,
    'mode': mode.code,
    'blur': blur,
    'overlay': ?overlay,
    if (updatedAtMs > 0) 't': updatedAtMs,
    'remote': ?syncedBlobId,
    if (!syncEnabled) 'sync': false,
  });
}

// ---------------------------------------------------------------------------
// Validation.

enum WallpaperImageFormat { png, jpeg, webp }

enum WallpaperImageError {
  /// Larger than [wallpaperMaxEncodedBytes].
  tooLarge,

  /// Not PNG, JPEG or still WebP.
  unsupported,

  /// Header or image data is damaged.
  corrupt,

  /// Header dimensions exceed the source limits.
  dimensions,

  /// The app-owned copy could not be written or read.
  storage,
}

class WallpaperImageException implements Exception {
  const WallpaperImageException(this.error);
  final WallpaperImageError error;

  @override
  String toString() => 'WallpaperImageException(${error.name})';
}

@immutable
class WallpaperImageInfo {
  const WallpaperImageInfo(this.format, this.width, this.height);
  final WallpaperImageFormat format;
  final int width;
  final int height;
}

/// Identifies the format by its signature (never by file name) and reads the
/// dimensions from the header, without decoding pixels.
WallpaperImageInfo wallpaperInspectImage(Uint8List bytes) {
  if (bytes.length > wallpaperMaxEncodedBytes) {
    throw const WallpaperImageException(WallpaperImageError.tooLarge);
  }
  final info = _inspectHeader(bytes);
  if (info.width <= 0 || info.height <= 0) {
    throw const WallpaperImageException(WallpaperImageError.corrupt);
  }
  if (info.width > wallpaperMaxSourceSide ||
      info.height > wallpaperMaxSourceSide ||
      info.width * info.height > wallpaperMaxSourcePixels) {
    throw const WallpaperImageException(WallpaperImageError.dimensions);
  }
  return info;
}

WallpaperImageInfo _inspectHeader(Uint8List b) {
  int be16(int i) => (b[i] << 8) | b[i + 1];
  int be32(int i) => (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
  int le16(int i) => b[i] | (b[i + 1] << 8);
  int le24(int i) => b[i] | (b[i + 1] << 8) | (b[i + 2] << 16);
  bool ascii(int i, String s) {
    if (i + s.length > b.length) return false;
    for (var k = 0; k < s.length; k++) {
      if (b[i + k] != s.codeUnitAt(k)) return false;
    }
    return true;
  }

  const corrupt = WallpaperImageException(WallpaperImageError.corrupt);
  const unsupported = WallpaperImageException(WallpaperImageError.unsupported);

  // PNG: signature + IHDR first chunk.
  const pngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (b.length >= 8 &&
      Iterable<int>.generate(8).every((i) => b[i] == pngSignature[i])) {
    if (b.length < 33 || !ascii(12, 'IHDR')) throw corrupt;
    return WallpaperImageInfo(WallpaperImageFormat.png, be32(16), be32(20));
  }

  // JPEG: walk markers to the first start-of-frame.
  if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    var i = 2;
    while (i + 4 <= b.length) {
      if (b[i] != 0xFF) throw corrupt;
      while (i < b.length && b[i] == 0xFF) {
        i++;
      }
      if (i >= b.length) break;
      final marker = b[i++];
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) continue;
      if (marker == 0xD9 || marker == 0xDA) break;
      if (i + 2 > b.length) break;
      final length = be16(i);
      if (length < 2) throw corrupt;
      final sof =
          marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (sof) {
        if (i + 7 > b.length) throw corrupt;
        return WallpaperImageInfo(
          WallpaperImageFormat.jpeg,
          be16(i + 5),
          be16(i + 3),
        );
      }
      i += length;
    }
    throw corrupt;
  }

  // WebP (RIFF): still images only.
  if (ascii(0, 'RIFF') && ascii(8, 'WEBP')) {
    if (b.length < 30) throw corrupt;
    if (ascii(12, 'VP8 ')) {
      if (b[23] != 0x9D || b[24] != 0x01 || b[25] != 0x2A) throw corrupt;
      return WallpaperImageInfo(
        WallpaperImageFormat.webp,
        le16(26) & 0x3FFF,
        le16(28) & 0x3FFF,
      );
    }
    if (ascii(12, 'VP8L')) {
      if (b[20] != 0x2F) throw corrupt;
      final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
      return WallpaperImageInfo(
        WallpaperImageFormat.webp,
        (bits & 0x3FFF) + 1,
        ((bits >> 14) & 0x3FFF) + 1,
      );
    }
    if (ascii(12, 'VP8X')) {
      if ((b[20] & 0x02) != 0) throw unsupported; // animated
      return WallpaperImageInfo(
        WallpaperImageFormat.webp,
        le24(24) + 1,
        le24(27) + 1,
      );
    }
    throw corrupt;
  }
  throw unsupported;
}

/// Validates [bytes] and decodes the first frame with its longest side
/// bounded by [wallpaperMaxDecodedSide]. Throws [WallpaperImageException].
Future<ui.Image> decodeWallpaperImage(Uint8List bytes) async {
  wallpaperInspectImage(bytes);
  ui.Codec codec;
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    codec = await ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (width, height) {
        if (width <= 0 ||
            height <= 0 ||
            width > wallpaperMaxSourceSide ||
            height > wallpaperMaxSourceSide ||
            width * height > wallpaperMaxSourcePixels) {
          throw const WallpaperImageException(WallpaperImageError.dimensions);
        }
        if (math.max(width, height) <= wallpaperMaxDecodedSide) {
          return const ui.TargetImageSize();
        }
        return width >= height
            ? const ui.TargetImageSize(width: wallpaperMaxDecodedSide)
            : const ui.TargetImageSize(height: wallpaperMaxDecodedSide);
      },
    );
  } on WallpaperImageException {
    rethrow;
  } on Object {
    throw const WallpaperImageException(WallpaperImageError.corrupt);
  }
  try {
    final frame = await codec.getNextFrame();
    final image = frame.image;
    if (image.width <= 0 ||
        image.height <= 0 ||
        math.max(image.width, image.height) > wallpaperMaxDecodedSide + 1) {
      image.dispose();
      throw const WallpaperImageException(WallpaperImageError.dimensions);
    }
    return image;
  } on WallpaperImageException {
    rethrow;
  } on Object {
    throw const WallpaperImageException(WallpaperImageError.corrupt);
  } finally {
    codec.dispose();
  }
}

/// Image-space blur sigma for slider value [blur] on [image].
double _imageSigma(ui.Image image, double blur) =>
    blur * math.max(image.width, image.height) / 1280;

/// Renders a blurred copy once so steady-state frames draw a plain image (no
/// per-frame filter over terminal output). Heavier blurs are baked at half
/// resolution, which is visually identical after the blur.
Future<ui.Image> bakeWallpaperBlur(ui.Image source, double blur) async {
  final scale = blur >= 4 ? 0.5 : 1.0;
  final width = math.max(1, (source.width * scale).round());
  final height = math.max(1, (source.height * scale).round());
  final sigma = _imageSigma(source, blur) * scale;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  // Draw slightly larger than the output so the blur's transparent edge
  // falls outside the bitmap.
  final margin = sigma * 2;
  canvas.drawImageRect(
    source,
    Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
    Rect.fromLTWH(-margin, -margin, width + margin * 2, height + margin * 2),
    Paint()
      ..filterQuality = FilterQuality.medium
      ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}

/// Height of the strip along the top edge of a window that stands for "what
/// is under the top bar" when the wallpaper there is needed as one color.
const wallpaperTopStripHeight = 48.0;

/// An image's 16x16 averaged thumbnail: each cell is the mean color of 1/256
/// of its area. Gives parts of the image as one flat color where it cannot
/// be painted, such as the browser's own bar above the page.
@immutable
class WallpaperSwatch {
  const WallpaperSwatch._(this.imageSize, this._rgba);

  static const _side = 16;

  /// Size of the measured image, which the thumbnail squeezes into a square.
  final Size imageSize;
  final ByteData _rgba;

  /// Mean color of the strip [height] logical pixels high along the top edge
  /// of a box of [size] covered by the image, cropped and centered the way
  /// [WallpaperImageLayer] paints it.
  Color topStrip(Size size, {double height = wallpaperTopStripHeight}) {
    var strip = Offset.zero & imageSize;
    if (!size.isEmpty && !imageSize.isEmpty) {
      final shown = Alignment.center.inscribe(
        applyBoxFit(BoxFit.cover, imageSize, size).source,
        strip,
      );
      strip = Rect.fromLTWH(
        shown.left,
        shown.top,
        shown.width,
        shown.height * (height / size.height).clamp(0.0, 1.0),
      );
    }
    final cellWidth = imageSize.width / _side;
    final cellHeight = imageSize.height / _side;
    var r = 0.0, g = 0.0, b = 0.0, total = 0.0;
    for (var y = 0; y < _side; y++) {
      final rows =
          math.min((y + 1) * cellHeight, strip.bottom) -
          math.max(y * cellHeight, strip.top);
      if (rows <= 0) continue;
      for (var x = 0; x < _side; x++) {
        final columns =
            math.min((x + 1) * cellWidth, strip.right) -
            math.max(x * cellWidth, strip.left);
        if (columns <= 0) continue;
        final weight = rows * columns;
        final i = (y * _side + x) * 4;
        r += _rgba.getUint8(i) * weight;
        g += _rgba.getUint8(i + 1) * weight;
        b += _rgba.getUint8(i + 2) * weight;
        total += weight;
      }
    }
    // A strip thinner than rounding can tell: the cell at its corner.
    if (total <= 0) {
      final x = (strip.left / cellWidth).floor().clamp(0, _side - 1);
      final y = (strip.top / cellHeight).floor().clamp(0, _side - 1);
      final i = (y * _side + x) * 4;
      return Color.fromARGB(
        255,
        _rgba.getUint8(i),
        _rgba.getUint8(i + 1),
        _rgba.getUint8(i + 2),
      );
    }
    return Color.fromARGB(
      255,
      (r / total).round(),
      (g / total).round(),
      (b / total).round(),
    );
  }
}

/// Relative-luminance range (0..1) of an image's 16x16 averaged thumbnail:
/// its darkest and brightest regions of at least ~1/256 of the area.
@immutable
class WallpaperLuminance {
  const WallpaperLuminance(this.min, this.max, {this.swatch});

  /// Unknown content: assume both extremes (strongest scrim).
  static const unknown = WallpaperLuminance(0, 1);

  final double min;
  final double max;

  /// The thumbnail the range was measured on, or null when it is unknown.
  final WallpaperSwatch? swatch;

  @override
  bool operator ==(Object other) =>
      other is WallpaperLuminance &&
      other.min == min &&
      other.max == max &&
      identical(other.swatch, swatch);

  @override
  int get hashCode => Object.hash(min, max);
}

/// Measures [image] once (tiny GPU downscale + one 1 KiB pixel read).
Future<WallpaperLuminance> measureWallpaperLuminance(ui.Image image) async {
  const side = 16;
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    const Rect.fromLTWH(0, 0, side * 1.0, side * 1.0),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final thumbnail = await picture.toImage(side, side);
  picture.dispose();
  try {
    final data = await thumbnail.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return WallpaperLuminance.unknown;
    var low = 1.0, high = 0.0;
    for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
      final y = Color.fromARGB(
        255,
        data.getUint8(i),
        data.getUint8(i + 1),
        data.getUint8(i + 2),
      ).computeLuminance();
      low = math.min(low, y);
      high = math.max(high, y);
    }
    if (low > high) return WallpaperLuminance.unknown;
    return WallpaperLuminance(
      low,
      high,
      swatch: WallpaperSwatch._(
        Size(image.width.toDouble(), image.height.toDouble()),
        data,
      ),
    );
  } finally {
    thumbnail.dispose();
  }
}

/// Default text and secondary (muted) text must reach this contrast over the
/// scrimmed wallpaper (WCAG AA for normal text).
const wallpaperChromeMinContrast = 4.5;

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + .05) / (math.min(la, lb) + .05);
}

Color _grayOfLuminance(double y) {
  final v = y <= 0.0031308 ? 12.92 * y : 1.055 * math.pow(y, 1 / 2.4) - 0.055;
  final c = (v.clamp(0.0, 1.0) * 255).round();
  return Color.fromARGB(255, c, c, c);
}

/// Readable, theme-aware scrim alpha for UI text drawn straight over the
/// wallpaper (window mode: the scaffold; panes: pane chrome, file lists).
/// Starts at the historic floor (window .58/.64, pane .38/.46) and rises only
/// as far as the image's worst extreme for this theme needs (brightest region
/// for dark UI, darkest for light UI) so `text` and `muted` keep
/// [wallpaperChromeMinContrast]. Images that suit the theme stay as visible
/// as before; clashing extremes get a stronger scrim.
double wallpaperScrimAlpha(
  AppPalette palette,
  WallpaperLuminance luminance, {
  required bool pane,
}) {
  final floor = pane
      ? (palette.isDark ? .38 : .46)
      : (palette.isDark ? .58 : .64);
  final backdrop = _grayOfLuminance(
    palette.isDark ? luminance.max : luminance.min,
  );
  for (var alpha = floor; alpha < 1; alpha += .01) {
    final surface = Color.alphaBlend(
      palette.background.withValues(alpha: alpha),
      backdrop,
    );
    if (_contrast(palette.text, surface) >= wallpaperChromeMinContrast + .1 &&
        _contrast(palette.muted, surface) >= wallpaperChromeMinContrast + .1) {
      return alpha;
    }
  }
  return 1;
}

/// Opacity of the color overlay (the theme background color) over the
/// wallpaper: the user's [overlay] when set, else [wallpaperScrimAlpha].
double wallpaperOverlayAlpha(
  AppPalette palette,
  WallpaperLuminance luminance, {
  required bool pane,
  required double? overlay,
}) => overlay ?? wallpaperScrimAlpha(palette, luminance, pane: pane);

const Object _keep = Object();

/// The account wallpaper values to show locally (from the encrypted Vault
/// preference). [blobId] identifies its image, null when it has none.
@immutable
class WallpaperAccountState {
  const WallpaperAccountState({
    required this.updatedAtMs,
    required this.mode,
    required this.blur,
    required this.overlay,
    required this.blobId,
  });

  final int updatedAtMs;
  final WallpaperLayoutMode mode;
  final double blur;
  final double? overlay;
  final String? blobId;

  WallpaperPreferences preferences(
    String? imageId, {
    required bool syncEnabled,
  }) => WallpaperPreferences(
    imageId: imageId,
    mode: mode,
    blur: sanitizeWallpaperBlur(blur),
    overlay: overlay == null ? null : sanitizeWallpaperOverlay(overlay),
    updatedAtMs: updatedAtMs,
    syncedBlobId: blobId,
    syncEnabled: syncEnabled,
  );
}

String _newImageId() {
  final random = math.Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

// ---------------------------------------------------------------------------
// Controller.

enum WallpaperStatus { none, loading, ready, missing, failed }

/// Owns the device wallpaper preference and the single shared decoded image.
/// Separate from the UI theme enum/store. Changing any value only repaints the
/// wallpaper layers; it never rebuilds or re-parents window/pane content.
class WallpaperController extends ChangeNotifier {
  WallpaperController({
    Future<ui.Image> Function(ui.Image source, double blur)? bakeBlur,
  }) : _bakeBlur = bakeBlur ?? bakeWallpaperBlur;

  final Future<ui.Image> Function(ui.Image source, double blur) _bakeBlur;

  static WallpaperController? _instance;

  /// Process-wide controller used by the app roots (one per window process).
  static WallpaperController get instance =>
      _instance ??= WallpaperController();

  @visibleForTesting
  static set debugInstance(WallpaperController? controller) =>
      _instance = controller;

  /// The controller installed by the nearest [WallpaperWindowHost], else the
  /// process instance. Does not register a rebuild dependency.
  static WallpaperController of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_WallpaperVisibility>()?.controller ??
      instance;

  /// What [load] was given; [_store] is the [owner]'s compartment of it.
  WallpaperStore? _stores;
  WallpaperStore? _store;
  WallpaperOwner _owner = WallpaperOwner.device;
  bool _ownerRecorded = false;
  int _ownerChanges = 0;
  bool _changingOwner = false;
  int _queuedWrites = 0;
  WallpaperLayoutMode _mode = WallpaperLayoutMode.window;
  double _blur = wallpaperDefaultBlur;
  double? _overlay;
  String? _imageId;
  ui.Image? _image;
  ui.Image? _baked;
  double? _bakedBlur;
  WallpaperStatus _status = WallpaperStatus.none;
  WallpaperImageError? _lastError;
  bool _busy = false;
  bool _writeFailed = false;
  bool _disposed = false;
  int _imageGeneration = 0;
  int _writeRevision = 0;
  Future<void> _writeChain = Future<void>.value();
  Timer? _bakeTimer;
  bool _baking = false;
  // Image + blur whose bake failed; not retried until either changes.
  ui.Image? _bakeFailedImage;
  double? _bakeFailedBlur;

  /// Whether the saved image reference is known. False after an unreadable,
  /// timed-out or untrusted settings record: then no image copy is cleaned
  /// and mode/blur changes are not persisted (they would drop the saved
  /// reference) until the user explicitly chooses or removes an image.
  bool _settingsKnown = true;
  Future<void>? _restoring;
  int _updatedAtMs = 0;
  String? _syncedBlobId;
  bool _syncEnabled = true;
  int _localChangeRevision = 0;
  String? _savedContent;

  /// Whose wallpaper this is, or null while another owner's is being read.
  WallpaperOwner? get owner => _changingOwner ? null : _owner;

  /// When the shown wallpaper was last changed by a user (0: unknown).
  int get updatedAtMs => _updatedAtMs;

  /// The account image the local copy is, or null when unsynchronized.
  String? get syncedBlobId => _syncedBlobId;

  /// Whether this device follows and publishes the account wallpaper.
  bool get syncEnabled => _syncEnabled;

  /// Advances on every local user change (not on applied account values).
  int get localChangeRevision => _localChangeRevision;

  WallpaperLayoutMode get mode => _mode;
  double get blur => _blur;

  /// Opacity (0..1) the user chose for the color overlay over the wallpaper,
  /// or null while it is automatic (see [wallpaperScrimAlpha]). It also sets
  /// how opaque terminal backgrounds are, so 0 shows the plain image and 1
  /// hides it everywhere.
  double? get overlay => _overlay;
  WallpaperStatus get status => _status;
  WallpaperImageError? get lastError => _lastError;

  /// Whether an image is configured (it may still be loading or missing).
  bool get hasImage => _imageId != null;

  /// Whether a decoded wallpaper is available to paint.
  bool get active => _image != null;
  bool get busy => _busy;
  bool get writeFailed => _writeFailed;
  ui.Image? get image => _image;

  /// Luminance range of [image], measured once per image.
  WallpaperLuminance get luminance => _luminance;
  WallpaperLuminance _luminance = WallpaperLuminance.unknown;

  /// The pre-blurred image when it matches the current [blur], else null.
  ui.Image? get bakedImage => _bakedBlur == _blur ? _baked : null;

  @visibleForTesting
  Future<void> get debugRestoring => _restoring ?? Future<void>.value();

  @visibleForTesting
  Future<void> get debugIdle async {
    await _writeChain;
    while (_baking || (_bakeTimer?.isActive ?? false)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Reads the preference and starts decoding the stored image in the
  /// background (startup is never blocked on decode). [cleanupStale] removes
  /// orphaned owned images; only the main window passes it, so a child window
  /// can never race a parent's in-progress replace.
  ///
  /// It is the wallpaper of whoever this device showed one for last, until
  /// [setOwner] says otherwise.
  Future<void> load(WallpaperStore store, {bool cleanupStale = false}) async {
    WallpaperOwner? recorded;
    try {
      recorded = await store.readOwner().timeout(const Duration(seconds: 2));
      _ownerRecorded = recorded != null;
    } on Object {
      // Rather no wallpaper than somebody else's.
      recorded = WallpaperOwner.nobody;
      _ownerRecorded = true;
    }
    if (_disposed) return;
    _stores = store;
    _owner = recorded ?? WallpaperOwner.device;
    if (_owner == WallpaperOwner.nobody) {
      _show(const WallpaperPreferences());
      return;
    }
    await _open(store.forOwner(_owner), cleanupStale: cleanupStale);
  }

  /// Shows [next]'s wallpaper from now on and puts the current one away.
  /// Nothing of it is shown, changed or synchronized for [next].
  ///
  /// A wallpaper saved before they had owners goes to the account that used
  /// this device then ([usedDeviceLast]), and to no other. Until somebody
  /// signs in, it waits for that account.
  Future<void> setOwner(
    WallpaperOwner next, {
    bool usedDeviceLast = false,
  }) async {
    final waits = !_ownerRecorded && next == WallpaperOwner.nobody;
    if (_disposed || (_owner == next && (_ownerRecorded || waits))) return;
    final stores = _stores;
    final adopt = usedDeviceLast && !_ownerRecorded && next.isAccount;
    final same = _owner == next;
    _owner = next;
    _ownerRecorded = !waits;
    if (same) {
      await _recordOwner(stores, next);
      return;
    }
    final change = ++_ownerChanges;
    bool superseded() => _disposed || change != _ownerChanges;
    final previous = _store;
    if (previous != null && _queuedWrites > 0 && _settingsKnown && !_busy) {
      // The queued writes would find the next owner's values.
      final last = _snapshot().encode();
      unawaited(_enqueue(() => previous.writeSettings(last)).catchError((_) {}));
    }
    ++_writeRevision;
    _store = null;
    _changingOwner = true;
    _show(const WallpaperPreferences());
    await _writeChain;
    if (superseded()) return;
    var recordable = !waits;
    if (adopt && stores != null) {
      try {
        await _enqueue(() => _moveSaved(stores, stores.forOwner(next)));
      } on Object {
        // Tried again at the next start, for as long as no owner is recorded.
        recordable = false;
      }
      if (superseded()) return;
    }
    if (recordable) await _recordOwner(stores, next);
    if (superseded()) return;
    if (stores != null && next != WallpaperOwner.nobody) {
      await _open(stores.forOwner(next), current: () => !superseded());
      if (superseded()) return;
    }
    _changingOwner = false;
    notifyListeners();
  }

  Future<void> _recordOwner(
    WallpaperStore? stores,
    WallpaperOwner owner,
  ) async {
    if (stores == null) return;
    try {
      await _enqueue(() async {
        if (_owner == owner) await stores.writeOwner(owner);
      });
    } on Object {
      // Only the next start's first moments depend on it.
    }
  }

  /// Moves a saved wallpaper to a compartment that holds none yet.
  static Future<void> _moveSaved(WallpaperStore from, WallpaperStore to) async {
    final raw = await from.readSettings();
    if (raw == null || !WallpaperPreferences.isTrusted(raw)) return;
    if (await to.readSettings() == null) {
      final id = WallpaperPreferences.parse(raw).imageId;
      if (id != null) {
        final bytes = await from.readImage(
          id,
          maxBytes: wallpaperMaxEncodedBytes,
        );
        if (bytes != null) await to.writeImage(id, bytes);
      }
      await to.writeSettings(raw);
    }
    await from.writeSettings(const WallpaperPreferences().encode());
    await from.deleteImagesExcept(null);
  }

  Future<void> _open(
    WallpaperStore store, {
    bool cleanupStale = false,
    bool Function()? current,
  }) async {
    String? raw;
    var readable = true;
    try {
      raw = await store.readSettings().timeout(const Duration(seconds: 2));
    } on Object {
      readable = false;
    }
    if (_disposed || (current != null && !current())) return;
    _store = store;
    // Corrupt/untrusted records still fall back visually field by field.
    final generation = _show(
      readable ? WallpaperPreferences.parse(raw) : const WallpaperPreferences(),
      known: readable && (raw == null || WallpaperPreferences.isTrusted(raw)),
    );
    // Only a successfully read, trusted record says which copy to keep.
    if (cleanupStale && _settingsKnown && raw != null) {
      final keep = _imageId;
      unawaited(_enqueue(() => store.deleteImagesExcept(keep)));
    }
    final id = _imageId;
    _restoring = id == null ? null : _restore(store, id, generation);
  }

  /// Takes [preferences] as the current values, without their image yet.
  int _show(WallpaperPreferences preferences, {bool known = true}) {
    _settingsKnown = known;
    _writeFailed = false;
    _lastError = null;
    _mode = preferences.mode;
    _blur = preferences.blur;
    _overlay = preferences.overlay;
    _imageId = preferences.imageId;
    _updatedAtMs = preferences.updatedAtMs;
    _syncedBlobId = preferences.syncedBlobId;
    _syncEnabled = preferences.syncEnabled;
    _savedContent = _contentSignature();
    final generation = ++_imageGeneration;
    _setImage(null);
    _status = _imageId == null ? WallpaperStatus.none : WallpaperStatus.loading;
    notifyListeners();
    return generation;
  }

  Future<void> _restore(WallpaperStore store, String id, int generation) async {
    ui.Image? decoded;
    var luminance = WallpaperLuminance.unknown;
    var status = WallpaperStatus.ready;
    try {
      final bytes = await store.readImage(id, maxBytes: wallpaperMaxEncodedBytes);
      if (bytes == null) {
        status = WallpaperStatus.missing;
      } else {
        decoded = await decodeWallpaperImage(bytes);
        luminance = await _measure(decoded);
      }
    } on Object {
      status = WallpaperStatus.failed;
    }
    if (_disposed || generation != _imageGeneration) {
      decoded?.dispose();
      return;
    }
    _status = status;
    _setImage(decoded, luminance);
    notifyListeners();
  }

  /// Validates, decodes and stores a copy of [bytes] as the wallpaper.
  /// Returns null on success. The previous image stays on any failure.
  Future<WallpaperImageError?> setImageBytes(Uint8List bytes) =>
      _replaceImage(bytes, account: null);

  /// Shows the account wallpaper [bytes] (already decrypted) with the
  /// account's layout values. It is not a local change, so it is never
  /// published back. Returns null on success; false-y errors leave the
  /// current wallpaper in place.
  Future<WallpaperImageError?> applyAccountImage(
    Uint8List bytes,
    WallpaperAccountState account,
  ) {
    if (bytes.length > wallpaperMaxEncodedBytes) {
      return Future.value(WallpaperImageError.tooLarge);
    }
    return _replaceImage(bytes, account: account);
  }

  Future<WallpaperImageError?> _replaceImage(
    Uint8List bytes, {
    required WallpaperAccountState? account,
  }) async {
    if (_busy || _disposed) return null;
    _busy = true;
    _lastError = null;
    notifyListeners();
    final generation = ++_imageGeneration;
    bool superseded() => _disposed || generation != _imageGeneration;
    final store = _store;
    ui.Image? decoded;
    final id = _newImageId();
    try {
      decoded = await decodeWallpaperImage(bytes);
      final luminance = await _measure(decoded);
      if (superseded()) return null;
      var next = account?.preferences(id, syncEnabled: _syncEnabled);
      if (store != null) {
        final copy = Uint8List.fromList(bytes);
        var committed = false;
        await _enqueue(() async {
          if (superseded()) return;
          await store.writeImage(id, copy);
          if (superseded()) return;
          final settings =
              next ??
              _snapshot(
                imageId: id,
                updatedAtMs: _nextChangeTime(),
                syncedBlobId: null,
              );
          await store.writeSettings(settings.encode());
          // Committed inside the chain so later coalesced writes keep it.
          if (!superseded()) {
            next = settings;
            _settingsKnown = true;
            committed = true;
          }
        });
        // Committed: the saved record names [id], so other copies are stale.
        // Superseded: only this uncommitted copy is removed.
        unawaited(
          _enqueue(
            () => committed
                ? store.deleteImagesExcept(id)
                : store.deleteImage(id),
          ),
        );
        if (!committed) return null;
      }
      if (superseded()) return null;
      _adopt(
        next ??
            _snapshot(
              imageId: id,
              updatedAtMs: _nextChangeTime(),
              syncedBlobId: null,
            ),
        localChange: account == null,
      );
      _status = WallpaperStatus.ready;
      _writeFailed = false;
      _setImage(decoded, luminance);
      decoded = null;
      return null;
    } on WallpaperImageException catch (error) {
      _lastError = error.error;
      return error.error;
    } on Object {
      // Never "delete all except current": the current reference may be
      // unknown. Only the copy this attempt may have written is removed.
      if (store != null) unawaited(_enqueue(() => store.deleteImage(id)));
      _lastError = WallpaperImageError.storage;
      return WallpaperImageError.storage;
    } finally {
      decoded?.dispose();
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Removes the wallpaper and every owned image copy.
  Future<void> reset() => _removeImage(account: null);

  /// Applies an account wallpaper without an image (removed on another
  /// device), keeping its layout values.
  Future<void> applyAccountRemoval(WallpaperAccountState account) =>
      _removeImage(account: account);

  Future<void> _removeImage({required WallpaperAccountState? account}) async {
    if (_disposed) return;
    ++_imageGeneration;
    _imageId = null;
    _settingsKnown = true; // explicit choice: no wallpaper
    _status = WallpaperStatus.none;
    _lastError = null;
    _setImage(null);
    if (account == null) {
      _touch();
      _savedContent = _contentSignature();
    } else {
      _adopt(account.preferences(null, syncEnabled: _syncEnabled),
          localChange: false);
    }
    notifyListeners();
    final store = _store;
    if (store == null) return;
    await _persist(() => store.deleteImagesExcept(null));
  }

  /// Applies the account layout values while the local image already is the
  /// account image ([WallpaperAccountState.blobId] equals [syncedBlobId]).
  void applyAccountSettings(WallpaperAccountState account) {
    if (_disposed) return;
    final blurChanged = account.blur != _blur;
    _adopt(account.preferences(_imageId, syncEnabled: _syncEnabled),
        localChange: false);
    notifyListeners();
    if (blurChanged) _scheduleBake();
    unawaited(_persist());
  }

  /// Records that the account now holds this device's wallpaper as of
  /// [updatedAtMs] (as image [blobId]). Ignored after a newer local change.
  void markPublished({required int updatedAtMs, required String? blobId}) {
    if (_disposed || updatedAtMs != _updatedAtMs) return;
    if (_syncedBlobId == blobId) return;
    _syncedBlobId = blobId;
    notifyListeners();
    unawaited(_persist());
  }

  /// Gives a wallpaper saved before account sync existed a change time, so
  /// it can be published and compared with the account wallpaper.
  void stampChangeTime() {
    if (_disposed || _updatedAtMs != 0) return;
    _updatedAtMs = _nextChangeTime();
    unawaited(_persist());
  }

  /// Device-local choice to follow and publish the account wallpaper.
  void setSyncEnabled(bool enabled) {
    if (_disposed || enabled == _syncEnabled) return;
    _syncEnabled = enabled;
    notifyListeners();
    unawaited(_persist());
  }

  /// The stored copy of the current image (to publish it), or null.
  Future<Uint8List?> readImageBytes() async {
    final store = _store;
    final id = _imageId;
    if (store == null || id == null) return null;
    return store.readImage(id, maxBytes: wallpaperMaxEncodedBytes);
  }

  void setMode(WallpaperLayoutMode mode) {
    if (mode == _mode || _disposed) return;
    _mode = mode;
    notifyListeners();
    unawaited(_persist(null, true));
  }

  /// Applies [value] immediately (sanitized). [persist] is false while a
  /// slider drags; the final value is persisted on release.
  void setBlur(double value, {bool persist = true}) {
    if (_disposed) return;
    final next = sanitizeWallpaperBlur(value);
    if (next != _blur) {
      _blur = next;
      notifyListeners();
      _scheduleBake();
    }
    if (persist) unawaited(_persist(null, true));
  }

  /// Sets the color overlay opacity (0..1), or null for automatic. [persist]
  /// is false while a slider drags; the final value is persisted on release.
  void setOverlay(double? value, {bool persist = true}) {
    if (_disposed) return;
    final next = value == null ? null : sanitizeWallpaperOverlay(value);
    if (next != _overlay) {
      _overlay = next;
      notifyListeners();
    }
    if (persist) unawaited(_persist(null, true));
  }

  /// Image, layout, blur and overlay: what a user change alters.
  String _contentSignature() => jsonEncode([
    _imageId,
    _mode.code,
    _blur,
    _overlay,
  ]);

  int _nextChangeTime() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return now > _updatedAtMs ? now : _updatedAtMs + 1;
  }

  /// Marks the current values as a new local change (published to the
  /// account by the sync coordinator).
  void _touch() {
    _updatedAtMs = _nextChangeTime();
    _localChangeRevision++;
  }

  WallpaperPreferences _snapshot({
    String? imageId,
    int? updatedAtMs,
    Object? syncedBlobId = _keep,
  }) => WallpaperPreferences(
    imageId: imageId ?? _imageId,
    mode: _mode,
    blur: _blur,
    overlay: _overlay,
    updatedAtMs: updatedAtMs ?? _updatedAtMs,
    syncedBlobId: identical(syncedBlobId, _keep)
        ? _syncedBlobId
        : syncedBlobId as String?,
    syncEnabled: _syncEnabled,
  );

  void _adopt(WallpaperPreferences next, {required bool localChange}) {
    _imageId = next.imageId;
    _mode = next.mode;
    _blur = next.blur;
    _overlay = next.overlay;
    _updatedAtMs = next.updatedAtMs;
    _syncedBlobId = next.syncedBlobId;
    _savedContent = _contentSignature();
    if (localChange) _localChangeRevision++;
  }

  /// Writes the current values. [userChange] marks a user edit: when it
  /// changed what is shown it gets a new change time (so it is published).
  Future<void> _persist([
    Future<void> Function()? after,
    bool userChange = false,
  ]) {
    if (userChange && _contentSignature() != _savedContent) {
      _touch();
      _savedContent = _contentSignature();
    }
    final store = _store;
    if (store == null) return Future<void>.value();
    if (!_settingsKnown) {
      // Applies for this run only; see [_settingsKnown].
      if (!_writeFailed) {
        _writeFailed = true;
        notifyListeners();
      }
      return Future<void>.value();
    }
    final revision = ++_writeRevision;
    _queuedWrites++;
    return _enqueue(() async {
      _queuedWrites--;
      if (_disposed) return;
      var failed = false;
      try {
        // Coalesced: only the latest snapshot is written.
        if (revision == _writeRevision) {
          await store.writeSettings(_snapshot().encode());
        }
        await after?.call();
      } on Object {
        failed = true;
      }
      if (_disposed || revision != _writeRevision) return;
      if (_writeFailed != failed) {
        _writeFailed = failed;
        notifyListeners();
      }
    });
  }

  /// Serializes storage operations; errors propagate to the caller only.
  Future<void> _enqueue(Future<void> Function() operation) {
    final next = _writeChain.then((_) => operation());
    _writeChain = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// Unmeasurable content keeps the conservative (strongest) scrim.
  static Future<WallpaperLuminance> _measure(ui.Image image) async {
    try {
      return await measureWallpaperLuminance(image);
    } on Object {
      return WallpaperLuminance.unknown;
    }
  }

  void _setImage(
    ui.Image? image, [
    WallpaperLuminance luminance = WallpaperLuminance.unknown,
  ]) {
    if (identical(image, _image)) return;
    _image?.dispose();
    _image = image;
    _luminance = luminance;
    _baked?.dispose();
    _baked = null;
    _bakedBlur = null;
    _bakeFailedImage = null;
    _bakeFailedBlur = null;
    _scheduleBake();
  }

  void _scheduleBake() {
    _bakeTimer?.cancel();
    _bakeTimer = null;
    if (_image == null || _blur == 0 || _disposed) return;
    if (identical(_image, _bakeFailedImage) && _blur == _bakeFailedBlur) return;
    _bakeTimer = Timer(const Duration(milliseconds: 120), () {
      _bakeTimer = null;
      unawaited(_bake());
    });
  }

  Future<void> _bake() async {
    if (_baking) return;
    _baking = true;
    try {
      // At most a few passes if the value keeps changing during a bake.
      for (var pass = 0; pass < 3; pass++) {
        final source = _image;
        final blur = _blur;
        if (_disposed || source == null || blur == 0) return;
        if (_bakedBlur == blur && _baked != null) return;
        final ui.Image result;
        try {
          result = await _bakeBlur(source, blur);
        } on Object {
          // The live filter keeps working; no retry for this signature.
          _bakeFailedImage = source;
          _bakeFailedBlur = blur;
          return;
        }
        if (_disposed || !identical(source, _image)) {
          result.dispose();
          return;
        }
        _baked?.dispose();
        _baked = result;
        _bakedBlur = blur;
        notifyListeners();
      }
    } finally {
      _baking = false;
      if (!_disposed && _image != null && _blur != 0 && _bakedBlur != _blur) {
        _scheduleBake();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _bakeTimer?.cancel();
    _image?.dispose();
    _image = null;
    _baked?.dispose();
    _baked = null;
    super.dispose();
  }
}

// ---------------------------------------------------------------------------
// Painting.

class _WallpaperVisibility extends InheritedWidget {
  const _WallpaperVisibility({
    required this.controller,
    required this.windowActive,
    required this.panesActive,
    required this.luminance,
    required this.overlay,
    required super.child,
  });

  final WallpaperController controller;
  final bool windowActive;
  final bool panesActive;

  /// Changes only with the image (never on blur ticks).
  final WallpaperLuminance luminance;

  /// [WallpaperController.overlay].
  final double? overlay;

  bool get anyActive => windowActive || panesActive;

  static _WallpaperVisibility? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_WallpaperVisibility>();

  @override
  bool updateShouldNotify(_WallpaperVisibility old) =>
      old.controller != controller ||
      old.windowActive != windowActive ||
      old.panesActive != panesActive ||
      old.luminance != luminance ||
      old.overlay != overlay;
}

/// TerminalView `backgroundOpacity` for terminals hosted in a window or pane
/// that shows the wallpaper; 1 otherwise. A color overlay opacity chosen by
/// the user applies to the terminal background too, so the whole range from
/// the plain image (0) to no wallpaper at all (1) is reachable. Rebuilds only
/// on visibility and overlay changes (never on blur ticks).
double wallpaperTerminalBackgroundOpacity(BuildContext context) {
  final visibility = _WallpaperVisibility.of(context);
  if (visibility?.anyActive != true) return 1;
  return visibility!.overlay ?? wallpaperTerminalOpacity;
}

bool wallpaperTerminalActive(BuildContext context) =>
    _WallpaperVisibility.of(context)?.anyActive == true;

AppPalette wallpaperDarkPaletteOf(BuildContext context) =>
    AppPalette.resolve(AppPalette.of(context).scheme, Brightness.dark);

/// Whether the whole-window wallpaper is shown behind the app chrome.
bool wallpaperWindowActive(BuildContext context) =>
    _WallpaperVisibility.of(context)?.windowActive == true;

/// [color] made translucent while the whole-window wallpaper is shown, so
/// large chrome fills (rail, terminal frame) let it through; else [color].
Color wallpaperWindowFill(
  BuildContext context,
  Color color, {
  double opacity = .3,
}) => _WallpaperVisibility.of(context)?.windowActive == true
    ? color.withValues(alpha: color.a * opacity)
    : color;

/// Installs the wallpaper for one window (wrap a MaterialApp `builder` child).
///
/// The tree shape is identical whether a wallpaper is set or not and in both
/// modes: toggling never re-parents or disposes [child]'s State.
class WallpaperWindowHost extends StatelessWidget {
  const WallpaperWindowHost({required this.child, this.controller, super.key});

  final Widget child;
  final WallpaperController? controller;

  @override
  Widget build(BuildContext context) {
    final wallpapers = controller ?? WallpaperController.instance;
    return ListenableBuilder(
      listenable: wallpapers,
      builder: (context, body) => _WallpaperVisibility(
        controller: wallpapers,
        windowActive:
            wallpapers.active && wallpapers.mode == WallpaperLayoutMode.window,
        panesActive:
            wallpapers.active && wallpapers.mode == WallpaperLayoutMode.panes,
        luminance: wallpapers.luminance,
        overlay: wallpapers.overlay,
        child: body!,
      ),
      child: _WallpaperWindowBody(child: child),
    );
  }
}

class _WallpaperWindowBody extends StatelessWidget {
  const _WallpaperWindowBody({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final visibility = _WallpaperVisibility.of(context);
    final active = visibility?.windowActive == true;
    return _WallpaperViewport(
      pane: false,
      controller: active ? visibility!.controller : null,
      child: _WallpaperThemeOverride(
        scaffoldBackground: active
            ? (palette) => palette.background.withValues(
                alpha: wallpaperOverlayAlpha(
                  palette,
                  visibility!.luminance,
                  pane: false,
                  overlay: visibility.overlay,
                ),
              )
            : null,
        child: child,
      ),
    );
  }
}

/// Paints one pane's own wallpaper in "follow splits" mode and keeps nested
/// scaffolds translucent while any wallpaper is shown. The slot structure is
/// fixed, so the pane child (session view) keeps its State and owner key.
class WallpaperPaneBackdrop extends StatelessWidget {
  const WallpaperPaneBackdrop({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final visibility = _WallpaperVisibility.of(context);
    return _WallpaperViewport(
      pane: true,
      controller: visibility?.panesActive == true
          ? visibility!.controller
          : null,
      child: _WallpaperThemeOverride(
        scaffoldBackground: visibility?.anyActive == true
            ? (_) => Colors.transparent
            : null,
        child: child,
      ),
    );
  }
}

/// A page shown inside a frame whose own [Scaffold] already paints the
/// window's color overlay, such as the lock and sign-in pages under the row
/// with the workspace-mode menu. A Scaffold of the page would paint that
/// translucent overlay a second time, leaving the frame's row lighter than
/// the page below it; under this widget it stays clear while the whole-window
/// wallpaper is shown, so the overlay is applied once across the window.
/// The slot structure is fixed, so [child] keeps its State.
class WallpaperFramedPage extends StatelessWidget {
  const WallpaperFramedPage({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) => _WallpaperThemeOverride(
    scaffoldBackground: wallpaperWindowActive(context)
        ? (_) => Colors.transparent
        : null,
    child: child,
  );
}

/// Publishes the size and origin of the wallpaper's cover fit. A terminal
/// can repaint the same portion of the image with its own scrim.
class _WallpaperViewport extends StatefulWidget {
  const _WallpaperViewport({
    required this.pane,
    required this.controller,
    required this.child,
  });

  final bool pane;
  final WallpaperController? controller;
  final Widget child;

  @override
  State<_WallpaperViewport> createState() => _WallpaperViewportState();
}

class _WallpaperViewportState extends State<_WallpaperViewport> {
  final _link = LayerLink();

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final parent = _WallpaperViewportScope.of(context);
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        fit: StackFit.expand,
        alignment: Alignment.topLeft,
        children: [
          if (controller != null)
            Positioned.fill(
              child: CompositedTransformTarget(
                link: _link,
                child: WallpaperImageLayer(
                  controller: controller,
                  scrim: widget.pane,
                ),
              ),
            ),
          _WallpaperViewportScope(
            viewport: controller == null
                ? parent
                : (
                    link: _link,
                    size: constraints.biggest,
                    controller: controller,
                    pane: widget.pane,
                  ),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

typedef _WallpaperPlacement = ({
  LayerLink link,
  Size size,
  WallpaperController controller,
  bool pane,
});

class _WallpaperViewportScope extends InheritedWidget {
  const _WallpaperViewportScope({required this.viewport, required super.child});

  final _WallpaperPlacement? viewport;

  static _WallpaperPlacement? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_WallpaperViewportScope>()
      ?.viewport;

  @override
  bool updateShouldNotify(_WallpaperViewportScope old) =>
      viewport != old.viewport;
}

/// Behind the terminal, the wallpaper always uses the app scheme's dark
/// scrim. Keep the same image position as the window or pane around it.
class WallpaperTerminalBackdrop extends StatelessWidget {
  const WallpaperTerminalBackdrop({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final viewport = _WallpaperViewportScope.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (viewport != null)
          Positioned.fill(
            child: IgnorePointer(
              child: ClipRect(
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: viewport.size.width,
                  maxWidth: viewport.size.width,
                  minHeight: viewport.size.height,
                  maxHeight: viewport.size.height,
                  child: CompositedTransformFollower(
                    link: viewport.link,
                    showWhenUnlinked: false,
                    child: WallpaperImageLayer.terminal(
                      controller: viewport.controller,
                      pane: viewport.pane,
                    ),
                  ),
                ),
              ),
            ),
          ),
        child,
      ],
    );
  }
}

/// An opaque page in a window that shows the whole-window wallpaper: the same
/// part of the image under the window's color overlay (the theme's canvas
/// color), which is what a translucent scaffold shows there. For a shell
/// whose pages must cover what is under them, such as routes that slide over
/// each other, where a translucent fill would let the page below through.
///
/// Without a whole-window wallpaper the page is filled with [color]. A null
/// [color] paints nothing: the page is covered by another surface for now.
/// The slot structure is fixed, so [child] keeps its State.
class WallpaperPageBackdrop extends StatelessWidget {
  const WallpaperPageBackdrop({
    required this.color,
    required this.child,
    super.key,
  });

  final Color? color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = this.color;
    final visibility = _WallpaperVisibility.of(context);
    final viewport = _WallpaperViewportScope.of(context);
    final palette = AppPalette.of(context);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: color == null
              ? const SizedBox.shrink()
              : visibility?.windowActive != true ||
                    viewport == null ||
                    viewport.pane
              ? ColoredBox(color: color)
              : IgnorePointer(
                  key: const ValueKey('wallpaper_page_backdrop'),
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: viewport.size.width,
                      maxWidth: viewport.size.width,
                      minHeight: viewport.size.height,
                      maxHeight: viewport.size.height,
                      child: CompositedTransformFollower(
                        link: viewport.link,
                        showWhenUnlinked: false,
                        // Opaque also behind transparent image pixels.
                        child: ColoredBox(
                          color: palette.background,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              WallpaperImageLayer(
                                controller: viewport.controller,
                              ),
                              ColoredBox(
                                color: palette.background.withValues(
                                  alpha: wallpaperOverlayAlpha(
                                    palette,
                                    visibility!.luminance,
                                    pane: false,
                                    overlay: visibility.overlay,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        child,
      ],
    );
  }
}

/// A bar that sits right above a terminal page: the workspace tab bar while
/// a terminal tab is selected, the header of a terminal window.
///
/// Such a bar has no fill of its own, so over a whole-window wallpaper it
/// shows the image under the window's overlay (the theme's canvas color),
/// while the terminal below it is under the terminal's own, darker one. While
/// [terminalBackground] is set the bar takes the page's overlay instead: the
/// same part of the image under the same scrim, then the terminal's background
/// at the terminal's opacity. Bar and page read as one surface and the labels
/// on the bar keep their contrast whatever the image is.
///
/// Only the whole-window wallpaper runs behind a bar; without one (or with a
/// wallpaper per pane) nothing is painted. See [wallpaperTerminalBarTinted].
/// The slot structure is fixed, so [child] keeps its State.
class WallpaperTerminalBar extends StatelessWidget {
  const WallpaperTerminalBar({
    required this.terminalBackground,
    required this.child,
    this.backgroundColor,
    super.key,
  });

  /// Background color of the terminal shown under the bar (its theme's), or
  /// null while the page under the bar is not a terminal.
  final Color? terminalBackground;

  /// Opaque surface of a covering page, such as the initial connection panel.
  /// It takes precedence over the terminal wallpaper while that page is shown.
  final Color? backgroundColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final background = terminalBackground;
    final tinted = backgroundColor == null &&
        background != null && wallpaperTerminalBarTinted(context);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: backgroundColor != null
              ? ColoredBox(color: backgroundColor!)
              : tinted
              ? WallpaperTerminalBackdrop(
                  key: const ValueKey('wallpaper_terminal_bar'),
                  child: ColoredBox(
                    color: background.withValues(
                      alpha:
                          background.a *
                          wallpaperTerminalBackgroundOpacity(context),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        child,
      ],
    );
  }
}

/// Whether a bar above a terminal page takes that page's color overlay
/// ([WallpaperTerminalBar]): its surface is then dark in both themes, so what
/// is drawn on it uses the dark palette.
bool wallpaperTerminalBarTinted(BuildContext context) =>
    wallpaperWindowActive(context);

/// The surface of a bar that has no fill of its own ([WallpaperTerminalBar]),
/// as one flat color per color of the wallpaper under it. Android's status
/// icons are checked against it ([WallpaperStatusBar]) and a browser is told
/// it as the color above the page ([WallpaperTopSurface]).
class _BarSurface {
  const _BarSurface._(
    this._visibility,
    this._palette,
    this._backgroundColor,
    this._terminal,
  );

  factory _BarSurface.of(
    BuildContext context, {
    required Color? backgroundColor,
    required Color? terminalBackground,
  }) {
    final tinted =
        backgroundColor == null &&
        terminalBackground != null &&
        wallpaperTerminalBarTinted(context);
    return _BarSurface._(
      _WallpaperVisibility.of(context),
      tinted ? wallpaperDarkPaletteOf(context) : AppPalette.of(context),
      backgroundColor,
      tinted
          ? terminalBackground.withValues(
              alpha:
                  terminalBackground.a *
                  wallpaperTerminalBackgroundOpacity(context),
            )
          : null,
    );
  }

  final _WallpaperVisibility? _visibility;

  /// The dark palette while the bar takes the terminal's overlay.
  final AppPalette _palette;
  final Color? _backgroundColor;

  /// The terminal's background at its opacity, while the bar takes it.
  final Color? _terminal;

  /// Whether the wallpaper shows through the bar. Otherwise the bar is one
  /// opaque color, which [over] returns whatever it is given.
  bool get showsWallpaper =>
      _backgroundColor == null && _visibility?.windowActive == true;

  /// Whether the bar is a covering page's surface or the wallpaper under an
  /// overlay, and not the plain window canvas.
  bool get filled => _backgroundColor != null || showsWallpaper;

  /// The bar where the wallpaper under it has the color [wallpaper].
  Color over(Color wallpaper) {
    if (_backgroundColor case final color?) return color;
    final visibility = _visibility;
    if (visibility == null || !visibility.windowActive) {
      return _palette.background;
    }
    final scrim = _palette.background.withValues(
      alpha: wallpaperOverlayAlpha(
        _palette,
        visibility.luminance,
        pane: false,
        overlay: visibility.overlay,
      ),
    );
    final background = Color.alphaBlend(scrim, wallpaper);
    final terminal = _terminal;
    return terminal == null ? background : Color.alphaBlend(terminal, background);
  }
}

/// Brightness of the system status icons that read on the surface a top bar
/// shows: the terminal's wallpaper overlay while [terminalBackground] is set
/// and the bar is tinted ([wallpaperTerminalBarTinted]), the opaque
/// [backgroundColor] of a covering page, else the window's canvas with its
/// whole-window wallpaper, if any.
Brightness wallpaperBarIconBrightness(
  BuildContext context, {
  required Color? terminalBackground,
  required Color? backgroundColor,
}) {
  final bar = _BarSurface.of(
    context,
    backgroundColor: backgroundColor,
    terminalBackground: terminalBackground,
  );
  Color surface(double luminance) => bar.over(_grayOfLuminance(luminance));

  // Compare the worst contrast for either icon color. This also follows a
  // manually reduced overlay over a bright image, rather than assuming
  // that the terminal's surface is always dark.
  final luminance =
      _WallpaperVisibility.of(context)?.luminance ?? WallpaperLuminance.unknown;
  final lightContrast = _contrast(Colors.white, surface(luminance.max));
  final darkContrast = _contrast(Colors.black, surface(luminance.min));
  return lightContrast >= darkContrast ? Brightness.light : Brightness.dark;
}

/// Extends the workspace bar's wallpaper overlay behind the system status bar
/// of Android and iOS and sets the status icons to read on it.
/// Place inside the scaffold body, outside its [SafeArea], so only the inset
/// is painted and the workspace keeps its size and session states.
///
/// The strip is painted above [child]. A shell whose own bar runs under the
/// status bar (the iPhone shell) passes null for both colors and keeps the
/// widget, so the tree has the same shape as in the shared shell.
class WallpaperStatusBar extends StatelessWidget {
  const WallpaperStatusBar({
    required this.terminalBackground,
    required this.child,
    this.backgroundColor,
    super.key,
  });

  final Color? terminalBackground;

  /// Opaque surface of a covering page, such as the initial connection panel.
  /// It takes precedence over the terminal wallpaper while that page is shown.
  final Color? backgroundColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Native Android and iOS lay the app out under the system status bar.
    final platform = Theme.of(context).platform;
    if (kIsWeb ||
        (platform != TargetPlatform.android &&
            platform != TargetPlatform.iOS)) {
      return child;
    }
    final icons = wallpaperBarIconBrightness(
      context,
      terminalBackground: terminalBackground,
      backgroundColor: backgroundColor,
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: icons,
        // iOS reads the brightness of the bar itself, not that of its icons.
        statusBarBrightness: icons == Brightness.light
            ? Brightness.dark
            : Brightness.light,
        systemStatusBarContrastEnforced: false,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.paddingOf(context).top,
            child: IgnorePointer(
              child: WallpaperTerminalBar(
                terminalBackground: terminalBackground,
                backgroundColor: backgroundColor,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Tells the browser what the page shows along its top edge.
///
/// Native Android continues the workspace bar's surface behind the system
/// status bar ([WallpaperStatusBar]). A page in a browser has nothing to
/// paint there: the browser's own bar above it (the toolbar of Safari and of
/// Chrome on Android, the title bar of an installed web app) is tinted with
/// the page's theme color. This reports the flat color of the same surface
/// for that: null for the plain canvas, which is the theme color the page
/// shell starts with; the wallpaper's top strip under the window's overlay;
/// with [terminalBackground], the terminal's overlay over that strip; with
/// [backgroundColor], that covering page.
///
/// The innermost one mounted speaks for the page: the app root reports the
/// window's own surface for the lock and sign-in pages, the workspace shell
/// its bar's. Outside a browser nothing is reported. The slot structure is
/// fixed, so [child] keeps its State.
class WallpaperTopSurface extends StatefulWidget {
  const WallpaperTopSurface({
    required this.child,
    this.terminalBackground,
    this.backgroundColor,
    super.key,
  });

  /// As for [WallpaperTerminalBar].
  final Color? terminalBackground;

  /// As for [WallpaperTerminalBar].
  final Color? backgroundColor;
  final Widget child;

  /// Receives the reported colors in place of the browser, starting with
  /// the current one.
  @visibleForTesting
  static set debugSink(void Function(Color? color)? sink) {
    _WallpaperTopSurfaceState._sink = sink;
    _WallpaperTopSurfaceState._reported = false;
  }

  @override
  State<WallpaperTopSurface> createState() => _WallpaperTopSurfaceState();
}

class _WallpaperTopSurfaceState extends State<WallpaperTopSurface> {
  /// Outermost first.
  static final _mounted = <_WallpaperTopSurfaceState>[];
  static void Function(Color? color)? _sink;
  static bool _reportScheduled = false;
  static bool _reported = false;
  static Color? _reportedColor;

  Color? _color;

  static void _scheduleReport() {
    if (_reportScheduled || !isBrowserVisual) return;
    _reportScheduled = true;
    // After the frame: a page that replaces another is mounted before the
    // old one is disposed, and only what is left then counts.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      final color = _mounted.lastOrNull?._color;
      if (_reported && color == _reportedColor) return;
      _reported = true;
      _reportedColor = color;
      (_sink ?? _publish)(color);
    });
  }

  static void _publish(Color? color) => publishBrowserTopSurface(
    color == null
        ? null
        : '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
  );

  Color? _surface(BuildContext context) {
    final bar = _BarSurface.of(
      context,
      backgroundColor: widget.backgroundColor,
      terminalBackground: widget.terminalBackground,
    );
    if (!bar.filled) return null;
    var wallpaper = const Color(0xFF000000);
    if (bar.showsWallpaper) {
      final luminance = bar._visibility!.luminance;
      final viewport = _WallpaperViewportScope.of(context);
      wallpaper =
          luminance.swatch?.topStrip(
            viewport != null && !viewport.pane
                ? viewport.size
                : MediaQuery.sizeOf(context),
          ) ??
          _grayOfLuminance((luminance.min + luminance.max) / 2);
    }
    return bar.over(wallpaper);
  }

  @override
  void initState() {
    super.initState();
    _mounted.add(this);
  }

  @override
  void dispose() {
    _mounted.remove(this);
    _scheduleReport();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isBrowserVisual) {
      _color = _surface(context);
      _scheduleReport();
    }
    return widget.child;
  }
}

/// Always a [Theme]; only its data changes, and it is cached per base theme.
class _WallpaperThemeOverride extends StatefulWidget {
  const _WallpaperThemeOverride({
    required this.scaffoldBackground,
    required this.child,
  });

  final Color Function(AppPalette palette)? scaffoldBackground;
  final Widget child;

  @override
  State<_WallpaperThemeOverride> createState() =>
      _WallpaperThemeOverrideState();
}

class _WallpaperThemeOverrideState extends State<_WallpaperThemeOverride> {
  ThemeData? _base;
  Color? _color;
  ThemeData? _data;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final color = widget.scaffoldBackground?.call(AppPalette.of(context));
    if (!identical(base, _base) || color != _color || _data == null) {
      _base = base;
      _color = color;
      _data = color == null
          ? base
          : base.copyWith(scaffoldBackgroundColor: color);
    }
    return Theme(data: _data!, child: widget.child);
  }
}

/// The shared decoded wallpaper, cover-fitted to this layer's box. Uses the
/// pre-blurred image when ready; while a new blur value is baking it filters
/// only this image (never text, controls, terminal glyphs or framebuffers).
class WallpaperImageLayer extends StatelessWidget {
  const WallpaperImageLayer({
    required this.controller,
    this.scrim = false,
    super.key,
  }) : _terminalPane = null;

  const WallpaperImageLayer.terminal({
    required this.controller,
    required bool pane,
  }) : scrim = true,
       _terminalPane = pane;

  final WallpaperController controller;
  final bool scrim;
  final bool? _terminalPane;

  @override
  Widget build(BuildContext context) {
    final terminal = _terminalPane != null;
    final palette = terminal
        ? wallpaperDarkPaletteOf(context)
        : AppPalette.of(context);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final source = controller.image;
              if (source == null) return const SizedBox.expand();
              final baked = controller.bakedImage;
              final image = CustomPaint(
                size: Size.infinite,
                painter: _WallpaperPainter(
                  image: baked ?? source,
                  sourceSigma: baked != null || controller.blur == 0
                      ? 0
                      : _imageSigma(source, controller.blur),
                  scrim: scrim
                      ? palette.background.withValues(
                          alpha: wallpaperOverlayAlpha(
                            palette,
                            controller.luminance,
                            pane: _terminalPane ?? true,
                            overlay: controller.overlay,
                          ),
                        )
                      : null,
                ),
              );
              // Cover the chrome scrim behind transparent image pixels too.
              return terminal
                  ? ColoredBox(color: palette.background, child: image)
                  : image;
            },
          ),
        ),
      ),
    );
  }
}

class _WallpaperPainter extends CustomPainter {
  _WallpaperPainter({
    required this.image,
    required this.sourceSigma,
    required this.scrim,
  });

  final ui.Image image;

  /// Live blur in source-image pixels (0 when [image] is already blurred).
  final double sourceSigma;
  final Color? scrim;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds);
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(BoxFit.cover, imageSize, size);
    final src = Alignment.center.inscribe(fitted.source, Offset.zero & imageSize);
    final paint = Paint()..filterQuality = FilterQuality.medium;
    var dst = bounds;
    if (sourceSigma > 0) {
      // Source-image pixels -> logical pixels of this layer.
      final sigma = sourceSigma * size.width / src.width;
      paint.imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
      dst = bounds.inflate(sigma * 2);
    }
    canvas.drawImageRect(image, src, dst, paint);
    if (scrim case final color?) canvas.drawRect(bounds, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WallpaperPainter old) =>
      !identical(old.image, image) ||
      old.sourceSigma != sourceSigma ||
      old.scrim != scrim;
}
