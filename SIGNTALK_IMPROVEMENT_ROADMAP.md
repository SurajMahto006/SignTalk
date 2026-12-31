# SignTalk — Prioritized Improvement Roadmap

**Guiding Principle:** Prioritize core assistive communication, security/privacy, and cross-branch stability over cosmetic polish or speculative ML features. Do not claim production readiness or live webcam accuracy until verified end-to-end on real devices.

---

## P0 — Essential Functionality & Security Blockers (Must Fix Immediately)

1. **Reconcile Local `main` (`c0c80aa` + Uncommitted Work) with `origin/main` (`f49f879` PR #9)**
   - Commit local Firebase Auth, `CallPresence`, `createIslBrowserRecognizer()`, and `web/v2/` work safely, merge `origin/main` (`f49f879`), resolve the 10 overlapping files (`video_call_screen.dart`, `webrtc_call_service.dart`, `server.js`, `signaling-room.js`, `conversations_screen.dart`, `cloud_database.dart`, `conversation_store.dart`, `build/web/*`), and run `flutter pub get && flutter analyze && flutter test && npm test`.
   - *Goal:* One unified, compiling, buildable codebase containing both Username Calling / ISL / Firebase Auth and Gemini Live Captions (`Share CC`).
2. **Patch Critical Security & Privacy Vulnerabilities**
   - Close public unauthenticated reads on Firestore `/handles/{handle}` (`allow get: if true;` leaking `{uid, email}`) and enforce field immutability in `firebase/firestore.rules`.
   - Add Firebase Auth ID token verification (`firebase-admin`) + `maxPayload` + per-user rate limiting + non-overwritable `inboxes` + room authorization to `tools/signaling-server/server.js` (protecting both P2P calls/chat and the Gemini API key quota).
   - Remove offline password bypass & weak local credential storage for cloud users in `AuthService`, add rollback in `CloudDatabase.registerAccount`, and align Settings Privacy Policy text with actual persistence/audio retention.
3. **Fix Inverted Camera Permission Bug & Unblock `SpeechToTextScreen`**
   - Ensure camera denial reports `granted: false` (`camera_preview_web.dart`), report WebRTC call media permissions to `DevicePermissionStatus`, and uncouple speech recognition startup from camera success (`origin/main` PR #9 + explicit manual Listen button).
4. **Diagnose Live Chrome `v2` ISL Failures Using Exported Webcam Captures**
   - Collect real `Download Last Isolated Clip (JSON)` recordings from Chrome physical webcam (`48.Hello`, `Happy`, `Thankyou`, `IDLE`) to measure exact `MediaPipe Tasks` vs Holistic `.pkl` drift before touching model architecture.

---

## P1 — Important Functional & Reliability Improvements

1. **Reliable Two-Device WebRTC Calling Over Real Networks**
   - Deploy/configure TURN server credentials (`TURN_URL`, `TURN_USERNAME`, `TURN_CREDENTIAL`), implement WebSocket auto-reconnect + `restartIce()` on `disconnected`, gate `VideoCallScreen._beginCall()` on actual callee `accepted: true` response, and verify across two physical devices on separate networks (Wi-Fi <-> mobile hotspot).
   - Either wire the `ConversationsScreen` Audio Call button to audio-only WebRTC (`video: false`) or remove the fake `SnackBar` trigger.
2. **Productionize SignTalk `v2` ISL Recognition & Replace Legacy `54`-Feature Model**
   - Record multi-signer webcam dataset (`>= 6–8` signers + `IDLE`) using `web/v2/collector.html`; retrain & export `TemporalCNNV2` (and compare against `BiLSTMAttentionV2`) with genuine signer-disjoint evaluation.
   - Connect the validated `v2` model + motion/UNKNOWN/hysteresis gates + `IslSentenceComposer` (`isl_sentence_composer.dart`) into `SignToTextScreen` and `VideoCallScreen`, removing dead `gesture_recognizer.js` / legacy unmasked paths.
   - Either connect `tools/isl-sidecar/server.py` (`engine.py`) to real `v2`/PyTorch inference or remove dead sidecar placeholders.
3. **Consolidate Contacts & Fix Conversation / Auth State Reliability**
   - Unify `ContactsService` (`ContactsScreen` mock data) and `ContactBook` (`Chats`/Firestore) into one backed contact service.
   - Ensure `ConversationsScreen` persistent chat clearing, `fromMe` incoming labels, TTS on `_SignBubble`, `captionsEnabled` preference enforcement, and `AuthScreen` tooltip/status/reset validation work cleanly.
4. **Fix Speech Engine Edge Cases & Build / CI Pipeline**
   - Ensure PR #9's `SpeechRecognitionService._engineOwners` fix, Indian language options (`en_IN`, `hi_IN`, `mr_IN` where supported), and cross-origin Gemini caption support (`allowedCaptionOrigin` + token auth) are verified cleanly.
   - Move `flutter build web --release` into a multi-stage `Dockerfile`, stop tracking `build/web/` in Git, configure `.github/workflows/ci.yml` (`flutter analyze`, `flutter test`, `npm test`, `web/v2` JS & Python tests), and add unit tests for `WebRtcCallService`, `CallPresence`, `SpeechRecognitionService`, `TextToSpeechService`, `server.js`, and Firestore Emulator rules.

---

## P2 — Performance, Accessibility & Mobile Readiness

1. **WCAG Accessibility & Usability Pass**
   - Replace `GestureDetector`/`InkWell` gaps with keyboard-focusable semantic buttons & `Tooltip`s (`HomeScreen`, `MainShell`, `ContactListScreen`, `ConversationsScreen`, `LearnIslScreen`, tool headers).
   - Fix `9px` local PiP captions, respect OS accessibility text scaling above `1.15`, enforce WCAG contrast on `_HeroCard` (`white70` on `#2F9BF4`), and handle browser Back navigation with `PopScope`/routing.
2. **State Management & Memory Hygiene**
   - Break up `SignTalkApp`'s 10-notifier root `Listenable.merge` around `MaterialApp` into targeted subtree listeners; await or gate initial `.load()` states cleanly; dispose all services cleanly; replace silent `catch (_) {}` blocks with structured error notices.
3. **Learn ISL & Visual Glossary Expansion**
   - Have an ISL expert validate the core 20–30+ demo vocabulary (`validated_by_isl_expert: true`), add word-level sign demonstration videos (`assets/signs/`) beyond the 36 alphanumeric clips, and add play/pause + error handling in `LearnIslScreen`.
4. **Native Android App Foundations (If Android Deployment Is Required)**
   - Generate `android/` (`AndroidManifest.xml`, permissions, Firebase config), implement native `camera` preview & `permission_handler`, and evaluate ONNX/TFLite + native MediaPipe Tasks execution for offline Android ISL inference.
5. **Observability & Scaling**
   - Add structured JSON logging + `/healthz` dependency telemetry in `server.js`, add Sentry/Crashlytics error reporting, and increase/autosize `fly.toml` / Railway memory budget beyond `256mb`.

---

## P3 — Optional Advanced Research Features

1. **Non-Manual ISL Recognition:** Integrate `FaceLandmarker` (eyebrows, head nod/shake, mouthing) and full 21-joint hand geometry for grammatical ISL distinctions (negation, WH-questions, polarity).
2. **True Continuous Sign Language Recognition (CSLR):** Transition from segmented isolated clips (`T = 32` windows) to CTC / sliding temporal-transformer decoding for connected multi-sign streams.
3. **Context-Aware ISL-to-Text Grammar Translation:** Upgrade `IncludeGlossPhrases` (`5` templates) to an ISL-SOV-aware gloss-to-English/Hindi phrase translator while keeping raw gloss visibility for transparency.
4. **Expressive Sign Avatar / Video Synthesis for Text-to-Sign:** Render continuous Text-to-Sign responses smoothly for non-manual feedback rather than text-only gloss hints.

---

## Recommended Phased Execution Sequence & Release Gates

| Phase | Scope | Release Gate (Evidence Required) |
| :--- | :--- | :--- |
| **Phase 0: Stabilize & Secure** | `P0` Git reconciliation, Firestore/WS/Auth security hardening, privacy text fix, Chrome `v2` clip capture diagnostics | `flutter analyze` (0 issues), all Dart/JS/Python/`server.js` tests green, Firebase Emulator rules pass, real Chrome `v2` clip JSON captured |
| **Phase 1: Reliable Two-Way Comm** | `P1` TURN + ICE/WS reconnect, Audio call wiring, unified Contacts, Gemini/STT cross-origin + CI/multi-stage Docker | Passing two-device Wi-Fi <-> Cellular WebRTC + captions + chat E2E test; automated GitHub Actions CI green on every PR |
| **Phase 2: Validated Live ISL (`v2`)** | `P1` Multi-signer webcam + `IDLE` dataset, `TemporalCNNV2` JS export, Flutter integration + `IslSentenceComposer` | Signer-disjoint held-out test metrics + live physical webcam evaluation logged without fabricated accuracy |
| **Phase 3: Accessibility & Android** | `P2` Screen-reader/contrast/navigation polish, root rebuild cleanup, word-level ISL assets, optional `android/` native port | Keyboard + screen-reader walkthrough passed; Android APK smoke test (if Android targeted) |
