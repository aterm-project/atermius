import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'settings_scaffold.dart';
import 'ascii_input_formatter.dart';

const _deviceLoginApi = '/api/v1/auth/cli-device';
final _deviceCodePattern = RegExp(r'^[2-9A-HJ-NP-Z]{4}-?[2-9A-HJ-NP-Z]{4}$');

class DeviceCodeLoginPanel extends StatefulWidget {
  const DeviceCodeLoginPanel({
    required this.app,
    this.showSessions = true,
    this.onReturn,
    super.key,
  });

  final AppController app;
  final bool showSessions;
  final VoidCallback? onReturn;

  @override
  State<DeviceCodeLoginPanel> createState() => _DeviceCodeLoginPanelState();
}

class _DeviceCodeLoginPanelState extends State<DeviceCodeLoginPanel> {
  final _code = TextEditingController();
  ({String id, String device, String code, String? encryptionKey})? _review;
  List<({String id, String device, DateTime expires})>? _sessions;
  bool _busy = false;
  String? _approvedDevice;
  bool _deviceLoginEnabled = true;
  String? _error;

  AppController get _app => widget.app;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.showSessions) _loadSessions();
    });
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() request) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await request();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        if (error is ApiException &&
            error.code == 'CLI_DEVICE_LOGIN_DISABLED') {
          _deviceLoginEnabled = false;
          _review = null;
          _approvedDevice = null;
          _code.clear();
        } else if (error is ApiException &&
            error.code == 'DEVICE_CODE_UNAVAILABLE') {
          _review = null;
          _error = context.l10n.deviceCodeUnavailable;
        } else {
          _error = _app.friendlyError(error);
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadSessions() => _run(_fetchSessions);

  Future<void> _fetchSessions() async {
    final response = await _app.withActiveAccountRequest(
      (api) => api.get('$_deviceLoginApi/sessions'),
    );
    final sessions = (response['sessions'] as List<dynamic>).map((item) {
      final data = item as Map<String, dynamic>;
      return (
        id: data['login_id'] as String,
        device: data['device_name'] as String,
        expires: DateTime.fromMillisecondsSinceEpoch(
          (data['expires_at'] as int) * 1000,
          isUtc: true,
        ).toLocal(),
      );
    }).toList();
    if (!mounted) return;
    setState(() {
      _sessions = sessions;
      // Older servers report the sessions without the administrator switch.
      _deviceLoginEnabled =
          response['device_code_login_enabled'] as bool? ?? true;
      if (!_deviceLoginEnabled) {
        _review = null;
        _approvedDevice = null;
        _code.clear();
      }
    });
  }

  Future<void> _inspect() => _run(() async {
    final code = _code.text.trim().toUpperCase();
    if (!_deviceCodePattern.hasMatch(code)) {
      setState(() => _error = context.l10n.deviceCodeInvalid);
      return;
    }
    setState(() => _approvedDevice = null);
    final response = await _app.inspectCliDeviceLogin(code);
    if (!mounted) return;
    setState(() {
      _review = (
        id: response['login_id'] as String,
        device: response['device_name'] as String,
        code: code,
        encryptionKey: response['encryption_public_key'] as String?,
      );
    });
  });

  Future<void> _approve() => _run(() async {
    final review = _review;
    if (review == null) return;
    await _app.approveCliDeviceLogin(
      loginId: review.id,
      code: review.code,
      deviceName: review.device,
      encryptionPublicKey: review.encryptionKey,
    );
    if (!mounted) return;
    _code.clear();
    setState(() {
      _review = null;
      _approvedDevice = review.device;
    });
  });

  Future<void> _revoke(String id) => _run(() async {
    final path = '$_deviceLoginApi/sessions/${Uri.encodeComponent(id)}';
    try {
      await _app.withActiveAccountRequest((api) => api.delete(path));
    } on ApiException catch (error) {
      if (error.statusCode != 404) rethrow;
    }
    if (!mounted) return;
    setState(() {
      _sessions = _sessions?.where((session) => session.id != id).toList();
    });
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final review = _review;
    final username = _app.authenticatedUsername;
    final approvedDevice = _approvedDevice;
    if (approvedDevice != null) {
      return SettingsCard(
        semanticContainer: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(
                Icons.check_circle_outline_rounded,
                size: 64,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Semantics(
                liveRegion: true,
                header: true,
                child: Text(
                  l10n.deviceCodeCompleteTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                l10n.deviceCodeCompleteDetails(approvedDevice, username ?? ''),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge,
              ),
              const SizedBox(height: 28),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : widget.onReturn ??
                              () => _app.showWorkspacePage(WorkspacePage.hosts),
                    icon: const Icon(Icons.arrow_back_rounded),
                    label: Text(l10n.deviceCodeReturn),
                  ),
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _approvedDevice = null;
                            _review = null;
                            _error = null;
                            _code.clear();
                          }),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(l10n.deviceCodeApproveAgain),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    return SettingsCards(
      children: [
        SettingsCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_deviceLoginEnabled) ...[
                Text(l10n.deviceCodeSignInHelp),
                const SizedBox(height: 16),
              ],
              if (!_deviceLoginEnabled)
                Semantics(
                  liveRegion: true,
                  child: Text(l10n.instanceSecurityDeviceCodeDisabled),
                )
              else if (review == null) ...[
                TextField(
                  controller: _code,
                  autofocus: true,
                  maxLength: 8,
                  inputFormatters: [
                    const AsciiInputFormatter(),
                    TextInputFormatter.withFunction(
                      (oldValue, newValue) =>
                          newValue.copyWith(text: newValue.text.toUpperCase()),
                    ),
                    FilteringTextInputFormatter.allow(
                      RegExp(r'[2-9A-HJ-NP-Z]'),
                    ),
                    LengthLimitingTextInputFormatter(8),
                  ],
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 24,
                    letterSpacing: 4,
                    fontWeight: FontWeight.w600,
                  ),
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  textCapitalization: TextCapitalization.characters,
                  textInputAction: TextInputAction.go,
                  decoration: InputDecoration(
                    labelText: l10n.deviceCodeFieldLabel,
                    counterText: '',
                  ),
                  onSubmitted: (_) => _inspect(),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _busy ? null : _inspect,
                  child: Text(l10n.deviceCodeReviewButton),
                ),
              ] else ...[
                Text(
                  l10n.deviceCodeApproveTitle,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.deviceCodeApproveDetails(review.device, username ?? ''),
                ),
                const SizedBox(height: 8),
                SelectableText(review.code),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _busy ? null : _approve,
                      child: Text(l10n.deviceCodeApproveButton),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() => _review = null),
                      child: Text(l10n.cancel),
                    ),
                  ],
                ),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ],
              if (_busy) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
            ],
          ),
        ),
        if (widget.showSessions)
          SettingsCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.deviceCodeSessionsTitle,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.refreshAccountSessions,
                      onPressed: _busy ? null : _loadSessions,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
                if (_sessions?.isEmpty == true) Text(l10n.deviceCodeNoSessions),
                for (final session in _sessions ?? [])
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.terminal_outlined),
                    title: Text(session.device),
                    subtitle: Text(
                      l10n.deviceCodeSessionExpiry(
                        MaterialLocalizations.of(context)
                            .formatMediumDate(session.expires),
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: l10n.deviceCodeRevokeSession,
                      onPressed: _busy ? null : () => _revoke(session.id),
                      icon: const Icon(Icons.logout_rounded),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
