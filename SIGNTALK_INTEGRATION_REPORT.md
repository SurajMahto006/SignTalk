# SignTalk — Git Integration Report (`origin/main` PR #9 + Local Backup)

**Date:** December 31, 2026  
**Integration Branch:** `integration/sign-talk-complete` (branched from `origin/main` @ `f49f879`)  
**Untouched Backup Branch:** `backup/sign-talk-before-sync-2026-12-31` (`731ddb3` -> `7f7fdaf` -> `c0c80aa`)  
**Untouched Local `main`:** `c0c80aa`

---

## 1. Git Integration History

1. Verified clean initial state on `backup/sign-talk-before-sync-2026-12-31` (`731ddb3`) and fetched `origin` (`origin/main` at `f49f879` merging `76630b9`: *"Add Gemini live captions for calls and speech transcription"*).
2. Created `integration/sign-talk-complete` from `origin/main` (`f49f879`).
3. Cherry-picked both backup commits in original chronological order:
   - `7f7fdaf` -> integrated as commit `df72de8` (Firebase Auth, `CallPresence`, browser ISL, security/privacy fixes, cleanup, rebuilt `build/web`, and audit docs).
   - `731ddb3` -> integrated cleanly as commit `2d1112b` (SignTalk `v2` datasets, PyTorch checkpoints, Python/JS tests, and `web/v2/` browser demo).
4. Added this report (`SIGNTALK_INTEGRATION_REPORT.md`) on `integration/sign-talk-complete`. Neither `backup/sign-talk-before-sync-2026-12-31`, `main`, nor `origin/main` was overwritten, reset, rebased, or pushed.

---

## 2. Files Added, Modified, and Deleted Across the Integration

- **Added on `integration/sign-talk-complete` (`HEAD` vs `origin/main`):**
  - Dart app & tests (`6`): `lib/services/isl/{browser_isl_adapter_stub.dart,browser_isl_adapter_web.dart,browser_isl_recognition_adapter.dart,include_word_list.dart}`, `lib/services/webrtc/call_presence.dart`, `test/browser_isl_adapter_test.dart`.
  - Firebase config (`1`): `firebase.json`.
  - SignTalk `v2` ML pipeline, models, datasets & tests (`48`): `tools/isl-sidecar/data_v2/*`, `tools/isl-sidecar/experiment-results/v2_demo10/*`, `tools/isl-sidecar/isl_v2/*`, `tools/isl-sidecar/tests_v2/*`, `web/v2/*`.
  - Audit & integration docs (`6`): `SIGNTALK_COMPLETE_AUDIT.md`, `SIGNTALK_LIMITATIONS.md`, `SIGNTALK_THREE_DEVELOPER_TASKS.md`, `SIGNTALK_IMPROVEMENT_ROADMAP.md`, `SIGNTALK_WORK_AND_CLEANUP_REPORT.md`, `SIGNTALK_INTEGRATION_REPORT.md`.
- **Preserved from PR #9 (`origin/main` `f49f879`):**
  - `GEMINI_CAPTIONS.md`, `Dockerfile` (`ENV SIGNALING_HOST=0.0.0.0`, copies `gemini.js` & `caption-config.js`), `.dockerignore`, `.railwayignore`, `pubspec.yaml` (`dart_webrtc: ^1.8.2`), `web/{call_audio.js,caption_pcm.js,standalone_speech.js}`, `lib/services/speech/{call_audio*.dart,gemini_speech*.dart,speech_recognition_service.dart}`, `lib/screens/translate/speech_to_text_screen.dart`, `lib/services/media/camera_preview_web.dart`, `lib/services/communication/chat_time.dart`, `tools/signaling-server/{gemini.js,caption-config.js,smoke/*,test/*}`.
- **Deleted during integration (`18` obsolete/dead files from `7f7fdaf` cleanup):**
  - Replaced HTTP auth stubs: `lib/services/auth/{auth_api.dart,auth_http_client*.dart,auth_redirect*.dart}` (`7`).
  - Abandoned empty auth server: `tools/auth-server/*` (`6`).
  - Superseded static-gesture demo files: `lib/services/gesture/gesture_recognizer_{service,stub,web}.dart`, `web/gesture_recognizer.js`, `build/web/gesture_recognizer.js` (`5`).

