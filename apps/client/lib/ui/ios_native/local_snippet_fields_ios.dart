part of '../local_profile_flow.dart';

class _IosParameter {
  _IosParameter([SnippetParameter? initial])
    : name = TextEditingController(text: initial?.name),
      value = TextEditingController(text: initial?.defaultValue),
      hasDefault = initial?.defaultValue != null,
      type = initial?.type ?? SnippetParameterType.text,
      credentialId = initial?.credentialId;

  final TextEditingController name;
  final TextEditingController value;
  bool hasDefault;
  SnippetParameterType type;
  String? credentialId;

  SnippetParameter get definition => type == SnippetParameterType.text
      ? SnippetParameter.text(
          name: name.text.trim(),
          defaultValue: hasDefault ? value.text : null,
        )
      : SnippetParameter.credential(
          name: name.text.trim(),
          credentialId: credentialId,
        );

  void dispose() {
    name.dispose();
    value.dispose();
  }
}

class _IosArgument {
  _IosArgument(this.reference, [String? initial])
    : literal = TextEditingController(text: initial);

  final TextEditingController literal;
  // Link to the row, not its current name or position, so a rename updates
  // every occurrence and deleting a different parameter never retargets it.
  _IosParameter? reference;
  SnippetArgument get definition => reference == null
      ? SnippetArgument.literal(literal.text)
      : SnippetArgument.reference(reference!.name.text.trim());
}

class _IosSnippetFields {
  _IosSnippetFields(SnippetRecord? initial) {
    if (initial == null) return;
    parameters.addAll(initial.parameters.map(_IosParameter.new));
    for (final argument in initial.arguments) {
      final name = argument.parameter;
      arguments.add(
        _IosArgument(
          name == null
              ? null
              : parameters.firstWhere((p) => p.name.text == name),
          argument.value,
        ),
      );
    }
  }

  final parameters = <_IosParameter>[];
  final arguments = <_IosArgument>[];
  bool dirty = false;

  void dispose() {
    for (final parameter in parameters) {
      parameter.dispose();
    }
    for (final argument in arguments) {
      argument.literal.dispose();
    }
  }
}

class _IosStructuredRows extends StatefulWidget {
  const _IosStructuredRows({required this.fields, required this.credentials});
  final _IosSnippetFields fields;
  final List<LocalCredentialSummary> credentials;

  @override
  State<_IosStructuredRows> createState() => _IosStructuredRowsState();
}

class _IosStructuredRowsState extends State<_IosStructuredRows> {
  List<_IosParameter> get _parameters => widget.fields.parameters;
  List<_IosArgument> get _arguments => widget.fields.arguments;

  void _change(VoidCallback change) => setState(() {
    widget.fields.dirty = true;
    change();
  });

