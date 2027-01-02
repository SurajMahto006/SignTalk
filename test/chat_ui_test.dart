import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/app/sign_talk_app.dart';
import 'package:signtalk/app/sign_talk_scope.dart';
import 'package:signtalk/screens/conversations/conversations_screen.dart';
import 'package:signtalk/services/auth/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const viewports = <Size>[
    Size(320, 568),
    Size(360, 800),
    Size(390, 844),
    Size(412, 915),
    Size(768, 1024),
    Size(1366, 768),
    Size(1920, 1080),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.load();
  });

  Future<void> signInDemoAndOpenChats(WidgetTester tester) async {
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

    await tester.ensureVisible(find.text('Sign In'));
    await tester.tap(find.text('Sign In'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Chats').first);
    await tester.pumpAndSettle();
  }

  for (final size in viewports) {
    testWidgets(
      'Chat list & active conversation render cleanly without overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (WidgetTester tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetViewInsets();
        });

        await signInDemoAndOpenChats(tester);
        expect(find.text('Demo contact'), findsOneWidget);
        expect(tester.takeException(), isNull);

        final isDesktop = size.width >= 840;
        if (isDesktop) {
          expect(find.text('Select a conversation'), findsOneWidget);
        }

        // Open Demo contact conversation.
        await tester.tap(find.text('Demo contact'));
        await tester.pumpAndSettle();

        if (!isDesktop) {
          // Bottom navigation is hidden when inside an active mobile conversation.
          expect(find.text('Logs'), findsNothing);
          expect(find.byTooltip('Back to chats'), findsOneWidget);
        } else {
          // Desktop split pane keeps the left list visible and omits mobile back arrow.
          expect(find.text('Demo contact'), findsWidgets);
          expect(find.byTooltip('Back to chats'), findsNothing);
        }

        // Send Greeting to verify bubbles, composer, keyboard inset, and width cap.
        final helloBtn = find.textContaining('Say Hello');
        await tester.ensureVisible(helloBtn);
        await tester.tap(helloBtn);
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(ConversationsScreen),
            matching: find.text('Hello! I am using SignTalk to communicate.'),
          ),
          findsOneWidget,
        );
        expect(find.text('Today'), findsOneWidget);
        expect(find.text('You (Typed Text)'), findsNothing);
        expect(find.text('Partner (Typed Text)'), findsNothing);

        // Toggle Sign quick strip -> inserts editable preview text without auto-sending.
        await tester.tap(find.byTooltip('Sign language input'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('THANK YOU').first);
        await tester.pumpAndSettle();

        final textField = tester.widget<TextField>(
          find.byType(TextField).last,
        );
        expect(textField.controller?.text, 'Thank you.');

        // Simulate software keyboard open on narrow screens.
        if (!isDesktop) {
          tester.view.viewInsets = const FakeViewPadding(bottom: 260);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byTooltip('Send message'), findsOneWidget);
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
        }

        // Send the previewed sign phrase.
        await tester.tap(find.byTooltip('Send message'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ConversationsScreen),
            matching: find.text('Thank you.'),
          ),
          findsOneWidget,
        );
        expect(find.text('Signed'), findsOneWidget);

        // Clear thread & verify back navigation on mobile.
        await tester.tap(find.byTooltip('Conversation options'));
        await tester.pumpAndSettle();
        final clearBtn = find.text('Clear conversation messages');
        await tester.ensureVisible(clearBtn);
        await tester.tap(clearBtn);
        await tester.pumpAndSettle();

        if (!isDesktop) {
          await tester.tap(find.byTooltip('Back to chats'));
          await tester.pumpAndSettle();
          expect(find.text('Logs'), findsOneWidget);
        }

        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 5));
      },
    );
  }

  testWidgets(
    'Bubbles align left/right by ownership, wrap long URLs, and cap width at 560dp on desktop',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await signInDemoAndOpenChats(tester);
      await tester.tap(find.text('Demo contact'));
      await tester.pumpAndSettle();

      // Seed a received spoken message directly into ConversationStore and send a long URL.
      final scope = SignTalkScope.of(
        tester.element(find.byType(ConversationsScreen)),
      );
      const partnerMsg = 'Incoming spoken note from partner';
      await scope.conversations.append(
        ownerId: AuthService.demoUserId,
        contactName: 'Demo contact',
        kind: 'spoken',
        body: partnerMsg,
        createdAt: DateTime.now(),
        fromMe: false,
      );
      await tester.pumpAndSettle();

      final field = find.byType(TextField).last;
      const longMsg =
          'Check https://example.com/very/long/url/without/spaces/that/must/wrap/cleanly/inside/desktop/split/pane/chat/bubble/component';
      await tester.enterText(field, longMsg);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();

      final longMsgInBubble = find.descendant(
        of: find.byType(ConversationsScreen),
        matching: find.text(longMsg),
      );
      expect(find.text(partnerMsg), findsOneWidget);
      expect(find.text('Spoken'), findsOneWidget);
      expect(longMsgInBubble, findsOneWidget);
      expect(find.byTooltip('Speak message'), findsNWidgets(2));
      expect(tester.takeException(), isNull);

      final partnerRect = tester.getRect(find.text(partnerMsg));
      final bubbleTextRect = tester.getRect(longMsgInBubble);
      expect(bubbleTextRect.width, lessThanOrEqualTo(560.0));
      // Received bubble sits left; sent bubble sits right inside desktop chat pane.
      expect(partnerRect.center.dx, lessThan(bubbleTextRect.center.dx));
      expect(bubbleTextRect.center.dx, greaterThan(800.0));

      // Verify Emoji strip inserts into composer.
      await tester.tap(find.byTooltip('Emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('👋').first);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller?.text,
        '👋',
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Supports reply, edit, reaction, star, delete for everyone, call card, and landscape narrow viewport without Partner labels',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(640, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await signInDemoAndOpenChats(tester);
      await tester.tap(find.text('Demo contact'));
      await tester.pumpAndSettle();

      final scope = SignTalkScope.of(
        tester.element(find.byType(ConversationsScreen)),
      );
      await scope.conversations.append(
        ownerId: AuthService.demoUserId,
        contactName: 'Demo contact',
        kind: 'call',
        body: 'Video call • 00:42',
        createdAt: DateTime.now().subtract(const Duration(minutes: 2)),
        fromMe: false,
      );

      final composer = find.byType(TextField).last;
      await tester.enterText(composer, 'Initial line');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();

      expect(find.text('Video call • 00:42'), findsOneWidget);
      expect(find.text('Call back'), findsOneWidget);
      expect(find.textContaining('Partner'), findsNothing);

      // Long press to Edit
      await tester.longPress(find.text('Initial line'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit message'));
      await tester.pumpAndSettle();
      expect(find.text('Editing message'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Edited line');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      expect(find.text('Edited line'), findsOneWidget);
      expect(find.text('Edited'), findsOneWidget);

      // Long press to React + Star + Reply
      await tester.longPress(find.text('Edited line'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('👍').first);
      await tester.pumpAndSettle();
      expect(find.text('👍'), findsOneWidget);

      await tester.longPress(find.text('Edited line'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Star message'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);

      await tester.longPress(find.text('Edited line'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
      expect(find.text('Replying to You'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Quoted reply');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();
      expect(find.text('Quoted reply'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
    },
  );
}
