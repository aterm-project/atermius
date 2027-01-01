import 'dart:async';

import 'package:flutter/cupertino.dart'
    show CupertinoTextField, OverlayVisibilityMode;
import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../desktop/desktop_session.dart' show DesktopSession;
import '../desktop/direct/rdp.dart' show rdpEngineFeatures;
import '../desktop/desktop_resolution.dart';
import '../desktop/rdp_features.dart';
import '../desktop/rdp_folder_picker.dart';
import '../desktop/rdp_local_drives.dart';
import '../desktop/rdp_permissions.dart';
import '../desktop/rdp_settings.dart';
import '../desktop/rdp_settings_editor.dart';
import '../domain/connection_source.dart';
import '../domain/models.dart';
import 'app_density.dart';
import 'app_menu.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'connection_source_field.dart';
import 'ios_native/ios_native.dart';
import 'jump_host_picker.dart';
import 'keychain_page.dart';
import 'password_field.dart';
import 'workspace_controls.dart' show WorkspaceAction;
import '../l10n/l10n.dart';
import '../telnet/telnet_ui.dart';

part 'ios_native/host_editor_ios.dart';

const _uuid = Uuid();

/// One selectable Keychain credential (public facts only) for a Host.
@immutable
/// A Vault a new Host can be saved into ("Save to").
class HostSaveVaultChoice {
  const HostSaveVaultChoice({
    required this.id,
    required this.label,
    this.icon = Icons.folder_outlined,
  });
  final String id;
  final String label;
  final IconData icon;
}

class HostKeychainChoice {
  const HostKeychainChoice({required this.id, required this.label});
  final String id;
  final String label;
}

const _sourceOwn = 'own';
const _sourceInherit = 'inherit';
String _sourceKeychain(String id) => 'k:$id';

Future<HostRecord?> showHostEditorPanel(
  BuildContext context, {
  HostRecord? existing,
  HostRecord? initialDraft,
  String? submitLabel,
  VoidCallback? onSaveAndConnect,
  HostProtocol initialProtocol = HostProtocol.ssh,
  required List<GroupRecord> groups,
  required List<HostRecord> hosts,
  CredentialRecord? initialCredential,
  List<HostKeychainChoice> keychain = const [],
  String? Function(HostRecord)? onValidate,
  bool canEdit = true,
  String keyPrefix = 'host_editor',
  ValueNotifier<String>? saveVault,
  List<HostSaveVaultChoice> saveVaultChoices = const [],
  VoidCallback? onShowHistory,
  ConnectionSourceOptions? connectionSources,
}) => showAppDialog<HostRecord>(
  context: context,
  motion: AppDialogMotion.sideSheet,
  builder: (_) => HostEditorPanel(
    existing: existing,
    initialDraft: initialDraft,
    submitLabel: submitLabel,
    onSaveAndConnect: onSaveAndConnect,
    initialProtocol: initialProtocol,
    groups: groups,
    hosts: hosts,
    initialCredential: initialCredential,
    keychain: keychain,
    onValidate: onValidate,
    canEdit: canEdit,
    keyPrefix: keyPrefix,
    saveVault: saveVault,
    saveVaultChoices: saveVaultChoices,
    onShowHistory: onShowHistory,
    connectionSources: connectionSources,
  ),
);

class HostEditorPanel extends StatefulWidget {
  const HostEditorPanel({
    super.key,
    required this.groups,
    required this.hosts,
    this.existing,
    this.initialDraft,
    this.submitLabel,
    this.onSaveAndConnect,
    this.initialProtocol = HostProtocol.ssh,
    this.initialCredential,
    this.keychain = const [],
    this.onValidate,
    this.canEdit = true,
    this.keyPrefix = 'host_editor',
    this.rdpFeaturesForTesting,
    this.saveVault,
    this.saveVaultChoices = const [],
    this.onShowHistory,
    this.connectionSources,
  });

  /// Opens the version history of the [existing] Host (null hides the
  /// button: a new Host, or no history on this workspace).
  final VoidCallback? onShowHistory;

  /// The Connection Source choices of an account workspace (design §13.2);
  /// null hides the field (local profiles).
  final ConnectionSourceOptions? connectionSources;

  /// For a NEW Host: the Vault to save into, chosen from [saveVaultChoices]
  /// (shown only when there is more than one). The caller reads the value
  /// after the editor returns.
  final ValueNotifier<String>? saveVault;
  final List<HostSaveVaultChoice> saveVaultChoices;
  final List<GroupRecord> groups;
  final List<HostRecord> hosts;

  /// The credential the Host currently resolves to (its own inline sign-in,
  /// a referenced Keychain item, or the group default).
  final CredentialRecord? initialCredential;

  /// Keychain items the Host may reference instead of its own sign-in.
  final List<HostKeychainChoice> keychain;
  final String? Function(HostRecord)? onValidate;
  final bool canEdit;
  final String keyPrefix;
  final HostRecord? existing;
  final HostRecord? initialDraft;
  final String? submitLabel;

  /// Signals the requested action after validation. The caller connects
  /// only after persistence, using the actual saved ID and protocol.
  final VoidCallback? onSaveAndConnect;
  final HostProtocol initialProtocol;

  /// Replaces the installed engine's capabilities in widget tests.
  @visibleForTesting
  final RdpFeatures? rdpFeaturesForTesting;

  @override
  State<HostEditorPanel> createState() => _HostEditorPanelState();
}

/// The fields of one protocol of the Host being edited (one endpoint, see
/// docs/MULTI-PROTOCOL-HOSTS.md). The shared fields (name, address, group,
/// tags, Jump Host, connection source) live in the editor state itself.
class _EndpointForm {
  _EndpointForm({
    required this.protocol,
    required this.original,
    required String port,
    required String username,
    required String password,
    required String privateKey,
    required String passphrase,
    required String certificate,
    required String rdpFingerprint,
    required this.kind,
    required this.source,
  }) : initialProtocol = protocol,
       initialKind = kind,
       initialSource = source,
       port = TextEditingController(text: port),
       username = TextEditingController(text: username),
       password = TextEditingController(text: password),
       privateKey = TextEditingController(text: privateKey),
       passphrase = TextEditingController(text: passphrase),
       certificate = TextEditingController(text: certificate),
       rdpFingerprint = TextEditingController(text: rdpFingerprint) {
    _initialTexts = [for (final c in controllers) c.text];
  }

