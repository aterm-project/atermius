import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../app_motion.dart';

Future<String?> workspaceNamePrompt(
  BuildContext context, {
  required String title,
  String initialValue = '',
}) => showAppDialog<String>(
  context: context,
  builder: (_) =>
      _WorkspaceNameDialog(title: title, initialValue: initialValue),
);

class _WorkspaceNameDialog extends StatefulWidget {
  const _WorkspaceNameDialog({required this.title, required this.initialValue});

  final String title;
  final String initialValue;

  @override
  State<_WorkspaceNameDialog> createState() => _WorkspaceNameDialogState();
}

class _WorkspaceNameDialogState extends State<_WorkspaceNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit([String? value]) {
    final trimmed = (value ?? _controller.text).trim();
    if (trimmed.isNotEmpty) Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('workspace-name-input'),
      controller: _controller,
      autofocus: true,
      maxLength: 256,
      textCapitalization: TextCapitalization.none,
      decoration: InputDecoration(labelText: context.l10n.workspaceName),
      onSubmitted: _submit,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(
        key: const ValueKey('workspace-name-save'),
        onPressed: _submit,
        child: Text(context.l10n.save),
      ),
    ],
  );
}
