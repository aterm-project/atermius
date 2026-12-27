import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_session.dart';

mixin AdminMonitoring on AdminSession {
  InstanceAdminOverview? instanceAdminOverview;
  bool instanceAdminOverviewLoading = false;
  String? instanceAdminOverviewError;
  int _instanceAdminOverviewRequestGeneration = 0;
  InstanceAdminPushHealth? instanceAdminPushHealth;
  bool instanceAdminPushHealthLoading = false;
  String? instanceAdminPushHealthError;
  int _instanceAdminPushHealthRequestGeneration = 0;
  InstanceAdminMetricsCredentialStatus? instanceAdminMetricsCredentialStatus;
  bool instanceAdminMetricsCredentialLoading = false;
  bool instanceAdminMetricsCredentialSaving = false;
  String? instanceAdminMetricsCredentialError;
  String? instanceAdminMetricsCredentialNotice;
  String? _instanceAdminMetricsCredentialOneTimeValue;
  int _instanceAdminMetricsCredentialRequestGeneration = 0;

  Future<void> loadInstanceAdminOverview() async {
    if (!canInstance(InstanceCapability.overviewRead)) {
      resetInstanceAdministration();
      instanceAdminOverviewError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    final client = api;
    if (client == null) {
      instanceAdminOverviewError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_instanceAdminOverviewRequestGeneration;
    instanceAdminOverviewLoading = true;
    instanceAdminOverviewError = null;
    notifyListeners();
    try {
      final overview = await client.instanceAdminOverview();
      if (requestGeneration != _instanceAdminOverviewRequestGeneration ||
          !canInstance(InstanceCapability.overviewRead)) {
        return;
      }
      instanceAdminOverview = overview;
    } catch (error) {
      if (requestGeneration != _instanceAdminOverviewRequestGeneration) return;
      instanceAdminOverviewError = friendlyError(error);
    } finally {
      if (requestGeneration == _instanceAdminOverviewRequestGeneration) {
        instanceAdminOverviewLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadInstanceAdminPushHealth() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminPushHealth();
      instanceAdminPushHealthError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    final client = api;
    if (client == null) {
      instanceAdminPushHealthError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_instanceAdminPushHealthRequestGeneration;
    instanceAdminPushHealthLoading = true;
    instanceAdminPushHealthError = null;
    notifyListeners();
    try {
      final health = await client.instanceAdminPushHealth();
      if (requestGeneration != _instanceAdminPushHealthRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      instanceAdminPushHealth = health;
    } catch (error) {
      if (requestGeneration != _instanceAdminPushHealthRequestGeneration) {
        return;
      }
      if (error is ApiException &&
          (error.statusCode == 401 || error.statusCode == 403)) {
        // Do not leave an old administrator snapshot visible after this
        // session loses authentication or the instance-admin allowlist role.
        instanceAdminPushHealth = null;
      }
      instanceAdminPushHealthError = friendlyError(error);
    } finally {
      if (requestGeneration == _instanceAdminPushHealthRequestGeneration) {
        instanceAdminPushHealthLoading = false;
        notifyListeners();
      }
    }
  }

  String? get instanceAdminMetricsCredentialOneTimeValue =>
      _instanceAdminMetricsCredentialOneTimeValue;

  Future<void> loadInstanceAdminMetricsCredential() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminMetricsCredential();
      instanceAdminMetricsCredentialError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    final client = api;
    if (client == null) {
      instanceAdminMetricsCredentialError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration =
        ++_instanceAdminMetricsCredentialRequestGeneration;
    instanceAdminMetricsCredentialLoading = true;
    instanceAdminMetricsCredentialError = null;
    notifyListeners();
    try {
      final status = await client.instanceAdminMetricsCredentialStatus();
      if (requestGeneration !=
              _instanceAdminMetricsCredentialRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      instanceAdminMetricsCredentialStatus = status;
    } catch (error) {
      if (requestGeneration !=
          _instanceAdminMetricsCredentialRequestGeneration) {
        return;
      }
      instanceAdminMetricsCredentialError = friendlyError(error);
    } finally {
      if (requestGeneration ==
          _instanceAdminMetricsCredentialRequestGeneration) {
        instanceAdminMetricsCredentialLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> rotateInstanceAdminMetricsCredential() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminMetricsCredential();
      instanceAdminMetricsCredentialError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      instanceAdminMetricsCredentialError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    final requestGeneration =
        ++_instanceAdminMetricsCredentialRequestGeneration;
    _instanceAdminMetricsCredentialOneTimeValue = null;
    instanceAdminMetricsCredentialSaving = true;
    instanceAdminMetricsCredentialError = null;
    instanceAdminMetricsCredentialNotice = null;
    notifyListeners();
    try {
      final rotation = await client.rotateInstanceAdminMetricsCredential();
      if (requestGeneration !=
              _instanceAdminMetricsCredentialRequestGeneration ||
          !isInstanceAdmin) {
        return false;
      }
      instanceAdminMetricsCredentialStatus =
          InstanceAdminMetricsCredentialStatus(
            active: true,
            updatedAt: rotation.createdAt,
          );
      _instanceAdminMetricsCredentialOneTimeValue = rotation.credential;
      instanceAdminMetricsCredentialNotice =
          currentL10n.theScrapeCredentialWasRotatedThe;
      return true;
    } catch (error) {
      if (requestGeneration !=
          _instanceAdminMetricsCredentialRequestGeneration) {
        return false;
      }
      instanceAdminMetricsCredentialError = friendlyError(error);
      return false;
    } finally {
      if (requestGeneration ==
          _instanceAdminMetricsCredentialRequestGeneration) {
        instanceAdminMetricsCredentialSaving = false;
        notifyListeners();
      }
    }
  }

  Future<bool> revokeInstanceAdminMetricsCredential() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminMetricsCredential();
      instanceAdminMetricsCredentialError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      instanceAdminMetricsCredentialError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    final requestGeneration =
        ++_instanceAdminMetricsCredentialRequestGeneration;
    _instanceAdminMetricsCredentialOneTimeValue = null;
    instanceAdminMetricsCredentialSaving = true;
    instanceAdminMetricsCredentialError = null;
    instanceAdminMetricsCredentialNotice = null;
    notifyListeners();
    try {
      final result = await client.revokeInstanceAdminMetricsCredential();
      if (requestGeneration !=
              _instanceAdminMetricsCredentialRequestGeneration ||
          !isInstanceAdmin) {
        return false;
      }
      if (!result.revoked) {
        instanceAdminMetricsCredentialError =
            currentL10n.theresNoActivePrometheusScrapeCredential;
        return false;
      }
      instanceAdminMetricsCredentialStatus =
          const InstanceAdminMetricsCredentialStatus(
            active: false,
            updatedAt: null,
          );
      instanceAdminMetricsCredentialNotice =
          currentL10n.prometheusScrapeCredentialRevoked;
      return true;
    } catch (error) {
      if (requestGeneration !=
          _instanceAdminMetricsCredentialRequestGeneration) {
        return false;
      }
      instanceAdminMetricsCredentialError = friendlyError(error);
      return false;
    } finally {
      if (requestGeneration ==
          _instanceAdminMetricsCredentialRequestGeneration) {
        instanceAdminMetricsCredentialSaving = false;
        notifyListeners();
      }
    }
  }

  void clearInstanceAdminMetricsCredentialOneTimeValue() {
    if (_instanceAdminMetricsCredentialOneTimeValue == null) return;
    _instanceAdminMetricsCredentialOneTimeValue = null;
    notifyListeners();
  }

  @override
  @protected
  @mustCallSuper
  void resetInstanceAdministration() {
    super.resetInstanceAdministration();
    _instanceAdminOverviewRequestGeneration++;
    instanceAdminOverview = null;
    instanceAdminOverviewLoading = false;
    instanceAdminOverviewError = null;
    _resetInstanceAdminPushHealth();
    _resetInstanceAdminMetricsCredential();
  }

  void _resetInstanceAdminPushHealth() {
    _instanceAdminPushHealthRequestGeneration++;
    instanceAdminPushHealth = null;
    instanceAdminPushHealthLoading = false;
    instanceAdminPushHealthError = null;
  }

  void _resetInstanceAdminMetricsCredential() {
    _instanceAdminMetricsCredentialRequestGeneration++;
    instanceAdminMetricsCredentialStatus = null;
    instanceAdminMetricsCredentialLoading = false;
    instanceAdminMetricsCredentialSaving = false;
    instanceAdminMetricsCredentialError = null;
    instanceAdminMetricsCredentialNotice = null;
    _instanceAdminMetricsCredentialOneTimeValue = null;
  }
}