---

## 3. Conflict-Resolution Decisions

1. **[`lib/screens/conversations/video_call_screen.dart`](lib/screens/conversations/video_call_screen.dart) & [`lib/services/webrtc/webrtc_call_service.dart`](lib/services/webrtc/webrtc_call_service.dart):**
   - Kept `7f7fdaf`'s username calling (`CallPresence` `peerUserId`/`roomId`/`outgoing`/`presence`, `_beginCall()`, `_answerSub`, `_quickCaption` quick-message bar) and 262-class live-call ISL recognition (`_signs = createIslBrowserRecognizer()`).
   - Combined PR #9's Gemini/Browser **Share CC** live captions (`_SpeechStrip`, `Share live captions?` dialog, `_call.startSharing()`, `_call.startBrowserSharing()`, `_call.stopSharing()` on close), removing dead `_LobbyPanel`/`_AssistancePanel`/`createGestureRecognizerService()` and redundant muted-mic `_captions`/`_speech` fields.
   - Restored `WebRtcCallService.sendSpeechCaption()` so `_quickCaption` continues working alongside `Share CC`.
2. **[`lib/screens/conversations/conversations_screen.dart`](lib/screens/conversations/conversations_screen.dart), [`lib/services/communication/conversation_store.dart`](lib/services/communication/conversation_store.dart), and [`lib/services/cloud/cloud_database.dart`](lib/services/cloud/cloud_database.dart):**
   - Kept PR #9's `chat_time.dart`, `ListenableBuilder`, `clearMessages`, and `_syncThread` write serialization, and preserved `fromMe` on `StoredChatMessage` + `CloudDatabase.saveMessage` + `_TypedBubble` (`You` vs `Partner`). Removed dead `_loadSavedMessages` / `_store` and fixed a duplicate `conversations.append()` call created during auto-merge.
   - Added `fromMe` persistence unit test in `test/conversation_store_test.dart` and updated `test/buttons_navigation_test.dart` to exercise `Chats -> Demo contact -> Say Hello -> Clear conversation messages` cleanly.
3. **[`tools/signaling-server/server.js`](tools/signaling-server/server.js), `signaling-room.js`, `caption-config.js`, and tests:**
   - Kept PR #9's `transcription_start`/`transcription_stop`, `caption_start`/`caption_stop`, binary PCM audio relay, `peer_left` `role` reassignment, and `maxPayload: 256 * 1024`.
   - Combined `7f7fdaf`'s `ping`, `register`, `invite`, `chat`, `call_response`, `inboxes`, `pendingChats`, and `unregisterInbox` on close.
4. **[`web/index.html`](web/index.html) & `build/web/*`:**
   - Kept all 4 active browser scripts (`call_audio.js`, `standalone_speech.js`, `video_frame_capture.js`, `isl_recognizer.js`) with dead `gesture_recognizer.js` removed.
   - Never manually merged minified `build/web/main.dart.js`; regenerated the full bundle via `flutter build web --release`.

---

## 4. Firebase, Auth, Camera, Speech & Security Hardening

- **Firebase Auth & CloudDatabase:**
  - Preserved email/password, `@handle` resolution, Google sign-in (`GoogleAuthProvider` popup), and Phone OTP flows.
  - Added Auth account deletion rollback in `CloudDatabase.registerAccount()` if writing `handles/{userId}` or `users/{userId}` fails (`credential.user?.delete()`).
  - Fixed `AuthService.login()` so when Firebase Auth is reachable (`!cloud.unavailable`) and rejects credentials, stale local password hashes in `SharedPreferences` can no longer bypass Firebase rejection.
- **Firestore Security Rules (`firebase/firestore.rules`):**
  - Tightened `/handles/{handle}` schema (`hasOnly(['uid', 'email'])`, explicit `allow list: if false`) and enforced `^[a-z0-9_.]{3,32}$`, handle ownership consistency, and immutable `authUid`/`createdAt` on `/users/{userId}` updates.
- **Privacy Policy Disclosure (`lib/screens/settings/settings_screen.dart`):**
  - Replaced misleading `"stay in memory until you refresh"` text with accurate disclosure of local browser storage, Cloud Firestore sync, and online speech/Gemini caption audio transmission.
