import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'surfaces.dart';
import 'apple_hig.dart';
import 'ios_native/ios_native.dart';
import 'ios_native/ios_settings_navigator.dart';
import 'responsive_layout.dart';

AppPalette _settingsPaletteOf(BuildContext context) {
  final theme = Theme.of(context);
  return theme.extension<AppPalette>() ?? AppPalette.fallback(theme.brightness);
}

/// 标记子组件在 iOS Phone 模式下自行管理分组卡片内边距（如通栏行与左缩进分割线），
/// 使 [SettingsCard] 在 iOS Phone 下不额外包裹四周内边距，保持非 iOS 平台不变。
mixin IosFlushSettingsChild on Widget {}

@immutable
class SettingsSection {
  const SettingsSection({
    required this.id,
    required this.title,
    required this.icon,
    this.description = '',
    required this.builder,
    this.wide = false,
    this.iosValue,
    this.iosTint,
    this.iosFullPage = false,
    this.iosOnTap,
    this.iosDestructive = false,
  });

  final String id;
  final String title;
  final IconData icon;
  final String description;
  final WidgetBuilder builder;

  /// Lets the page use the whole width it is given instead of the reading
  /// width of a form: for a section that is a table rather than a form.
  final bool wide;

  /// iOS Phone 一级设置列表右侧展示的当前状态灰字（可选）。
  final String Function(BuildContext)? iosValue;

  /// iOS Phone 一级设置列表左侧 29pt 圆角图标块色（可选，缺省按 [id] 自动匹配系统色）。
  final Color? iosTint;

  /// 当 [builder] 自身已经是完整的 `IosLargeTitlePage`（如 `SessionLogsPage`）时设为 true，
  /// 二级页直接渲染 [builder] 产物而不重复包裹导航栏与滚动容器。
  final bool iosFullPage;

  /// iOS Phone 一级行点击动作覆盖（例如“锁定配置库”直接执行动作而不 push 二级页）。
  final VoidCallback? iosOnTap;

  /// iOS Phone 一级行标题使用破坏性红色样式。
  final bool iosDestructive;

  Color iconColor(AppPalette palette) => switch (id) {
    'sync' || 'data' || 'vaults' || 'updates' => palette.complement,
    'terminal' || 'mcp' || 'shortcuts' => palette.tools,
    'security' ||
    'trust' ||
    'device-login' ||
    'remote-access' => palette.complement,
    'appearance' || 'notifications' => palette.activity,
    'workspace' ||
    'connections' ||
    'remote-desktop' ||
    'account' => palette.accentText,
    _ => palette.muted,
  };
}

/// Categories are built on first visit. Visited forms keep their drafts and
/// scroll positions while navigating within settings.
class SettingsScaffold extends StatefulWidget {
  const SettingsScaffold({
    required this.sections,
    this.sectionToOpen,
    this.title,
    this.categoriesLabel,
    this.sectionRequests,
    this.onSectionShown,
    this.navigationHeader,
    this.navigationFooter,
    this.narrowHeader,
    super.key,
  });

  final List<SettingsSection> sections;

  /// Category named by an external route, when it first opens or changes.
  final String? sectionToOpen;

  /// Called with the id of the category on screen, when the page first shows
  /// one and every time another is selected.
  final ValueChanged<String>? onSectionShown;

  /// Replaces the heading above the category list (wide layout).
  final Widget? navigationHeader;

  /// Pinned under the category list (wide layout).
  final Widget? navigationFooter;

  /// Shown above the category picker (narrow layout), where the category
  /// column and with it [navigationHeader] and [navigationFooter] are gone.
  final Widget? narrowHeader;

  /// Heading above the category list; defaults to "Settings". Other pages in
  /// the same visual language (the admin panel) pass their own.
  final String? title;

  /// Label of the category picker shown on narrow layouts; defaults to
  /// "Settings categories".
  final String? categoriesLabel;

  /// Channel for categories requested from outside this page. Defaults to the
  /// shared [requestedSection]; a page with its own category namespace passes
  /// its own notifier so requests never cross between pages.
  final ValueNotifier<String?>? sectionRequests;