  /// Changes only while it is the Host's only protocol (the Protocol field).
  HostProtocol protocol;
  final HostProtocol initialProtocol;

  /// The saved endpoint this form started from; null for a new protocol.
  final HostEndpoint? original;
  final TextEditingController port;
  final TextEditingController username;
  final TextEditingController password;
  final TextEditingController privateKey;
  final TextEditingController passphrase;
  final TextEditingController certificate;
  final TextEditingController rdpFingerprint;
  AuthKind kind;
  final AuthKind initialKind;

  /// Sign-in source of an SSH endpoint: own, inherited or a Keychain item.
  String source;
  final String initialSource;
  bool editingPrivateKey = false;
  late final List<String> _initialTexts;

  List<TextEditingController> get controllers => [
    port,
    username,
    password,
    privateKey,
    passphrase,
    certificate,
    rdpFingerprint,
  ];

  bool get dirty {
    if (protocol != initialProtocol ||
        kind != initialKind ||
        source != initialSource) {
      return true;
    }
    final now = controllers;
    for (var i = 0; i < now.length; i++) {
      if (now[i].text != _initialTexts[i]) return true;
    }
    return false;
  }

  void dispose() {
    for (final controller in controllers) {
      controller.dispose();
    }
  }
}

class _HostEditorPanelState extends State<HostEditorPanel> {
  late final TextEditingController _name;
  late final TextEditingController _address;
  late final TextEditingController _tags;

  /// One form per protocol the Host offers, in [HostProtocol] order.
  final _forms = <_EndpointForm>[];

  /// Forms of removed protocols, disposed with the editor (a field of one
  /// may still be in the tree for the frame it is removed in).
  final _retiredForms = <_EndpointForm>[];

  /// The protocol whose fields are shown.
  late _EndpointForm _form;

  /// The chosen default protocol; see [_defaultProtocol].
  HostProtocol? _defaultChoice;

  /// The Host as it was opened (canonical), or null for a new Host.
  HostRecord? _item;

  /// The protocol the editor was opened for; the resolved
  /// [HostEditorPanel.initialCredential] belongs to it.
  late final HostProtocol _openedProtocol;

  /// The protocols the Host started with, default first.
  late final List<HostProtocol> _initialProtocols;
  late String? _groupId;
  late String? _jumpHostId;
  late bool _legacySshEnabled;
  late HostConnectionSource? _connectionSource;
  late final HostConnectionSource? _initialConnectionSource;
  String? _formError;

  late RdpSettings _rdpSettings;
  late VncSettings _vncSettings;

  /// Device-local "Map local disks" choice (on by default, never synced).
  late bool _mapLocalDisks;

  late final String _initialName;
  late final String _initialAddress;
  late final String _initialTags;
  late final String? _initialGroupId;
  late final String? _initialJumpHostId;
  late final bool _initialLegacySshEnabled;
  late final RdpSettings _initialRdpSettings;
  late final VncSettings _initialVncSettings;
  bool _iosAdvancedExpanded = false;
  bool _lastKnownIosDirty = false;

  // The selected protocol's fields. Code that edits "the" port, username or
  // sign-in edits the protocol shown.
  HostProtocol get _protocol => _form.protocol;
  set _protocol(HostProtocol value) => _form.protocol = value;
  TextEditingController get _port => _form.port;
  TextEditingController get _username => _form.username;
  TextEditingController get _password => _form.password;
  TextEditingController get _privateKey => _form.privateKey;
  TextEditingController get _passphrase => _form.passphrase;
  TextEditingController get _rdpFingerprint => _form.rdpFingerprint;
  AuthKind get _kind => _form.kind;
  set _kind(AuthKind value) => _form.kind = value;

  /// Sign-in source: own inline login, inherited group default, or a
  /// referenced Keychain item. Referenced/inherited credentials are never
  /// silently copied into the Host (no relink, certificates preserved).
  String get _source => _form.source;
  set _source(String value) => _form.source = value;
  String get _initialSource => _form.initialSource;
  bool get _editingPrivateKey => _form.editingPrivateKey;
  set _editingPrivateKey(bool value) => _form.editingPrivateKey = value;

  /// More than one protocol: the editor shows protocol chips instead of the
  /// single Protocol field.
  bool get _multi => _forms.length > 1;

  HostProtocol get _defaultProtocol {
    final choice = _defaultChoice;
    if (choice != null && _forms.any((form) => form.protocol == choice)) {
      return choice;
    }
    return _forms.first.protocol;
  }

  /// The Host's protocols as they are now, default first.
  List<HostProtocol> get _protocolsInOrder {
    final primary = _defaultProtocol;
    return [
      primary,
      for (final form in _forms)
        if (form.protocol != primary) form.protocol,
    ];
  }

  bool get _showsUsername => switch (_protocol) {
    HostProtocol.telnet || HostProtocol.adb => false,
    HostProtocol.vnc => !DesktopSession.supportsDirect(_protocol),
    _ => true,
  };

  bool get _showsConnectionSource => widget.connectionSources != null;

  void _setConnectionSource(HostConnectionSource? value) => setState(() {
    _connectionSource = value;
    _lastKnownIosDirty = _hasIosUnsavedChanges();
  });

  void _iosSetState(VoidCallback fn) => setState(fn);

  /// A form for [protocol], filled from [endpoint] (the saved one, when the
  /// Host has it). [primary] is the protocol the editor was opened for: the
  /// resolved [HostEditorPanel.initialCredential] belongs to it.
  _EndpointForm _formFor(
    HostProtocol protocol,
    HostEndpoint? endpoint, {
    required bool primary,
  }) {
    final credential = primary ? widget.initialCredential : null;
    final referenceId = endpoint?.credentialId;
    final source = endpoint?.login != null
        ? _sourceOwn
        : referenceId != null
        ? _sourceKeychain(referenceId)
        : credential != null && endpoint != null
        ? _sourceInherit
        : _sourceOwn;
    var username = endpoint?.username ?? '';
    if (username.isEmpty) username = credential?.username ?? '';
    final form = _EndpointForm(
      protocol: protocol,
      original: endpoint,
      port: '${endpoint?.port ?? protocol.defaultPort}',
      username: username,
      // Only the Host's own login is shown in its fields.
      password: endpoint?.login?.password ?? '',
      privateKey: endpoint?.login?.privateKey ?? '',
      passphrase: endpoint?.login?.passphrase ?? '',
      certificate: endpoint?.login?.certificate ?? '',
      rdpFingerprint: endpoint?.rdpCertificateSha256 ?? '',
      kind:
          endpoint?.login?.kind ??
          credential?.kind ??
          endpoint?.authKind ??
          AuthKind.password,
      source: source,
    );
    for (final controller in form.controllers) {
      controller.addListener(_syncIosDirtyFlag);
    }
    return form;
  }

