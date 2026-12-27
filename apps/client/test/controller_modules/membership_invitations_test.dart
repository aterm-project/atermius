import 'dart:typed_data';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/vault/membership_invitations.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('invitation version must agree exactly when supplied', () {
    int read(Map<String, dynamic> body) =>
        MembershipInvitations.invitationVersion(body, 7);
    expect(read({}), 7);
    expect(read({'membership_version': 7}), 7);
    for (final value in [null, '7', 7.1, 6, 8, double.nan, double.infinity]) {
      expect(() => read({'membership_version': value}), throwsFormatException);
    }
  });

  test('invitation binds the device to the instance and a permitted role', () {
    final card = PublicDeviceCard(
      accountId: 'recipient',
      instanceId: 'here',
      deviceId: 'device',
      name: 'device',
      signingPublicKey: Uint8List(32),
      encryptionPublicKey: Uint8List(32),
      device: const {},
    );
    void check(String instance, String role, bool canManage) =>
        MembershipInvitations.validateRecipient(
          card,
          role,
          instance,
          canManage,
        );
    check('here', 'viewer', true);
    expect(() => check('away', 'editor', true), throwsFormatException);
    expect(() => check('here', 'owner', true), throwsFormatException);
    expect(() => check('here', 'viewer', false), throwsStateError);
  });

  for (final stop in ['drain', 'submit', 'load', 'select', 'pull', 'none']) {
    test('acceptance checks the original scope after $stop', () async {
      final calls = <String>[];
      final result = MembershipInvitations.accept(
        token: '  once  ',
        drain: () async {
          calls.add('drain');
        },
        submit: (token) async {
          expect(token, 'once');
          calls.add('submit');
          return {'vault_id': 'v'};
        },
        load: (id) async {
          expect(id, 'v');
          calls.add('load');
          return true;
        },
        select: (id) async {
          expect(id, 'v');
          calls.add('select');
          return true;
        },
        pull: () async {
          calls.add('pull');
        },
        requireCurrent: (committed) {
          if (calls.last == stop) {
            throw StateError(committed ? 'committed' : 'unsent');
          }
        },
      );
      const steps = ['drain', 'submit', 'load', 'select', 'pull'];
      if (stop == 'none') {
        await result;
        expect(calls, steps);
      } else {
        await expectLater(
          result,
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'commit state',
              stop == 'drain' ? 'unsent' : 'committed',
            ),
          ),
        );
        expect(calls, steps.take(steps.indexOf(stop) + 1));
      }
    });
  }
}
