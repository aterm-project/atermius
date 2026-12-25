import 'package:flutter_test/flutter_test.dart';

import 'package:aterm_client/app_controller.dart';

void main() {
  group('TerminalTabSession output fanout', () {
    test('delivers output to a listener until it is removed', () {
      final tab = TerminalTabSession(id: 'tab-1', host: null);
      final observerOutput = <String>[];
      final token = tab.addOutputFanout(observerOutput.add);

      tab.publishOutputToFanout('prompt> ');
      expect(observerOutput, ['prompt> ']);

      tab.removeOutputFanout(token);
      tab.publishOutputToFanout('next');
      expect(observerOutput, ['prompt> ']);
    });

    test('a failed observer listener does not block remaining listeners', () {
      final tab = TerminalTabSession(id: 'tab-2', host: null);
      final delivered = <String>[];
      tab.addOutputFanout((_) => throw StateError('observer transport failed'));
      tab.addOutputFanout(delivered.add);

      tab.publishOutputToFanout('still delivered');

      expect(delivered, ['still delivered']);
    });
  });
}
