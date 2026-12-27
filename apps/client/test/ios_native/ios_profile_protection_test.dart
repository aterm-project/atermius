import 'dart:io';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/ios_vault_files.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_profile_resume_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../local_profile_resume_test.dart' show MemoryResumeStore;

void main() {
  late VaultCrypto crypto;
  late LocalProfileCatalog catalog;
  late LocalProfileService service;
  late MemoryResumeStore resume;
  late MemoryResumeStore legacy;
  late Map<String, MemoryResumeStore> keys;
  const password = 'correct horse battery staple';

  setUpAll(() async => crypto = VaultCrypto(await SodiumSumoInit.init()));
  setUp(() {
    catalog = LocalProfileCatalog.forTesting(NativeDatabase.memory());
    resume = MemoryResumeStore();
    legacy = MemoryResumeStore();
    keys = {};
    service = LocalProfileService(
      catalog: catalog,
      crypto: crypto,
      resumeStore: resume,
      deviceKeyStore: legacy,
      iosDeviceKeyStoreFor: (id) => keys.putIfAbsent(id, MemoryResumeStore.new),
    );
  });
  tearDown(() => catalog.close());

  test('permanent deletion also purges revoked device items, respecting workspace and owner', () async {
    FlutterSecureStorage.setMockInitialValues({});
    const storage = FlutterSecureStorage();
    final markers = <String>{};
    NativeLocalProfileResumeStore native(String prefix) =>
        NativeLocalProfileResumeStore(
          keyPrefix: prefix,
          isRevoked: (key) async => markers.contains(key),
          setRevoked: (key, value) async {
            if (value) {
              markers.add(key);
            } else {
              markers.remove(key);
            }
          },
        );
    final device = native('atermius.device-key');
    final cloud = native('atermius.icloud-device-key');
    final automatic = native('atermius');
    final nativeService = LocalProfileService(
      catalog: catalog,
      crypto: crypto,
      deviceKeyStore: device,
      resumeStore: automatic,
      iosDeviceKeyStoreFor: device.forProfile,
    );
    final profile = await nativeService.createIosKeychainProfile(
      initializeVault: (_) async {},
    );
    final id = profile.record.profileId;
    await profile.lock();
    final other = await nativeService.create(password: password);
    await nativeService.remember(other);
    await other.lock();
    final retained = (await device.forProfile(id).read())!;
    await device.write(retained);
    await cloud.forProfile(id).write(retained);
    markers.addAll(
      (await storage.readAll()).keys.where(
        (s) => s.startsWith('atermius.device-key.'),
      ),
    );
    expect(await device.forProfile(id).read(), isNull);
    await nativeService.deleteLockedIosProfile(
      profile.record,
      removeVault: (_) async {},
    );
    expect(
      (await storage.readAll()).keys.where(
        (s) => s.startsWith('atermius.device-key.'),
      ),
      isEmpty,
    );
    expect(await cloud.forProfile(id).read(), retained);
    final resumed = await nativeService.tryResume();
    expect(resumed?.record.profileId, other.record.profileId);
    await resumed?.lock();
  });

  test('additional keychain profiles survive lock, preserve bootstrap and delete independently', () async {
    final first = await service.createDeviceProtected();
    final initial = legacy.value;
    await first.lock();
    await service.forgetResume();
    final ids = <String>[first.record.profileId];
    for (var i = 0; i < 2; i++) {
      final extra = await service.createIosKeychainProfile(
        initializeVault: (profile) async {
          expect(await catalog.get(profile.record.profileId), isNull);
          expect(keys[profile.record.profileId]!.value, isNotNull);
        },
      );
      ids.add(extra.record.profileId);
      await extra.lock();
    }
    expect(legacy.value, initial);
    expect(await service.tryResume(), isNull);
    for (final id in ids) {
      final unlocked = await service.unlockDeviceProfile(id);
      expect(unlocked?.record.profileId, id);
      if (id == ids.last) await service.remember(unlocked!);
      await unlocked!.lock();
    }
    for (final id in ids) {
      final record = (await catalog.get(id))!;
      await service.deleteLockedIosProfile(
        record,
        removeVault: (removed) async => expect(removed, id),
      );
      expect(await catalog.get(id), isNull);
      expect(await service.unlockDeviceProfile(id), isNull);
      expect(keys[id]?.value, isNull);
      expect(resume.value, id == ids.last ? isNull : isNotNull);
    }
    expect(legacy.value, isNull);
  });

  test('removal verifies password, persists before changing, preserves keys and can be reversed', () async {
    final profile = await service.create(password: password);
    addTearDown(profile.lock);
    final before = profile.record;
    final id = before.profileId;
    final key = profile.copyVaultKey();
    addTearDown(() => key.fillRange(0, key.length, 0));
    await service.remember(profile);
    await expectLater(
      service.removeIosPassword(
        profile: profile,
        currentPassword: 'another long password',
      ),
      throwsFormatException,
    );
    expect(keys[id]?.value, isNull);
    keys[id]!.dropWrites = true;
    await expectLater(
      service.removeIosPassword(profile: profile, currentPassword: password),
      throwsStateError,
    );
    expect((await catalog.get(id))!.umkEnvelope, before.umkEnvelope);
    expect(resume.value, isNotNull);
    keys[id]!.dropWrites = false;
    await service.removeIosPassword(
      profile: profile,
      currentPassword: password,
    );
    expect(resume.value, isNull);
    await profile.lock();
    expect(await service.isDeviceManaged(id), isTrue);
    await expectLater(
      service.unlock(profileId: id, password: password),
      throwsFormatException,
    );
    final unlocked = (await service.unlockDeviceProfile(id))!;
    addTearDown(unlocked.lock);
    expect(unlocked.copyVaultKey(), key);
    await service.changePassword(
      profile: unlocked,
      currentPassword: null,
      newPassword: password,
    );
    expect(keys[id]!.value, isNull);
    expect(await service.unlockDeviceProfile(id), isNull);
    final verified = await service.unlock(profileId: id, password: password);
    expect(verified.copyVaultKey(), key);
    await verified.lock();
  });

  test('failed initialization and stale deletion never publish or remove another profile', () async {
    await expectLater(
      service.createIosKeychainProfile(
        initializeVault: (_) async => throw StateError('unavailable'),
      ),
      throwsStateError,
    );
    expect(await catalog.list(), isEmpty);
    expect(keys.values.single.value, isNull);
    final profile = await service.create(password: password);
    final stale = profile.record;
    await service.changePassword(
      profile: profile,
      currentPassword: password,
      newPassword: 'a different password',
    );
    await profile.lock();
    await expectLater(
      service.deleteLockedIosProfile(
        stale,
        removeVault: (_) async => fail('stale deletion'),
      ),
      throwsStateError,
    );
    await expectLater(
      service.deleteLockedIosProfile(
        profile.record,
        removeVault: (_) async => throw StateError('file busy'),
      ),
      throwsStateError,
    );
    expect((await catalog.list()).single.profileId, stale.profileId);
  });

  test('removal targets only one mode, one UUID and its SQLite sidecars', () async {
    final root = await Directory.systemTemp.createTemp('ios-vault-');
    addTearDown(() => root.delete(recursive: true));
    const id = '7e70ac3a-39cf-4a22-a5a9-09aac2f90332';
    final base =
        '${root.path}/${localVaultDatabaseName(id, prefix: icloudVaultDatabaseNamePrefix)}.sqlite';
    final other = File('${root.path}/${localVaultDatabaseName(id)}.sqlite');
    await other.create();
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      await File('$base$suffix').create();
    }
    await removeIosVaultAt(root, id, icloud: true);
    await removeIosVaultAt(root, id, icloud: true);
    expect(root.listSync().single.path, other.path);
    await expectLater(
      removeIosVaultAt(root, '../x', icloud: false),
      throwsFormatException,
    );
  });
}
