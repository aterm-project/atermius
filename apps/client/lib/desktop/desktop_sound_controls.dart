import 'package:flutter/material.dart';

import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../ui/app_menu.dart';
import '../ui/app_motion.dart';
import '../ui/workspace_controls.dart' show workspaceMenuBorder;
import 'desktop_audio.dart';
import 'desktop_session.dart';

/// Whether this session has sound controls: not over VNC, and not before the
/// connection knows whether it can play.
bool desktopSoundShown(DesktopSession session) =>
    session.protocol != HostProtocol.vnc &&
    session.protocol != HostProtocol.adb &&
    session.audio.state != DesktopSoundState.unknown;

/// One short line saying why there is no sound; null while it plays.
String? desktopSoundReason(
  AppLocalizations l10n,
  DesktopSoundState state,
) => switch (state) {
  DesktopSoundState.disabledByHost => l10n.desktopSoundOffForHost,
  DesktopSoundState.noDevice => l10n.desktopSoundNoDevice,
  DesktopSoundState.unsupported => l10n.desktopSoundUnsupported,
  DesktopSoundState.unknown || DesktopSoundState.playing => null,
};

/// The mute button of a remote desktop session, the same everywhere. A long
/// press or a right click opens the volume. Takes no room without sound
/// controls ([desktopSoundShown]).
class DesktopSoundButton extends StatelessWidget {
  const DesktopSoundButton({
    super.key,
    required this.session,
    this.extent = 48,
    this.iconSize,
    this.decorate,
    this.onMenuOpened,
    this.onMenuClosed,
  });

  final DesktopSession session;
  final double extent;
  final double? iconSize;

  /// Backing of a button that floats over the remote desktop.
  final Widget Function(Widget button)? decorate;

  /// Around the volume menu (a pane keeps its actions on screen for it).
  final VoidCallback? onMenuOpened, onMenuClosed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session.audio,
    builder: (context, _) {
      if (!desktopSoundShown(session)) return const SizedBox.shrink();
      final l10n = context.l10n;
      final audio = session.audio;
      final reason = desktopSoundReason(l10n, audio.state);
      final muted = reason == null && audio.muted;
      Future<void> volume() async {
        onMenuOpened?.call();
        await showDesktopVolumeMenu(context, audio);
        onMenuClosed?.call();
      }

      final button = Tooltip(
        message:
            reason ??
            (muted ? l10n.desktopSoundUnmute : l10n.desktopSoundMute),
        // A long press opens the volume; a disabled button says why on a tap.
        triggerMode: reason == null
            ? TooltipTriggerMode.manual
            : TooltipTriggerMode.tap,
        child: GestureDetector(
          onLongPress: reason == null ? volume : null,
          onSecondaryTap: reason == null ? volume : null,
          child: IconButton(
            key: const ValueKey('desktop_sound_button'),
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(width: extent, height: extent),
            onPressed: reason == null ? () => audio.setMuted(!muted) : null,
            icon: Icon(
              reason != null || muted
                  ? Icons.volume_off_outlined
                  : Icons.volume_up_outlined,
              size: iconSize,
              semanticLabel:
                  reason ??
                  (muted ? l10n.desktopSoundMuted : l10n.desktopSoundOn),
            ),
          ),
        ),
      );
      return decorate?.call(button) ?? button;
    },
  );
}

/// The volume slider by itself, below or above [context]'s control.
Future<void> showDesktopVolumeMenu(BuildContext context, DesktopAudio audio) {
  final button = context.findRenderObject()! as RenderBox;
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final rect =
      button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
  return showMenu<String>(
    context: context,
    popUpAnimationStyle: AppMotion.menuStyle(context),
    shape: workspaceMenuBorder(context),
    position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
    items: [DesktopVolumeEntry(audio)],
  );
}

/// The volume of this session, as a row of a menu.
class DesktopVolumeEntry extends PopupMenuEntry<String> {
  const DesktopVolumeEntry(this.audio, {super.key});

  final DesktopAudio audio;

  @override
  double get height => kMinInteractiveDimension;

  @override
  bool represents(String? value) => false;

  @override
  State<DesktopVolumeEntry> createState() => _DesktopVolumeEntryState();
}

class _DesktopVolumeEntryState extends State<DesktopVolumeEntry> {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.audio,
    builder: (context, _) {
      final audio = widget.audio;
      final percent = (audio.volume * 100).round();
      final label = context.l10n.desktopSoundVolume;
      return Padding(
        key: const ValueKey('desktop_sound_volume'),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: SizedBox(
          width: 240,
          height: kMinInteractiveDimension,
          child: Row(
            children: [
              Icon(
                Icons.volume_down_outlined,
                size: appMenuIconSize(context),
                semanticLabel: label,
              ),
              Expanded(
                child: Slider(
                  value: audio.volume,
                  divisions: 20,
                  semanticFormatterCallback: (v) =>
                      '$label ${(v * 100).round()}%',
                  onChanged: audio.setVolume,
                ),
              ),
              Text('$percent%'),
            ],
          ),
        ),
      );
    },
  );
}
