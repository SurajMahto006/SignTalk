import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/app/sign_talk_app.dart';
import 'package:signtalk/services/auth/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.load();
  });

  testWidgets(
    'Contacts flow: Open from Home, check empty real state, Requests tab, and Add Contact sheet',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(const SignTalkApp());
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextFormField).at(0),
        AuthService.demoUserId,
      );
      await tester.enterText(
        find.byType(TextFormField).at(1),
        AuthService.demoPassword,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign In'));
      await tester.pumpAndSettle();

      expect(find.text('Contacts'), findsWidgets);
      await tester.ensureVisible(find.text('Contacts').first);
      await tester.tap(find.text('Contacts').first);
      await tester.pumpAndSettle();

      expect(find.text('Saved Contacts'), findsOneWidget);
      expect(find.text('Requests'), findsOneWidget);
      expect(find.text('No contacts yet'), findsOneWidget);
      expect(find.text('Simulate Accept'), findsNothing);

      await tester.tap(find.text('Requests'));
      await tester.pumpAndSettle();
      expect(find.text('No pending requests'), findsOneWidget);

      await tester.tap(find.text('Add Contact'));
      await tester.pumpAndSettle();
      expect(find.text('Add New Contact'), findsOneWidget);
    },
  );
}
