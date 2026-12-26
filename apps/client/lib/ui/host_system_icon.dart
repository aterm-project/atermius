import 'package:flutter/material.dart';

import '../domain/host_operating_system.dart';
import '../domain/models.dart';
import '../telnet/telnet_ui.dart' show hostProtocolIcon;
import 'app_theme.dart';
import 'host_system_marks.g.dart';
import 'svg_path.dart';
import '../l10n/l10n.dart';

/// A host's system mark on its card and session tabs.
///
/// A Host whose operating system was observed over an authenticated
/// connection shows that system's local vector mark. Without an observation
/// the address or name never predicts a system: a remote desktop Host shows
/// its protocol's icon (an RDP Host until a Windows server states its version
/// while authenticating, a VNC Host always). Terminal hosts use the two-part
/// server mark unless a session supplies its own glyph.
class HostSystemIcon extends StatelessWidget {
  const HostSystemIcon({
    required this.host,
    this.size = 24,
    this.plain = false,
    this.fallbackIcon,
    this.fallbackColor,
    this.cloud = false,
    this.device,
    super.key,
  }) : assert(size > 0);
  final HostRecord host;
  final double size;
  final bool cloud;

  /// The name of the remote client this Host connects through (its
  /// Connection Source, or the route of a tab); non-null shows the device
  /// badge next to the cloud badge (design §13.3).
  final String? device;

  /// Only the picture, without the tooltip and semantics label naming the
  /// operating system. For places that describe themselves, such as a tab.
  final bool plain;

  /// Icon and colour used instead of the defaults when no operating system
  /// has been observed.
  final IconData? fallbackIcon;
  final Color? fallbackColor;

  Widget _serverMark(AppPalette palette) {
    final face = fallbackColor ?? palette.accentText;
    // Telnet and saved amber host colors already have a warm face.
    final warm = face.r > face.b && face.g > face.b;
    final tray = warm
        ? AppPalette.resolve(AppAccent.ocean, palette.brightness).accentText
        : palette.isDark
        ? AppPalette.dark.actionFill
        : const Color(0xFFBF6900);
    return CustomPaint(
      key: const ValueKey('host-unidentified-server'),
      size: Size.square(size),
      painter: _TerminalHostMark(face, tray),
    );
  }

  @override
  Widget build(BuildContext context) {
    final system = host.detectedOperatingSystem;
    final useServerMark =
        system == null && fallbackIcon == null && host.protocol.isTerminal;
    final mark = hostSystemMarks[system?.markId];
    final original = mark != null
        ? Color(mark.color)
        : _systemColor(system, context.palette.accentText);
    // Preserve each system outline, using the theme for green marks.
    final color = original.g > original.r && original.g > original.b
        ? context.palette.accentText
        : original;
    final glyph = mark != null
        ? CustomPaint(
            key: ValueKey('host-system-mark-${system!.markId}'),
            size: Size.square(size),
            painter: _OutlineMark(system.markId!, mark.path, color),
          )
        : useServerMark
        ? _serverMark(context.palette)
        : system == null
        ? Icon(
            fallbackIcon ?? hostProtocolIcon(host.protocol),
            size: size,
            color: fallbackColor ?? color,
          )
        : _networkDevices.containsKey(system.family)
        ? Icon(Icons.router_outlined, size: size, color: color)
        : {
            HostOperatingSystemFamily.solaris,
            HostOperatingSystemFamily.aix,
            HostOperatingSystemFamily.unix,
          }.contains(system.family)
        ? Icon(Icons.computer_outlined, size: size, color: color)
        : CustomPaint(
            size: Size.square(size),
            painter: _SystemMark(system.family, color),
          );
    // Keep both corner badges below the prompt, even on compact cards.
    final badgeSize = size * (useServerMark ? .46 : .55);
    Widget badge(Key key, IconData icon) => DecoratedBox(
      key: key,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(size),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: Icon(icon, size: badgeSize, color: context.palette.hostBlue),
      ),
    );
    final picture = cloud || device != null
        ? Stack(
            clipBehavior: Clip.none,
            children: [
              glyph,
              if (cloud)
                Positioned(
                  right: -3,
                  bottom: -3,
                  child: badge(
                    ValueKey('host-cloud-badge-${host.id}'),
                    Icons.cloud,
                  ),
                ),
              if (device != null)
                Positioned(
                  // Next to the cloud badge when both are shown.
                  left: cloud ? -3 : null,
                  right: cloud ? null : -3,
                  bottom: -3,
                  child: badge(
                    ValueKey('host-device-badge-${host.id}'),
                    Icons.devices_outlined,
                  ),
                ),
            ],
          )
        : glyph;
    if (plain) return picture;
    final label = system == null
        ? context.l10n.operatingSystemNotIdentifiedYet
        : system.version != null &&
              !system.displayName.contains(system.version!)
        ? '${system.displayName} · ${system.version}'
        : system.displayName;
    return Semantics(
      label: [
        context.l10n.operatingSystemLabel(label),
        if (cloud) context.l10n.cloudSshStart,
        if (device case final name?) context.l10n.remoteDevicesTabThrough(name),
      ].join(' · '),
      child: Tooltip(message: label, child: picture),
    );
  }
}

/// The cutouts reveal the actual tile, including any host-specific tint.
class _TerminalHostMark extends CustomPainter {
  const _TerminalHostMark(this.face, this.tray);
  final Color face, tray;

