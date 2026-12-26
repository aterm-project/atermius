bool get browserReportsOffline => false;

void Function() listenToBrowserConnectivity(
  void Function(bool online) changed,
) => () {};
