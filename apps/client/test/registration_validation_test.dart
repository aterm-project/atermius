import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

void main() {
  for (final setup in [true, false]) {
    testWidgets(
      'registration explains invalid input before sending (setup=$setup)',
      (tester) async {
        final database = ClientDatabase.forTesting(NativeDatabase.memory());
        final app =
            AppController(
                sodium: await SodiumSumoInit.init(),
                database: database,
                secureStore: ClientSecureStore(),
              )
              ..stage = ClientStage.register
              ..api = ApiClient(baseUrl: 'https://example.invalid')
              ..instance = InstanceInfo(
                instanceId: 'server',
                serverSpaceId: 'space',
                generation: '1',
                protocolVersion: 1,
                setupRequired: setup,
                capabilities: const ['online_center_v1'],
              );
        addTearDown(database.close);
        addTearDown(app.dispose);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: ListenableBuilder(
              listenable: app,
              builder: (_, _) => AuthFlow(controller: app, webForTesting: true),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final fields = find.byType(EditableText);
        await tester.enterText(fields.at(0), 'admin');
        final submit = find.text(
          setup
              ? currentL10n.createOwnerAccount
              : currentL10n.createInvitedAccount,
        );
        Future<void> submitWith(String password) async {
          await tester.enterText(fields.at(1), password);
          await tester.enterText(fields.at(2), password);
          await tester.ensureVisible(submit);
          await tester.pumpAndSettle();
          await tester.tap(submit);
          await tester.pumpAndSettle();
          expect(find.text(currentL10n.registrationFailed), findsNothing);
          expect(app.busy, isFalse);
          expect(app.session, isNull);
        }

        await submitWith('short');
        expect(app.errorMessage, currentL10n.theMasterPasswordMustBeAt2);
        expect(find.text(currentL10n.theMasterPasswordMustBeAt2), findsWidgets);
        await tester.enterText(fields.at(3), '   ');
        await submitWith('twelve-chars');
        expect(
          app.errorMessage,
          setup
              ? currentL10n.enterTheBootstrapToken
              : 'Enter an invitation code.',
        );
        expect(find.text(app.errorMessage!), findsWidgets);
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(find.text(app.errorMessage!), findsOneWidget);
        expect(find.text(currentL10n.theMasterPasswordMustBeAt2), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
