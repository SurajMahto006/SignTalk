# SignTalk — Complete Technical Audit Report

**Audit Date:** December 30, 2026  
**Repository:** `https://github.com/SurajMahto006/SignTalk`  
**Workspace Audited:** `C:\Users\Lenovo\Desktop\SignTalk`  
**Git Context at Audit Time:**
- **Local checked-out branch:** `main` at `c0c80aa` (*"Publish INCLUDE test metrics for the epoch-507 262-class LSTM"*)
- **Remote `origin/main`:** `f49f879` (*"Merge pull request #9 from SurajMahto006/Kunal-Works"*, merging `76630b9`: *"Add Gemini live captions for calls and speech transcription"*)
- **Sync State:** Local `main` is **2 commits behind** `origin/main` and contains **41 uncommitted tracked changes** (`34` modified + `7` deleted legacy auth HTTP/redirect files) plus **11 untracked directories/files** (Firebase Auth migration, `CallPresence` username call flow, 262-class live-call adapter, `web/v2/`, `tools/isl-sidecar/*_v2`). **10 files collide directly** between `c0c80aa..origin/main` and local uncommitted edits.

---

## 1. Overall Project Readiness Assessment

**Verdict: Experimental Research / Multi-Module Prototype — NOT Production-Ready (and Currently Unmerged Across Branches)**

SignTalk demonstrates real engineering across several subsystems—most notably a working Flutter Web UI shell, WebRTC P2P calling foundations, Firebase Auth/Firestore integration (locally), an offline-trained 262-class INCLUDE BiLSTM (`81.50%` test accuracy on legacy offline features), a validated `v2` `(32, 135)` ISL training/parity pipeline (`TemporalCNNV2` `100%` and `BiLSTMAttentionV2` `87.5%` on 40 offline demo clips), and a new Gemini Live captioning architecture on `origin/main`.

However, **end-to-end production readiness is blocked** by five critical architectural gaps:
1. **Unreconciled Git Divergence:** Collaborator PR #9 (`origin/main` `f49f879`) and local uncommitted development (`Firebase Auth` + `CallPresence` + `live-call ISL` + `v2`) modify the same core call, chat, and signaling files (`video_call_screen.dart`, `webrtc_call_service.dart`, `server.js`, `conversations_screen.dart`, `build/web/main.dart.js`). Pulling directly will break `VideoCallScreen` compilation until reconciled.
2. **ISL Recognition Split & Domain Gap:** Flutter Web still runs the legacy `54`-feature 262-class `web/isl_recognizer.js` model (no aspect normalization, no validity masks, no velocity channels, no `UNKNOWN`/`IDLE`/motion gates). Meanwhile, the newer `(32, 135)` `web/v2/` pipeline is completely disconnected from Flutter, lacks `IDLE` class and multi-signer training data (`known_signer_count: 0`), and still fails physical webcam recognition on `48.Hello` (`Happy`/`Thank you` confusion pending real browser JSON replay).
3. **Web-Only Platform Architecture:** `android/` and `ios/` directories **do not exist** in the repository. All camera, ISL, gesture, and call-audio integrations depend on `dart:js_interop` browser APIs and throw or return unsupported/no-op stubs everywhere outside Flutter Web.
4. **Critical Security & Privacy Defects:** Public unauthenticated reads on Firestore `/handles/{handle}` expose `{uid, email}`; local `AuthService` uses weak single-pass SHA-256 + offline local bypass; WebSocket signaling (`server.js` / `CallPresence`) has **no authentication, no room authorization, no rate limiting**, and allows handle hijacking (`inboxes.set`); UI Privacy Policy contradicts actual `SharedPreferences` + Firestore + Gemini persistence.
5. **Test & Deployment Gaps:** All 60 passing Flutter tests run in-memory on the Dart VM with mocked `SharedPreferences`—with **zero** live/emulated Firebase, WebRTC, Speech, or real-browser E2E coverage, **zero** TURN server configuration, **zero** CI/CD workflows (`.github/` absent), and prebuilt `build/web/` committed into Git.

---

## 2. Feature Verification Matrix (Verified vs Missing vs Untested)

