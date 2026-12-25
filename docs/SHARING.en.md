# Share a Host

[中文](SHARING.md) · [First use](GETTING_STARTED.en.md)

## Registered users and teams

1. Sign in to the same instance. In Account settings, open organizations and create/join the appropriate organization. The server normally restricts organization creation to configured instance administrators.
2. Add members/teams or issue an organization join link. Recipients still need an account permitted by the instance's account-registration policy.
3. Open the Host menu → **Share…** → members/teams. Prefer a dedicated sharing Vault for only the selected Host. Review every copied key, group or jump-host dependency; whole-Vault sharing is a separate choice.
4. Set the desired role, verify the recipient device fingerprint and explicitly deliver the encrypted key. An organization administrator cannot obtain a Vault key just by adding a grant. Pending-key states are not an active cryptographic membership.
5. When changing an accepted member's role, use the owner-confirmed Make Editor/Viewer action. Removing a member restricts server access immediately; the Vault owner still needs key rotation, and any credentials already seen by the recipient should be changed.

## Team Vaults

A team Vault is an encrypted Vault that belongs to an organization. Use it to hand a set of Hosts to a team for ongoing shared use, instead of sharing Hosts one by one.

1. An owner or administrator of the organization opens **Account settings → Organizations →** the organization and chooses **New team Vault** in the **Team Vaults** section; the same action is offered in the **Put in Vault…** dialog of a Host. Enter a name and pick Viewer or Editor for teams or individual members.
2. After creation, the same window lists member devices: verify each fingerprint and deliver the key. A grant is only the desired access; a member has no Vault key until you confirm their device, and an organization administrator cannot obtain one alone.
3. Put Hosts in it: Host menu → **Put in Vault…**, choose the target Vault, then **Move** or **Copy**.
   - **Move** removes the Host from the source Vault only after its copy in the target Vault is synchronized.
   - **Copy** leaves both; later edits are not kept in step.
   - Credentials, jump Hosts and trusted host keys the Host uses are copied along. A credential with identical content or the same jump Host that already exists in the target is reused instead of duplicated, and a group of the same name is kept.
   - A Host that other Hosts still use as their jump Host can only be copied, or moved together with them.
   - Everyone with access to the target Vault can connect to these Hosts and use the logins saved with them.
4. When you create a Host and can write to more than one Vault, the editor shows **Save to** at the top, so the Host can go straight into a team Vault without passing through your personal one.
5. While a member is signed in and unlocked, team Vaults delivered to their device arrive on their own (checked shortly after sign-in or unlock, on return to the foreground and every few minutes); opening the **Organizations** page receives them too, and is still the only way with an older server. Members then switch to them from the Vault list in the top menu, where team Vaults are labeled with their organization. Editors can add Hosts to a team Vault; Viewers can only use them. The Vault owner is told when people are waiting for access; checking the fingerprint and delivering the key still needs the owner's confirmation.

## Managing an organization

- **Rename and delete**: owners and administrators can rename the organization and its teams; only an owner can delete the organization, and not while a Vault is still in it. Deleting a team also removes its grants.
- **Remove a Vault from the organization**: only the Vault owner can. The server blocks access that came through the organization at once; direct Vault members keep theirs. The owner still needs to rotate the Vault key.
- **Activity**: owners and administrators can see changes to members, teams, invitations, Vaults and grants. Vault names are encrypted, so the server's log holds only the Vault ID.
- **Instance administrators**: **Organizations** in the administration pages lists every organization, lets administrators create member invitations, and can make an active member, or the administrator themselves, an owner (to take over an organization with no usable owner). This gives control of the organization and no Vault key.
- In **Administration → Organizations**, open an organization and choose **Add member**. Find an active account by username or email and select any number of teams. Opening the picker from a team preselects it. Existing roles and memberships stay in place. No invitation is required. Vault owners still deliver keys separately.
- New members default to viewer. Editors can edit Vault contents. Organization admins also manage members, teams and grants for that organization. Manage system roles separately in **System roles**. Joining or changing roles updates grants on the current organization Vaults. Key delivery still needs device confirmation. The strongest team grant applies.
- **Deleting an account**: it is refused while you are the only active owner of an organization that has other members; make another member an owner first. Otherwise the organization stays for the remaining members. When the account is purged, an organization with no member left is removed.

## Temporary browser links

The operator must first enable SQLite cloud access, guacd, an exact HTTPS public origin, a gateway key and narrow target CIDR/port rules. See the [cloud sharing deployment guide](CLOUD-SHARING.md).

1. Establish the target's trusted SSH host key or RDP certificate pin.
2. In **Share…**, select temporary access and choose the start/expiry, custom address, openings, connection/concurrency limits and clipboard/read-only policy.
3. Copy the complete link once. The secret cannot be displayed again; rotate it if lost. Anyone holding the link may use it within its policy.
4. The visitor opens the link in a browser, clicks **Continue** to redeem and **Connect** to open a session. Nothing redeems or connects automatically. Refresh resumes only the same link's session.
5. Use activity to inspect sessions or terminate access; pause, revoke or rotate the link when required.

The gateway can decrypt login capsules and observe the session; this temporary-access mode is not zero-knowledge. Guests do not receive the login through the sharing API, but the remote account's own permissions still determine what they can do. File/drive/printing/recording channels are not offered by this guest flow. VNC is opt-in and not live-validated.

Openings are counted on redemption. Connection attempts count when the gateway admits an attempt; capacity/concurrency refusals do not consume that attempt, while target/login failure after admission may. Links use UTC time windows. Recurring schedules are not implemented.

## Missing Share controls

Check server capabilities, SQLite mode, account/Vault role and target trust. Switching account, instance or Vault while sharing cancels stale operations; an error may report a step already committed on the old server. It does not silently roll back that step or install old keys into a new session.
