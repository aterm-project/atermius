// This is the POST body produced by the Linux MCP's newVaultPayload, also
// checked by server/src/vault_creation_interop_tests.rs.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium.dart' as sodium_api;
import 'package:sodium/sodium_sumo.dart';

const _vectorPath = '../../protocol/test-vectors/vault-creation-v1.json';

void main() {
  final vector =
      jsonDecode(File(_vectorPath).readAsStringSync()) as Map<String, dynamic>;
  final request = vector['request'] as Map<String, dynamic>;
  final inputs = vector['test_only'] as Map<String, dynamic>;
  final creator = vector['creator'] as Map<String, dynamic>;
  final second = vector['second_device'] as Map<String, dynamic>;
  final vaultId = request['vault_id'] as String;
  final signer = decodeBase64Url(creator['signing_public_key'] as String);
  final own = request['key_envelope'] as Map<String, dynamic>;
  final extra =
      (request['device_key_envelopes'] as List).single as Map<String, dynamic>;

  late SodiumSumo sodium;
  late VaultCrypto crypto;
  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
    crypto = VaultCrypto(sodium);
  });

  Future<Uint8List> open(
    Map<String, dynamic> recipient,
    String secretField,
    Map<String, dynamic> envelope,
  ) async {
    final identity = DeviceIdentity(
      deviceId: recipient['device_id'] as String,
      // Opening only needs the recipient's box key and the creator's public
      // signing key. Keep signing secrets out of the shared vector.
      signing: sodium.crypto.sign.keyPair(),
      encryption: sodium_api.KeyPair(
        publicKey: decodeBase64Url(
          recipient['encryption_public_key'] as String,
        ),
        secretKey: sodium.secureCopy(
          decodeBase64Url(inputs[secretField] as String),
        ),
      ),
    );
    try {
      return await crypto.openVaultKeyEnvelope(
        vaultId: vaultId,
        deviceId: identity.deviceId,
        identity: identity,
        keyEnvelope: envelope,
        signerPublicKey: signer,
      );
    } finally {
      identity.dispose();
    }
  }

  test('Linux MCP creator signs the initial owner and display name', () async {
    final chain = await crypto.verifyMembershipChain(
      vaultId: vaultId,
      entries: [request['membership'] as Map<String, dynamic>],
      signerPublicKeys: {creator['device_id'] as String: signer},
      expectedLatestVersion: 1,
    );
    final manifest = chain.single.manifest;
    expect(manifest['display_name_envelope'], request['name_envelope']);
    expect(manifest['key_epoch'], 1);
    final member = (manifest['members'] as List).single as Map<String, dynamic>;
    expect(member['user_id'], vector['account_id']);
    expect(member['role'], 'owner');
    expect(member['state'], 'active');
  });

  test('both devices open the same Linux MCP Vault key and name', () async {
    final firstKey = await open(creator, 'creator_encryption_secret', own);
    final secondKey = await open(second, 'second_encryption_secret', extra);
    expect(encodeBase64Url(firstKey), inputs['vault_key']);
    expect(secondKey, firstKey);
    expect(
      await crypto.decryptVaultName(
        vaultId: vaultId,
        vaultKey: secondKey,
        envelope: request['name_envelope'] as Map<String, dynamic>,
      ),
      inputs['name'],
    );
  });

  test('Linux MCP envelopes are bound to their signed recipients', () async {
    await expectLater(
      open(creator, 'creator_encryption_secret', extra),
      throwsFormatException,
    );
    await expectLater(
      open(second, 'second_encryption_secret', {
        ...extra,
        'signature': own['signature'],
      }),
      throwsFormatException,
    );
  });
}
