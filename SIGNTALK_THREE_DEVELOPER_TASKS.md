# SignTalk — Three-Developer Task Breakdown & Conflict Prevention Plan

**Prerequisite Before Starting:** Reconcile local `main` (`c0c80aa` + uncommitted local edits) with remote `origin/main` (`f49f879`, PR #9) on an integration branch so no work from Firebase Auth, `CallPresence`, `web/v2/`, or Gemini Live Captions is lost.

---

## Developer 1 — AI/ML and Sign Recognition

**Primary Ownership:** `web/v2/`, `web/isl_recognizer.js`, `web/include/`, `tools/isl-sidecar/`, `lib/services/isl/`, `assets/signs/`

### Tasks
1. **[P0] Capture & Replay Live Chrome `v2` Clips to Diagnose `48.Hello` Domain Shift**
   - Use the newly added `Download Last Isolated Clip (JSON)` control in [web/v2/demo.html](file:///c:/Users/Lenovo/Desktop/SignTalk/web/v2/demo.html) to record real desk-webcam attempts (`48.Hello`, `3.happy`, `55.Thankyou`, `IDLE`).
   - Replay recorded JSONs through `classifyIsolatedClip`, `SlidingSignRecognizer`, and Python `preprocess_clip` to measure exact MediaPipe Tasks (`PoseLandmarker` + `HandLandmarker`) vs Holistic `.pkl` distribution shift (missing hip/elbow joints, wrist velocity spikes, `BiLSTMAttentionV2` bias).
2. **[P0] Collect Multi-Signer Webcam Training Set & Explicit `IDLE` Class**
   - Collect isolated + continuous clips across `>= 6–8` signers + diverse `IDLE` recordings using `web/v2/collector.html`.
   - Enforce signer-disjoint `train/val/test` splits via `isl_v2/split_generator.py` so real test metrics replace `known_signer_count: 0` legacy figures.
3. **[P1] Export `TemporalCNNV2` (or Augmented Retrained `v2` Model) to Browser**
   - Extend `tools/isl-sidecar/isl_v2/export_v2_weights.py` beyond `bilstm` (`TemporalCNNV2` achieved `100%` test vs `87.5%` BiLSTM at `7x` faster CPU inference `0.164 ms/clip`).
   - Implement matching JS inference layer in `web/v2/v2_inference.js` and add Python/JS bit-exact logit parity tests.
4. **[P1] Wire Verified `v2` Pipeline into Flutter (`SignToTextScreen` & `VideoCallScreen`)**
   - Decide single production browser recognizer interface (`lib/services/isl/isl_browser_*.dart` vs `BrowserIslRecognitionAdapter`).
   - Replace/upgrade the unmasked `54`-feature legacy `web/isl_recognizer.js` (`0.25` threshold, no `UNKNOWN`, no motion gate) with the `(32, 135)` pipeline + `UNKNOWN`/motion/hysteresis gates, and delete unused `web/gesture_recognizer.js` / dead adapter paths cleanly (`web/index.html:44`).
5. **[P1] Integrate `IslPredictionSmoother` & `IslSentenceComposer`**
   - Wire `lib/services/isl/isl_sentence_composer.dart` and `isl_prediction_smoother.dart` (currently `0` callers in `lib/`) into `SignToTextScreen` and `VideoCallScreen` so pause-delimited words form coherent utterances rather than unbounded duplicates.
6. **[P1] Clean Up or Connect `tools/isl-sidecar/` Python HTTP Server**
   - Either replace `_predict_openhands_placeholder()` in `tools/isl-sidecar/engine.py` with real `include_words_best.pt` / `v2` `(32, 135)` inference + `pose_from_frames.py` alignment, or formally archive the sidecar if all inference remains browser-only.
7. **[P2] ISL Expert Validation & Word-Level Visual Sign Assets**
   - Coordinate ISL-knowledgeable review to resolve `"validated_by_isl_expert": false` across `vocabulary_30_provisional.json` and `demo_manifest.json`.
   - Expand `TextToSignReference` beyond 4 movement notes and add word-level clips/visuals alongside the existing 36 alphanumeric videos in `assets/signs/`.
8. **[P3] Non-Manual ISL Features (FaceMesh) & 21-Joint Hand / Android Export**
   - Prototype adding `FaceLandmarker` non-manual signals (eyebrow/head/mouth) + full 21-joint hand vectors, plus ONNX/TFLite export for future native Android.

---

## Developer 2 — Flutter Application and UI/UX

**Primary Ownership:** `lib/app/`, `lib/screens/`, `lib/widgets/`, `lib/theme/`, `lib/services/{media,permissions,preferences,logs,contacts,communication}/`

### Tasks
1. **[P0] Fix Inverted Web Camera Permission Reporting (`camera_preview_web.dart`)**
   - Apply/verify `final denied = _isPermissionError(e); _lastPermissionGranted = denied ? false : null;` (`origin/main` fix), wire WebRTC call camera/mic outcomes into `DevicePermissionStatus`, and test denied vs unavailable states.
2. **[P1] Unify Disconnected Contact Stores (`ContactsService` vs `ContactBook`)**
   - Replace the separate mock directory (`ContactsService` in `st_contacts_list`) and simulated request acceptance with one shared Firestore-synced contact model used identically by `HomeScreen`, `ContactsScreen`, `ContactListScreen`, and `MainShell`.
3. **[P1] Fix Fake Audio Call Button & Broken `ConversationsScreen` UX**
   - Wire the `_ConversationsHeader` phone button to audio-only WebRTC (`video: false`) via `CallPresence` + `WebRtcCallService` (or remove placeholder UI until ready).
   - Ensure `ConversationsScreen` calls `ConversationStore.clearMessages` persistently, uses real message dates (`chat_time.dart`), labels incoming peer bubbles accurately (`fromMe ? 'You' : contactName`), and enables TTS on `_SignBubble`.
4. **[P1] Wire `captionsEnabled` Preference & Decouple Root `MaterialApp` Rebuilds**
   - Read `SignTalkPreferences.captionsEnabled` inside `VideoCallScreen`, `SpeechToTextScreen`, and `ConversationsScreen`.
   - Replace the 10-notifier `Listenable.merge` wrapping `MaterialApp` in `sign_talk_app.dart` with scoped `ListenableBuilder`s, safely handle async initialization states, dispose all app-owned `ChangeNotifier`s in `dispose()`, and remove the uninitialized fallback `ContactsService()` in `SignTalkScope.contactsOf`.
5. **[P1] Fix `AuthScreen` & `LearnIslScreen` Bugs**
   - Fix password tooltip boolean mismatch (`_obscurePassword` at `auth_screen.dart:896`), remove duplicate `'Normal person'`/`'Normal'` status strings, add reset-password form validation & OTP resend cooldown.
   - Add play/pause button and concurrency guard (`_open()` race) in `LearnIslScreen`.
6. **[P1] Implement Real Back-Button Navigation (`PopScope` / Router) & Consistent Notices**
   - Support browser/mobile Back navigation across `_activeTool`, `_chatContact`, `_videoCallOpen`, and tabs in `MainShell`.
   - Replace custom bell buttons in `HomeScreen` and `SettingsScreen` with `NoticeBellButton` -> `showNoticeSheet`, and surface swallowed web interop errors cleanly instead of `catch (_) {}`.
7. **[P2] Accessibility Overhaul (`Semantics`, Contrast, Resizable Captions)**
   - Replace raw `GestureDetector` action buttons (`HomeScreen._RoundIconButton`) and unlabeled `InkWell`s (`MainShell._NavItem`, contact add, send button, tool headers) with accessible semantic controls and `Tooltip`s.
   - Increase `VideoCallScreen` local PiP caption size (`>= 13–14px`), remove fixed text-scale ceiling (`1.15`) overriding OS accessibility settings, and fix low-contrast `white70` on gradient blue in `_HeroCard`.
8. **[P2] Scaffold Native Android Platform Project (`android/`)**
   - When native mobile scope begins, run `flutter create . --platforms=android`, add `AndroidManifest.xml` (`CAMERA`, `RECORD_AUDIO`, `INTERNET`), native `camera` preview plugin, and `permission_handler`.

---

## Developer 3 — Speech Processing, Accessibility Captions, Backend & System Integration

**Primary Ownership:** `lib/services/{speech,webrtc,auth,cloud}/`, `tools/signaling-server/`, `firebase/`, `Dockerfile`, `.github/`, `web/{call_audio,caption_pcm,standalone_speech}.js`, `test/` integration

### Tasks
1. **[P0] Reconcile `origin/main` (`f49f879` PR #9) With Local `main` (`CallPresence` + Firebase Auth + `VideoCallScreen`)**
   - Merge `tools/signaling-server/{server.js,signaling-room.js,test/signaling-room.test.js}` so both Gemini/PCM captions (`gemini.js`, `caption-config.js`) and `CallPresence` (`register`, `invite`, `chat`, `ping`) coexist cleanly.
   - Reconcile `webrtc_call_service.dart` + `video_call_screen.dart` so `CallPresence` + `createIslBrowserRecognizer()` work alongside `Share CC` (`startSharing` / `startBrowserSharing` / `_SpeechStrip`) without dead `releaseMicForSpeechRecognition()` calls.
2. **[P0] Fix Firestore Public `/handles/{handle}` Leak & Harden Rules (`firebase/firestore.rules`)**
   - Stop `allow get: if true;` exposure of `{uid, email}` on `/handles/{handle}` (switch handle->email resolution to an authenticated/rate-limited Cloud Function or sign in directly via email/Google/phone without world-readable handles).
   - Validate immutable fields (`authUid`, `createdAt`, `role`) on `/users/{userId}` writes and add Firebase Emulator tests.
3. **[P0] Authenticate & Rate-Limit WebSocket Signaling + Gemini Quota Proxy**
   - Verify Firebase Auth ID tokens (`firebase-admin`) on WS connection in `tools/signaling-server/server.js`; derive `ws.uid` from verified token rather than trusting client `register(userId)` or `fromUserId`.
   - Enforce `maxPayload`, room membership checks, randomized/unguessable room tokens instead of `c-<a>-<b>`, per-user rate limits, and origin/token checks covering cross-origin Firebase->Railway deployments (`allowedCaptionOrigin`).
4. **[P0] Fix `AuthService` Weak Password Storage, Offline Auth Bypass & Signup Rollbacks**
   - Eliminate client-side `SharedPreferences` password-hash storage (`st_user_credentials_v1`), legacy plaintext fallback, and local offline password bypass for cloud accounts (`auth_service.dart:340`).
   - Roll back/delete newly created Firebase Auth users in `CloudDatabase.registerAccount` if writing `/handles` or `/users` fails.
5. **[P0] Align Privacy Policy Text With Actual Persistence & Audio Sharing**
   - Update `SettingsScreen` Privacy Policy (`lines 187-190`) to accurately disclose `SharedPreferences` (`localStorage`), Cloud Firestore persistence, signaling RAM queues, and browser/Gemini speech audio transmission, and wire a working Account & Data Deletion flow.
6. **[P1] Provision TURN Server & Implement WebRTC/WebSocket Reconnect + Call Acceptance Gate**
   - Configure `TURN_URL`, `TURN_USERNAME`, `TURN_CREDENTIAL` in Railway / `--dart-define`; add WebSocket exponential reconnect + `restartIce()` on `RTCIceConnectionStateDisconnected`.
   - Wait for `CallPresence` callee acceptance (`accepted: true`) before initializing caller PeerConnection/camera in `VideoCallScreen._beginCall`.
7. **[P1] Fix `SpeechToTextScreen` Camera-Free Startup, Singleton Bug & Indian Language Support**
   - Merge PR #9's uncoupled mic/camera startup + `_engineOwners` singleton fix + Gemini-first flow with manual Start/Retry controls; expand locale selector beyond `en_US`/`en_IN` to `hi_IN`/`mr_IN` and validate TTS on physical Android Chrome.
8. **[P1] Replace Committed `build/web/` With Multi-Stage Docker Build & Add CI/CD + Real Tests**
   - Update `Dockerfile` to run `flutter build web --release` cleanly; remove `build/` from Git tracking; add `.github/workflows/ci.yml` running `flutter analyze`, `flutter test`, `npm test` (`tools/signaling-server`), `web/v2/test_v2_js.mjs`, and `pytest`.
   - Add automated mocked WS/PeerConnection tests for `WebRtcCallService`, `CallPresence`, `SpeechRecognitionService`, `TextToSpeechService`, and full `server.js` handlers, plus two-device & `fly.toml`/Railway load verification.

---

## Shared Files & Git Conflict Prevention Matrix

Developers **must** coordinate before editing these shared boundary files:

| Shared File | Owning Developers | Conflict Risk & Coordination Rule |
| :--- | :--- | :--- |
| `lib/screens/conversations/video_call_screen.dart` | Dev 1 (ISL UI), Dev 2 (Call UI), Dev 3 (WebRTC / Share CC) | **Highest conflict file.** Dev 3 completes PR #9 + `CallPresence` skeleton first; Dev 1 only touches `_signs` / `_partnerWords` / `IslSentenceComposer` hook; Dev 2 handles layout/PiP accessibility afterward. |
| `lib/screens/conversations/conversations_screen.dart` | Dev 2 (Chat UI / Clear Chat / Audio button), Dev 3 (Dictation / Gemini STT / Firestore sync) | Dev 3 merges PR #9 `clearMessages` + `chatDayLabel` + `preferGemini` with local `fromMe`; Dev 2 layers `Audio Call` + accessibility/bubble UI changes after. |
| `lib/screens/translate/sign_to_text_screen.dart` | Dev 1 (v2 recognizer / composer), Dev 2 (Camera permissions / UI / accessibility) | Dev 1 edits recognition polling & composer hook (`IslRecognitionAdapter`); Dev 2 edits UI/permissions/semantics via clean widget callbacks. |
| `lib/screens/translate/speech_to_text_screen.dart` | Dev 2 (UI / accessibility), Dev 3 (Gemini + STT lifecycle) | Dev 3 merges PR #9 startup decoupling first; Dev 2 adjusts layout/accessibility without altering `_speech` lifecycle. |
| `lib/app/main_shell.dart` & `sign_talk_app.dart` | Dev 2 (Nav / `PopScope` / scoped builders), Dev 3 (`CallPresence` / `AuthService`) | Keep `CallPresence` logic encapsulated behind `CallPresence` service callbacks; Dev 2 manages `Navigator`/`ListenableBuilder` boundaries. |
| `web/index.html` | Dev 1 (`isl_recognizer.js` / `v2` / removing `gesture_recognizer.js`), Dev 3 (`call_audio.js` / `standalone_speech.js`) | Never hand-edit `build/web/`; only edit `web/index.html` and let `flutter build web --release` regenerate output. |
| `pubspec.yaml` & `pubspec.lock` | Dev 1 (native ML plugins later), Dev 3 (`dart_webrtc` / Firebase / monitoring) | Only one PR modifies `pubspec.yaml` at a time, running `flutter pub get` cleanly. |
| `lib/services/webrtc/webrtc_call_service.dart` & `tools/signaling-server/server.js` | Dev 3 primary; Dev 1 (`isl_caption` relay payload only) | Keep `isl_caption` message schema frozen in `signaling-room.js` so Dev 1 & Dev 3 do not collide. |
