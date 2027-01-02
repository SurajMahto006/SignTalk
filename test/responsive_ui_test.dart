import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signtalk/app/sign_talk_app.dart';
import 'package:signtalk/app/sign_talk_scope.dart';
import 'package:signtalk/screens/home/home_screen.dart';
import 'package:signtalk/services/auth/auth_service.dart';
import 'package:signtalk/services/communication/contact_book.dart';
import 'package:signtalk/services/communication/conversation_draft.dart';
import 'package:signtalk/services/communication/conversation_store.dart';
import 'package:signtalk/services/isl/favorite_signs.dart';
import 'package:signtalk/services/isl/isl_recognition_adapter.dart';
import 'package:signtalk/services/isl/isl_recognition_factory.dart';
import 'package:signtalk/services/logs/activity_log_service.dart';
import 'package:signtalk/services/media/camera_preview_service.dart';
import 'package:signtalk/services/notices/notice_center.dart';
import 'package:signtalk/services/permissions/device_permission_status.dart';
import 'package:signtalk/services/preferences/sign_talk_preferences.dart';
import 'package:signtalk/services/speech/speech_recognition_service.dart';
import 'package:signtalk/services/speech/text_to_speech_service.dart';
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
        await tester.enterText(
          find.byType(TextFormField).at(0),
          AuthService.demoUserId,
        );
        await tester.enterText(
          find.byType(TextFormField).at(1),
          AuthService.demoPassword,
        );
        await tester.pumpAndSettle();

        final signInBtn = find.text('Sign In');
        await tester.ensureVisible(signInBtn);
        await tester.tap(signInBtn);
        await tester.pumpAndSettle();

        expect(find.byType(SignTalkLogo), findsWidgets);
        expect(find.text('Hello, Demo!'), findsOneWidget);
        expect(find.text('Communication,\nwithout barriers.'), findsNothing);
        expect(find.text('Start a Conversation'), findsOneWidget);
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

  for (final size in const <Size>[Size(320, 568), Size(1080, 768)]) {
    testWidgets(
      'Home renders cleanly with 1.5x text scale at ${size.width.toInt()}x${size.height.toInt()}',
      (WidgetTester tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });

        await AuthService.instance.login(
          userId: AuthService.demoUserId,
          password: AuthService.demoPassword,
        );

        final speech = SpeechRecognitionService();
        final tts = TextToSpeechService();
        final camera = CameraPreviewService.create();
        final isl = SmoothedIslRecognitionService(createIslRecognitionAdapter());
        addTearDown(() {
          speech.dispose();
          tts.dispose();
          camera.dispose();
        });

        await tester.pumpWidget(
          SignTalkScope(
            preferences: SignTalkPreferences.instance,
            authService: AuthService.instance,
            speechRecognition: speech,
            textToSpeech: tts,
            cameraPreview: camera,
            permissionStatus: DevicePermissionStatus(),
            conversationDraft: ConversationDraft(),
            islRecognition: isl,
            activityLogs: ActivityLogService(),
            contacts: ContactBook(),
            conversations: ConversationStore(),
            favoriteSigns: FavoriteSigns(),
            notices: NoticeCenter(),
            child: MaterialApp(
              home: Scaffold(
                body: SafeArea(
                  child: HomeScreen(
                    onSignToTextTap: () {},
                    onSpeechToTextTap: () {},
                    onOpenConversations: () {},
                    onOpenContacts: () {},
                    onOpenLogs: () {},
                    onProfileTap: () {},
                    onLearnTap: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Hello, Demo!'), findsOneWidget);
        expect(find.text('Start a Conversation'), findsOneWidget);
        expect(find.text('Find by Username'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