  /// Selects another category of the enclosing settings page, for example a
  /// cross-link from Account to Account security. Returns false when
  /// [context] is not inside a settings page or the category is not offered.
  static bool selectSection(BuildContext context, String id) {
    final state = context.findAncestorStateOfType<_SettingsScaffoldState>();
    if (state == null || !state.widget.sections.any((s) => s.id == id)) {
      return false;
    }
    state._select(id);
    return true;
  }

  /// A category requested from outside any settings page (for example the
  /// workspace credential-visibility indicator, which then opens Settings).
  /// The settings page showing now, or the next one built, selects it and
  /// clears the request; a page that does not offer it just clears it.
  static final ValueNotifier<String?> requestedSection = ValueNotifier(null);

  static void requestSection(String id) {
    // Reset first so requesting the same category again still notifies.
    requestedSection.value = null;
    requestedSection.value = id;
  }

  @override
  State<SettingsScaffold> createState() => _SettingsScaffoldState();
}

class _SettingsScaffoldState extends State<SettingsScaffold> {
  final _contentKey = GlobalKey();
  final _activeRow = GlobalKey();
  (String?, Size, TextScaler)? _lastLayout;

  // Navigation can also come from a deep link. Reveal the actual row after
  // wrapping and scaling, without resetting a subsequent manual scroll.
  void _revealSelection(Size size, TextScaler scaler) {
    final layout = (_selectedId, size, scaler);
    if (layout == _lastLayout) return;
    _lastLayout = layout;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _activeRow.currentContext;
      if (row == null || _lastLayout != layout) return;
      final position = Scrollable.of(row).position;
      final target = row.findRenderObject()!;
      for (final policy in [
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ]) {
        position.ensureVisible(target, alignmentPolicy: policy);
      }
    });
  }

  final _visited = <String>{};
  String? _selectedId;
  String? _iosOpenId;

  late final ValueNotifier<String?> _requests =
      widget.sectionRequests ?? SettingsScaffold.requestedSection;

  /// The category last reported through [SettingsScaffold.onSectionShown].
  String? _reportedId;

  void _reportShown(String id) {
    if (_reportedId == id) return;
    _reportedId = id;
    final report = widget.onSectionShown;
    if (report == null) return;
    // Listeners may rebuild this page: never from inside its own build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _reportedId == id) report(id);
    });
  }

  @override
  void initState() {
    super.initState();
    _selectedId = _iosOpenId = widget.sectionToOpen;
    _takeRequestedSection(initial: true);
    _requests.addListener(_takeRequestedSection);
  }

  @override
  void didUpdateWidget(covariant SettingsScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    final id = widget.sectionToOpen;
    if (id != null && id != oldWidget.sectionToOpen) {
      _selectedId = _iosOpenId = id;
    }
  }

  @override
  void dispose() {
    _requests.removeListener(_takeRequestedSection);
    super.dispose();
  }

  void _takeRequestedSection({bool initial = false}) {
    final id = _requests.value;
    if (id == null || !mounted) return;
    _requests.value = null;
    if (!widget.sections.any((section) => section.id == id)) return;
    if (initial) {
      _selectedId = _iosOpenId = id;
    } else {
      _select(id);
    }
  }

  void _select(String id) {
    final iosPhone = isIosPhone(context);
    if (!iosPhone && _selectedId == id) return;
    if (iosPhone && _iosOpenId == id) return;
    AppleHaptics.selection(context);
    FocusScope.of(context).unfocus();
    setState(() {
      _selectedId = id;
      _visited.add(id);
      if (iosPhone) _iosOpenId = id;
    });
  }

  void _onIosOpenChanged(String? nextId) {
    if (nextId != null) {
      AppleHaptics.selection(context);
      FocusScope.of(context).unfocus();
    }
    if (_iosOpenId == nextId) return;
    setState(() {
      _iosOpenId = nextId;
      if (nextId != null) {
        _selectedId = nextId;
        _visited.add(nextId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final sections = widget.sections;
    if (sections.isEmpty) return const SizedBox.shrink();
    final ids = sections.map((section) => section.id).toSet();
    if (isIosPhone(context)) {
      if (_iosOpenId != null && !ids.contains(_iosOpenId)) {
        _iosOpenId = null;
      }
      return IosSettingsNavigator(
        title: widget.title,
        sections: sections,
        openSectionId: _iosOpenId,
        onOpenSectionChanged: _onIosOpenChanged,
      );
    }

    _visited.removeWhere((id) => !ids.contains(id));
    if (!ids.contains(_selectedId)) _selectedId = sections.first.id;
    _visited.add(_selectedId!);
    final selected = sections.indexWhere((s) => s.id == _selectedId);
    final activeSection = sections[selected];
    _reportShown(activeSection.id);
    final density = AppDensity.of(context);
    final platform = Theme.of(context).platform;
    final touch = isTouchPlatform(platform);
    final apple = isAppleContext(context);
    final palette = _settingsPaletteOf(context);
    // Padding follows the width this scaffold actually gets (not the window),
    // so it always agrees with the picker/navigation choice below, e.g. on a
    // tablet beside the Home rail or in Android split-screen.
    Widget content(bool narrow) => KeyedSubtree(
      key: _contentKey,
      child: IndexedStack(
        index: selected,
        sizing: StackFit.expand,
        children: [
          for (final section in sections)
            TickerMode(
              key: ValueKey('settings_page_${section.id}'),
              enabled: section.id == _selectedId,
              child: !_visited.contains(section.id)
                  ? const SizedBox.shrink()
                  : SingleChildScrollView(
                      key: PageStorageKey('settings_scroll_${section.id}'),
                      primary: false,
                      // Touch: dragging the page hides the soft keyboard, as
                      // Android users expect, instead of leaving it covering
                      // the form.
                      // Desktop keeps the inherited scroll behaviour.
                      keyboardDismissBehavior: touch
                          ? ScrollViewKeyboardDismissBehavior.onDrag
                          : null,
                      padding: narrow
                          ? const EdgeInsets.all(12)
                          : density.pagePadding,
                      // The key above keeps this page's scroll offset. Every
                      // widget inside would otherwise store its own state
                      // (an expansion tile's bool, a text field's offset)
                      // under that same key and read the others' values.
                      child: PageStorage(
                        bucket: _sectionContentStorage,
                        // A form keeps a reading width and sits in the middle
                        // of the space beside the navigation.
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: section.wide
                                  ? double.infinity
                                  : density.dialogXl,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  section.title,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineSmall,
                                ),
                                if (section.description.isNotEmpty) ...[
                                  SizedBox(height: density.space3),
                                  Text(
                                    section.description,
                                    style: TextStyle(
                                      color: palette.muted,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                                SizedBox(
                                  height: density.isCompact
                                      ? density.space6
                                      : density.space7,
                                ),
                                section.builder(context),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < AppBreakpoints.settingsNavigation) {
          _lastLayout = null;
          final pickerField = DropdownButtonFormField<String>(
            key: ValueKey('settings_category_picker_$_selectedId'),
            initialValue: _selectedId,
            isExpanded: true,
            dropdownColor: apple ? palette.surfaceRaised : null,
            borderRadius: BorderRadius.circular(density.radiusMd),
            icon: apple
                ? Icon(
                    Icons.expand_more_rounded,
                    size: 20,
                    color: palette.muted,
                  )
                : null,
            decoration: apple
                ? InputDecoration(
                    labelText:
                        widget.categoriesLabel ??
                        context.l10n.settingsCategories,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.fromLTRB(0, 10, 12, 10),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 50,
                      minHeight: 44,
                    ),
                    prefixIcon: Padding(
                      padding: const EdgeInsets.only(left: 12, right: 10),
                      child: _SettingsCategoryIconBadge(
                        icon: activeSection.icon,
                        selected: true,
                      ),
                    ),
                  )
                : InputDecoration(
                    labelText:
                        widget.categoriesLabel ??
                        context.l10n.settingsCategories,
                  ),
            items: [
              for (final section in sections)
                DropdownMenuItem(value: section.id, child: Text(section.title)),
            ],
            onChanged: (id) {
              if (id != null) _select(id);
            },
          );
          return Column(
            children: [
              ?widget.narrowHeader,
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: apple
                    ? DecoratedBox(
                        decoration: ShapeDecoration(
                          color: palette.isDark
                              ? palette.surfaceRaised
                              : palette.surface,
                          shape: appleSquircleBorder(
                            BorderRadius.circular(density.radiusLg),
                            platform: platform,
                          ),
                        ),
                        child: pickerField,
                      )
                    : pickerField,
              ),
              Expanded(child: content(true)),
            ],
          );
        }
        final inset = density.blockInset;
        final leading = apple ? 28.0 : density.iconMd;
        final padding = apple ? density.space4 : density.space5;
        final gap = apple ? density.space4 : density.navigationGap;
        final width = _categoryWidth(
          context,
          constraints.maxWidth,
          chrome: 8 + 2 * (inset + padding) + leading + gap,
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: width,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 0, 8),
                child: Material(
                  color: palette.surface,
                  shape: appleSquircleBorder(
                    BorderRadius.circular(density.radiusLg),
                    platform: platform,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      widget.navigationHeader ??
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              inset + padding,
                              density.space6,
                              inset + padding,
                              density.space4,
                            ),
                            child: Text(
                              widget.title ?? context.l10n.settings,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, bounds) {
                            _revealSelection(
                              bounds.biggest,
                              MediaQuery.textScalerOf(context),
                            );
                            final (:height, :gap) = density.navigationRows(
                              context,
                              available: bounds.maxHeight - inset,
                              count: sections.length,
                            );
                            return SingleChildScrollView(
                              key: const ValueKey(
                                'settings_category_navigation',
                              ),
                              primary: false,
                              padding: EdgeInsets.fromLTRB(
                                inset,
                                0,
                                inset,
                                inset,
                              ),
                              child: Column(
                                children: [
                                  for (final section in sections)
                                    Padding(
                                      key: section.id == _selectedId
                                          ? _activeRow
                                          : null,
                                      padding: EdgeInsets.symmetric(
                                        vertical: gap,
                                      ),
                                      child: _category(
                                        context,
                                        section,
                                        height: height,
                                        padding: padding,
                                      ),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      ?widget.navigationFooter,
                    ],
                  ),
                ),
              ),
            ),
            Expanded(child: content(false)),
          ],
        );
      },
    );
  }

  /// Size to the widest selected title so switching sections never moves the
  /// content. On small windows leave room for the form and let titles wrap.
  double _categoryWidth(
    BuildContext context,
    double available, {
    required double chrome,
  }) {
    final compact = AppDensity.of(context).isCompact;
    final min = compact ? 200.0 : 220.0;
    final max = (available * .30).clamp(min, 272.0);
    if (min == max) return min;
    final style = Theme.of(context).textTheme.bodyMedium!
        .merge(AppDensity.navigationLabel)
        .copyWith(fontWeight: FontWeight.w600);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    var width = min;
    for (final section in widget.sections) {
      painter.text = TextSpan(text: section.title, style: style);
      painter.layout();
      width = math.max(width, chrome + painter.width.ceilToDouble());
      if (width >= max) break;
    }
    painter.dispose();
    return math.min(width, max);
  }

  Widget _category(
    BuildContext context,
    SettingsSection section, {
    required double height,
    required double padding,
  }) {
    final density = AppDensity.of(context);
    final palette = _settingsPaletteOf(context);
    final selected = section.id == _selectedId;
    final apple = isAppleContext(context);
    return ListTile(
      key: ValueKey('settings_category_${section.id}'),
      selected: selected,
      selectedColor: palette.onAccent,
      selectedTileColor: palette.accent,
      shape: appleSquircleBorder(
        BorderRadius.circular(density.radiusMd),
        platform: Theme.of(context).platform,
      ),
      leading: apple
          ? _SettingsCategoryIconBadge(
              icon: section.icon,
              selected: selected,
              tone: section.iconColor(palette),
            )
          : Icon(
              section.icon,
              size: density.iconMd,
              color: selected ? palette.onAccent : section.iconColor(palette),
            ),
      minLeadingWidth: apple ? 28 : density.iconMd,
      horizontalTitleGap: apple ? density.space4 : null,
      visualDensity: VisualDensity.standard,
      minTileHeight: height,
      minVerticalPadding: density.space2,
      contentPadding: EdgeInsets.symmetric(horizontal: padding),
      title: Text(
        section.title,
        style: AppDensity.navigationLabel.copyWith(
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      onTap: () => _select(section.id),
    );
  }
}

/// System-Settings style 28x28 continuous-squircle tinted icon badge.
class _SettingsCategoryIconBadge extends StatelessWidget {
  const _SettingsCategoryIconBadge({
    required this.icon,
    required this.selected,
    this.tone,
  });

  final IconData icon;
  final bool selected;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final palette = _settingsPaletteOf(context);
    final iconColor = selected ? palette.onAccent : tone ?? palette.muted;
    final fillColor = iconColor.withValues(alpha: palette.isDark ? .14 : .09);
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox.square(
        dimension: 28,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: fillColor,
            shape: appleSquircleBorder(
              BorderRadius.circular(AppDensity.of(context).radiusSm),
              platform: Theme.of(context).platform,
            ),
          ),
          child: Center(child: Icon(icon, size: 16, color: iconColor)),
        ),
      ),
    );
  }
}

/// Keeps individual settings visually separate without nesting scroll views.
class SettingsCards extends StatelessWidget {
  const SettingsCards({required this.children, super.key});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final gap = isIosPhone(context) ? 20.0 : AppDensity.of(context).space5;
    final theme = Theme.of(context);
    // Plain [Card] children line up with [SettingsCard]: the gap between them
    // is the list's, not the theme's card margin.
    return Theme(
      data: theme.copyWith(
        cardTheme: theme.cardTheme.copyWith(margin: EdgeInsets.zero),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(height: gap),
            children[i],
          ],
        ],
      ),
    );
  }
}

