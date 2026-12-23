import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../mcp/mcp_ui.dart';
import '../mcp_ui_scope.dart';
import '../password_field.dart' show passwordRevealKey;
import '../workspace_controls.dart' show WorkspaceAction;
import 'ios_icons.dart';
import 'ios_large_title_page.dart';
import 'ios_list.dart';
import 'ios_pull_down_menu.dart';
import 'ios_tokens.dart';

/// 表单行：左标签（17pt，固定 96pt 宽）+ 右侧无边框输入（右对齐）。
///
/// 不提供标签时为全宽占位符行。严禁 clearButtonMode（默认图标字体会显示方块）。
class IosTextFieldRow extends StatelessWidget {
  const IosTextFieldRow({
    super.key,
    this.label,
    required this.controller,
    this.placeholder,
    this.fieldKey,
    this.keyboardType,
    this.secret = false,
    this.onChanged,
    this.onSubmitted,
    this.enabled = true,
    this.autofillHints,
    this.textInputAction,
    this.labelWidth = IosMetrics.formLabelWidth,
    this.mono = false,
    this.maxLines = 1,
    this.minLines,
    this.focusNode,
    this.inputFormatters,
    this.autofocus = false,
    this.textAlign,
    this.errorText,
  });

  final String? label;
  final TextEditingController controller;
  final String? placeholder;
  final Key? fieldKey;
  final TextInputType? keyboardType;

  /// A password: hidden, with a button that shows it again.
  final bool secret;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool enabled;
  final Iterable<String>? autofillHints;
  final TextInputAction? textInputAction;
  final double labelWidth;
  final bool mono;
  final int? maxLines;
  final int? minLines;
  final FocusNode? focusNode;
  final List<TextInputFormatter>? inputFormatters;
  final bool autofocus;
  final TextAlign? textAlign;

  /// 校验错误：在行下方以 footnote 红字显示。
  final String? errorText;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    final multiline = (maxLines ?? 2) > 1;
    final style = (mono ? IosType.mono.copyWith(fontSize: 16) : IosType.body)
        .copyWith(color: enabled ? c.label : c.secondaryLabel);
    Widget buildInput(TextAlign align, {bool hidden = false}) => CupertinoTextField(
      key: fieldKey,
      controller: controller,
      placeholder: placeholder,
      placeholderStyle: IosType.body.copyWith(color: c.tertiaryLabel),
      style: style,
      decoration: null,
      padding: EdgeInsets.zero,
      keyboardType: secret && !hidden
          ? TextInputType.visiblePassword
          : keyboardType,
      obscureText: hidden,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      enabled: enabled,
      autofillHints: autofillHints,
      textInputAction: textInputAction,
      maxLines: secret ? 1 : maxLines,
      minLines: minLines,
      focusNode: focusNode,
      inputFormatters: inputFormatters,
      autofocus: autofocus,
      autocorrect: false,
      enableSuggestions: !secret && !mono,
      enableIMEPersonalizedLearning: !secret,
      cursorColor: c.tint,
      textAlign: align,
    );
    Widget buildField(TextAlign align) => secret
        ? _IosSecretField(
            fieldKey: fieldKey,
            builder: (hidden) => buildInput(align, hidden: hidden),
          )
        : buildInput(align);
    final field = buildField(
      textAlign ??
          (label == null || multiline ? TextAlign.start : TextAlign.end),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: IosMetrics.rowMinHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: IosMetrics.rowPaddingH,
              vertical: 11,
            ),
            child: label == null
                ? field
                : multiline
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label!,
                        style: IosType.footnote.copyWith(
                          color: c.secondaryLabel,
                        ),
                      ),
                      const SizedBox(height: 4),
                      field,
                    ],
                  )
                : LayoutBuilder(
                    // Labels keep the common column and take more, up to
                    // half the row, only when they need it.
                    builder: (context, constraints) {
                      final labelStyle = IosType.body.copyWith(color: c.label);
                      final maxLabel = math.max(
                        labelWidth,
                        constraints.maxWidth * 0.5,
                      );
                      final painter = TextPainter(
                        text: TextSpan(
                          text: label,
                          style: DefaultTextStyle.of(
                            context,
                          ).style.merge(labelStyle),
                        ),
                        maxLines: 2,
                        textDirection: Directionality.of(context),
                        textScaler: MediaQuery.textScalerOf(context),
                      )..layout(maxWidth: maxLabel);
                      // A label that half the row cannot hold without cutting
                      // a word goes above its field.
                      final stacked =
                          painter.didExceedMaxLines ||
                          painter.minIntrinsicWidth > maxLabel;
                      painter.dispose();
                      if (stacked) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(label!, style: labelStyle),
                            const SizedBox(height: 4),
                            buildField(textAlign ?? TextAlign.start),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: labelWidth,
                              maxWidth: maxLabel,
                            ),
                            child: Text(label!, style: labelStyle),
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: field),
                        ],
                      );
                    },
                  ),
          ),
        ),
        if (errorText != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.rowPaddingH,
              0,
              IosMetrics.rowPaddingH,
              10,
            ),
            child: Text(
              errorText!,
              style: IosType.footnote.copyWith(color: c.destructive),
            ),
          ),
      ],
    );
  }
}

