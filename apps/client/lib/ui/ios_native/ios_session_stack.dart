import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../wallpaper.dart';
import 'ios_push_stack.dart';
import 'ios_tokens.dart';

/// Both workspace modes keep the home navigators and the current session
/// mounted. Only the detail consumes the keyboard inset. Its bar and status
/// icons follow the visible connection panel, file page or terminal palette.
class IosSessionStack extends StatelessWidget {
  const IosSessionStack({
    super.key,
    required this.home,
    required this.detail,
    required this.showDetail,
    required this.onBack,
    required this.barBuilder,
    required this.terminalColor,
    required this.loadingBackground,
    required this.terminalBackground,
    required this.isFileTab,
    required this.hasKeybar,
    this.onShown,
    this.keybar,
  });

  final Widget home;
  final Widget detail;
  final bool showDetail;
  final VoidCallback onBack;
  final VoidCallback? onShown;
  final Widget Function(Color? background, bool onOverlay, bool onWallpaper)
  barBuilder;
  final Color terminalColor;
  final Color? loadingBackground;
  final Color? terminalBackground;
  final bool isFileTab;
  final bool hasKeybar;
  final Widget? keybar;

  @override
  Widget build(BuildContext context) {
    final filePage = isFileTab && loadingBackground == null;
    final overlay =
        loadingBackground == null &&
            !filePage &&
            wallpaperTerminalBarTinted(context)
        ? terminalBackground
        : null;
    final wallpaper = wallpaperWindowActive(context);
    final background = loadingBackground ?? (filePage ? null : terminalColor);
    SystemUiOverlayStyle overWallpaper(Color? terminal) =>
        wallpaperBarIconBrightness(
              context,
              terminalBackground: terminal,
              backgroundColor: null,
            ) ==
            Brightness.light
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    final brightness = background == null
        ? Theme.of(context).brightness
        : ThemeData.estimateBrightnessForColor(background);
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    return IosPushStack(
      showDetail: showDetail,
      homeStatusBarStyle: wallpaper ? overWallpaper(null) : null,
      detailStatusBarStyle: overlay != null || (filePage && wallpaper)
          ? overWallpaper(overlay)
          : brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      onPopGesture: onBack,
      onShown: onShown,
      home: home,
      detail: WallpaperPageBackdrop(
        color: filePage ? IosColors.of(context).groupedBackground : null,
        child: WallpaperTerminalBar(
          terminalBackground: overlay,
          backgroundColor: overlay != null ? null : background,
          child: AnimatedPadding(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.only(bottom: keyboard),
            child: MediaQuery(
              data: media.copyWith(
                viewInsets: media.viewInsets.copyWith(bottom: 0),
                padding: keyboard > 0
                    ? media.padding.copyWith(bottom: 0)
                    : media.padding,
              ),
              child: Column(
                children: [
                  barBuilder(
                    background,
                    overlay != null,
                    filePage && wallpaper,
                  ),
                  Expanded(
                    child: SafeArea(
                      top: false,
                      bottom: !hasKeybar && keyboard == 0,
                      child: detail,
                    ),
                  ),
                  ?keybar,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