  Future<void> _removeParameter(_IosParameter parameter) async {
    final referenced = _arguments
        .where((item) => item.reference == parameter)
        .toList();
    if (referenced.isNotEmpty) {
      final confirmed = await showIosDestructiveConfirm(
        context,
        action: context.l10n.delete,
        title: parameter.name.text,
        message: context._iosLocalText(
          '同时删除引用此参数的命令行参数？',
          'Also remove all command arguments that use this parameter?',
          'このパラメータを使う引数もすべて削除しますか？',
          'Удалить также все аргументы, использующие этот параметр?',
        ),
      );
      if (!confirmed || !mounted) return;
    }
    _change(() {
      _parameters.remove(parameter);
      parameter.dispose();
      for (final item in referenced) {
        _arguments.remove(item);
        item.literal.dispose();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = context._iosLocalText('文本', 'Text', 'テキスト', 'Текст');
    final defaultLabel = context._iosLocalText(
      '默认值',
      'Default value',
      '既定値',
      'По умолчанию',
    );
    final literal = context._iosLocalText('固定值', 'Literal', '固定値', 'Значение');
    final passwords = widget.credentials.where(
      (c) => c.kind == AuthKind.password,
    );
    return Column(
      children: [
        IosListSection(
          key: const ValueKey('local_snippet_parameters'),
          header: l10n.parameterDefinitions,
          children: [
            for (final (i, parameter) in _parameters.indexed)
              Column(
                key: ObjectKey(parameter),
                children: [
                  IosTextFieldRow(
                    fieldKey: ValueKey('local_snippet_parameter_name_$i'),
                    label: l10n.parameterName,
                    controller: parameter.name,
                    placeholder: 'name',
                    mono: true,
                    onChanged: (_) => _change(() {}),
                  ),
                  IosSegmentedRow<SnippetParameterType>(
                    controlKey: ValueKey('local_snippet_parameter_type_$i'),
                    value: parameter.type,
                    segments: {
                      SnippetParameterType.text: text,
                      SnippetParameterType.credentialSecret:
                          l10n.passwordCredential,
                    },
                    onChanged: (type) => _change(() => parameter.type = type),
                  ),
                  if (parameter.type == SnippetParameterType.text) ...[
                    IosSwitchRow(
                      switchKey: ValueKey('local_snippet_has_default_$i'),
                      label: defaultLabel,
                      value: parameter.hasDefault,
                      onChanged: (value) =>
                          _change(() => parameter.hasDefault = value),
                    ),
                    if (parameter.hasDefault)
                      IosTextFieldRow(
                        fieldKey: ValueKey('local_snippet_default_$i'),
                        controller: parameter.value,
                        placeholder: defaultLabel,
                        mono: true,
                        onChanged: (_) => widget.fields.dirty = true,
                      ),
                  ] else
                    IosPickerRow<String>(
                      rowKey: ValueKey('local_snippet_credential_$i'),
                      label: l10n.credential,
                      enabled: passwords.isNotEmpty,
                      value: parameter.credentialId,
                      placeholder: passwords.isEmpty
                          ? l10n.noCredentialsYet
                          : l10n.passwordCredential,
                      options: [
                        for (final c in passwords)
                          IosPickerOption(
                            value: c.id,
                            label: c.name,
                            subtitle: c.username,
                          ),
                      ],
                      onChanged: (id) =>
                          _change(() => parameter.credentialId = id),
                    ),
                  IosListActionRow(
                    key: ValueKey('local_snippet_remove_parameter_$i'),
                    label: l10n.delete,
                    destructive: true,
                    icon: IosIcons.delete,
                    onTap: () => _removeParameter(parameter),
                  ),
                ],
              ),
            IosListActionRow(
              key: const ValueKey('local_snippet_add_parameter'),
              label: l10n.addParameter,
              onTap: _parameters.length >= maxSnippetParameters
                  ? null
                  : () => _change(() => _parameters.add(_IosParameter())),
            ),
          ],
        ),
        IosListSection(
          key: const ValueKey('local_snippet_arguments'),
          header: l10n.argumentList,
          children: [
            for (final (i, argument) in _arguments.indexed)
              Column(
                key: ObjectKey(argument),
                children: [
                  IosPickerRow<int>(
                    rowKey: ValueKey('local_snippet_argument_kind_$i'),
                    label: '#${i + 1}',
                    value: argument.reference == null
                        ? -1
                        : _parameters.indexOf(argument.reference!),
                    options: [
                      IosPickerOption(value: -1, label: literal),
                      for (final (index, p) in _parameters.indexed)
                        IosPickerOption(
                          value: index,
                          label: p.name.text.trim().isEmpty
                              ? '${l10n.parameterName} ${index + 1}'
                              : p.name.text.trim(),
                        ),
                    ],
                    onChanged: (index) => _change(
                      () => argument.reference = index == -1
                          ? null
                          : _parameters[index],
                    ),
                  ),
                  if (argument.reference == null)
                    IosTextFieldRow(
                      fieldKey: ValueKey('local_snippet_literal_$i'),
                      controller: argument.literal,
                      placeholder: literal,
                      mono: true,
                      onChanged: (_) => widget.fields.dirty = true,
                    ),
                  IosListActionRow(
                    key: ValueKey('local_snippet_remove_argument_$i'),
                    label: l10n.delete,
                    destructive: true,
                    icon: IosIcons.delete,
                    onTap: () => _change(() {
                      _arguments.remove(argument);
                      argument.literal.dispose();
                    }),
                  ),
                ],
              ),
            IosListActionRow(
              key: const ValueKey('local_snippet_add_argument'),
              label: context._iosLocalText(
                '添加命令行参数',
                'Add argument',
                '引数を追加',
                'Добавить аргумент',
              ),
              onTap: _arguments.length >= maxSnippetArguments
                  ? null
                  : () => _change(() => _arguments.add(_IosArgument(null))),
            ),
          ],
        ),
      ],
    );
  }
}
