# SignTalk — Improvement Plan & Cleanup Report

**Generated:** December 31, 2026  
**Workspace:** `C:\Users\Lenovo\Desktop\SignTalk`

This report summarizes the unnecessary files removed in this cleanup pass, files intentionally preserved for compatibility/research, and the concrete things to improve and work on next (cross-referenced with [`SIGNTALK_COMPLETE_AUDIT.md`](SIGNTALK_COMPLETE_AUDIT.md), [`SIGNTALK_LIMITATIONS.md`](SIGNTALK_LIMITATIONS.md), [`SIGNTALK_THREE_DEVELOPER_TASKS.md`](SIGNTALK_THREE_DEVELOPER_TASKS.md), and [`SIGNTALK_IMPROVEMENT_ROADMAP.md`](SIGNTALK_IMPROVEMENT_ROADMAP.md)).

---

## 1. Unnecessary Files Deleted (`11` Files)

1. **Abandoned Custom Auth Server (`tools/auth-server/`, `6` files):**
   - `tools/auth-server/.env.example` (0 bytes)
   - `tools/auth-server/README.md` (0 bytes)
   - `tools/auth-server/migrations/001_auth.sql` (0 bytes)
   - `tools/auth-server/package.json` (0 bytes)
   - `tools/auth-server/server.js` (0 bytes)
   - `tools/auth-server/package-lock.json` (45,037 bytes; orphaned lockfile for an empty `package.json`, superseded by Firebase Auth and unreferenced across code, tests, and `Dockerfile`)
2. **Unused Legacy Static-Gesture Recognizer (`5` files + script tag cleanup):**
   - `lib/services/gesture/gesture_recognizer_service.dart` (0 Dart callers)
   - `lib/services/gesture/gesture_recognizer_stub.dart` (0 Dart callers)
   - `lib/services/gesture/gesture_recognizer_web.dart` (0 Dart callers)
   - `web/gesture_recognizer.js` (superseded by `web/isl_recognizer.js` and `web/v2/`)
   - `build/web/gesture_recognizer.js` (compiled copy of unused script)
   - Removed the dead `<script type="module" src="gesture_recognizer.js"></script>` tag from [`web/index.html`](web/index.html) and [`build/web/index.html`](build/web/index.html) to prevent unnecessary network loads / 404 errors.

