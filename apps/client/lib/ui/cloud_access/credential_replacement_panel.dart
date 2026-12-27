/// "Credentials to replace" after somebody lost access to shared Vaults. The
/// list is made on this device from the Vaults it can open; no secret is
/// shown, copied or stored, and ticks stay on this device.
library;

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../cloud/credential_replacement_reader.dart';
import '../../domain/credential_replacement.dart';
import '../../l10n/l10n.dart';
import '../admin_reauth.dart';
import '../vault_record_editors.dart' show editRecordOfOpenVault;
import 'credential_replacement_view.dart';
import 'team_vaults.dart' show teamVaultDisplayName;

export 'credential_replacement_view.dart';

/// Reads every Vault this device has open, the selected one left as it is.
/// [knownVaultIds] are Vaults the person is known to have had, so that the
/// ones this device cannot open are counted.
Future<ReplacementList> loadCredentialReplacements(
  AppController app, {
  required String userId,
  Set<String> knownVaultIds = const {},
}) async {
  try {
    await app.refreshVaultMemberships();
  } catch (_) {
    // An out-of-date membership makes that Vault count as not readable.
  }
  final api = app.api;
  final identity = app.identity;
  final instance = app.instance;
  if (api == null || identity == null || instance == null) {
    return ReplacementList(unopenedVaults: knownVaultIds.length);
  }
  final scope = app.authScopeToken;
  final rows = <ReplacementRow>[];
  final opened = <String>{};
  final failed = <String>{};
  Object? failure;
  var read = 0;
  var unreadable = 0;
  for (final vault in app.vaults.toList()) {
    opened.add(vault.id);
    final keys = app.vaultReadKeys(vault.id);
    try {
      if (keys.isEmpty) {
        failed.add(vault.id);
        continue;
      }
      final reading = await readVaultForReplacement(
        api: api,
        crypto: app.crypto,
        identity: identity,
        serverSpaceId: instance.serverSpaceId,
        vault: vault,
        keys: keys,
        userId: userId,
      );
      read++;
      if (reading == null) continue;
      rows.addAll(reading.rows);
      unreadable += reading.unreadable;
    } catch (error) {
      failure = error;
      failed.add(vault.id);
    } finally {
      for (final key in keys.values) {
        key.fillRange(0, key.length, 0);
      }
    }
    if (app.authScopeToken != scope || app.workspaceLocked) {
      throw StateError(_workspaceChanged);
    }
  }
  // Nothing at all could be read: say why instead of showing an empty list.
  if (read == 0 && failure != null) throw failure;
  return ReplacementList(
    rows: rows,
    unopenedVaults: {...knownVaultIds.difference(opened), ...failed}.length,
    unreadableRecords: unreadable,
  );
}

/// Never shown: the panel closes itself when its account or lock state goes.
const _workspaceChanged = 'The workspace changed while the list was made.';

Future<void> showCredentialReplacementPanel(
  BuildContext context, {
  required AppController app,
  required String userId,
  required String username,
  Set<String> knownVaultIds = const {},
}) => showAdminSideSheet(
  context: context,
  app: app,
  title: context.l10n.credReplaceTitle(username),
  closeKey: 'cred_replace_close',
  builder: (_) => CredentialReplacementPanel(
    app: app,
    userId: userId,
    vaultName: (id) => teamVaultDisplayName(app, id),
    onEdit: (detailContext, row) => editRecordOfOpenVault(
      detailContext,
      app,
      recordId: row.recordId,
      hostProtocol: row.protocol,
    ),
    load: () => loadCredentialReplacements(
      app,
      userId: userId,
      knownVaultIds: knownVaultIds,
    ),
  ),
);
