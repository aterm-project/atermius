// The maintenance note, sealed with the Vault key before it leaves the client.
//
// Envelope (the `note_envelope` string):
//   {"version":1,"nonce":<b64url 24 bytes>,"ciphertext":<b64url>}
// key   = HKDF-SHA256(ikm: Vault key, salt: 32 zero bytes,
//         info: JCS ["atermius","host-maintenance-note",1,vault_id,host_id])
// AEAD  = XChaCha20-Poly1305-IETF, plaintext = UTF-8 note,
//         ad = JCS {"host_id":…,"purpose":"host_maintenance_note",
//                   "vault_id":…,"version":1}
// No key epoch is stored: a reader tries the Vault keys it holds, newest
// first; the AEAD tag tells which one is right.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as crypto;

import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';

/// Longest note the editor takes; its envelope stays under the server's 2 KiB.
const hostMaintenanceNoteLimit = 200;

Future<Uint8List> _noteKey(
  Uint8List vaultKey,
  String vaultId,
  String hostId,
) async {
  final derived =
      await crypto.Hkdf(
        hmac: crypto.Hmac.sha256(),
        outputLength: 32,
      ).deriveKey(
        secretKey: crypto.SecretKey(vaultKey),
        nonce: Uint8List(32),
        info: utf8.encode(
          canonicalJson([
            'atermius',
            'host-maintenance-note',
            1,
            vaultId,
            hostId,
          ]),
        ),
      );
  return Uint8List.fromList(await derived.extractBytes());
}

Uint8List _noteContext(String vaultId, String hostId) => Uint8List.fromList(
  utf8.encode(
    canonicalJson({
      'vault_id': vaultId,
      'host_id': hostId,
      'version': 1,
      'purpose': 'host_maintenance_note',
    }),
  ),
);

Future<String> sealHostMaintenanceNote(
  VaultCrypto vault, {
  required Uint8List vaultKey,
  required String vaultId,
  required String hostId,
  required String note,
}) async {
  final bytes = await _noteKey(vaultKey, vaultId, hostId);
  final key = vault.sodium.secureCopy(bytes);
  bytes.fillRange(0, bytes.length, 0);
  try {
    final nonce = vault.randomBytes(24);
    final cipherText = vault.sodium.crypto.aeadXChaCha20Poly1305IETF.encrypt(
      message: Uint8List.fromList(utf8.encode(note)),
      nonce: nonce,
      key: key,
      additionalData: _noteContext(vaultId, hostId),
    );
    return jsonEncode({
      'version': 1,
      'nonce': encodeBase64Url(nonce),
      'ciphertext': encodeBase64Url(cipherText),
    });
  } finally {
    key.dispose();
  }
}

/// Null when no held key opens [envelope] (an older key this member never
/// had, another Host, a later format): the mark is then shown without a note.
Future<String?> openHostMaintenanceNote(
  VaultCrypto vault, {
  required Iterable<Uint8List> vaultKeys,
  required String vaultId,
  required String hostId,
  required String envelope,
}) async {
  final Uint8List nonce, cipherText;
  try {
    final decoded = jsonDecode(envelope);
    if (decoded is! Map || decoded['version'] != 1) return null;
    nonce = decodeBase64Url(decoded['nonce'] as String);
    cipherText = decodeBase64Url(decoded['ciphertext'] as String);
    if (nonce.length != 24) return null;
  } on Object {
    return null;
  }
  for (final vaultKey in vaultKeys) {
    final bytes = await _noteKey(vaultKey, vaultId, hostId);
    final key = vault.sodium.secureCopy(bytes);
    bytes.fillRange(0, bytes.length, 0);
    try {
      return utf8.decode(
        vault.sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
          cipherText: cipherText,
          nonce: nonce,
          key: key,
          additionalData: _noteContext(vaultId, hostId),
        ),
      );
    } on Object {
      // Not this key.
    } finally {
      key.dispose();
    }
  }
  return null;
}