  @override
  void initState() {
    super.initState();
    // A view for one protocol opens on that protocol; the Host is edited
    // whole (canonical).
    final opened = widget.existing ?? widget.initialDraft;
    final item = _item = opened?.canonical;
    final shown = _openedProtocol = opened?.protocol ?? widget.initialProtocol;
    if (item == null) {
      _forms.add(_formFor(shown, null, primary: true));
    } else {
      _defaultChoice = item.defaultProtocol;
      for (final protocol in HostProtocol.values) {
        final endpoint = item.endpointFor(protocol);
        if (endpoint == null) continue;
        _forms.add(_formFor(protocol, endpoint, primary: protocol == shown));
      }
    }
    _form = _forms.firstWhere(
      (form) => form.protocol == shown,
      orElse: () => _forms.first,
    );
    _initialProtocols = _protocolsInOrder;
    _connectionSource = _initialConnectionSource = item?.connectionSource;
    _rdpSettings = item == null ? RdpSettings.defaults : RdpSettings.of(item);
    _vncSettings = item == null ? VncSettings.defaults : VncSettings.of(item);
    _mapLocalDisks = RdpLocalDrivesController.instance.enabled(
      widget.existing?.id,
    );
    _name = TextEditingController(text: item?.name ?? '');
    _address = TextEditingController(text: item?.address ?? '');
    _tags = TextEditingController(text: item?.tags.join(', ') ?? '');
    _groupId = item?.groupId;
    _jumpHostId = item?.jumpHostId;
    _legacySshEnabled =
        widget.existing?.legacySshEnabled ?? item?.legacySshPreference ?? false;

    _initialName = _name.text;
    _initialAddress = _address.text;
    _initialTags = _tags.text;
    _initialGroupId = _groupId;
    _initialJumpHostId = _jumpHostId;
    _initialLegacySshEnabled = _legacySshEnabled;
    _initialRdpSettings = _rdpSettings;
    _initialVncSettings = _vncSettings;
    _iosAdvancedExpanded =
        _jumpHostId != null ||
        (_protocol == HostProtocol.ssh && _legacySshEnabled) ||
        _tags.text.trim().isNotEmpty ||
        _protocol == HostProtocol.rdp ||
        _protocol == HostProtocol.vnc;
    for (final c in [_name, _address, _tags]) {
      c.addListener(_syncIosDirtyFlag);
    }
  }

