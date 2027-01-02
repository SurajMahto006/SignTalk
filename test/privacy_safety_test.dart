import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/app/sign_talk_app.dart';
import 'package:signtalk/screens/conversations/conversations_screen.dart';
import 'package:signtalk/screens/settings/settings_screen.dart';
import 'package:signtalk/screens/settings/trust_center_pages.dart';
import 'package:signtalk/services/auth/auth_service.dart';
import 'package:signtalk/services/auth/auth_user.dart';
import 'package:signtalk/services/communication/conversation_store.dart';
import 'package:signtalk/services/contacts/contact_item.dart';
import 'package:signtalk/services/contacts/contacts_service.dart';
import 'package:signtalk/services/logs/activity_log_service.dart';
import 'package:signtalk/services/privacy/privacy_safety_service.dart';
import 'package:signtalk/services/speech/speech_recognition_service.dart';
import 'package:signtalk/services/webrtc/webrtc_call_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.load();
  });

  test('privacy settings persist per account with safe defaults and isolation', () async {
    final service = PrivacySafetyService();
    await service.load();

    final defaults = service.settingsFor('alice01');
    expect(defaults.externalAiEnabled, isFalse);
    expect(defaults.shareDiagnostics, isFalse);
    expect(defaults.readReceiptsEnabled, isFalse);
    expect(defaults.contactsOnlyCalls, isTrue);

    await service.updateSettings(
      ownerId: 'alice01',
      next: defaults.copyWith(
        shareOnlineStatus: false,
        shareLastSeen: false,
        allowContactRequests: false,
      ),
    );

    final reopened = PrivacySafetyService();
    await reopened.load();
    final alice = reopened.settingsFor('alice01');
    final bob = reopened.settingsFor('bob01');
    expect(alice.shareOnlineStatus, isFalse);
    expect(alice.shareLastSeen, isFalse);
    expect(alice.allowContactRequests, isFalse);
    expect(bob.shareOnlineStatus, isTrue);
    expect(bob.allowContactRequests, isTrue);
  });

  test('blocking isolates contacts, prevents self-blocking, and supports unblocking', () async {
    final privacy = PrivacySafetyService();
    await privacy.load();
    final contacts = ContactsService();
    await contacts.load();
    await contacts.sendRequest(
      ContactItem(
        id: 'bob01',
        username: 'bob01',
        name: 'Bob',
        role: 'Member',
        addedAt: DateTime.now(),
      ),
    );
    expect(contacts.outgoingRequests, hasLength(1));

    expect(
      await privacy.blockUser(ownerId: 'alice01', targetUserId: 'alice01'),
      contains('yourself'),
    );
    expect(
      await privacy.blockUser(
        ownerId: 'alice01',
        targetUserId: 'bob01',
        targetName: 'Bob',
        reason: 'spam',
      ),
      isNull,
    );
    expect(privacy.isBlocked(ownerId: 'alice01', targetIdentifier: 'bob01'), isTrue);
    expect(privacy.isBlocked(ownerId: 'other01', targetIdentifier: 'bob01'), isFalse);

    contacts.updateBlockedHandles(privacy.blockedHandlesFor('alice01'));
    expect(contacts.outgoingRequests, isEmpty);

    await privacy.unblockUser(ownerId: 'alice01', targetUserId: 'bob01');
    contacts.updateBlockedHandles(privacy.blockedHandlesFor('alice01'));
    expect(privacy.isBlocked(ownerId: 'alice01', targetIdentifier: 'bob01'), isFalse);
    expect(contacts.outgoingRequests, hasLength(1));
  });

  test('safety reports minimize evidence and personal export enforces account isolation', () async {
    final privacy = PrivacySafetyService();
    await privacy.load();
    final longSnippet = List.filled(400, 'x').join();
    final res = await privacy.submitSafetyReport(
      ownerId: 'alice01',
      category: 'harassment',
      targetType: 'message',
      targetUserId: 'bob01',
      targetMessageId: 'msg-1',
      description: 'Unwanted message',
      evidenceSnippet: longSnippet,
    );
    expect(res.ok, isTrue);
    expect(res.reportId, startsWith('rep-'));
    final aliceReports = privacy.reportsFor('alice01');
    expect(aliceReports, hasLength(1));
    expect(aliceReports.single.evidenceSnippet.length, lessThanOrEqualTo(280));
    expect(privacy.reportsFor('bob01'), isEmpty);

    final conversations = ConversationStore();
    await conversations.load();
    await conversations.append(
      ownerId: 'alice01',
      contactName: 'carol01',
      kind: 'typed',
      body: 'Alice private note',
      createdAt: DateTime(2027, 1, 1, 10, 0),
    );
    await conversations.append(
      ownerId: 'other02',
      contactName: 'dan01',
      kind: 'typed',
      body: 'Secret other user note',
      createdAt: DateTime(2027, 1, 1, 10, 1),
    );

    final logs = ActivityLogService();
    await logs.load();
    await logs.addCall(
      ownerId: 'alice01',
      contactName: 'Carol',
      roomId: 'call-alice-123456',
    );
    await logs.addCall(
      ownerId: 'other02',
      contactName: 'Dan',
      roomId: 'call-other-123456',
    );

    final jsonText = privacy.buildPersonalDataExportJson(
      user: AuthUser(
        id: 'u1',
        userId: 'alice01',
        name: 'Alice',
        email: 'alice@example.com',
        role: 'Deaf',
        createdAt: DateTime(2027, 1, 1),
      ),
      contactsService: null,
      conversations: conversations,
      activityLogs: logs,
    );
    final decoded = jsonDecode(jsonText) as Map<String, dynamic>;
    expect(decoded['account']['userId'], 'alice01');
    expect(jsonText, contains('Alice private note'));
    expect(jsonText, isNot(contains('Secret other user note')));
    expect((decoded['callAndActivityHistory'] as List), hasLength(1));
  });

  test('unpaid Gemini gate stays disabled even if preferGemini() is invoked without build flag', () async {
    expect(WebRtcCallConfig.allowUnpaidGeminiDemoCaptions, isFalse);
    final speech = SpeechRecognitionService();
    await speech.preferGemini(explicitUserConsent: true);
    expect(speech.useGemini, isFalse);
    speech.dispose();
  });

  testWidgets('unauthenticated Auth screen opens public Trust & Privacy pages cleanly', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(const SignTalkApp());
    await tester.pumpAndSettle();

    final privacyBtn = find.text('Privacy Policy');
    await tester.ensureVisible(privacyBtn);
    await tester.tap(privacyBtn);
    await tester.pumpAndSettle();

    expect(find.byType(PolicyViewerScreen), findsOneWidget);
    expect(find.textContaining('Pre-Publication Legal & Governance Decisions'), findsOneWidget);
    final policyScroll = find.descendant(
      of: find.byType(PolicyViewerScreen),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.textContaining('Digital Personal Data Protection Act'),
      250,
      scrollable: policyScroll.first,
    );
    expect(find.textContaining('Digital Personal Data Protection Act'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    final hubBtn = find.text('Safety, Security & AI');
    await tester.ensureVisible(hubBtn);
    await tester.tap(hubBtn);
    await tester.pumpAndSettle();
    expect(find.byType(TrustHubScreen), findsOneWidget);
    expect(find.text('AI and Sign Language Transparency'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings 3-section center, search, Privacy Controls, Your Data & About work across mobile & desktop', (WidgetTester tester) async {
    for (final size in const [Size(360, 800), Size(1366, 768)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;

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

      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();

      final settingsScroll = find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      );
      expect(find.text('Account and preferences'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Trust and transparency'),
        250,
        scrollable: settingsScroll.first,
      );
      expect(find.text('Trust and transparency'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Support and information'),
        250,
        scrollable: settingsScroll.first,
      );
      expect(find.text('Support and information'), findsOneWidget);

      // Scroll back to top of Settings so the Search TextField is built & visible
      await tester.fling(settingsScroll.first, const Offset(0, 1200), 2500);
      await tester.pumpAndSettle();
      final settingsField = find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(TextField),
      );
      expect(settingsField, findsOneWidget);
      expect(tester.takeException(), isNull);

      // Search settings filters to About SignTalk cleanly
      await tester.enterText(settingsField.first, 'About');
      await tester.pumpAndSettle();
      await tester.tap(find.text('About SignTalk').first);
      await tester.pumpAndSettle();
      expect(find.byType(AboutSignTalkScreen), findsOneWidget);
      expect(find.text('Communication without barriers'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      // Clear search -> open Your Data -> confirm delete checkbox safeguard
      await tester.enterText(settingsField.first, 'Your Data');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Your Data').last);
      await tester.pumpAndSettle();
      expect(find.byType(YourDataScreen), findsOneWidget);
      final dataScroll = find.descendant(
        of: find.byType(YourDataScreen),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Delete Account & Data'),
        250,
        scrollable: dataScroll.first,
      );
      await tester.ensureVisible(find.text('Delete Account & Data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Account & Data'));
      await tester.pumpAndSettle();
      final deleteBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Delete Everything'),
      );
      expect(deleteBtn.onPressed, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Log out cleanly before next viewport iteration
      await tester.scrollUntilVisible(
        find.text('Sign Out Active Session'),
        -250,
        scrollable: dataScroll.first,
      );
      await tester.ensureVisible(find.text('Sign Out Active Session'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign Out Active Session'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    addTearDown(() => tester.view.resetPhysicalSize());
  });

  testWidgets('Blocking in Conversations disables composer and Unblock restores it', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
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
    await tester.ensureVisible(find.text('Sign In'));
    await tester.tap(find.text('Sign In'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Chats').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Demo contact').first);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Conversation options'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Block Demo contact'));
    await tester.tap(find.text('Block Demo contact'));
    await tester.pumpAndSettle();

    expect(find.byType(ConversationsScreen), findsOneWidget);
    expect(find.textContaining('You blocked Demo contact'), findsOneWidget);
    expect(find.byTooltip('Send message'), findsNothing);

    // Wait for the confirmation SnackBar to dismiss so the bottom Unblock action is unobstructed.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Send message'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