/// Picker 选项。
@immutable
class IosPickerOption<T> {
  const IosPickerOption({
    required this.value,
    required this.label,
    this.icon,
    this.subtitle,
  });

  final T value;
  final String label;
  final IconData? icon;
  final String? subtitle;
}

/// The iOS counterpart of PasswordField: hidden until the eye is tapped.
class _IosSecretField extends StatefulWidget {
  const _IosSecretField({required this.fieldKey, required this.builder});

  final Key? fieldKey;
  final Widget Function(bool hidden) builder;

  @override
  State<_IosSecretField> createState() => _IosSecretFieldState();
}

class _IosSecretFieldState extends State<_IosSecretField> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final fieldKey = widget.fieldKey;
    // An AI client may type into the field, but never reads or shows it.
    return McpUiScope.secret(
      child: Row(
        children: [
          Expanded(child: widget.builder(!_revealed)),
          Semantics(
            label: _revealed
                ? l10n.passwordRevealHide
                : l10n.passwordRevealShow,
            button: true,
            excludeSemantics: true,
            child: CupertinoButton(
              key: fieldKey is ValueKey<String>
                  ? passwordRevealKey(fieldKey.value)
                  : null,
              padding: const EdgeInsetsDirectional.only(start: 12),
              minimumSize: const Size(34, 22),
              onPressed: () {
                if (McpUiGuard.active && !_revealed) return;
                setState(() => _revealed = !_revealed);
              },
              child: Icon(
                _revealed
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 20,
                color: c.secondaryLabel,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 枚举选择行：左标签 + 右侧当前值 + `⌃⌄`（≤ 6 项弹下拉菜单）或 `›`（> 6 项 push 勾选列表）。
class IosPickerRow<T> extends StatelessWidget {
  const IosPickerRow({
    super.key,
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    this.rowKey,
    this.enabled = true,
    this.leading,
    this.forcePush = false,
    this.pageTitle,
    this.placeholder,
  });

  final String label;
  final List<IosPickerOption<T>> options;
  final T? value;
  final ValueChanged<T>? onChanged;

  /// 落在可点击行上的 key（沿用旧 Dropdown 的 key 便于测试）。
  final Key? rowKey;
  final bool enabled;
  final Widget? leading;

  /// 强制以 push 勾选列表页呈现。
  final bool forcePush;
  final String? pageTitle;

  /// 未选择时右侧显示的文字。
  final String? placeholder;

  bool get _usePush => forcePush || options.length > 6;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    final current = options.where((o) => o.value == value).firstOrNull;
    final active = enabled && onChanged != null;
    return Builder(
      builder: (rowContext) => IosListRow(
        key: rowKey,
        leading: leading,
        title: Text(label),
        value: current?.label ?? placeholder,
        enabled: active,
        accessory: _usePush ? IosRowAccessory.chevron : IosRowAccessory.none,
        trailing: _usePush
            ? null
            : Padding(
                padding: const EdgeInsetsDirectional.only(start: 2),
                child: IosUpDownChevron(color: c.secondaryLabel),
              ),
        onTap: !active
            ? null
            : () async {
                if (_usePush) {
                  final picked = await Navigator.of(rowContext).push<T>(
                    CupertinoPageRoute<T>(
                      builder: (_) => IosSelectionPage<T>(
                        title: pageTitle ?? label,
                        options: options,
                        value: value,
                      ),
                    ),
                  );
                  if (picked != null) onChanged!(picked);
                  return;
                }
                await showIosPullDownMenu(
                  rowContext,
                  anchor: iosWidgetRect(rowContext),
                  sections: [
                    [
                      for (final option in options)
                        WorkspaceAction(
                          'picker_${option.value}',
                          option.label,
                          option.value == value
                              ? IosIcons.check
                              : (option.icon ?? kIosMenuNoIcon),
                          () => onChanged!(option.value),
                        ),
                    ],
                  ],
                );
              },
      ),
    );
  }
}

/// 单选勾选列表页（Settings 式，选中后自动返回并带回结果）。
class IosSelectionPage<T> extends StatelessWidget {
  const IosSelectionPage({
    super.key,
    required this.title,
    required this.options,
    required this.value,
    this.backLabel,
  });

  final String title;
  final List<IosPickerOption<T>> options;
  final T? value;
  final String? backLabel;

  @override
  Widget build(BuildContext context) => IosLargeTitlePage(
    title: title,
    largeTitle: false,
    showBackButton: true,
    backLabel: backLabel,
    slivers: [
      SliverToBoxAdapter(
        child: IosListSection(
          children: [
            for (final option in options)
              IosListRow(
                key: ValueKey('ios_selection_${option.value}'),
                title: Text(option.label),
                subtitle: option.subtitle == null
                    ? null
                    : Text(option.subtitle!),
                minHeight: option.subtitle == null ? null : 56,
                accessory: option.value == value
                    ? IosRowAccessory.checkmark
                    : IosRowAccessory.none,
                onTap: () => Navigator.of(context).pop(option.value),
              ),
          ],
        ),
      ),
    ],
  );
}

/// 开关行：标签 + `CupertinoSwitch`（tint 色）。
class IosSwitchRow extends StatelessWidget {
  const IosSwitchRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.switchKey,
  });

  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? subtitle;
  final Widget? leading;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    return IosListRow(
      leading: leading,
      title: Text(label),
      subtitle: subtitle == null ? null : Text(subtitle!),
      minHeight: subtitle == null ? null : 56,
      trailing: CupertinoSwitch(
        key: switchKey,
        value: value,
        onChanged: onChanged,
        activeTrackColor: c.tint,
      ),
    );
  }
}

/// A segment's text. It never breaks inside a word: a word wider than
/// [width] makes the whole label smaller instead.
class IosSegmentLabel extends StatelessWidget {
  const IosSegmentLabel(
    this.text, {
    super.key,
    required this.style,
    required this.width,
  });

  final String text;
  final TextStyle style;

  /// Room for the text in one segment, see [widthIn].
  final double width;

  static double widthIn(double control, int segments, double padding) =>
      math.max(1, (control - 6) / segments - 2 * padding - 2);

  @override
  Widget build(BuildContext context) {
    // Measured in the font it is painted with, which [style] does not name.
    final full = DefaultTextStyle.of(context).style.merge(style);
    var longest = 0.0;
    for (final word in text.split(' ')) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: full),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      longest = math.max(longest, painter.width);
      painter.dispose();
    }
    final label = Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: style,
    );
    // The control does not grow for a second line, so both lines shrink to fit.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: math.max(width, longest + 1)),
        child: label,
      ),
    );
  }
}

