import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';

class FilePermissionsDialog extends StatefulWidget {
  const FilePermissionsDialog({
    super.key,
    required this.name,
    required this.mode,
  });
  final String name;
  final int mode;

  @override
  State<FilePermissionsDialog> createState() => _FilePermissionsDialogState();
}

class _FilePermissionsDialogState extends State<FilePermissionsDialog> {
  late int _mode = widget.mode;
  late final _octal = TextEditingController(text: _format(_mode));
  bool get _valid => RegExp(r'^[0-7]{3,4}$').hasMatch(_octal.text);
  String _format(int mode) => mode.toRadixString(8).padLeft(4, '0');

  void _toggle(int bit, bool enabled) => setState(() {
    _mode = enabled ? _mode | bit : _mode & ~bit;
    _octal.text = _format(_mode);
  });

  @override
  void dispose() {
    _octal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.fileManagerPermissions),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.name),
              const SizedBox(height: 16),
              Table(
                columnWidths: const {0: FlexColumnWidth(1.6)},
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(
                    children: [
                      const SizedBox(),
                      Text(l10n.filePermissionRead),
                      Text(l10n.filePermissionWrite),
                      Text(l10n.filePermissionExecute),
                    ],
                  ),
                  for (final (label, shift) in [
                    (l10n.filePermissionOwner, 6),
                    (l10n.filePermissionGroup, 3),
                    (l10n.filePermissionOthers, 0),
                  ])
                    TableRow(
                      children: [
                        Text(label),
                        for (final bit in [4, 2, 1])
                          Checkbox(
                            key: ValueKey('file-permission-${bit << shift}'),
                            value: _mode & (bit << shift) != 0,
                            onChanged: (checked) =>
                                _toggle(bit << shift, checked == true),
                          ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('file-permissions-octal'),
                controller: _octal,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp('[0-7]')),
                  LengthLimitingTextInputFormatter(4),
                ],
                decoration: InputDecoration(
                  labelText: l10n.filePermissionOctal,
                  hintText: '0644',
                ),
                onChanged: (value) => setState(() {
                  if (_valid) _mode = int.parse(value, radix: 8);
                }),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('file-permissions-save'),
          onPressed: _valid ? () => Navigator.pop(context, _mode) : null,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
