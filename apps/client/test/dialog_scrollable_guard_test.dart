import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Index of the bracket that closes the one at [open], ignoring strings and
/// line comments.
int _closing(String source, int open) {
  var depth = 0;
  String? quote;
  for (var i = open; i < source.length; i++) {
    final char = source[i];
    if (quote == null && source.startsWith('//', i)) {
      final end = source.indexOf('\n', i);
      if (end < 0) break;
      i = end;
    } else if (quote != null) {
      if (char == r'\') {
        i++;
      } else if (char == quote) {
        quote = null;
      }
    } else if (char == "'" || char == '"') {
      quote = char;
    } else if ('([{'.contains(char)) {
      depth++;
    } else if (')]}'.contains(char) && --depth == 0) {
      return i;
    }
  }
  return source.length;
}

void main() {
  // A scrollable AlertDialog asks its content for intrinsic sizes. Lazy lists
  // and LayoutBuilder refuse, and the dialog then stays empty.
  test('no scrollable dialog holds a lazy list or a LayoutBuilder', () {
    final found = <String>[];
    var dialogs = 0;
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final match in RegExp(r'\bAlertDialog\(').allMatches(source)) {
        final dialog = source.substring(
          match.start,
          _closing(source, match.end - 1),
        );
        if (!dialog.contains('scrollable: true')) continue;
        dialogs++;
        if (RegExp(
          r'\b(ListView|GridView|ReorderableListView|CustomScrollView|'
          r'PageView|LayoutBuilder)\b',
        ).hasMatch(dialog)) {
          final line =
              '\n'.allMatches(source.substring(0, match.start)).length + 1;
          found.add('${file.path}:$line');
        }
      }
    }
    expect(dialogs, greaterThan(20));
    expect(found, isEmpty);
  });
}
