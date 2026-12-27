part of 'local_profile_service.dart';

/// Extra iOS profiles have their own durable Keychain item. The single
/// automatic-resume item is still cleared by an explicit lock.
extension IosProfileProtection on LocalProfileService {
  LocalProfileResumeStore _requireIosKey(String id) =>
      _profileKey(id) ?? (throw StateError('iOS Keychain unavailable.'));

  Future<void> _stageIosKey(
    LocalProfileResumeStore store,
    LocalProfileRecord record,
    Uint8List umk,
  ) async {
    final retained = jsonEncode({
      'version': 1,
      'profile_id': record.profileId,
      'fingerprint': _fingerprint(record),
      'umk': base64Encode(umk),
      'pending_profile': record.toJson(),
    });
    await store.write(retained);
    if (await store.read() != retained) {
      throw StateError('Could not verify the profile key in Keychain.');
    }
  }

  Future<T> _withDevicePassword<T>(Future<T> Function(String) action) async {
    final random = _crypto.randomBytes(32);
    try {
      return await action(base64Encode(random));
    } finally {
      random.fillRange(0, random.length, 0);
    }
  }

  Future<UnlockedLocalProfile> createIosKeychainProfile({
    required Future<void> Function(UnlockedLocalProfile) initializeVault,
  }) => withLocalProfileBootstrapLock(
    () => _withDevicePassword(
      (password) => _create(
        password: password,
        iosKeychain: true,
        initializeVault: initializeVault,
      ),
    ),
  );

  Future<void> removeIosPassword({
    required UnlockedLocalProfile profile,
    required String currentPassword,
  }) => withLocalProfileBootstrapLock(() async {
    final previous = profile.record;
    final id = previous.profileId;
    final store = _requireIosKey(id);
    final current = await _catalog.get(id);
    if (currentPassword.isEmpty ||
        current == null ||
        _fingerprint(current) != _fingerprint(previous) ||
        await isDeviceManaged(id)) {
      throw StateError('Expected a current password-protected profile.');
    }
    try {
      // _replacePassword authenticates the old password and verifies the
      // device key write before publishing the new envelope.
      await _withDevicePassword(
        (password) => _replacePassword(
          profile: profile,
          currentPassword: currentPassword,
          newPassword: password,
          retainIn: store,
        ),
      );
    } on Object {
      // A commit can have succeeded even if the database reported an error.
      // Never remove the only usable key when the outcome is uncertain.
      final after = await _catalog.get(id);
      if (after != null && _fingerprint(after) == _fingerprint(previous)) {
        await _clearRetainedKey(store, id);
      }
      rethrow;
    }
  });

  Future<void> deleteLockedIosProfile(
    LocalProfileRecord record, {
    required Future<void> Function(String id) removeVault,
  }) => withLocalProfileBootstrapLock(() async {
    final id = record.profileId;
    final scoped = _requireIosKey(id);
    await _catalog.deleteLockedProfile(
      record,
      removeData: () async {
        await removeVault(id);
        for (final store in [scoped, _deviceKeyStore, _resumeStore]) {
          if (store is NativeLocalProfileResumeStore) {
            await store.purgeIosKey(id, scoped: identical(store, scoped));
            continue;
          }
          final value = await store.read();
          if (value == null) continue;
          final data = jsonDecode(value);
          if (data is Map && data['profile_id'] == id) await store.clear();
        }
      },
    );
  });
}