### Deliberately Preserved Files (Not Safe to Delete Yet)
- `tools/signaling-server/signaling-logic.js` — Still referenced by [`Dockerfile`](Dockerfile#L5); remove together with updating `Dockerfile` during PR #9 reconciliation.
- `lib/services/gesture/gesture_demo_labels.dart` & `gesture_detection.dart` — Used by `test/gesture_demo_labels_test.dart`, `WebRtcCallService`, and `VideoCallScreen` (`IslCaptionMessage`, `SpeechCaptionMessage`).
- `tools/isl-sidecar/{downloads,.venv-openhands-py39,openhands_assets,scripts,data_v2,isl_v2,experiment-results}` & `web/v2/` — Active ML datasets, virtual environments, baseline checkpoints, and `v2` experiments.
- `tools/isl-sidecar/{server.py,engine.py,pose_from_frames.py}` & `http_isl_recognition_adapter.dart` — Preserved until AI/ML track decides whether to connect `v2`/PyTorch inference or formally archive the sidecar.

---

## 2. What Things to Improve & Work On Next

### Immediate Blockers (`P0` — Do First)
1. **Reconcile Local `main` (`c0c80aa` + uncommitted work) with `origin/main` (`f49f879` PR #9):**
   - Commit local Firebase Auth, `CallPresence`, 262-class live-call ISL adapter, and `web/v2/` files cleanly on a branch, merge `origin/main` (`f49f879`), and resolve the **10 overlapping files** (`video_call_screen.dart`, `webrtc_call_service.dart`, `server.js`, `signaling-room.js`, `conversations_screen.dart`, `cloud_database.dart`, `conversation_store.dart`, `test/buttons_navigation_test.dart`, `build/web/{flutter_bootstrap.js,main.dart.js}`).
   - Restore Gemini Live Captions (`Share CC` in `webrtc_call_service.dart`) alongside `CallPresence` + `createIslBrowserRecognizer()` in `VideoCallScreen`, removing deleted `releaseMicForSpeechRecognition()` calls.
2. **Patch Critical Security & Privacy Vulnerabilities:**
   - Lock down `firebase/firestore.rules` so `/handles/{handle}` is **not** publicly readable (`allow get: if true;` leaks `{uid, email}`) and enforce immutable `authUid`/`createdAt`/`role` fields on `/users/{userId}`.
   - Authenticate WebSocket connections in `tools/signaling-server/server.js` with Firebase Auth ID tokens (`firebase-admin`), verify room membership, add `maxPayload` + per-user rate limits (protecting calls, `inboxes`, and Gemini API quota), and replace predictable `c-<a>-<b>` room IDs.
   - Remove client-side weak SHA-256 credential storage & offline password login bypass for cloud users in `lib/services/auth/auth_service.dart`, and roll back Firebase Auth users if profile creation fails in `CloudDatabase.registerAccount`.
   - Fix `lib/screens/settings/settings_screen.dart` Privacy Policy copy (currently states messages stay only in memory until refresh despite `SharedPreferences`, Firestore, and Gemini/Web Speech usage).
3. **Fix Camera Permission Bug & Speech-to-Text Dead End:**
   - Apply PR #9's fix in `lib/services/media/camera_preview_web.dart` so denied camera permission sets `_lastPermissionGranted = false` instead of `true`.
   - Uncouple microphone speech recognition from camera startup in `SpeechToTextScreen` and add an explicit manual Listen/Retry button.
4. **Capture Real Chrome `v2` ISL Webcam Clips (`Download Last Isolated Clip (JSON)`):**
   - Record real `48.Hello`, `3.happy`, `55.Thankyou`, and `IDLE` captures from `web/v2/demo.html` to diagnose the physical Chrome `Hello -> Happy/Thank you` mismatch before updating models.

### Core Reliability & Feature Fixes (`P1`)
5. **Reliable Two-Device WebRTC Calling:** Configure TURN server credentials (`TURN_URL`, `TURN_USERNAME`, `TURN_CREDENTIAL`), add WebSocket auto-reconnect + `restartIce()` on `disconnected`, gate caller setup on callee `accepted: true`, and wire or remove the fake Audio Call button in `ConversationsScreen`.
6. **Upgrade Production ISL Pipeline (`v2`):** Collect multi-signer webcam clips (`>= 6–8` signers) + `IDLE` data via `web/v2/collector.html`, export `TemporalCNNV2` (`100%` offline test, `0.164 ms` CPU) alongside `BiLSTMAttentionV2`, integrate `v2` + `IslPredictionSmoother` + `IslSentenceComposer` into `SignToTextScreen` and `VideoCallScreen`, and replace the legacy unmasked `54`-dim pipeline.
7. **Unify Contacts & Fix Conversation UX:** Merge `ContactsService` (mock directory) and `ContactBook` (Firestore) into one backed contact list; fix persistent Clear Chat (`clearMessages`), incoming peer bubble labels (`fromMe`), `_SignBubble` TTS, `captionsEnabled` preference enforcement, and `AuthScreen` password tooltip/status cleanup.
8. **Fix Build & CI/CD Pipeline:** Build `flutter build web --release` inside a multi-stage `Dockerfile` instead of tracking `build/web/` in Git; add `.github/workflows/ci.yml` running `flutter analyze`, `flutter test`, `npm test`, `web/v2/test_v2_js.mjs`, and `pytest`; add tests for `WebRtcCallService`, `CallPresence`, `SpeechRecognitionService`, `TextToSpeechService`, `server.js`, and Firestore rules.

### Quality, Accessibility & Future Roadmap (`P2`–`P3`)
9. **Accessibility & Mobile Readiness (`P2`):** Replace raw `GestureDetector` / unlabeled icon buttons with semantic `IconButton`/`Semantics`/`Tooltip`, enlarge `9px` local PiP captions, respect OS accessibility text scaling above `1.15`, fix `_HeroCard` contrast, add `PopScope` Back-button navigation in `MainShell`, decouple root `MaterialApp` `Listenable.merge` rebuilds, and generate `android/` if native mobile APK support is targeted.
10. **Advanced ISL Capabilities (`P3`):** Add non-manual ISL expressions (`FaceLandmarker`) + 21-joint hand landmarks, true continuous sign recognition (CSLR), ISL-grammar translation beyond `IncludeGlossPhrases`, and expert-validated word-level ISL sign videos (`assets/signs/`).
