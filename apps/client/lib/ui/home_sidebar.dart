import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'apple_hig.dart';
import 'surfaces.dart';

/// Home destinations shown in the Home LEFT sidebar. The sidebar exists only
/// on the Home surface; terminal/file panes never show it.
enum HomeDestination {
  hosts,
  files,
  groups,
  logs,
  forwarding,
  snippets,
  keychain,
  settings,
}

/// One footer action (for example an Import / Export menu entry).
@immutable
class HomeSidebarAction {
  const HomeSidebarAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelected,
    this.enabled = true,
  });

  final String id;
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool enabled;
}

enum HomeSidebarLayout { labelled, rail, phoneRail }

/// Layout chosen from the Home surface width. Always a LEFT column: there is
/// no horizontal strip / second topbar variant.
HomeSidebarLayout homeSidebarLayoutFor(double width) => width >= 1000
    ? HomeSidebarLayout.labelled
    : width >= 600
    ? HomeSidebarLayout.rail
    : HomeSidebarLayout.phoneRail;

typedef HomeSidebarBuilder = Widget Function(
  BuildContext context,
  HomeSidebarLayout layout,
  VoidCallback? onToggle,
  VoidCallback onNavigate,
);

/// A compact Home rail can temporarily show its labels over the page. The
/// page keeps its width and input state while the same sidebar expands.
class HomeSidebarFrame extends StatefulWidget {
  const HomeSidebarFrame({
    super.key,
    required this.layout,
    required this.selected,
    required this.sidebarBuilder,
    required this.child,
    this.visible = true,
  });

  final HomeSidebarLayout layout;
  final Object selected;
  final HomeSidebarBuilder sidebarBuilder;
  final Widget child;
  final bool visible;

  @override
  State<HomeSidebarFrame> createState() => _HomeSidebarFrameState();
}