  static final _face = parseSvgPath(unidentifiedHostMark.face)
    ..fillType = PathFillType.evenOdd;
  static final _tray = parseSvgPath(unidentifiedHostMark.tray)
    ..fillType = PathFillType.evenOdd;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    canvas.drawPath(_face, paint..color = face);
    canvas.drawPath(_tray, paint..color = tray);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TerminalHostMark oldDelegate) =>
      oldDelegate.face != face || oldDelegate.tray != tray;
}

/// Network device systems -> vendor colour. They share one router icon (no
/// vendor outlines are bundled), told apart by this colour and the tooltip.
/// The colours are in the lightness range of the outline marks
/// (tool/host_system_marks.dart), so they read on light and dark surfaces.
const _networkDevices = <HostOperatingSystemFamily, Color>{
  HostOperatingSystemFamily.cisco: Color(0xff25b0e4),
  HostOperatingSystemFamily.juniper: Color(0xff6394e8),
  HostOperatingSystemFamily.arista: Color(0xffe42542),
};

Color _systemColor(HostOperatingSystem? system, Color fallback) {
  if (system == null) return fallback;
  final device = _networkDevices[system.family];
  if (device != null) return device;
  if (system.family == HostOperatingSystemFamily.windows) {
    return const Color(0xff42a5f5);
  }
  if (system.family == HostOperatingSystemFamily.macos) {
    return const Color(0xffb0bec5);
  }
  if (system.family != HostOperatingSystemFamily.linux) {
    return const Color(0xffef7064);
  }
  // A Linux system without a mark of its own: the penguin's beak and feet.
  return const Color(0xffe9bb58);
}

/// One identified system's outline (see host_system_marks.g.dart), drawn in
/// a single colour on the 24-unit icon canvas.
class _OutlineMark extends CustomPainter {
  const _OutlineMark(this.name, this.data, this.color);
  final String name, data;
  final Color color;

  /// Parsed once per mark for the lifetime of the app.
  static final _paths = <String, Path>{};

  @override
  void paint(Canvas canvas, Size size) {
    final path = _paths[name] ??= parseSvgPath(data);
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    canvas.drawPath(path, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OutlineMark oldDelegate) =>
      name != oldDelegate.name || color != oldDelegate.color;
}

class _SystemMark extends CustomPainter {
  const _SystemMark(this.family, this.color);
  final HostOperatingSystemFamily family;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final ink = Paint()..color = color;
    if (family == HostOperatingSystemFamily.windows) {
      for (final x in [2.0, 13.0]) {
        for (final y in [2.0, 13.0]) {
          canvas.drawRect(Rect.fromLTWH(x, y, 9, 9), ink);
        }
      }
    } else if (family == HostOperatingSystemFamily.macos) {
      final apple = Path()
        ..moveTo(12, 7)
        ..cubicTo(7, 3, 2, 8, 4, 14)
        ..cubicTo(6, 21, 8, 23, 12, 20)
        ..cubicTo(16, 23, 18, 21, 21, 15)
        ..cubicTo(16, 13, 17, 9, 21, 8)
        ..cubicTo(18, 4, 15, 5, 12, 7)
        ..close();
      canvas.drawPath(apple, ink);
      canvas.drawPath(
        Path()
          ..moveTo(12, 5)
          ..quadraticBezierTo(12, 1, 17, 1)
          ..quadraticBezierTo(17, 5, 12, 5)
          ..close(),
        ink,
      );
    } else if (family == HostOperatingSystemFamily.linux) {
      final dark = Paint()..color = const Color(0xff38434d);
      canvas.drawOval(const Rect.fromLTWH(3, 6, 18, 16), dark);
      canvas.drawOval(const Rect.fromLTWH(7, 1, 10, 16), dark);
      canvas.drawOval(
        const Rect.fromLTWH(7, 10, 10, 11),
        Paint()..color = const Color(0xffedf2f6),
      );
      final white = Paint()..color = Colors.white;
      canvas.drawOval(const Rect.fromLTWH(8, 5, 3, 4), white);
      canvas.drawOval(const Rect.fromLTWH(13, 5, 3, 4), white);
      canvas.drawCircle(const Offset(10, 7), .7, dark);
      canvas.drawCircle(const Offset(14, 7), .7, dark);
      canvas.drawPath(
        Path()
          ..moveTo(9, 9)
          ..lineTo(15, 9)
          ..lineTo(12, 12)
          ..close(),
        ink,
      );
      canvas.drawOval(const Rect.fromLTWH(3, 20, 8, 3), ink);
      canvas.drawOval(const Rect.fromLTWH(13, 20, 8, 3), ink);
    } else {
      // A shared BSD/Unix mark; exact system text remains in the tooltip.
      canvas.drawPath(
        Path()
          ..moveTo(5, 8)
          ..lineTo(3, 2)
          ..lineTo(10, 6)
          ..lineTo(14, 6)
          ..lineTo(21, 2)
          ..lineTo(19, 8)
          ..close(),
        ink,
      );
      canvas.drawOval(const Rect.fromLTWH(4, 6, 16, 16), ink);
      final eye = Paint()..color = const Color(0xff263238);
      canvas.drawCircle(const Offset(9, 13), 1.4, eye);
      canvas.drawCircle(const Offset(15, 13), 1.4, eye);
      canvas.drawLine(
        const Offset(9, 18),
        const Offset(15, 18),
        eye..strokeWidth = 1.2,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SystemMark oldDelegate) =>
      family != oldDelegate.family || color != oldDelegate.color;
}
