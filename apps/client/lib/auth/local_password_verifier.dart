import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';

/// Only the public derivation parameters are cached. The login attempt owns
/// its salt and erases it on return, so the cache needs an independent copy.
class LocalPasswordVerifier {
  LocalPasswordVerifier(this.crypto);

  final VaultCrypto crypto;
  KdfParameters? _params;
  int _generation = 0;

  void clear() {
    _generation++;
    final salt = _params?.salt;
    _params = null;
    salt?.fillRange(0, salt.length, 0);
  }

  void remember(KdfParameters params) {
    final copy = KdfParameters(
      salt: Uint8List.fromList(params.salt),
      memoryKib: params.memoryKib,
      iterations: params.iterations,
      parallelism: params.parallelism,
      version: params.version,
    );
    clear();
    _params = copy;
  }

  Future<bool> verify({
    required AccountProfile profile,
    required String password,
    required bool Function() isCurrent,
    required Future<Map<String, dynamic>> Function()? prelogin,
  }) async {
    if (password.isEmpty || !isCurrent()) return false;
    final generation = _generation;
    bool current() => _generation == generation && isCurrent();

    Future<bool> attempt(KdfParameters params) async {
      try {
        final key = await crypto.unwrapAccountKey(
          password: password,
          params: params,
          envelope: profile.accountKeyEnvelope,
        );
        final valid = key.length == 32;
        key.fillRange(0, key.length, 0);
        return valid && current();
      } catch (_) {
        return false;
      }
    }

    final cached = _params;
    if (cached != null && await attempt(cached)) return current();
    // A password change can make the cached parameters obsolete.
    if (prelogin == null || !current()) return false;
    KdfParameters? params;
    try {
      final response = await prelogin();
      if (!current() || response['account_id'] != profile.accountId) {
        return false;
      }
      params = KdfParameters.fromJson(
        Map<String, dynamic>.from(response['kdf'] as Map),
      );
      if (!await attempt(params) || !current()) return false;
      remember(params);
      return true;
    } catch (_) {
      return false;
    } finally {
      params?.salt.fillRange(0, params.salt.length, 0);
    }
  }
}
