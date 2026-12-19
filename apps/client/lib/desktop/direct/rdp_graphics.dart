// The native decoder retries legacy graphics if AVC negotiation fails.
// Keep explicit overrides independent so CPU and texture paths can be tested.
({String? graphics, String? texture}) rdpGraphicsOptions(
  Map<String, String> environment, {
  required bool isWindows,
  bool enabled = true,
}) {
  if (isWindows && !enabled) return (graphics: null, texture: null);
  final graphics =
      environment['ATERMIUS_RDP_GRAPHICS'] ?? (isWindows ? 'avc420' : null);
  final texture =
      environment['ATERMIUS_RDP_TEXTURE'] ??
      (isWindows && graphics == 'avc420' ? 'dxva' : null);
  return (
    graphics: const {'avc420', 'avc444', 'software'}.contains(graphics)
        ? graphics
        : null,
    texture: isWindows && const {'upload', 'dxva'}.contains(texture)
        ? texture
        : null,
  );
}
