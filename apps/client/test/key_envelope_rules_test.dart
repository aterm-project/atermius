import 'package:aterm_client/crypto/key_envelope_rules.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// Version 3 of a chain: an owner, a manager, an editor, a viewer and the
/// former owner, now an editor.
const _membership = VerifiedMembership(
  version: 3,
  digest: 'digest',
  signerDeviceId: 'device',
  manifest: {
    'members': [
      {'user_id': 'owner', 'role': 'owner', 'state': 'active'},
      {
        'user_id': 'manager',
        'role': 'editor',
        'state': 'active',
        'manager': true,
      },
      {'user_id': 'editor', 'role': 'editor', 'state': 'active'},
      {'user_id': 'viewer', 'role': 'viewer', 'state': 'active'},
      {'user_id': 'former', 'role': 'editor', 'state': 'active'},
      {'user_id': 'gone', 'role': 'owner', 'state': 'revoked'},
    ],
  },
);

bool _may(String? signer, {String manifestSigner = 'owner'}) =>
    mayHaveSignedKeyEnvelope(
      membership: _membership,
      signerUserId: signer,
      manifestSignerUserId: manifestSigner,
      recipientUserId: 'viewer',
    );

void main() {
  test('the owner, a manager and the recipient may have signed', () {
    expect(_may('owner'), isTrue);
    expect(_may('manager'), isTrue);
    // Approving a new device or recovering an account.
    expect(_may('viewer'), isTrue);
  });

  test('the signer of that manifest may have: an ownership transfer', () {
    expect(_may('former', manifestSigner: 'former'), isTrue);
  });

  test('nobody else may have', () {
    for (final signer in ['editor', 'former', 'gone', 'stranger', null]) {
      expect(_may(signer), isFalse, reason: '$signer');
    }
  });
}