- **WebSocket Signaling Hardening (`tools/signaling-server/`):**
  - Required registered `ws.inboxUserId` for `invite` and `call_response`, added per-socket rate limiting (`80` JSON messages / `10s`), capped `pendingChats` queue map at `500` handles, and added optional `CAPTION_ALLOWED_ORIGINS` support in `caption-config.js`.
- **CallPresence Timer Cleanup (`lib/services/webrtc/call_presence.dart`):**
  - Completed pending `_inviteWait` and `_chatWait` futures inside `CallPresence.stop()` to prevent dangling 4-second timers on dispose.
- **Camera & Speech Verification (from PR #9):**
  - Verified `camera_preview_web.dart` properly sets `_lastPermissionGranted = false` when camera permission is denied.
  - Verified `SpeechToTextScreen` starts microphone recognition independently of camera success/failure and `WebRtcCallService.hangUp()` calls `stopSharing(notify: false)`.

---

## 5. Tests Executed & Actual Results

All checks below ran **after** resolving conflicts, applying security/privacy fixes, and rebuilding `build/web/`:

| Check Command | Result | Scope / Notes |
| :--- | :--- | :--- |
| `flutter build web --release` | **Passed** | Compiled `build/web` cleanly (`√ Built build\web`). |
| `flutter analyze` | **Passed (`No issues found!`)** | Entire Dart codebase. |
| `flutter test` | **63 / 63 passed** | All unit & widget tests (VM `SharedPreferences` mocks; includes updated `buttons_navigation_test.dart` and new `fromMe` persistence test). |
| `node --test web/v2/test_v2_js.mjs` | **8 / 8 passed** | `v2` extractor, segmentation, parity, isolated export replay, and persistent HUD. |
| `npm --prefix tools/signaling-server test` | **12 / 12 passed** | `caption-config.test.js`, `captions.test.js`, `standalone.test.js`, `signaling-room.test.js` (includes new `CallPresence` + `CAPTION_ALLOWED_ORIGINS` checks). |
| `node tools/isl-sidecar/scripts/check_lstm.mjs` | **Passed** | Baseline 262-class JS vs PyTorch parity (`max abs error 0.00000762939453125`). |
| `tools/isl-sidecar/.venv-v2/Scripts/python.exe -m pytest -v tools/isl-sidecar/tests_v2/` | **15 passed, 3 skipped** | 3 `C:\Users\Lenovo\Downloads\INCLUDE` filesystem tests skipped under workspace sandbox boundary. |

### Explicitly Unverified / Untested Live Paths
- Live two-device Chrome WebRTC video + Gemini Live Captions (`models/gemini-transcribe-live-1`) against real network & TURN servers.
- Live Chrome Playwright smoke scripts (`tools/signaling-server/smoke/*.cjs`; `playwright-core` not installed locally via `npm ci`).
- Firebase Emulator / live production Firestore rules execution.
- Physical Chrome webcam `web/v2/` classification (legacy 262-class `SignTalkIsl` preserved as primary browser recognizer).

---

## 6. External Configuration Required Before Production Deployment

1. **Gemini Live Captions (Server Runtime / Local):** Set `GEMINI_API_KEY` (restricted to Generative Language API on Free Tier) and `GEMINI_FREE_TIER_CONFIRMED=true` in Railway runtime env or `%LOCALAPPDATA%\SignTalk\.env`.
2. **Cross-Origin Deployments (Optional):** If hosting the Flutter Web frontend on Firebase Hosting separately from Railway signaling, set `CAPTION_ALLOWED_ORIGINS=https://<your-app-domain>` on the signaling server.
3. **WebSocket Authentication (Recommended Next Hardening):** Full Firebase Admin ID-token verification (`firebase-admin`) on WS connections requires deploying Firebase service account credentials on the signaling server. Currently `/handles/{handle}` `allow get: if true` remains open for pre-login `@handle -> email` resolution unless replaced by a Cloud Function.
4. **WebRTC NAT Traversal:** Configure `TURN_URL`, `TURN_USERNAME`, and `TURN_CREDENTIAL` (`--dart-define` at build time) for reliable calls across restrictive/cellular NATs.
5. **Firestore Rules Deployment:** Deploy updated [`firebase/firestore.rules`](firebase/firestore.rules) with `firebase deploy --only firestore:rules`.