class _HomeSidebarFrameState extends State<HomeSidebarFrame>
    with SingleTickerProviderStateMixin {
  bool _expanded = false;
  late final _expansion =
      AnimationController(
        vsync: this,
        duration: MotionDurations.sheet,
        reverseDuration: MotionDurations.standard,
      )..addStatusListener((status) {
        // Keep the labelled layout intact until the last sliver has retracted.
        if (status == AnimationStatus.dismissed) setState(() {});
      });
  late final _progress = _expansion.drive(CurveTween(curve: MotionCurves.move));
  final _dismissFocus = FocusNode(
    debugLabel: 'Home sidebar dismissal',
    skipTraversal: true,
  );
  FocusNode? _previousFocus;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) _expansion.value = _expanded ? 1 : 0;
  }

  @override
  void didUpdateWidget(HomeSidebarFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.layout != widget.layout ||
        (oldWidget.visible && !widget.visible)) {
      _expanded = false;
      _expansion.value = 0;
      _restoreFocus();
    } else if (oldWidget.selected != widget.selected) {
      _collapse();
    }
  }

  void _collapse() => _setExpanded(false);
  void _toggle() => _setExpanded(!_expanded);

  void _setExpanded(bool expanded) {
    if (_expanded == expanded) return;
    setState(() => _expanded = expanded);
    if (AppMotion.reduced(context)) {
      _expansion.value = expanded ? 1 : 0;
    } else if (expanded) {
      _expansion.forward();
    } else {
      _expansion.reverse();
    }
    if (expanded) {
      _previousFocus = FocusManager.instance.primaryFocus;
      _dismissFocus.requestFocus();
    } else {
      _restoreFocus();
    }
  }

  void _restoreFocus() {
    final previous = _previousFocus;
    _previousFocus = null;
    if (!_dismissFocus.hasPrimaryFocus) return;
    if (previous != null &&
        previous.context != null &&
        previous.canRequestFocus) {
      previous.requestFocus();
    } else {
      _dismissFocus.unfocus();
    }
  }

  @override
  void dispose() {
    _expansion.dispose();
    _dismissFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.layout != HomeSidebarLayout.labelled;
    final expanded = compact && _expanded && widget.visible;
    final motion = AppMotion.levelOf(context);
    final railWidth = HomeSidebar.widthFor(widget.layout);
    final reveal =
        compact &&
        motion == MotionLevel.full &&
        (expanded || !_expansion.isDismissed);
    final panelLayout = expanded || reveal
        ? HomeSidebarLayout.labelled
        : widget.layout;
    final panelWidth = HomeSidebar.widthFor(panelLayout);
    return Focus(
      focusNode: _dismissFocus,
      includeSemantics: false,
      onKeyEvent: (_, event) {
        if (expanded &&
            event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _collapse();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          PositionedDirectional(
            top: 0,
            bottom: 0,
            start: widget.visible ? railWidth : 0,
            end: 0,
            child: widget.child,
          ),
          if (widget.visible)
            PositionedDirectional(
              top: 0,
              bottom: 0,
              start: 0,
              child: TapRegion(
                // Wait for release so a footer popup can run its selected
                // action before the sidebar changes its menu anchor's layout.
                onTapUpOutside: expanded ? (_) => _collapse() : null,
                child: SizeTransition(
                  axis: Axis.horizontal,
                  alignment: AlignmentDirectional.centerStart,
                  sizeFactor: reveal
                      ? _progress.drive(
                          Tween(begin: railWidth / panelWidth, end: 1.0),
                        )
                      : kAlwaysCompleteAnimation,
                  child: FadeTransition(
                    opacity: motion == MotionLevel.fadeOnly && compact
                        ? (expanded ? _progress : ReverseAnimation(_progress))
                        : kAlwaysCompleteAnimation,
                    alwaysIncludeSemantics: true,
                    child: SizedBox(
                      width: panelWidth,
                      child: widget.sidebarBuilder(
                        context,
                        panelLayout,
                        compact ? _toggle : null,
                        _collapse,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The top icon opens a compact rail's labels and closes its temporary panel.
class HomeSidebarToggle extends StatelessWidget {
  const HomeSidebarToggle({
    super.key,
    required this.expanded,
    required this.onPressed,
    required this.child,
  });

  final bool expanded;
  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (onPressed == null) return child;
    final material = MaterialLocalizations.of(context);
    final label = expanded
        ? material.closeButtonTooltip
        : material.openAppDrawerTooltip;
    // Keep the page's text field focused through pointer-down so the frame
    // can save it on activation and restore it when Escape closes the panel.
    return TextFieldTapRegion(
      child: Semantics(
        button: true,
        expanded: expanded,
        label: label,
        onTap: onPressed,
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: InkWell(
            key: const ValueKey('home_nav_toggle'),
            // The node above names the control and carries the tap; a second
            // one here would be an unnamed button to screen readers.
            excludeFromSemantics: true,
            onTap: onPressed,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

IconData homeDestinationIcon(HomeDestination destination) =>
    switch (destination) {
      HomeDestination.hosts => Icons.dns_outlined,
      HomeDestination.files => Icons.folder_open_outlined,
      HomeDestination.groups => Icons.folder_copy_outlined,
      HomeDestination.logs => Icons.receipt_long_outlined,
      HomeDestination.forwarding => Icons.hub_outlined,
      HomeDestination.snippets => Icons.code_rounded,
      HomeDestination.keychain => Icons.key_outlined,
      HomeDestination.settings => Icons.settings_outlined,
    };

/// Local and cloud navigation share these glyphs, even in the icon-only rail.
Color homeNavigationColor(AppPalette palette, IconData icon) => switch (icon) {
  Icons.folder_open_outlined ||
  Icons.folder_copy_outlined ||
  Icons.key_outlined => palette.complement,
  Icons.hub_outlined ||
  Icons.code_rounded ||
  Icons.view_quilt_outlined => palette.tools,
  Icons.receipt_long_outlined || Icons.history_rounded => palette.activity,
  Icons.dns_outlined || Icons.devices_outlined => palette.accentText,
  _ => palette.muted,
};

String homeDestinationLabel(
  AppLocalizations l10n,
  HomeDestination destination,
) {
  return switch (destination) {
    HomeDestination.hosts => l10n.hosts,
    HomeDestination.files => l10n.files,
    HomeDestination.groups => l10n.groups,
    HomeDestination.logs => l10n.r7NavLogs,
    HomeDestination.forwarding => l10n.r7NavPortForwarding,
    HomeDestination.snippets => l10n.r7NavSnippets,
    HomeDestination.keychain => l10n.r7NavKeychain,
    HomeDestination.settings => l10n.settings,
  };
}

/// Responsive Home navigation column.
///
/// * labelled (>= 1000 px): 200 px column with icon + label.
/// * rail (600–999 px): 72 px rail with icon + short label + tooltip.
/// * phoneRail (< 600 px): 52 px icon rail; each item keeps a 48 dp hit target,
///   tooltip and semantics label.
class HomeSidebar extends StatelessWidget {
  const HomeSidebar({
    super.key,
    required this.selected,
    required this.onSelect,
    required this.destinations,
    this.layout,
    this.footerActions = const [],
    this.footerLabel,
    this.badges = const {},
    this.onToggle,
    this.onNavigate,
  });

  final HomeDestination selected;
  final ValueChanged<HomeDestination> onSelect;

  /// Visible destinations in order. A destination whose page is not wired
  /// (for example forwarding before integration) is simply omitted.
  final List<HomeDestination> destinations;

  /// Forces a layout (tests); otherwise derived from the incoming width.
  final HomeSidebarLayout? layout;
  final List<HomeSidebarAction> footerActions;
  final String? footerLabel;
  final Map<HomeDestination, int> badges;
  final VoidCallback? onToggle;
  final VoidCallback? onNavigate;

  static double widthFor(HomeSidebarLayout layout) => switch (layout) {
    HomeSidebarLayout.labelled => 200,
    HomeSidebarLayout.rail => 72,
    HomeSidebarLayout.phoneRail => 52,
  };

  @override
  Widget build(BuildContext context) {
    final mode =
        layout ?? homeSidebarLayoutFor(MediaQuery.sizeOf(context).width);
    final platform = Theme.of(context).platform;
    final density = AppDensity.of(context);
    // A floating glass block beside Home; the phone rail stays flush with
    // the window edge.
    final floating = mode != HomeSidebarLayout.phoneRail;
    final touch = switch (platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };
    final itemHeight = mode == HomeSidebarLayout.rail
        ? 56.0
        : touch
        ? 48.0
        : 38.0;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: context.l10n.r7NavHomeNavigation,
      child: SizedBox(
        key: const ValueKey('home_sidebar'),
        width: widthFor(mode),
        child: Padding(
          padding: floating
              ? const EdgeInsets.fromLTRB(8, 2, 0, 8)
              : EdgeInsets.zero,
          child: GlassSurface(
            tint: context.palette.rail,
            sigma: 22,
            borderRadius: BorderRadius.circular(
              floating ? density.radiusLg : 0,
            ),
            child: Column(
              children: [
                if (onToggle != null)
                  HomeSidebarToggle(
                    expanded: mode == HomeSidebarLayout.labelled,
                    onPressed: onToggle,
                    child: SizedBox(
                      height: 48,
                      child: mode == HomeSidebarLayout.labelled
                          ? Row(
                              children: [
                                const SizedBox(width: 12),
                                const Icon(Icons.menu_open_rounded, size: 22),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    context.l10n.r7NavHomeNavigation,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                              ],
                            )
                          : const Center(
                              child: Icon(Icons.menu_rounded, size: 22),
                            ),
                    ),
                  ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    children: [
                      for (final destination in destinations)
                        _HomeSidebarItem(
                          key: ValueKey('home_nav_${destination.name}'),
                          icon: homeDestinationIcon(destination),
                          label: homeDestinationLabel(
                            context.l10n,
                            destination,
                          ),
                          selected: destination == selected,
                          layout: mode,
                          height: itemHeight,
                          badge: badges[destination] ?? 0,
                          onTap: () {
                            AppleHaptics.selection(context);
                            onNavigate?.call();
                            onSelect(destination);
                          },
                        ),
                    ],
                  ),
                ),
                if (footerActions.isNotEmpty) ...[
                  _HomeSidebarFooterMenu(
                    actions: footerActions,
                    label: footerLabel ?? context.l10n.r7NavImportExport,
                    layout: mode,
                    height: itemHeight,
                    onNavigate: onNavigate,
                  ),
                  const SizedBox(height: 6),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Inset of sidebar rows from the block edge, and their concentric radius.
(double inset, double radius) _homeSidebarRowGeometry(
  BuildContext context,
  HomeSidebarLayout layout,
) {
  final density = AppDensity.of(context);
  final inset = layout == HomeSidebarLayout.labelled ? density.blockInset : 4.0;
  final radius = layout == HomeSidebarLayout.phoneRail
      ? density.radiusMd
      : concentricRadius(density.radiusLg, inset);
  return (inset, radius);
}

class _HomeSidebarItem extends StatelessWidget {
  const _HomeSidebarItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.layout,
    required this.height,
    required this.badge,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final HomeSidebarLayout layout;
  final double height;
  final int badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final apple = isAppleContext(context);
    final palette = context.palette;
    final iconWidget = Badge(
      isLabelVisible: badge > 0,
      label: Text('$badge'),
      child: Icon(
        icon,
        size: 18,
        color: selected
            ? palette.accentText
            : homeNavigationColor(palette, icon),
      ),
    );
    final Widget content = switch (layout) {
      HomeSidebarLayout.labelled => Row(
        children: [
          const SizedBox(width: 12),
          iconWidget,
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.15,
                color: selected ? palette.text : palette.navigationLabel,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
      HomeSidebarLayout.rail => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          iconWidget,
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10,
                color: selected ? palette.text : palette.navigationLabel,
              ),
            ),
          ),
        ],
      ),
      HomeSidebarLayout.phoneRail => Center(child: iconWidget),
    };
    final (rowInset, rowRadius) = _homeSidebarRowGeometry(context, layout);
    final itemRadius = BorderRadius.circular(rowRadius);
    final pillShape = appleSquircleBorder(itemRadius, platform: platform);
    final hitShape = appleSquircleBorder(itemRadius, platform: platform);
    final pillColor = selected
        ? palette.navigationSelection
        : Colors.transparent;
    final tile = Padding(
      padding: EdgeInsets.symmetric(horizontal: rowInset, vertical: 1.5),
      child: DecoratedBox(
        decoration: ShapeDecoration(color: pillColor, shape: pillShape),
        child: Material(
          type: MaterialType.transparency,
          shape: hitShape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: hitShape,
            hoverColor: palette.text.withValues(alpha: apple ? 0.05 : 0.06),
            highlightColor: apple ? palette.text.withValues(alpha: 0.08) : null,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: content,
            ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: layout == HomeSidebarLayout.labelled
          ? tile
          : Tooltip(message: label, child: tile),
    );
  }
}

class _HomeSidebarFooterMenu extends StatelessWidget {
  const _HomeSidebarFooterMenu({
    required this.actions,
    required this.label,
    required this.layout,
    required this.height,
    this.onNavigate,
  });

  final List<HomeSidebarAction> actions;
  final String label;
  final HomeSidebarLayout layout;
  final double height;
  final VoidCallback? onNavigate;

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final apple = isAppleContext(context);
    final (rowInset, rowRadius) = _homeSidebarRowGeometry(context, layout);
    final footerShape = appleSquircleBorder(
      BorderRadius.circular(rowRadius),
      platform: platform,
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: rowInset, vertical: 4),
      child: MenuAnchor(
        menuChildren: [
          for (final action in actions)
            MenuItemButton(
              key: ValueKey('home_nav_action_${action.id}'),
              leadingIcon: Icon(action.icon, size: 18),
              onPressed: action.enabled
                  ? () {
                      AppleHaptics.light(context);
                      onNavigate?.call();
                      action.onSelected();
                    }
                  : null,
              child: Text(action.label),
            ),
        ],
        builder: (context, controller, _) {
          void toggle() {
            AppleHaptics.selection(context);
            if (controller.isOpen) {
              controller.close();
            } else {
              controller.open();
            }
          }

          final icon = Icon(
            Icons.import_export_rounded,
            size: 18,
            color: context.palette.muted,
          );
          return Semantics(
            button: true,
            label: label,
            excludeSemantics: true,
            onTap: toggle,
            child: Tooltip(
              message: label,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: apple && controller.isOpen
                      ? context.palette.text.withValues(alpha: 0.06)
                      : Colors.transparent,
                  shape: footerShape,
                ),
                child: Material(
                  type: MaterialType.transparency,
                  shape: footerShape,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: const ValueKey('home_nav_import_export'),
                    customBorder: footerShape,
                    hoverColor: context.palette.text.withValues(
                      alpha: apple ? 0.05 : 0.06,
                    ),
                    onTap: toggle,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: height),
                      child: layout == HomeSidebarLayout.labelled
                          ? Row(
                              children: [
                                const SizedBox(width: 12),
                                icon,
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    label,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 1.15,
                                      color: context.palette.muted,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Center(child: icon),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
