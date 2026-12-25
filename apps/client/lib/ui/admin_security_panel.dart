import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../api/instance_security_api.dart';
import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'app_motion.dart';
import 'ascii_input_formatter.dart';
import 'admin_table.dart';
import 'app_theme.dart';
import 'settings_scaffold.dart';

class InstanceAdminSecurityPanel extends StatefulWidget {
  const InstanceAdminSecurityPanel({required this.app, super.key});

  final AppController app;

  @override
  State<InstanceAdminSecurityPanel> createState() =>
      _InstanceAdminSecurityPanelState();
}

class _InstanceAdminSecurityPanelState
    extends State<InstanceAdminSecurityPanel> {
  final _formKey = GlobalKey<FormState>();
  final _codeTtl = TextEditingController();
  final _failures = TextEditingController();
  final _banDuration = TextEditingController();
  InstanceSecurityPolicy? _policy;
  NetworkBans? _bans;
  bool _deviceLoginEnabled = false;
  bool _networkProtectionEnabled = false;
  bool _loadingPolicy = false;
  bool _saving = false;
  bool _loadingBans = false;
  String? _policyError;
  String? _policyNotice;
  String? _bansError;
  String? _unblocking;

  AppController get _app => widget.app;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_loadPolicy());
      unawaited(_loadBans());
    });
  }

  @override
  void dispose() {
    _codeTtl.dispose();
    _failures.dispose();
    _banDuration.dispose();
    super.dispose();
  }

  Future<T> _request<T>(Future<T> Function(ApiClient api) request) =>
      _app.withActiveAccountRequest(request, requiresInstanceAdmin: true);

  void _applyPolicy(InstanceSecurityPolicy policy) {
    _policy = policy;
    _deviceLoginEnabled = policy.cliDeviceLoginEnabled;
    _networkProtectionEnabled = policy.networkProtectionEnabled;
    _codeTtl.text = '${policy.deviceCodeTtlSeconds}';
    _failures.text = '${policy.failureThreshold}';
    _banDuration.text = '${policy.banDurationSeconds}';
  }

  Future<void> _loadPolicy() async {
    if (_loadingPolicy || _saving) return;
    setState(() {
      _loadingPolicy = true;
      _policyError = null;
      _policyNotice = null;
    });
    try {
      final policy = await _request((api) => api.instanceSecurityPolicy());
      if (mounted) setState(() => _applyPolicy(policy));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _policyError =
            error is ApiException &&
                const {404, 405, 501}.contains(error.statusCode)
            ? context.l10n.instanceSecurityNotAvailable
            : _app.friendlyError(error);
      });
    } finally {
      if (mounted) setState(() => _loadingPolicy = false);
    }
  }

  Future<void> _save() async {
    final policy = _policy;
    if (policy == null || _saving || _loadingPolicy) return;
    if (_formKey.currentState?.validate() != true) return;
    final deviceLoginEnabled = _deviceLoginEnabled;
    final networkProtectionEnabled = _networkProtectionEnabled;
    final codeTtl = int.parse(_codeTtl.text);
    final failures = int.parse(_failures.text);
    final banDuration = int.parse(_banDuration.text);
    setState(() {
      _saving = true;
      _policyError = null;
      _policyNotice = null;
    });
    try {
      final updated = await _request(
        (api) => api.updateInstanceSecurityPolicy(
          expectedRevision: policy.revision,
          cliDeviceLoginEnabled: deviceLoginEnabled,
          deviceCodeTtlSeconds: codeTtl,
          networkProtectionEnabled: networkProtectionEnabled,
          failureThreshold: failures,
          banDurationSeconds: banDuration,
        ),
      );
      if (!mounted) return;
      setState(() {
        _applyPolicy(updated);
        _policyNotice = context.l10n.instanceSecuritySaved;
      });
      unawaited(_loadBans());
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.code == 'SECURITY_POLICY_CONFLICT') {
        await _reloadAfterConflict();
      } else {
        setState(() => _policyError = _app.friendlyError(error));
      }
    } catch (error) {
      if (mounted) setState(() => _policyError = _app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _reloadAfterConflict() async {
    try {
      final policy = await _request((api) => api.instanceSecurityPolicy());
      if (!mounted) return;
      setState(() {
        _applyPolicy(policy);
        _policyError = context.l10n.instanceSecurityConflict;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _policy = null;
        _policyError = context.l10n.instanceSecurityReloadRequired;
      });
    }
  }

  Future<void> _loadBans() async {
    if (_loadingBans || _unblocking != null) return;
    setState(() {
      _loadingBans = true;
      _bansError = null;
    });
    try {
      final bans = await _request((api) => api.instanceNetworkBans());
      if (mounted) setState(() => _bans = bans);
    } catch (error) {
      if (mounted) setState(() => _bansError = _app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _loadingBans = false);
    }
  }

  Future<void> _unblock(String network) async {
    if (_loadingBans || _unblocking != null) return;
    final l10n = context.l10n;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.instanceSecurityUnblock),
        content: Text(l10n.instanceSecurityUnblockConfirm(network)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.instanceSecurityUnblock),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _unblocking != null) return;
    setState(() {
      _unblocking = network;
      _bansError = null;
    });
    try {
      await _request((api) => api.unblockInstanceNetwork(network));
      if (!mounted) return;
      final bans = _bans;
      if (bans != null) {
        setState(() {
          _bans = (
            items: bans.items.where((item) => item.network != network).toList(),
            truncated: bans.truncated,
          );
        });
      }
      final updated = await _request((api) => api.instanceNetworkBans());
      if (mounted) setState(() => _bans = updated);
    } catch (error) {
      if (mounted) setState(() => _bansError = _app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _unblocking = null);
    }
  }

  Widget _numberField({
    required TextEditingController controller,
    required String label,
    required ({int min, int max}) range,
    required bool enabled,
  }) => TextFormField(
    controller: controller,
    enabled: enabled,
    keyboardType: TextInputType.number,
    inputFormatters: [
      const AsciiInputFormatter(),
      FilteringTextInputFormatter.digitsOnly,
    ],
    style: const TextStyle(fontFamily: 'monospace', fontSize: 16),
    decoration: InputDecoration(labelText: label),
    validator: (input) {
      final value = int.tryParse(input ?? '');
      if (value == null || value < range.min || value > range.max) {
        return context.l10n.instanceSecurityNumberRange(range.min, range.max);
      }
      return null;
    },
  );

  Widget _feedback(String message, {required bool error}) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: TextStyle(
          color: error ? Theme.of(context).colorScheme.error : null,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final policy = _policy;
    final busy = _loadingPolicy || _saving;
    final bansBusy = _loadingBans || _unblocking != null;
    return SettingsCards(
      children: [
        AdminCard(
          title: l10n.instanceSecurityPolicyTitle,
          actions: [
            AdminRefreshButton(
              tooltip: l10n.refresh,
              busy: false,
              onPressed: busy ? null : _loadPolicy,
            ),
          ],
          children: [
              if (busy) const LinearProgressIndicator(),
              if (_policyError case final error?) _feedback(error, error: true),
              if (_policyNotice case final notice?)
                _feedback(notice, error: false),
              if (policy != null)
                Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      appSwitchListTile(
                        context,
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.deviceCodeSignInTitle),
                        value: _deviceLoginEnabled,
                        onChanged: busy
                            ? null
                            : (value) =>
                                  setState(() => _deviceLoginEnabled = value),
                      ),
                      const SizedBox(height: 10),
                      _numberField(
                        controller: _codeTtl,
                        label: l10n.instanceSecurityDeviceCodeLifetime,
                        range: InstanceSecurityPolicy.deviceCodeTtlRange,
                        enabled: !busy,
                      ),
                      const SizedBox(height: 12),
                      appSwitchListTile(
                        context,
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.instanceSecurityNetworkProtection),
                        value: _networkProtectionEnabled,
                        onChanged: busy
                            ? null
                            : (value) => setState(
                                () => _networkProtectionEnabled = value,
                              ),
                      ),
                      const SizedBox(height: 10),
                      _numberField(
                        controller: _failures,
                        label: l10n.instanceSecurityFailureThreshold,
                        range: InstanceSecurityPolicy.failureThresholdRange,
                        enabled: !busy,
                      ),
                      const SizedBox(height: 18),
                      _numberField(
                        controller: _banDuration,
                        label: l10n.instanceSecurityBanDuration,
                        range: InstanceSecurityPolicy.banDurationRange,
                        enabled: !busy,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: busy ? null : _save,
                        icon: const Icon(Icons.save_outlined),
                        label: Text(l10n.save),
                      ),
                    ],
                  ),
                ),
          ],
        ),
        AdminCard(
          title: l10n.instanceSecurityBansTitle,
          actions: [
            AdminRefreshButton(
              tooltip: l10n.refresh,
              busy: false,
              onPressed: bansBusy ? null : _loadBans,
            ),
          ],
          children: [
              if (bansBusy) const LinearProgressIndicator(),
              if (_bansError case final error?) _feedback(error, error: true),
              if (_bans?.items.isEmpty == true)
                Text(
                  l10n.instanceSecurityNoBans,
                  style: TextStyle(color: context.palette.muted, fontSize: 12),
                ),
              if (_bans?.items case final bans? when bans.isNotEmpty) ...[
                const SizedBox(height: 12),
                AdminTable(
                  columns: [
                    AdminColumn(l10n.instanceSecurityBansTitle),
                  ],
                  compactBelow: double.infinity,
                  rows: [
                    for (final ban in bans)
                      AdminRow(
                        key: ValueKey('admin_ban_${ban.network}'),
                        cells: const [],
                        compact: [
                          SelectableText(
                            ban.network,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          adminCell(
                            context,
                            l10n.instanceSecurityBanDetails(
                              ban.failures,
                              adminDate(context, ban.expires, time: true),
                            ),
                            muted: true,
                          ),
                        ],
                        action: IconButton(
                          tooltip: l10n.instanceSecurityUnblock,
                          onPressed: bansBusy
                              ? null
                              : () => _unblock(ban.network),
                          icon: const Icon(Icons.lock_open_outlined),
                        ),
                      ),
                  ],
                ),
              ],
              if (_bans?.truncated == true)
                Text(l10n.instanceSecurityBansTruncated),
          ],
        ),
      ],
    );
  }
}