class SettingsCard extends StatelessWidget {
  const SettingsCard({
    required this.child,
    this.semanticContainer = true,
    this.iosPadding,
    super.key,
  });
  final Widget child;

  /// Passed to [Card.semanticContainer]. Keep the default for read-only cards
  /// (they are announced as one block). Pass false for cards that hold
  /// interactive controls such as text fields: otherwise a field that does not
  /// form its own semantics boundary is merged into the card node, so Android
  /// accessibility and UI automation report the field with the whole card's
  /// bounds and all of the card's text as its label.
  final bool semanticContainer;

  /// iOS Phone 模式下的显式内边距覆盖；缺省在 [child] 实现 [IosFlushSettingsChild]
  /// 时为 `EdgeInsets.zero`，否则为 16pt。
  final EdgeInsetsGeometry? iosPadding;

  @override
  Widget build(BuildContext context) {
    if (isIosPhone(context)) {
      final colors = IosColors.of(context);
      final effectivePadding =
          iosPadding ??
          (child is IosFlushSettingsChild
              ? EdgeInsets.zero
              : const EdgeInsets.all(IosMetrics.rowPaddingH));
      final body = ClipRSuperellipse(
        borderRadius: BorderRadius.circular(IosMetrics.groupRadius),
        // Material, not a plain color: the rows inside paint their ink on it.
        child: Material(
          color: colors.cell,
          child: effectivePadding == EdgeInsets.zero
              ? child
              : Padding(padding: effectivePadding, child: child),
        ),
      );
      return semanticContainer ? Semantics(container: true, child: body) : body;
    }

    // A block one level above whatever it sits on; no outline.
    final density = AppDensity.of(context);
    final palette = _settingsPaletteOf(context);
    final depth = SurfaceScope.depthOf(context) + 1;
    final radius = SurfaceScope.concentric(
      context,
      fallback: density.radiusLg,
      floor: density.radiusMd,
    );
    return Card(
      margin: EdgeInsets.zero,
      semanticContainer: semanticContainer,
      elevation: 0,
      color: palette.blockFill(depth),
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: appleSquircleBorder(
        BorderRadius.circular(radius),
        platform: Theme.of(context).platform,
      ),
      child: SurfaceScope(
        depth: depth,
        innerRadius: concentricRadius(
          radius,
          density.space6,
          floor: density.radiusSm,
        ),
        child: Padding(padding: EdgeInsets.all(density.space6), child: child),
      ),
    );
  }
}

/// Storage for what is inside a settings page: it keeps nothing. The pages
/// are rebuilt from the app's state, and their widgets would otherwise share
/// the page's scroll-offset slot (see `SettingsScaffold`).
final _sectionContentStorage = _NoPageStorage();

class _NoPageStorage extends PageStorageBucket {
  @override
  void writeState(BuildContext context, dynamic data, {Object? identifier}) {}

  @override
  dynamic readState(BuildContext context, {Object? identifier}) => null;
}
