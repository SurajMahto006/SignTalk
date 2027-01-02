import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/screens/auth/auth_screen.dart';
import 'package:signtalk/services/auth/auth_service.dart';
import 'package:signtalk/services/cloud/cloud_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.load();
  });

  testWidgets('Desktop (1440x900) shows split panel and all auth entry points', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('Communication\nwithout barriers.'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Continue with Phone'), findsOneWidget);
    expect(find.text('Create an account'), findsOneWidget);
    expect(find.text('Fill Demo Account (@demo_user)'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Small mobile (360x740) renders login, phone, reset & 2-step signup without overflow', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('Bridging ISL & Speech'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Phone entry flow
    await tester.tap(find.text('Continue with Phone'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in with phone'), findsOneWidget);
    expect(find.text('Send OTP'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Back to Sign In -> Forgot Password flow
    await tester.tap(find.text('Back to Sign In'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forgot password?'));
    await tester.pumpAndSettle();
    expect(find.text('Reset your password'), findsOneWidget);
    expect(find.text('Send Reset Link'), findsOneWidget);

    // Back to Sign In -> Create account 2-step wizard
    await tester.tap(find.text('Back to Sign In'));
    await tester.pumpAndSettle();
    final createAccountBtn = find.text('Create an account');
    await tester.ensureVisible(createAccountBtn);
    await tester.tap(createAccountBtn);
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 2'), findsOneWidget);
    expect(find.text('Continue to Profile'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextFormField).at(0), 'Priya Patel');
    await tester.enterText(find.byType(TextFormField).at(1), 'priya_isl');
    await tester.enterText(find.byType(TextFormField).at(2), 'priya@domain.com');
    await tester.enterText(find.byType(TextFormField).at(3), 'SignTalk@123');
    await tester.enterText(find.byType(TextFormField).at(4), 'SignTalk@123');
    final continueBtn = find.text('Continue to Profile');
    await tester.ensureVisible(continueBtn);
    await tester.tap(continueBtn);
    await tester.pumpAndSettle();

    expect(find.text('Step 2 of 2'), findsOneWidget);
    expect(find.text('Create Account'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('normalizePhone handles Indian and international numbers cleanly', () {
    expect(CloudDatabase.normalizePhone('9876543210'), '+919876543210');
    expect(CloudDatabase.normalizePhone('+91 98765-43210'), '+919876543210');
    expect(CloudDatabase.normalizePhone('+1 415 555 2671'), '+14155552671');
  });
}