/// 分段选择行：可选标签 + `CupertinoSlidingSegmentedControl`。
class IosSegmentedRow<T extends Object> extends StatelessWidget {
  const IosSegmentedRow({
    super.key,
    this.label,
    required this.segments,
    required this.value,
    required this.onChanged,
    this.controlKey,
  });

  final String? label;
  final Map<T, String> segments;
  final T value;
  final ValueChanged<T>? onChanged;
  final Key? controlKey;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    Widget control(double room) => CupertinoSlidingSegmentedControl<T>(
      key: controlKey,
      groupValue: value,
      backgroundColor: c.fill,
      thumbColor: c.isDark ? const Color(0xFF636366) : Colors.white,
      onValueChanged: (next) {
        if (next != null && onChanged != null) onChanged!(next);
      },
      children: {
        for (final entry in segments.entries)
          entry.key: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: IosSegmentLabel(
              entry.value,
              width: IosSegmentLabel.widthIn(room, segments.length, 8),
              style: IosType.footnote.copyWith(
                color: c.label,
                fontWeight: entry.key == value
                    ? FontWeight.w600
                    : FontWeight.w500,
              ),
            ),
          ),
      },
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: IosMetrics.rowPaddingH,
        vertical: 8,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final labelStyle = IosType.body.copyWith(color: c.label);
          double width(String text, TextStyle style) {
            final painter = TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout();
            final result = painter.width;
            painter.dispose();
            return result;
          }

          if (label != null) {
            final segmentWidth = segments.values
                .map(
                  (text) =>
                      width(
                        text,
                        IosType.footnote.copyWith(fontWeight: FontWeight.w600),
                      ) +
                      16,
                )
                .fold<double>(
                  0,
                  (largest, next) => next > largest ? next : largest,
                );
            if (width(label!, labelStyle) +
                    12 +
                    segmentWidth * segments.length +
                    8 >
                constraints.maxWidth) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(label!, style: labelStyle),
                  const SizedBox(height: 8),
                  control(constraints.maxWidth),
                ],
              );
            }
          }
          return label == null
              ? SizedBox(
                  width: double.infinity,
                  child: control(constraints.maxWidth),
                )
              : Row(
                  children: [
                    Text(label!, style: IosType.body.copyWith(color: c.label)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: control(
                          constraints.maxWidth -
                              width(label!, labelStyle) -
                              12,
                        ),
                      ),
                    ),
                  ],
                );
        },
      ),
    );
  }
}
