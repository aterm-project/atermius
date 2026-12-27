import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/models.dart';
import '../../domain/snippet_invocation.dart';
import '../../l10n/l10n.dart';
import 'ios_toast.dart';

/// Scripts keep their exact text. The structured preview quotes each Bash
/// argument, masks Credential references and never fetches Credential values.
Future<void> copyIosSnippet(BuildContext context, SnippetRecord snippet) async {
  final placeholders = {
    for (final parameter in snippet.parameters)
      if (parameter.type == SnippetParameterType.text &&
          parameter.defaultValue == null)
        parameter.name: '{${parameter.name}}',
  };
  final bool previewOnly;
  try {
    final preview = previewSnippetInvocation(snippet, values: placeholders);
    previewOnly = preview.hasCredentialReference || placeholders.isNotEmpty;
    await Clipboard.setData(ClipboardData(text: preview.command));
  } on Object {
    if (context.mounted) {
      IosToast.show(
        context,
        context.l10n.copyFailedSelectTheValueManually,
        kind: IosToastKind.error,
      );
    }
    return;
  }
  if (context.mounted) {
    final l10n = context.l10n;
    IosToast.show(
      context,
      previewOnly ? l10n.iosCopiedValue(l10n.executionPreview) : l10n.copied,
      kind: IosToastKind.success,
    );
  }
}
