import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../storage/offline_host_directory.dart';

/// Keep dialogs and navigation scoped to this cache. A fresh login or a
/// rejected session removes the entire view, including any open dialogs.
class CachedWorkspaceView extends StatelessWidget {
  const CachedWorkspaceView({
    required this.onRetry,
    required this.onLock,
    required this.child,
    super.key,
  });

  final VoidCallback? onRetry;
  final VoidCallback onLock;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.secondaryContainer,
      child: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
              child: Row(
                children: [
                  Icon(
                    Icons.cloud_off_outlined,
                    color: colors.onSecondaryContainer,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.cachedServerWorkspace,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(color: colors.onSecondaryContainer),
                    ),
                  ),
                  TextButton(onPressed: onRetry, child: Text(l10n.retry)),
                  IconButton(
                    tooltip: l10n.lockWorkspace,
                    onPressed: onLock,
                    icon: const Icon(Icons.lock_outline),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Navigator(
              onGenerateRoute: (_) =>
                  MaterialPageRoute<void>(builder: (_) => child),
            ),
          ),
        ],
      ),
    );
  }
}

/// Remains interactive while the server workspace reconnects. No authenticated
/// controller or credentials are handed to the cached directory.
class OfflineWorkspaceScreen extends StatefulWidget {
  const OfflineWorkspaceScreen({
    required this.directory,
    required this.onRetry,
    required this.onCancel,
    super.key,
  });

  final OfflineHostDirectory? directory;
  final VoidCallback? onRetry;
  final VoidCallback? onCancel;

  @override
  State<OfflineWorkspaceScreen> createState() => _OfflineWorkspaceScreenState();
}

class _OfflineWorkspaceScreenState extends State<OfflineWorkspaceScreen> {
  String _query = '';

  Future<void> _copyAddress(String address) async {
    final l10n = context.l10n;
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: address));
      message = l10n.copied;
    } catch (_) {
      message = l10n.copyFailedSelectTheValueManually;
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final directory = widget.directory;
    final hosts =
        directory?.hosts
            .where(
              (host) =>
                  host.name.toLowerCase().contains(_query) ||
                  host.address.toLowerCase().contains(_query),
            )
            .toList() ??
        const <OfflineHost>[];
    return Scaffold(
      key: const ValueKey('offline_workspace'),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView.builder(
              padding: const EdgeInsets.all(20),
              shrinkWrap: directory == null,
              itemCount: hosts.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    children: [
                      const Icon(Icons.cloud_off_outlined, size: 36),
                      const SizedBox(height: 12),
                      Text(l10n.offline, style: text.headlineSmall),
                      const SizedBox(height: 8),
                      Text(
                        l10n.couldntConnectToTheServer,
                        textAlign: TextAlign.center,
                      ),
                      Text(
                        l10n.sessionReconnectAutomatic,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton(
                            onPressed: widget.onRetry,
                            child: Text(l10n.retry),
                          ),
                          TextButton(
                            onPressed: widget.onCancel,
                            child: Text(l10n.cancel2),
                          ),
                        ],
                      ),
                      if (directory != null) ...[
                        const Divider(height: 36),
                        Text(
                          l10n.offlineHostDirectory,
                          style: text.titleMedium,
                        ),
                        Text(
                          directory.vaultName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 12),
                        Semantics(
                          container: true,
                          child: TextField(
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: l10n.search,
                            ),
                            onChanged: (value) => setState(
                              () => _query = value.trim().toLowerCase(),
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                }
                final host = hosts[index - 1];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    host.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: SelectableText(
                    '${host.protocol.toUpperCase()} · ${displayEndpoint(host.address, host.port)}',
                  ),
                  trailing: IconButton(
                    tooltip: l10n.iosCopyAddress,
                    icon: const Icon(Icons.copy_outlined),
                    onPressed: () => _copyAddress(host.address),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