  void _syncIosDirtyFlag() {
    if (!mounted) return;
    final dirty = _hasIosUnsavedChanges();
    if (dirty != _lastKnownIosDirty) {
      setState(() => _lastKnownIosDirty = dirty);
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _address, _tags]) {
      c.removeListener(_syncIosDirtyFlag);
    }
    for (final form in [..._forms, ..._retiredForms]) {
      for (final c in form.controllers) {
        c.removeListener(_syncIosDirtyFlag);
      }
      form.dispose();
    }
    _name.dispose();
    _address.dispose();
    _tags.dispose();
    super.dispose();
  }

  /// Shows [protocol]'s fields.
  void _selectProtocol(HostProtocol protocol) {
    final form = _forms.where((f) => f.protocol == protocol).firstOrNull;
    if (form == null || identical(form, _form)) return;
    setState(() {
      _form = form;
      _formError = null;
    });
  }

  /// Adds [protocol] (its saved fields when the Host had it) and shows it.
  void _addProtocol(HostProtocol protocol) {
    if (_forms.any((form) => form.protocol == protocol)) return;
    // The single protocol becomes the default explicitly: adding never
    // changes what a plain click opens.
    _defaultChoice = _defaultProtocol;
    final form = _formFor(
      protocol,
      _item?.endpointFor(protocol),
      primary: protocol == _openedProtocol,
    );
    setState(() {
      _forms
        ..add(form)
        ..sort((a, b) => a.protocol.index.compareTo(b.protocol.index));
      _form = form;
      _formError = null;
      _lastKnownIosDirty = _hasIosUnsavedChanges();
    });
  }

  /// Removes the protocol shown; the Host keeps at least one. Removing the
  /// default makes the first remaining protocol the default.
  void _removeShownProtocol() {
    if (!_multi) return;
    final removed = _form;
    setState(() {
      _forms.remove(removed);
      _retiredForms.add(removed);
      if (_defaultChoice == removed.protocol) _defaultChoice = null;
      final primary = _defaultProtocol;
      _defaultChoice = primary;
      _form = _forms.firstWhere((form) => form.protocol == primary);
      _formError = null;
      _lastKnownIosDirty = _hasIosUnsavedChanges();
    });
  }

  void _makeShownProtocolDefault() => setState(() {
    _defaultChoice = _protocol;
    _lastKnownIosDirty = _hasIosUnsavedChanges();
  });

  /// The single protocol changes (the Protocol field of a one-protocol Host).
  void _changeSingleProtocol(HostProtocol value) {
    if (_multi || value == _protocol) return;
    if (_port.text == '${_protocol.defaultPort}') {
      _port.text = '${value.defaultPort}';
    }
    _protocol = value;
    _defaultChoice = value;
    if (value != HostProtocol.ssh) {
      _kind = AuthKind.password;
      if (value == HostProtocol.telnet) _jumpHostId = null;
    }
  }

  List<HostProtocol> get _missingProtocols => [
    for (final protocol in HostProtocol.values)
      if (!_forms.any((form) => form.protocol == protocol)) protocol,
  ];

  @override
  Widget build(BuildContext context) {
    if (isIosPhone(context)) return _buildIos(context);
    final canEdit = widget.canEdit;
    final eligibleJumpHosts = jumpHostCandidates(
      widget.hosts,
      targetId: widget.existing?.id,
    );
    final density = AppDensity.of(context);
    // A floating label stands half above its field, so the gap has to hold it
    // and still part it from the helper text of the field before.
    final fieldGap = SizedBox(height: density.space6);
    return Dialog(
      insetPadding: EdgeInsets.zero,
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: density.dialogMd + density.space7,
        height: double.infinity,
        child: Padding(
          padding: density.dialogPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.existing == null
                          ? context.l10n.addAHost
                          : context.l10n.editHost,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (widget.existing != null && widget.onShowHistory != null)
                    IconButton(
                      key: ValueKey('${widget.keyPrefix}_history'),
                      tooltip: context.l10n.recordHistoryTitle,
                      onPressed: widget.onShowHistory,
                      icon: const Icon(Icons.history_rounded),
                    ),
                  IconButton(
                    tooltip: context.l10n.close,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              SizedBox(height: density.space5),
              Expanded(
                child: SizedBox(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.existing == null &&
                            widget.saveVault != null &&
                            widget.saveVaultChoices.length > 1) ...[
                          DropdownButtonFormField<String>(
                            borderRadius: dropdownRadius(context),
                            isExpanded: true,
                            key: ValueKey('${widget.keyPrefix}_save_vault'),
                            initialValue: widget.saveVault!.value,
                            decoration: InputDecoration(
                              labelText: context.l10n.teamVaultSaveTo,
                            ),
                            items: [
                              for (final choice in widget.saveVaultChoices)
                                DropdownMenuItem(
                                  value: choice.id,
                                  child: Row(
                                    children: [
                                      Icon(choice.icon, size: 18),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          choice.label,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                widget.saveVault!.value = value;
                              }
                            },
                          ),
                          SizedBox(height: density.space4),
                        ],
                        ..._fields(
                          context,
                          canEdit: canEdit,
                          fieldGap: fieldGap,
                          eligibleJumpHosts: eligibleJumpHosts,
                        ),
                        if (_formError != null)
                          Padding(
                            padding: EdgeInsets.only(top: density.space5),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                _formError!,
                                style: TextStyle(color: context.palette.red),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(height: density.space5),
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(context.l10n.cancel2),
                  ),
                  if (canEdit &&
                      widget.onSaveAndConnect != null &&
                      widget.submitLabel == null &&
                      isIosWorkspace(context))
                    _saveAndConnectButton(),
                  FilledButton(
                    key: ValueKey('${widget.keyPrefix}_save'),
                    onPressed: canEdit ? _save : null,
                    child: Text(
                      widget.submitLabel ?? context.l10n.saveEncryptedHost,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The editor's fields. A one-protocol Host looks as it always did, with a
  /// "+" beside the Protocol field; a Host with several protocols shows the
  /// shared fields first, then one chip per protocol and the fields of the
  /// chip selected.
  List<Widget> _fields(
    BuildContext context, {
    required bool canEdit,
    required Widget fieldGap,
    required List<HostRecord> eligibleJumpHosts,
  }) {
    final l10n = context.l10n;
    final prefix = widget.keyPrefix;
    final connectionSource = [
      if (widget.connectionSources case final sources?) ...[
        ConnectionSourceField(
          fieldKey: ValueKey('${prefix}_connection_source'),
          options: sources,
          protocol: _defaultProtocol,
          value: _connectionSource,
          initialValue: _initialConnectionSource,
          enabled: canEdit,
          onChanged: _setConnectionSource,
        ),
        fieldGap,
      ],
    ];
    final name = _field(
      _name,
      l10n.displayName,
      id: 'name',
      icon: Icons.computer_rounded,
    );
    final address = _field(
      _address,
      l10n.hostnameOrIp,
      id: 'address',
      icon: Icons.language_rounded,
    );
    // Beside another field the port keeps a quarter of the row, too narrow
    // for its label on a small phone or with large text. No LayoutBuilder:
    // the editor also sits in dialogs that ask for intrinsic sizes.
    final stacked =
        MediaQuery.sizeOf(context).width <
        MediaQuery.textScalerOf(context).scale(360);
    final port = _field(
      _port,
      l10n.port2,
      id: 'port',
      keyboard: TextInputType.number,
    );
    final username = _field(
      _username,
      _protocol == HostProtocol.ssh ? l10n.sshUsername : l10n.usernameOptional,
      id: 'username',
      icon: Icons.person_outline,
    );
    final tags = TextField(
      textAlignVertical: TextAlignVertical.center,
      key: ValueKey('${prefix}_tags'),
      controller: _tags,
      decoration: InputDecoration(
        labelText: l10n.tags,
        prefixIcon: const Icon(Icons.sell_outlined),
      ),
    );
    final groups = [
      if (_groupId != null || widget.groups.isNotEmpty) ...[
        fieldGap,
        _groupField(context, canEdit),
      ],
    ];
    final legacySsh = [
      if (_protocol == HostProtocol.ssh)
        appSwitchListTile(
          context,
          key: ValueKey('${prefix}_legacy_ssh'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.legacySshCompatibility),
          subtitle: Text(l10n.legacySshCompatibilityHelp),
          value: _legacySshEnabled,
          onChanged: canEdit
              ? (value) => setState(() => _legacySshEnabled = value)
              : null,
        ),
    ];
    if (!_multi) {
      return [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<HostProtocol>(
              borderRadius: dropdownRadius(context),
              isExpanded: true,
              key: ValueKey('${prefix}_protocol'),
              initialValue: _protocol,
              decoration: InputDecoration(labelText: l10n.protocol),
              items: HostProtocol.values
                  .map((p) => DropdownMenuItem(value: p, child: Text(p.label)))
                  .toList(),
              onChanged: canEdit
                  ? (value) => setState(() {
                      if (value != null) _changeSingleProtocol(value);
                    })
                  : null,
            ),
            if (canEdit)
              Align(
                alignment: Alignment.centerLeft,
                child: _addProtocolButton(context),
              ),
          ],
        ),
        fieldGap,
        ...connectionSource,
        name,
        fieldGap,
        if (stacked) ...[
          address,
          fieldGap,
          port,
        ] else
          Row(
            children: [
              Expanded(flex: 3, child: address),
              const SizedBox(width: 10),
              Expanded(child: port),
            ],
          ),
        fieldGap,
        if (_showsUsername) ...[username, fieldGap],
        tags,
        fieldGap,
        ..._endpointFields(context, canEdit: canEdit, fieldGap: fieldGap),
        if (_protocol != HostProtocol.telnet) _jumpHostField(eligibleJumpHosts),
        ...legacySsh,
        ...groups,
      ];
    }
    return [
      ...connectionSource,
      name,
      fieldGap,
      address,
      fieldGap,
      tags,
      if (_forms.any((form) => form.protocol != HostProtocol.telnet)) ...[
        fieldGap,
        _jumpHostField(eligibleJumpHosts),
      ],
      ...groups,
      fieldGap,
      _protocolChips(context, canEdit: canEdit),
      fieldGap,
      // A fresh subtree per protocol: no field keeps another protocol's
      // editing state.
      KeyedSubtree(
        key: ObjectKey(_form),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stacked && _showsUsername) ...[
              username,
              fieldGap,
              port,
            ] else
              Row(
                children: [
                  if (_showsUsername) ...[
                    Expanded(flex: 3, child: username),
                    const SizedBox(width: 10),
                  ],
                  Expanded(child: port),
                ],
              ),
            fieldGap,
            ..._endpointFields(context, canEdit: canEdit, fieldGap: fieldGap),
            ...legacySsh,
          ],
        ),
      ),
    ];
  }

  /// A visible label also makes adding a protocol discoverable without hover.
  Widget _addProtocolButton(BuildContext context) {
    final missing = _missingProtocols;
    final prefix = widget.keyPrefix;
    return PopupMenuButton<HostProtocol>(
      key: ValueKey('${prefix}_add_protocol'),
      tooltip: context.l10n.mpUiAddProtocol,
      enabled: missing.isNotEmpty,
      popUpAnimationStyle: AppMotion.menuStyle(context),
      onSelected: _addProtocol,
      itemBuilder: (context) => [
        for (final protocol in missing)
          appMenuItem(
            context,
            key: ValueKey('${prefix}_add_protocol_${protocol.name}'),
            value: protocol,
            child: Text(protocol.label),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.add_rounded, size: 20),
            const SizedBox(width: 6),
            Flexible(child: Text(context.l10n.mpUiAddProtocol)),
          ],
        ),
      ),
    );
  }

  /// One chip per protocol (default first and marked), "+", and the shown
  /// protocol's "Make default" / "Remove".
  Widget _protocolChips(BuildContext context, {required bool canEdit}) {
    final l10n = context.l10n;
    final palette = context.palette;
    final prefix = widget.keyPrefix;
    final primary = _defaultProtocol;
    return Column(
      key: ValueKey('${prefix}_protocols'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.mpUiProtocols,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: palette.muted),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final protocol in _protocolsInOrder)
              ChoiceChip(
                key: ValueKey('${prefix}_protocol_chip_${protocol.name}'),
                label: Text(
                  protocol == primary
                      ? '${protocol.label} · ${l10n.mpUiDefaultMark}'
                      : protocol.label,
                ),
                selected: _protocol == protocol,
                onSelected: (_) => _selectProtocol(protocol),
              ),
            if (canEdit && _missingProtocols.isNotEmpty)
              _addProtocolButton(context),
          ],
        ),
        if (canEdit)
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 4,
            children: [
              if (_protocol != primary)
                TextButton.icon(
                  key: ValueKey('${prefix}_make_default'),
                  onPressed: _makeShownProtocolDefault,
                  icon: const Icon(Icons.star_outline_rounded, size: 18),
                  label: Text(l10n.mpUiMakeDefault),
                ),
              TextButton.icon(
                key: ValueKey('${prefix}_remove_protocol'),
                onPressed: _removeShownProtocol,
                style: TextButton.styleFrom(foregroundColor: palette.red),
                icon: const Icon(Icons.remove_circle_outline, size: 18),
                label: Text(l10n.mpUiRemoveProtocol(_protocol.label)),
              ),
            ],
          ),
      ],
    );
  }

  /// The shown protocol's own settings and sign-in.
  List<Widget> _endpointFields(
    BuildContext context, {
    required bool canEdit,
    required Widget fieldGap,
  }) {
    final l10n = context.l10n;
    final prefix = widget.keyPrefix;
    final density = AppDensity.of(context);
    return [
      if (_protocol == HostProtocol.rdp) ...[
        TextField(
          key: ValueKey('${prefix}_rdp_fingerprint'),
          controller: _rdpFingerprint,
          decoration: InputDecoration(
            labelText: l10n.rdpCertificateSha256Optional,
          ),
        ),
        fieldGap,
        RdpSettingsEditor(
          keyPrefix: prefix,
          initial: _rdpSettings,
          unreadable:
              widget.existing != null &&
              RdpSettings.unreadable(widget.existing!),
          features: widget.rdpFeaturesForTesting ?? rdpEngineFeatures(),
          pickFolder: pickRdpRedirectFolder,
          pickDisk: rdpDiskPickerAvailable ? pickRdpRedirectDisk : null,
          onChanged: (value) => _rdpSettings = value,
          localVolumes: RdpLocalDrivesController.instance.source,
          localDrives: RdpLocalDrivesController.instance,
          mapLocalDisks: _mapLocalDisks,
          onMapLocalDisksChanged: _setMapLocalDisks,
          permissions: RdpConnectPermissions.instance.broker,
        ),
        fieldGap,
      ],
      if (_protocol == HostProtocol.vnc) ...[
        VncSettingsEditor(
          keyPrefix: prefix,
          initial: _vncSettings,
          onChanged: (value) => _vncSettings = value,
        ),
        fieldGap,
      ],
      if (_protocol == HostProtocol.ssh &&
          (widget.keychain.isNotEmpty || _initialSource != _sourceOwn)) ...[
        DropdownButtonFormField<String>(
          borderRadius: dropdownRadius(context),
          key: ValueKey('${prefix}_sign_in_source'),
          initialValue: _source,
          isExpanded: true,
          decoration: InputDecoration(labelText: l10n.r7NavSignInSource),
          items: _sourceItems(context),
          onChanged: canEdit
              ? (value) => setState(() => _selectSource(value!))
              : null,
        ),
        if (_source != _sourceOwn)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _source == _sourceInherit
                  ? l10n.r7NavSignInInheritedNote
                  : l10n.r7NavSignInKeychainNote,
              key: ValueKey('${prefix}_sign_in_note'),
              style: const TextStyle(fontSize: 12),
            ),
          ),
        const SizedBox(height: 11),
      ],
      if (_protocol == HostProtocol.ssh && _source == _sourceOwn)
        DropdownButtonFormField<AuthKind>(
          borderRadius: dropdownRadius(context),
          isExpanded: true,
          key: ValueKey('${prefix}_kind'),
          initialValue: _kind,
          decoration: InputDecoration(labelText: l10n.authentication),
          items: [
            DropdownMenuItem(
              value: AuthKind.password,
              child: Text(l10n.password),
            ),
            DropdownMenuItem(
              value: AuthKind.privateKey,
              child: Text(l10n.privateKey),
            ),
          ],
          onChanged: canEdit ? (value) => setState(() => _kind = value!) : null,
        ),
      fieldGap,
      if (_protocol == HostProtocol.adb)
        Text(
          l10n.adbAuthorizationHint,
          key: const ValueKey('adb_authorization_hint'),
        )
      else if (_protocol == HostProtocol.telnet)
        const TelnetPlaintextNotice()
      else if (_protocol == HostProtocol.ssh && _source != _sourceOwn)
        const SizedBox.shrink()
      else if (_kind == AuthKind.password)
        _secretField(
          _password,
          _protocol == HostProtocol.ssh
              ? l10n.sshPasswordLabel
              : l10n.passwordOptionalLabel,
          'host_login_password',
        )
      else ...[
        _secretField(_privateKey, l10n.sshPrivateKey, 'host_login_private_key'),
        if (canEdit) _importKeyButton(),
        fieldGap,
        _secretField(
          _passphrase,
          l10n.keyPassphraseOptional,
          'host_login_passphrase',
        ),
        if (canEdit) ...[
          fieldGap,
          KeychainCertificateField(controller: _form.certificate),
        ],
      ],
      if (_signInHint(l10n) case final hint?) ...[
        SizedBox(height: density.space3),
        Text(hint, style: const TextStyle(fontSize: 12)),
      ],
      fieldGap,
    ];
  }

  /// What a remote desktop sign-in passes through; SSH and Telnet need no
  /// note (Telnet carries its own warning block).
  String? _signInHint(AppLocalizations l10n) =>
      _protocol.isTerminal || _protocol == HostProtocol.adb
      ? null
      // Direct desktops (Android VNC/RDP, Windows) have no gateway; the
      // gateway notice stays for web and gateway-routed clients.
      : _jumpHostId != null
      ? (kIsWeb ? l10n.desktopJumpNativeRequired : null)
      : DesktopSession.supportsDirect(_protocol)
      ? l10n.directDesktopSignInHint
      : l10n.signInDetailsAreStoredEncrypted;

  Widget _groupField(BuildContext context, bool canEdit) {
    final l10n = context.l10n;
    final unavailable =
        _groupId != null && !widget.groups.any((group) => group.id == _groupId);
    return DropdownButtonFormField<String?>(
      borderRadius: dropdownRadius(context),
      isExpanded: true,
      key: ValueKey('${widget.keyPrefix}_group'),
      initialValue: _groupId,
      decoration: InputDecoration(
        labelText: l10n.group,
        helperText: unavailable ? l10n.thisSavedGroupIsUnavailableChoose : null,
      ),
      items: [
        DropdownMenuItem<String?>(value: null, child: Text(l10n.noGroup)),
        if (unavailable)
          DropdownMenuItem<String?>(
            value: _groupId,
            enabled: false,
            child: Text(l10n.unavailableGroup),
          ),
        ...widget.groups.map(
          (group) => DropdownMenuItem(value: group.id, child: Text(group.name)),
        ),
      ],
      onChanged: canEdit ? (value) => setState(() => _groupId = value) : null,
    );
  }

  Widget _jumpHostField(List<HostRecord> eligible) {
    final l10n = context.l10n;
    final selected = eligible
        .where((host) => host.id == _jumpHostId)
        .firstOrNull;
    final unavailable = _jumpHostId != null && selected == null;
    final fallback = unavailable
        ? l10n.unavailableJumpHost
        : l10n.directConnection;
    final prefix = '${widget.keyPrefix}_jump_host';
    Future<void> choose() async {
      final choice = await showJumpHostPicker(
        context,
        keyPrefix: prefix,
        candidates: eligible,
        selectedId: _jumpHostId,
        groups: widget.groups,
      );
      if (!mounted || !widget.canEdit || choice == null) return;
      setState(() {
        _jumpHostId = choice.jumpHostId;
        _lastKnownIosDirty = _hasIosUnsavedChanges();
      });
    }

    if (isIosPhone(context)) {
      return IosListRow(
        key: ValueKey(prefix),
        title: Text(l10n.jumpHost),
        value: selected?.name ?? fallback,
        enabled: widget.canEdit,
        accessory: IosRowAccessory.chevron,
        onTap: widget.canEdit ? choose : null,
      );
    }
    final label = selected == null
        ? fallback
        : '${selected.name} · ${selected.endpoint}';
    final hint = unavailable ? l10n.thisSavedJumpHostIsUnavailable : null;
    return Semantics(
      key: ValueKey(prefix),
      button: true,
      enabled: widget.canEdit,
      label: l10n.jumpHost,
      value: label,
      hint: hint,
      excludeSemantics: true,
      onTap: widget.canEdit ? choose : null,
      child: InkWell(
        onTap: widget.canEdit ? choose : null,
        // The ink takes the filled well's shape.
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
        child: InputDecorator(
          textAlignVertical: TextAlignVertical.center,
          decoration: InputDecoration(
            enabled: widget.canEdit,
            labelText: l10n.jumpHost,
            helperText: hint,
            suffixIcon: const Icon(Icons.arrow_drop_down),
          ),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }

  List<DropdownMenuItem<String>> _sourceItems(BuildContext context) {
    final l10n = context.l10n;
    final items = <String, String>{
      _sourceOwn: l10n.r7NavSignInOwn,
      if (_initialSource == _sourceInherit)
        _sourceInherit: l10n.r7NavSignInInherited,
      for (final choice in widget.keychain)
        _sourceKeychain(choice.id): l10n.r7NavSignInKeychainItem(choice.label),
    };
    if (_initialSource.startsWith('k:') && !items.containsKey(_initialSource)) {
      items[_initialSource] = l10n.r7NavSignInKeychainItem(
        widget.initialCredential?.name ?? l10n.r7NavKeychain,
      );
    }
    return [
      for (final entry in items.entries)
        DropdownMenuItem(
          value: entry.key,
          child: Text(entry.value, overflow: TextOverflow.ellipsis),
        ),
    ];
  }

  void _selectSource(String value) {
    _source = value;
    if (value == _sourceOwn &&
        _password.text.isEmpty &&
        _privateKey.text.isEmpty) {
      // Explicit user choice: start the Host's own sign-in from the
      // credential it used so far, including its user certificate. The
      // resolved credential belongs to the protocol the editor opened on.
      final credential = _protocol == _openedProtocol
          ? widget.initialCredential
          : null;
      if (credential != null) {
        _kind = credential.kind;
        _password.text = credential.secret ?? '';
        _privateKey.text = credential.privateKey ?? '';
        _passphrase.text = credential.passphrase ?? '';
        _form.certificate.text = credential.certificate ?? '';
      }
    }
  }

  Widget _secretField(
    TextEditingController controller,
    String label,
    String key,
  ) {
    if (key == 'host_login_private_key') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_editingPrivateKey)
            TextField(
              key: ValueKey(
                '${widget.keyPrefix}_${key == 'host_login_password'
                    ? 'password'
                    : key == 'host_login_private_key'
                    ? 'private_key'
                    : 'passphrase'}',
              ),
              controller: controller,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: InputDecoration(labelText: label),
            )
          else
            InputDecorator(
              decoration: InputDecoration(labelText: label),
              child: Text(
                controller.text.isEmpty
                    ? context.l10n.noKeyEntered
                    : '••••••••',
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () =>
                  setState(() => _editingPrivateKey = !_editingPrivateKey),
              icon: Icon(
                _editingPrivateKey
                    ? Icons.visibility_off_outlined
                    : Icons.edit_outlined,
                size: 16,
              ),
              label: Text(
                _editingPrivateKey
                    ? context.l10n.hidePrivateKey
                    : context.l10n.editPrivateKey,
              ),
            ),
          ),
        ],
      );
    }
    // The field holds the Host's saved sign-in (see initState), so the eye
    // button shows the stored password again. A read-only Vault member can
    // show it too: this panel already shows them the private key, and they
    // hold the same decrypted record to connect with.
    return PasswordField(
      fieldKey: ValueKey(
        '${widget.keyPrefix}_${key == 'host_login_password'
            ? 'password'
            : key == 'host_login_private_key'
            ? 'private_key'
            : 'passphrase'}',
      ),
      controller: controller,
      decoration: InputDecoration(labelText: label),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    // Stable widget identity; never derived from the (localized) label.
    required String id,
    IconData? icon,
    TextInputType? keyboard,
  }) => TextField(
    textAlignVertical: icon == null ? null : TextAlignVertical.center,
    key: ValueKey('${widget.keyPrefix}_$id'),
    controller: controller,
    keyboardType: keyboard,
    decoration: InputDecoration(
      labelText: label,
      prefixIcon: icon == null ? null : Icon(icon),
    ),
  );

  /// A saved Host applies the device-local choice at once, even where the
  /// Host itself is read-only; a new Host keeps it until it is saved.
  void _setMapLocalDisks(bool value) {
    _mapLocalDisks = value;
    final id = widget.existing?.id;
    if (id != null) {
      unawaited(RdpLocalDrivesController.instance.setEnabled(id, value));
    }
  }

  /// The saved Host's manifest. A Host without RDP or VNC drops their
  /// settings. Settings the user left untouched on a saved Host keep their
  /// stored entry exactly, so opening and saving the editor is not a change
  /// to them (and an entry a newer client wrote, which this version shows as
  /// defaults, survives).
  Map<String, Object?>? _manifestForSave(Set<HostProtocol> protocols) {
    final existing = widget.existing;
    var manifest = existing?.manifest;
    final hasRdp = protocols.contains(HostProtocol.rdp);
    final rdp = hasRdp ? _rdpSettings : RdpSettings.defaults;
    if (existing == null || !hasRdp || rdp != _initialRdpSettings) {
      manifest = rdp.applyTo(manifest);
    }
    final hasVnc = protocols.contains(HostProtocol.vnc);
    final vnc = hasVnc ? _vncSettings : VncSettings.defaults;
    if (existing == null || !hasVnc || vnc != _initialVncSettings) {
      manifest = vnc.applyTo(manifest);
    }
    return manifest;
  }

  /// Writes the chosen Connection Source (design §13.1). An untouched
  /// source on unchanged protocols keeps its stored keys exactly, so
  /// opening and saving the editor is not a change to it.
  HostRecord _withConnectionSource(HostRecord host) {
    if (!_showsConnectionSource) return host;
    if (widget.existing != null &&
        _connectionSource == _initialConnectionSource &&
        listEquals(_protocolsInOrder, _initialProtocols)) {
      return host;
    }
    return HostConnectionSource.write(host, _connectionSource);
  }

  /// One protocol's endpoint from its form.
  HostEndpoint _endpointOf(_EndpointForm form) {
    final protocol = form.protocol;
    final original = form.original;
    final ownSignIn =
        !(protocol == HostProtocol.ssh && form.source != _sourceOwn);
    final kind = form.kind;
    final username = switch (protocol) {
      HostProtocol.telnet || HostProtocol.adb => '',
      // Preserve a username supplied for this VNC host for gateway
      // connections where the field is hidden.
      HostProtocol.vnc when DesktopSession.supportsDirect(protocol) =>
        original?.protocol == HostProtocol.vnc ? original!.username : '',
      _ => form.username.text.trim(),
    };
    final fingerprint = form.rdpFingerprint.text.trim();
    return HostEndpoint(
      protocol: protocol,
      port: int.tryParse(form.port.text.trim()) ?? 0,
      username: username,
      credentialId: protocol == HostProtocol.ssh && form.source.startsWith('k:')
          ? form.source.substring(2)
          : null,
      login:
          !protocol.acceptsLogin ||
              !ownSignIn ||
              (kind == AuthKind.password
                  ? form.password.text.isEmpty
                  : form.privateKey.text.isEmpty)
          ? null
          : HostLogin(
              kind: kind,
              password: kind == AuthKind.password ? form.password.text : null,
              privateKey: kind == AuthKind.privateKey
                  ? form.privateKey.text
                  : null,
              certificate:
                  kind == AuthKind.privateKey &&
                      form.certificate.text.trim().isNotEmpty
                  ? form.certificate.text.trim()
                  : null,
              passphrase:
                  kind == AuthKind.privateKey && form.passphrase.text.isNotEmpty
                  ? form.passphrase.text
                  : null,
            ),
      authKind: ownSignIn ? kind : original?.authKind ?? kind,
      rdpCertificateSha256:
          protocol == HostProtocol.rdp && fingerprint.isNotEmpty
          ? fingerprint.replaceAll(':', '').toLowerCase()
          : null,
      portForwardProfiles:
          protocol == HostProtocol.ssh && original?.protocol == HostProtocol.ssh
          ? original!.portForwardProfiles
          : const [],
    );
  }

  /// The Host to save, canonical: the default endpoint at the top level and
  /// every other protocol in its endpoints.
  HostRecord _buildHost() {
    final primaryProtocol = _defaultProtocol;
    final endpoints = [for (final form in _forms) _endpointOf(form)];
    final primary = endpoints.firstWhere((e) => e.protocol == primaryProtocol);
    final existing = widget.existing;
    var host = HostRecord(
      id: existing?.id ?? _uuid.v4(),
      name: _name.text.trim(),
      address: _address.text.trim(),
      port: primary.port,
      protocol: primary.protocol,
      rdpCertificateSha256: primary.rdpCertificateSha256,
      username: primary.username,
      groupId: _groupId,
      credentialId: primary.credentialId,
      login: primary.login,
      jumpHostId: _jumpHostId,
      authKind: primary.authKind,
      color: existing?.color ?? 0,
      tags: parseHostTags(_tags.text),
      portForwardProfiles: primary.portForwardProfiles,
      isFavorite: existing?.isFavorite ?? false,
      lastConnected: existing?.lastConnected,
      revisionId: existing?.revisionId,
      baseRevisionId: existing?.baseRevisionId,
      online: existing?.online ?? false,
      manifest: _manifestForSave({for (final e in endpoints) e.protocol}),
    );
    for (final endpoint in endpoints) {
      if (endpoint.protocol != primaryProtocol) {
        host = host.withEndpoint(endpoint);
      }
    }
    return _withConnectionSource(
      host.copyWithLegacySsh(_legacySshEnabled, explicit: existing == null),
    );
  }

  /// The first problem of [host], and the protocol it belongs to when it
  /// belongs to one (a Host with several protocols names it).
  ({String issue, HostProtocol? protocol})? _validate(HostRecord host) {
    final protocols = host.protocols;
    String? settings(HostProtocol protocol) => switch (protocol) {
      HostProtocol.rdp => _rdpSettings.validate(),
      HostProtocol.vnc => _vncSettings.validate(),
      _ => null,
    };
    if (!host.isMultiProtocol) {
      final issue = settings(host.protocol) ?? host.validate();
      return issue == null ? null : (issue: issue, protocol: null);
    }
    final l10n = currentL10n;
    if (host.name.trim().isEmpty) {
      return (issue: l10n.hostNameIsRequired, protocol: null);
    }
    if (host.address.trim().isEmpty) {
      return (issue: l10n.hostAddressIsRequired, protocol: null);
    }
    for (final protocol in protocols) {
      final issue =
          settings(protocol) ??
          host
              .forProtocol(protocol)
              .copyWith(otherEndpoints: const [])
              .validate();
      if (issue != null) return (issue: issue, protocol: protocol);
    }
    final issue = host.validate();
    return issue == null ? null : (issue: issue, protocol: null);
  }

  void _showFormError(String message, {HostProtocol? protocol}) {
    setState(() {
      _formError = message;
      if (protocol != null) {
        _form = _forms.firstWhere((form) => form.protocol == protocol);
      }
    });
    // The error banner is at the top, even if the action was at the bottom.
    if (isIosPhone(context)) {
      final scroll = PrimaryScrollController.maybeOf(context);
      if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    }
  }

  Widget _saveAndConnectButton() {
    final button = TextButton(
      key: ValueKey('${widget.keyPrefix}_save_and_connect'),
      onPressed: () => _save(connect: true),
      child: Text(context.l10n.saveAndConnect),
    );
    final vault = widget.saveVault;
    if (vault == null || widget.saveVaultChoices.length < 2) return button;
    // A transfer makes a separate record in another Vault. The current
    // workspace can only open the record saved to its own Vault.
    return ValueListenableBuilder<String>(
      valueListenable: vault,
      child: button,
      builder: (_, id, child) => id == widget.saveVaultChoices.first.id
          ? child!
          : const SizedBox.shrink(),
    );
  }

  Widget _importKeyButton() {
    final form = _form;
    return KeychainKeyFileButton(
      key: ValueKey('${widget.keyPrefix}_import_private_key'),
      onLoaded: (text) {
        if (!mounted || form != _form) return;
        setState(() {
          form.privateKey.text = text;
          form.editingPrivateKey = false;
          _formError = null;
        });
      },
      onError: (message) {
        if (mounted && form == _form) _showFormError(message);
      },
    );
  }

  void _save({bool connect = false}) {
    if (!widget.canEdit) return;
    for (final form in _forms) {
      if (form.protocol != HostProtocol.ssh ||
          form.source != _sourceOwn ||
          form.kind != AuthKind.privateKey ||
          form.certificate.text.trim().isEmpty) {
        continue;
      }
      final check = checkKeychainKey(
        privateKey: form.privateKey.text,
        passphrase: form.passphrase.text.isEmpty ? null : form.passphrase.text,
        certificateText: form.certificate.text,
      );
      if (check.error case final error?) {
        _showFormError(error, protocol: form.protocol);
        return;
      }
      form.certificate.text = check.certificate!;
    }
    final host = _buildHost();
    final problem = _validate(host);
    if (problem != null) {
      final protocol = problem.protocol;
      _showFormError(
        protocol == null
            ? problem.issue
            : '${protocol.label}: ${problem.issue}',
        protocol: protocol,
      );
      return;
    }
    final referenceIssue = widget.onValidate?.call(host);
    if (referenceIssue != null) {
      _showFormError(referenceIssue);
      return;
    }
    // Device-local only. A saved Host applied a change already when the
    // switch moved; re-applying the value shown would turn mapping off for
    // good if the stored choices could not be read when the editor opened.
    if (host.supports(HostProtocol.rdp) && widget.existing == null) {
      unawaited(
        RdpLocalDrivesController.instance.setEnabled(host.id, _mapLocalDisks),
      );
    }
    if (connect) widget.onSaveAndConnect?.call();
    Navigator.pop(context, host);
  }
}
