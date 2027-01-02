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
    'Test all core buttons and navigation flows with authentication',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(const SignTalkApp());
      await tester.pumpAndSettle();

      // Authenticate using demo account credentials to enter the application
      expect(find.text('Fill Demo Account (@demo_user)'), findsNothing);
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

      // 1. Verify Home screen buttons
      expect(find.text('SignTalk'), findsOneWidget);
      expect(find.text('Sign to Text'), findsWidgets);
      expect(find.text('Speech to Text'), findsWidgets);
      expect(find.text('Start a Conversation'), findsOneWidget);

      // 2. Tap profile button on Home -> navigates to Settings
      final profileBtn = find.text('DU');
      await tester.tap(profileBtn);
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsWidgets);
      expect(find.text('Account and preferences'), findsOneWidget);

      // 3. Navigate back to Home via bottom nav
      final homeNav = find.text('Home');
      await tester.tap(homeNav);
      await tester.pumpAndSettle();
      expect(find.text('Start a Conversation'), findsOneWidget);

      // 4. Tap "Start a Conversation" -> opens Chats screen
      await tester.ensureVisible(find.text('Start a Conversation'));
      await tester.tap(find.text('Start a Conversation'));
      await tester.pumpAndSettle();
      expect(find.text('Chats'), findsWidgets);

      // 5. Test Contacts / Chats Back Button -> returns to Home via Home nav
      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(find.text('Start a Conversation'), findsOneWidget);

      // 6. Sign and speech actions open their dedicated working tools.
      await tester.tap(find.text('Sign to Text').first);
      await tester.pumpAndSettle();
      expect(find.text('Sign to Text'), findsOneWidget);

      // 7. Verify the four primary tabs.
      await tester.tap(find.text('Logs'));
      await tester.pumpAndSettle();
      expect(find.text('Your activity will appear here'), findsOneWidget);

      await tester.tap(find.text('Chats'));
      await tester.pumpAndSettle();
      expect(find.text('Demo contact'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Account and preferences'), findsOneWidget);

      // Verify the chat screen uses persistent history after navigation.
      await tester.tap(find.text('Chats'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Demo contact'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Say Hello'));
      await tester.pumpAndSettle();
      const greeting = 'Hello! I am using SignTalk to communicate.';
      await tester.tap(find.byTooltip('Back to chats'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Demo contact'));
      await tester.pumpAndSettle();
      expect(find.text(greeting), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);

      await tester.tap(find.byTooltip('Conversation options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear conversation messages'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back to chats'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Demo contact'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Say Hello'), findsOneWidget);
      expect(find.text(greeting), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    },
  );
}
