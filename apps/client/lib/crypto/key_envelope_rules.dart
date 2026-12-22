/// Which account may have signed a Vault key envelope. The signature itself is
/// checked by the caller against that account's device key.
library;

import 'vault_crypto.dart';

/// True when an envelope of [membership]'s version may have been signed by a
/// device of [signerUserId]:
///
/// - the account the envelope is addressed to ([recipientUserId]): approving a
///   new device, account recovery, the first envelope of a new Vault;
/// - the account that signed that version's manifest. The chain rules already
///   decided that it could; this covers the step an owner signs while handing
///   ownership over, after which they are an editor;
/// - the active owner or an active manager in that version's manifest.
///
/// [membership] must come from a chain that passed
/// `validateMembershipChainRules`.
bool mayHaveSignedKeyEnvelope({
  required VerifiedMembership membership,
  required String? signerUserId,
  required String? manifestSignerUserId,
  required String? recipientUserId,
}) {
  if (signerUserId == null) return false;
  if (signerUserId == recipientUserId || signerUserId == manifestSignerUserId) {
    return true;
  }
  final members = membership.manifest['members'];
  if (members is! List) return false;
  return members.any(
    (member) =>
        member is Map &&
        member['user_id'] == signerUserId &&
        member['state'] == 'active' &&
        (member['role'] == 'owner' ||
            (member['role'] == 'editor' && member['manager'] == true)),
  );
}
