import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/app/sign_talk_app.dart';
import 'package:signtalk/services/auth/auth_service.dart';
import 'package:signtalk/widgets/sign_talk_logo.dart';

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
    Size(640, 360), // Landscape mobile check
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.load();
  });

  for (final size in viewports) {
    testWidgets(
      'Auth and Home render cleanly without overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (WidgetTester tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        await tester.pumpWidget(const SignTalkApp());
        await tester.pumpAndSettle();

        expect(find.byType(SignTalkLogo), findsWidgets);
        expect(tester.takeException(), isNull);

        // Log in with demo account and verify Home + adaptive navigation.
        final demoBtn = find.text('Fill Demo Account (@demo_user)');
        await tester.ensureVisible(demoBtn);
        await tester.tap(demoBtn);
        await tester.pumpAndSettle();

        final signInBtn = find.text('Sign In');
        await tester.ensureVisible(signInBtn);
        await tester.tap(signInBtn);
        await tester.pumpAndSettle();

        expect(find.byType(SignTalkLogo), findsWidgets);
        expect(find.text('Find by Username'), findsOneWidget);
        expect(find.text('Sign to Text'), findsWidgets);
        expect(find.text('Speech to Text'), findsWidgets);
        expect(tester.takeException(), isNull);

        if (size.width >= 840) {
          // Desktop shows sidebar navigation labels.
          expect(find.text('Contacts'), findsWidgets);
        }

        // Open Contacts screen and check responsive header.
        final contactsFinder = find.text('Contacts').first;
        await tester.ensureVisible(contactsFinder);
        await tester.tap(contactsFinder);
        await tester.pumpAndSettle();
        expect(find.text('Saved Contacts'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Clean up back to Home.
        await tester.tap(find.byTooltip('Back to Home'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
