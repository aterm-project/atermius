import 'package:flutter/material.dart';

import '../desktop/rdp_acceleration.dart';
import '../l10n/l10n.dart';

class RdpAccelerationSetting extends StatelessWidget {
  const RdpAccelerationSetting({super.key, this.controller});

  final RdpAcceleration? controller;

  @override
  Widget build(BuildContext context) {
    final setting = controller ?? RdpAcceleration.instance;
    return ListenableBuilder(
      listenable: setting,
      builder: (context, _) {
        final l10n = context.l10n;
        return SwitchListTile(
          key: const ValueKey('rdp_hardware_acceleration'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.rdpHardwareAcceleration),
          subtitle: Text(
            setting.failed
                ? l10n.rdpAccelerationSaveError
                : setting.selected != setting.active
                ? l10n.rdpAccelerationPending
                : l10n.rdpAccelerationHint,
          ),
          value: setting.selected,
          onChanged: setting.saving ? null : setting.save,
        );
      },
    );
  }
}
