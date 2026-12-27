import '../../l10n/l10n.dart';

String shortAuditId(String? value) {
  if (value == null || value.isEmpty) return '—';
  if (value.length <= 16) return value;
  return '${value.substring(0, 8)}…${value.substring(value.length - 5)}';
}

String? deviceActivityPlatform(Map<String, dynamic> device) =>
    (device['activity'] as Map<String, dynamic>?)?['platform'] as String?;

String deviceActivityDisplayName(
  AppLocalizations l10n,
  Map<String, dynamic> device,
) {
  if (deviceActivityPlatform(device) == 'web') return l10n.browserDevice;
  return (device['activity'] as Map<String, dynamic>?)?['device_name']
          as String? ??
      device['name'] as String? ??
      l10n.unnamedDevice;
}