| Subsystem | Classification | Exact Implementation Status & Evidence |
| :--- | :--- | :--- |
| **Flutter Web UI Shell & Navigation** | Verified Working (with edge bugs) | `lib/app/main_shell.dart`, `home_screen.dart`, `settings_screen.dart`, `logs_screen.dart`. Runs & passes 60 VM widget/unit tests, but lacks `PopScope`/route stack for hardware Back button. |
| **Legacy 262-Class ISL Browser Model** | Implemented / Unverified Live Accuracy | `web/isl_recognizer.js` loads `web/include/lstm_manifest.json` + `lstm_weights.bin` (`6,552,600` bytes, epoch 507). Connected to `SignToTextScreen` and `VideoCallScreen`. Offline `.pkl` eval = `81.50%` (`665/816`); lacks `UNKNOWN`/`IDLE`/motion gates. |
| **SignTalk v2 `(32, 135)` ISL Pipeline** | Partially Implemented (Disconnected) | `web/v2/{demo.html,collector.html,v2_inference.js}` + `tools/isl-sidecar/isl_v2/`. Verified Python/JS feature & logit parity (`<1e-5`, 8/8 JS tests, 15/18 pytest). **Zero** references in `lib/` or `web/index.html`. Offline BiLSTM `87.5%`, TCN `100%` (not exported). Live webcam `48.Hello` fails on physical Chrome tests. |
| **Python ISL HTTP Sidecar** | Confirmed Missing (Live Model) | `tools/isl-sidecar/{server.py,engine.py}` uses `_predict_openhands_placeholder()` returning `""` or missing `checkpoints/prototype_clf.npz`. Unused by Flutter screens (`HttpIslRecognitionAdapter`). |
| **MediaPipe Static Gesture Prototype** | Partially Implemented (Unused) | `web/gesture_recognizer.js` (`SignTalkGesture`) loaded in `web/index.html:44` with 4 demo labels (`gesture_demo_labels.dart`), not called by any Flutter screen. |
| **Android / iOS Native Support** | Confirmed Missing | `android/` and `ios/` folders do not exist. `camera_preview_stub.dart`, `isl_browser_stub.dart`, `browser_isl_adapter_stub.dart`, `gesture_recognizer_stub.dart`, `video_frame_capture_stub.dart` all disable core features off-web. |
| **Camera Permission Reporting** | Partially Implemented (Buggy) | `lib/services/media/camera_preview_web.dart:64-67` sets `_lastPermissionGranted = _isPermissionError(e)` — reporting `true` (granted) when permission was actually denied. |
| **WebRTC Video Calling** | Implemented / Untested on 2 Devices | `lib/services/webrtc/webrtc_call_service.dart` + `tools/signaling-server/server.js`. STUN-only default (`turn.env.example` empty), no WS auto-reconnect or `restartIce()`. |
| **Username Call Presence (`CallPresence`)** | Implemented (Local Only) / Untested | `lib/services/webrtc/call_presence.dart` + local `server.js` `register`/`invite`/`chat`. Not in `origin/main`, collides with PR #9, untested in Dart or Node tests. |
| **Audio Call Button** | Confirmed Missing (Fake UI) | `lib/screens/conversations/conversations_screen.dart:515-537` only shows a `'Calling... Ringing...'` `SnackBar`. |
| **Speech-to-Text (`speech_to_text`)** | Partially Implemented / Browser-Limited | Chrome/Edge Web Speech API only (`BROWSER_SPEECH_LIMITATIONS.md`). `SpeechToTextScreen` won't start listening if camera fails (`if (started)`). Local `VideoCallScreen` mutes call mic during STT. |
| **Gemini Live Captions (PR #9)** | Implemented on `origin/main` Only / Untested Live | Exists on `origin/main` (`f49f879`), **not yet pulled locally**. Uses `models/gemini-transcribe-live-1` + Web Audio `caption_pcm.js`. Requires `GEMINI_API_KEY` + `GEMINI_FREE_TIER_CONFIRMED=true`. Mock-tested only (`captions.test.js`); unverified live. |
| **Text-to-Speech (TTS)** | Implemented / Untested on Mobile | `TextToSpeechService` + `text_to_speech_web.dart`. Uses retry polling `[150, 350, 700]` ms and disables `cancel()` on Android Chrome (`line 33`). |
| **Text-to-Sign & Learn ISL** | Partially Implemented | `assets/signs/` has 172 `.mp4` videos for `a–z` & `0–9` only (`SignVideoCatalog`). `TextToSignReference` provides movement notes for 4 words; other 258 INCLUDE words are text placeholders. |
| **ISL Sentence Composition** | Partially Implemented (Bypassed) | `IslSentenceComposer` (`isl_sentence_composer.dart`) is unused. `VideoCallScreen` uses `IncludeGlossPhrases.toTemplateSentence()` (5 fixed 2-word templates + 3 WH-prefixes); `SignToTextScreen` concatenates raw words. |
| **Firebase Auth & Firestore** | Partially Implemented (Security Gaps) | Local workspace adds real Google/Phone/Email Auth + `handles` collection; `firestore.rules:19` exposes `/handles/{handle}` publicly (`allow get: if true`). Zero Firebase emulator/live tests. |
| **Contacts Management** | Partially Implemented (Split Brain) | `ContactsScreen` (`ContactsService` with hardcoded mock users) is completely disconnected from `ContactListScreen`/`MainShell` (`ContactBook` + Firestore). |
| **CI/CD & Production Deployment** | Confirmed Missing / Fragile | `.github/` does not exist. `Dockerfile` copies prebuilt `build/web` (`COPY build/web ./public`) rather than building Flutter. `fly.toml` sets `256mb` RAM. No error tracking or telemetry. |

---

## 3. Architectural Audit by Domain

### A. AI/ML and Sign Recognition
- **Connected vs Disconnected Models:**
  - `web/index.html:43-45` loads `video_frame_capture.js`, `gesture_recognizer.js`, and `isl_recognizer.js`. Flutter (`SignToTextScreen` and `VideoCallScreen`) calls `createIslBrowserRecognizer()` -> `globalThis.SignTalkIsl` (`web/isl_recognizer.js`), which runs the **262-class INCLUDE BiLSTM** (`inputSize: 54`, `hidden: 128`, 4 layers + attention, `web/include/lstm_weights.bin`).
  - Meanwhile, `SignTalkApp` (`lib/app/sign_talk_app.dart:46-47`) initializes `SmoothedIslRecognitionService(createIslRecognitionAdapter())`, which creates `BrowserIslRecognitionAdapter`, `IslPredictionSmoother`, and `IslSentenceComposer`—**none of `lib/` actually calls `recognizeClip()` or `IslSentenceComposer`**.
  - The newer **SignTalk v2** (`web/v2/` + `tools/isl-sidecar/isl_v2/`) implements the `(32, 135)` contract (`x, y, dx, dy, joint_valid` across 27 joints) with `BiLSTMAttentionV2` exported to `web/v2/demo_weights.bin` (`6,625,320` bytes) and `TemporalCNNV2` (`100%` offline test accuracy, not yet exported to JS). `web/v2/` is completely standalone (`demo.html` / `collector.html`) and unwired from Flutter.
- **Dataset Quality, Generalization & Domain Shift:**
  - `tools/isl-sidecar/data_v2/demo10/dataset_report.json` confirms all clips carry `signer_id: "unknown_include_legacy"` (`known_signer_count: 0`), zero browser webcam/IDLE samples, and zero `IDLE` training class.
  - Training used offline AI4Bharat MediaPipe Holistic `.pkl` features (empirically corrected from swapped `vid_shape=(1080, 1920)`, synthetic 25 fps timestamps, `100%` resting left-hand detection at hip `y ~ +1.74` for one-handed signs), whereas live Chrome uses `@mediapipe/tasks-vision@0.10.14` dual `PoseLandmarker` + `HandLandmarker` (`mediapipe_tasks_dual_v1`) from laptop/desk webcams where resting hip hands and elbows are frequently out-of-frame or dropped.
- **Non-Manual Features & Linguistic Scope:** Both `web/isl_recognizer.js` and `web/v2/contract.json` extract **only 27 joints** (`pose [0,2,5,11,12,13,14]` + `10` landmarks per hand `[0,4,5,8,9,12,13,16,17,20]`). Facial expressions (`FaceLandmarker`), eyebrow movement, lip patterns, head nods/shakes, and 11 intermediate finger joints per hand are omitted—making grammatical ISL cues (negation, questions, intensity) undetectable.
- **ISL vs ASL & Expert Validation:** All datasets/vocabularies use Indian Sign Language (INCLUDE + `assets/signs/` alphanumeric clips from `Indian/videos`), with no ASL mixing; however, every v2 manifest/report (`vocabulary_30_provisional.json`, `demo_manifest.json`, `dataset_report.json`, `evaluation_report.json`) explicitly records `validated_by_isl_expert: false`.

### B. Flutter Application, Permissions & Android Compatibility
- **Coarse Root State & Disposal:** `SignTalkApp` (`lib/app/sign_talk_app.dart:76-90`) wraps `MaterialApp` in a `Listenable.merge` of 10 `ChangeNotifier`s (rebuilding the full app root on any chat, draft, notice, or preference change), fires 8 async `.load()` calls unawaited in `initState()`, and disposes only 3 of 12+ stateful services in `dispose()`.
- **Dual Disconnected Contact Models:** `ContactsScreen` edits `ContactsService` (hardcoded mock directory + `localStorage` `st_contacts_list`), while `MainShell` & `ContactListScreen` use `ContactBook` + `CloudDatabase` (`st_contacts_v1`).
- **Navigation & Accessibility:** `MainShell` swaps screens via integer/string state (`_selectedIndex`, `_activeTool`, `_chatContact`, `_videoCallOpen`) without `Navigator` or `PopScope`—breaking browser/Android back buttons. Multiple interactive icons use raw `GestureDetector`/`InkWell` without `Semantics` or `Tooltip`, `HomeScreen._HeroCard` uses `white70` over `#2F9BF4`, `VideoCallScreen` PiP captions render at `9px`, and `SignTalkApp` overrides OS accessibility text scaling with `TextScaler.linear` capped at `1.15`.
- **Android Feasibility:** **Not buildable for native Android today.** Zero `android/` files (`AndroidManifest.xml`, Gradle, `google-services.json`) exist; live camera (`HtmlElementView`), ISL (`@JS('SignTalkIsl')`), gestures, video capture, and WebRTC DOM rendering (`video_RTCVideoRenderer-...`) are strictly web-only.

### C. Speech, TTS, WebRTC & Signaling
- **Speech-to-Text:** Browser `speech_to_text` works reliably only in Chrome/Edge on HTTPS/localhost (`BROWSER_SPEECH_LIMITATIONS.md`). In local workspace `VideoCallScreen`, enabling STT captions mutes the caller's WebRTC mic (`releaseMicForSpeechRecognition`). On `origin/main` (PR #9), `CallAudio` + `caption_pcm.js` streams 16 kHz mono PCM to `tools/signaling-server/gemini.js` (`models/gemini-transcribe-live-1`), which solves mic conflict but caps concurrent streams at `active = 2` globally, restarts every `9m30s` (risking mid-sentence cuts), and is unmerged locally.
- **Language Support:** UI only exposes `en_US` and `en_IN` (`settings_screen.dart:245-256`)—no UI controls for Hindi, Marathi, or regional Indian languages.
- **WebRTC & Signaling Reliability:** Default `iceServers()` is STUN-only (`stun:stun.l.google.com:19302`); without a TURN relay, calls fail across symmetric NAT/mobile carrier networks. `WebRtcCallService` has no WebSocket reconnect and no `restartIce()` on `disconnected`, failing permanently after 45s. `CallPresence` opens a redundant second WebSocket, initiates `_connect()` immediately upon `invite` delivery before callee acceptance, and aborts direct calls if the callee is not registered in `inboxes`.

### D. Backend, Security, Auth & Data Privacy
- **Signaling Server Exposure:** Neither local `server.js` nor `origin/main` `server.js` authenticates WebSocket clients or verifies Firebase tokens. Local `server.js` lets any socket claim and overwrite any `userId` (`inboxes.set`), intercept calls/offline queued messages (`pendingChats`), lacks `maxPayload` (present only in `origin/main`), and exposes predictable room IDs `c-<a>-<b>`. `origin/main`'s Gemini proxy exposes the server's `GEMINI_API_KEY` quota to any client passing a spoofable `Origin` header (`GEMINI_CAPTIONS.md:54`).
- **Firestore Rules & Auth Weaknesses:** Local `firebase/firestore.rules:19` sets `allow get: if true` on `/handles/{handle}`, leaking `{uid, email}` without sign-in; `/users/{userId}` omits server-side schema/role immutability and handle-to-user consistency checks. `AuthService` stores single-pass unsalted SHA-256 credentials in browser `localStorage` (`st_user_credentials_v1`), still accepts legacy plaintext passwords, allows offline local password login even if Firebase rejects (`line 340`), and `CloudDatabase.registerAccount` leaves orphaned Firebase Auth users if subsequent Firestore writes fail.
- **Privacy Policy Misalignment:** `settings_screen.dart:187-190` claims *"Conversation messages and captions stay in memory until you refresh"*, whereas `ConversationStore` and `ActivityLogService` persist history to `SharedPreferences` (`localStorage`) + Firestore, `server.js` queues offline messages in RAM, and Gemini/Web Speech transmit audio externally.

### E. Testing & Deployment
- **Measured Baseline Checks (Current Local Workspace `c0c80aa` + Uncommitted Edits):**
  - `flutter analyze`: **0 issues**
  - `flutter test`: **60 / 60 passed** (all VM-mocked with `SharedPreferences.setMockInitialValues({})`)
  - `npm --prefix tools/signaling-server test`: **5 / 5 passed** (`signaling-room.test.js` only)
  - `node --test web/v2/test_v2_js.mjs`: **8 / 8 passed**
  - `node tools/isl-sidecar/scripts/check_lstm.mjs`: **`max abs error 0.00000762939453125`**
  - `tools/isl-sidecar/.venv-v2/Scripts/python.exe -m pytest -v tools/isl-sidecar/tests_v2/`: **15 passed, 3 skipped** (3 `INCLUDE` dataset tests skipped due to workspace sandbox path guard)
- **Critical Unverified / Untested Areas:** `WebRtcCallService`, `CallPresence`, `VideoCallScreen`, `SpeechRecognitionService`, `TextToSpeechService`, live Firebase Auth/Firestore rules, live physical two-device WebRTC calls, Gemini Live caption API (`origin/main`), Android builds, and Chrome E2E flows (`test:call` Playwright suite on `origin/main` is unmerged locally and mocks media/Gemini).
- **Build & CI/CD Fragility:** No `.github/` workflows exist; `.gitignore` un-ignores `build/web/` (`223` tracked compiled artifacts including `main.dart.js`), which `Dockerfile` copies verbatim (`COPY build/web ./public`) instead of compiling cleanly from source. `fly.toml` limits RAM to `256mb`.

---

## 4. Accompanying Audit Deliverables

1. [`SIGNTALK_COMPLETE_AUDIT.md`](file:///c:/Users/Lenovo/Desktop/SignTalk/SIGNTALK_COMPLETE_AUDIT.md) — Executive readiness assessment, subsystem verification matrix, and cross-module architectural audit (this document).
2. [`SIGNTALK_LIMITATIONS.md`](file:///c:/Users/Lenovo/Desktop/SignTalk/SIGNTALK_LIMITATIONS.md) — Exhaustive catalog of **34 classified limitations** (Critical / High / Medium / Low) with exact file paths, line numbers, code evidence, user impact, solutions, complexity, and module dependencies.
3. [`SIGNTALK_THREE_DEVELOPER_TASKS.md`](file:///c:/Users/Lenovo/Desktop/SignTalk/SIGNTALK_THREE_DEVELOPER_TASKS.md) — Role-split execution checklists for Developer 1 (AI/ML), Developer 2 (Flutter UI/UX), and Developer 3 (Speech, Backend & Integration), plus a Git shared-file conflict matrix.
4. [`SIGNTALK_IMPROVEMENT_ROADMAP.md`](file:///c:/Users/Lenovo/Desktop/SignTalk/SIGNTALK_IMPROVEMENT_ROADMAP.md) — Communication-first `P0`–`P3` prioritized roadmap, phased merge/hardening plan, and measurable release gates.
