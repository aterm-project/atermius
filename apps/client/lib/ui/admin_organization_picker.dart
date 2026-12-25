part of 'admin_organizations.dart';

/// Stays inside the organization sheet so that closing it or losing access
/// also discards the account directory and any selections.
class _MemberPicker extends StatefulWidget {
  const _MemberPicker({
    required this.detail,
    required this.scope,
    required this.initialTeamId,
    required this.busy,
    required this.onCancel,
    required this.onAdd,
  });

  final _Detail detail;
  final _Scope scope;
  final String? initialTeamId;
  final bool busy;
  final VoidCallback onCancel;
  final void Function(
    AdminAccountMetadata account,
    List<String> teams,
    String? role,
  )
  onAdd;

  @override
  State<_MemberPicker> createState() => _MemberPickerState();
}

class _MemberPickerState extends State<_MemberPicker> {
  final _accounts = <String, AdminAccountMetadata>{};
  late final _members = {
    for (final member in widget.detail.members) member.userId: member.teamIds,
  };
  final _search = TextEditingController();
  final _selected = <String>{};
  String _role = 'member';
  AdminAccountMetadata? _account;
  int? _next = 0;
  bool _loading = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMore());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Iterable<AdminAccountMetadata> get _matches {
    final query = _search.text.trim().toLowerCase();
    return _accounts.values.where(
      (a) =>
          a.username.toLowerCase().contains(query) ||
          (a.email?.toLowerCase().contains(query) ?? false),
    );
  }

  // Read another page on demand. A search with no local match continues
  // across pages without changing the Users page in the admin console.
  Future<void> _loadMore() async {
    if (_loading || _next == null || !widget.scope.current) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      do {
        final page = await widget.scope.app.api!.adminAccounts(
          limit: 100,
          offset: _next!,
        );
        if (!mounted || !widget.scope.current) return;
        setState(() {
          for (final account in page.accounts) {
            if (account.status == 'active') _accounts[account.userId] = account;
          }
          _next = page.hasNext && page.accounts.isNotEmpty
              ? page.offset + page.accounts.length
              : null;
        });
      } while (_next != null && _account == null && _matches.isEmpty);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final account = _account;
    final existing = _members[account?.userId];
    final initial = widget.initialTeamId;
    final teams = widget.detail.teams;
    final matches = _matches.toList();
    final target = teams.where((t) => t.id == initial).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: l10n.back,
              onPressed: widget.busy
                  ? null
                  : account == null
                  ? widget.onCancel
                  : () => setState(() => _account = null),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            Expanded(
              child: Text(
                account != null && teams.isNotEmpty
                    ? l10n.adminOrgChooseTeams
                    : target == null
                    ? l10n.adminOrgAddMember
                    : '${l10n.adminOrgAddMember} · ${target.name}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (account == null) ...[
          TextField(
            key: const ValueKey('admin_org_account_search'),
            controller: _search,
            autofocus: true,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              hintText: l10n.adminOrgFindUser,
            ),
            onChanged: (_) {
              setState(() {});
              if (_matches.isEmpty) unawaited(_loadMore());
            },
          ),
          if (_loading) const LinearProgressIndicator(),
          Expanded(
            child: ListView.builder(
              key: const ValueKey('admin_org_accounts'),
              itemCount: matches.length + 1,
              itemBuilder: (context, index) {
                if (index == matches.length) {
                  return Column(
                    children: [
                      if (_error != null)
                        Text(
                          adminErrorText(context, _error!),
                          style: TextStyle(color: context.palette.red),
                        ),
                      if (_next != null && !_loading)
                        TextButton(
                          onPressed: _loadMore,
                          child: Text(
                            _error == null
                                ? l10n.orgManageActivityMore
                                : l10n.retry,
                          ),
                        )
                      else if (!_loading && matches.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(18),
                          child: Text(l10n.noAccountsFound),
                        ),
                    ],
                  );
                }
                final candidate = matches[index];
                final joined = _members[candidate.userId];
                final alreadyIn =
                    joined != null &&
                    (initial == null
                        ? joined.length == teams.length
                        : joined.contains(initial));
                return ListTile(
                  key: ValueKey('admin_org_account_${candidate.userId}'),
                  contentPadding: EdgeInsets.zero,
                  enabled: !alreadyIn,
                  title: Text(candidate.username),
                  subtitle:
                      candidate.email != null &&
                          candidate.email != candidate.username
                      ? Text(candidate.email!)
                      : null,
                  trailing: alreadyIn
                      ? Text(l10n.adminOrgAlreadyJoined)
                      : const Icon(Icons.chevron_right_rounded),
                  onTap: alreadyIn
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          setState(() {
                            _account = candidate;
                            _role = 'member';
                            _selected.clear();
                            if (initial != null) _selected.add(initial);
                          });
                        },
                );
              },
            ),
          ),
        ] else ...[
          Expanded(
            child: ListView(
              key: const ValueKey('admin_org_team_choices'),
              children: [
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  tileColor: context.palette.surfaceSoft,
                  leading: const Icon(Icons.person_outline_rounded),
                  title: Text(
                    account.username,
                    style: TextStyle(
                      color: context.palette.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle:
                      account.email != null && account.email != account.username
                      ? Text(account.email!)
                      : null,
                ),
                if (widget.detail.supportsRoles && existing == null) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    key: const ValueKey('admin_org_pick_role'),
                    initialValue: _role,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: l10n.orgMemberLevel),
                    items: [
                      for (final item in _roleChoices(l10n).entries)
                        DropdownMenuItem(
                          value: item.key,
                          child: Text(item.value),
                        ),
                    ],
                    onChanged: widget.busy
                        ? null
                        : (r) => setState(() => _role = r ?? 'member'),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.orgRoleHelp,
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
                if (teams.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      existing == null
                          ? l10n.adminOrgAddHint
                          : l10n.adminOrgKeepTeams,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 13,
                      ),
                    ),
                  ),
                for (final team in teams)
                  CheckboxListTile(
                    key: ValueKey('admin_org_team_choice_${team.id}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      team.name,
                      style: TextStyle(color: context.palette.text),
                    ),
                    secondary: existing?.contains(team.id) == true
                        ? Text(l10n.adminOrgAlreadyJoined)
                        : null,
                    value:
                        existing?.contains(team.id) == true ||
                        _selected.contains(team.id),
                    onChanged:
                        widget.busy || existing?.contains(team.id) == true
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add(team.id);
                            } else {
                              _selected.remove(team.id);
                            }
                          }),
                  ),
              ],
            ),
          ),
          FilledButton.icon(
            key: const ValueKey('admin_org_add_confirm'),
            onPressed:
                widget.busy ||
                    ((existing != null || initial != null) && _selected.isEmpty)
                ? null
                : () => widget.onAdd(
                    account,
                    _selected.toList(),
                    existing == null && widget.detail.supportsRoles
                        ? _role
                        : null,
                  ),
            icon: const Icon(Icons.person_add_alt_rounded, size: 18),
            label: Text(l10n.adminOrgAddMember),
          ),
        ],
      ],
    );
  }
}

Map<String, String> _roleChoices(AppLocalizations l10n) => {
  'member': l10n.cloudAccessOrgRoleMember,
  'editor': l10n.orgMemberEditor,
  'admin': l10n.cloudAccessOrgRoleAdmin,
};
