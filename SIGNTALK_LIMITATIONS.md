# SignTalk — Technical Limitations Catalog

**Evidence Policy:** Every finding below is grounded in direct inspection of `C:\Users\Lenovo\Desktop\SignTalk` (`main` @ `c0c80aa` + uncommitted local workspace) and `origin/main` (`f49f879`, PR #9 `Kunal-Works`). Unexecuted runtime paths (e.g., live Gemini API, physical two-device TURN, live Chrome `v2` capture) are explicitly marked **Untested / Unverified**.

**Classification Tags Used:**
- `CONFIRMED_MISSING`: Feature absent, stubbed, or placeholder-only.
- `PARTIALLY_IMPLEMENTED`: Code exists in isolated files/branches but is disconnected, incomplete, or buggy.
- `IMPLEMENTED_UNTESTED`: Logic exists in code but lacks automated or real-environment verification.
- `POTENTIAL_RISK`: Verified architectural risk under real-world network, browser, or multi-user load.

---

## Module A — AI/ML and Sign Recognition

### A1. Experimental `web/v2/` Pipeline and `TemporalCNNV2` Are Disconnected from Flutter App
- **Severity:** Critical | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `web/index.html:43-45`; `lib/screens/translate/sign_to_text_screen.dart:43`; `lib/screens/conversations/video_call_screen.dart:50`; `tools/isl-sidecar/isl_v2/export_v2_weights.py:33`
- **Evidence:** `web/index.html` loads `video_frame_capture.js`, `gesture_recognizer.js`, and legacy `isl_recognizer.js`, with zero references to `web/v2/`. Both Flutter recognition screens call `createIslBrowserRecognizer()` (`SignTalkIsl` -> legacy 262-class model). Meanwhile, `export_v2_weights.py` only exports `bilstm` (`87.5%` offline test), not `TemporalCNNV2` (`100%` test, `0.164 ms` CPU latency).
- **Why Limitation & Impact:** All `v2` improvements (aspect-ratio normalization, explicit 27-joint validity masks, masked velocity channels, `UNKNOWN`/motion gates, pre-resampling segmentation) never reach SignTalk users in the main app.
- **Recommended Solution:** Validate and stabilize `v2` on real webcam clips, add JS export support for `TemporalCNNV2` (or improved `v2` model), and wire `v2` behind `BrowserIslRecognitionAdapter` / `IslBrowserRecognizer`.
- **Estimated Complexity:** High | **Dependencies:** `web/v2/*`, `web/index.html`, `lib/services/isl/*`, `tools/isl-sidecar/isl_v2/*`

### A2. Live Legacy 262-Class Pipeline (`web/isl_recognizer.js`) Lacks Coordinate Normalization, Masks, Velocities, and Unknown/Motion Gates
- **Severity:** Critical | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `web/isl_recognizer.js:18-25, 250-335` (`MIN_CONFIDENCE = 0.25`, `STRONG_CONFIDENCE = 0.42`, `UNCERTAIN_FLOOR = 0.14`, `inputSize: 54`)
- **Evidence:** Legacy recognizer passes raw `54` coordinates without `(W, H)` aspect unswap/correction, without `joint_valid` masks or `dx/dy` velocity channels, without a margin gate (`p1 - p2`), without a stationary-hand motion gate, and without `UNKNOWN` or `IDLE` classes. Every window clearing `0.25` emits one of 262 classes.
- **Why Limitation & Impact:** Causes frequent false positives during resting poses, transitions, and out-of-vocabulary gestures during live calls and Sign-to-Text.
- **Recommended Solution:** Deprecate the `54`-feature pipeline in favor of the `v2` `(32, 135)` contract once multi-signer webcam data and `IDLE` are trained.
- **Estimated Complexity:** High | **Dependencies:** `web/isl_recognizer.js`, `lib/screens/translate/sign_to_text_screen.dart`, `video_call_screen.dart`

### A3. `web/v2/` Live Webcam `48.Hello` Recognition Fails Under Chrome Webcam Domain Shift (Unverified Live Telemetry)
- **Severity:** Critical | **Status:** `IMPLEMENTED_UNTESTED`
- **File & Symbol:** `web/v2/demo.js`, `web/v2/tasks_extractor.js`, `web/v2/v2_inference.js`, `tools/isl-sidecar/data_v2/demo10/dataset_report.json`
- **Evidence:** Physical Chrome testing by the user in both Continuous and Isolated Capture modes failed to recognize `48.Hello` and produced `Happy`/`Thank you` predictions despite correct Amber (`R`) and Green (`L`) landmark dots. Offline analysis shows `BiLSTMAttentionV2` clears `0.60/0.12` on only `11/21` intact INCLUDE `Hello` clips and relies heavily on resting `left_hand` hanging at hip `y ~ +1.74` (`LH_valid = 1.00`), whereas desk webcams crop hips/elbows and use MediaPipe Tasks (`mediapipe_tasks_dual_v1`) rather than INCLUDE's offline Holistic (`mediapipe_holistic_include_v1`).
- **Why Limitation & Impact:** Core sign recognition cannot reliably recognize even basic greetings on a real laptop webcam.
- **Recommended Solution:** Capture and replay exported Chrome JSON clips (`Download Last Isolated Clip (JSON)`), diagnose MediaPipe Tasks vs Holistic feature drift, collect multi-signer desk-webcam training clips + `IDLE`, and evaluate `TemporalCNNV2` + augmentation.
- **Estimated Complexity:** High | **Dependencies:** `web/v2/*`, `tools/isl-sidecar/isl_v2/*`

### A4. Dataset Lacks Signer Diversity Metadata (`known_signer_count: 0`) and Zero `IDLE` Class Training Data
- **Severity:** Critical | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** `tools/isl-sidecar/data_v2/demo10/dataset_report.json:68-305`; `tools/isl-sidecar/isl_v2/dataset_prep.py:231-267`
- **Evidence:** Every record in `demo10` has `signer_id: "unknown_include_legacy"`, `known_signer_count: 0`, and `"No browser-recorded webcam or IDLE bundles were supplied; IDLE class not fabricated"`. The `262`-class test set (`include_words_test_metrics.json`) also contains classes with `support = 1` and `F1 = 0.0` (`1.Dog`, `14.thin`, `22.loose`, `39.famous`).
- **Why Limitation & Impact:** Reported `81.5%` / `87.5%` / `100%` test scores are not guaranteed to be signer-independent, and no learned `IDLE` decision boundary exists against neutral/non-signing posture.
- **Recommended Solution:** Record multi-signer webcam bundles (`>= 6–8` signers) plus explicit `IDLE` recordings using `web/v2/collector.html` across `Continuous` and `Isolated` framing, enforcing signer-disjoint splits via `split_generator.py`.
- **Estimated Complexity:** High | **Dependencies:** `web/v2/collector.html`, `isl_v2/dataset_prep.py`, `isl_v2/train_v2.py`

### A5. Non-Manual ISL Features (Facial Expressions) and Intermediate Finger Joints Are Completely Ignored
- **Severity:** High | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** `web/isl_recognizer.js:16-17`; `web/v2/contract.json:3-4`; `tools/isl-sidecar/isl_v2/include_importer.py:28-29`
- **Evidence:** Both legacy and v2 extract strictly 27 joints: `pose [0,2,5,11,12,13,14]` and `hand [0,4,5,8,9,12,13,16,17,20]`. No `FaceLandmarker`, eyebrow raise, mouthing, head tilt/nod, or intermediate PHALANGEAL finger joints (`1,2,3,6,7,10,11,14,15,18,19`) are captured.
- **Why Limitation & Impact:** ISL relies heavily on non-manual signals (questions, negation, intensity) and subtle finger articulation. Dropping face and mid-finger joints causes sign ambiguity.
- **Recommended Solution:** Treat as a `P3` model architecture upgrade (21-joint hand + key FaceMesh landmarks) after desktop/webcam isolated recognition is stable.
- **Estimated Complexity:** High | **Dependencies:** `web/v2/contract.json`, `tasks_extractor.js`, `preprocess.py/js`, retrained models

### A6. Python Sidecar Server (`tools/isl-sidecar/`) Has Non-Functional Live Model Inference
- **Severity:** High | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** `tools/isl-sidecar/server.py`, `tools/isl-sidecar/engine.py:42-50, 132-142` (`_predict_openhands_placeholder`), `pose_from_frames.py:32-42`
- **Evidence:** `IncludeEngine._predict_openhands_placeholder()` returns `"", 0.0, {"reason": "openhands_live_clip_pending"}` and fallback `checkpoints/prototype_clf.npz` does not exist. Meanwhile `pose_from_frames.py` outputs `126`-dim hand-only vectors incompatible with both `54`-dim legacy and `135`-dim `v2` models. Also `HttpIslRecognitionAdapter` (`isl_sidecar_config.dart`) defaults to `127.0.0.1:8766` and is unused.
- **Why Limitation & Impact:** Any attempt to run server-side ISL recognition fails silently (`model_loaded: false` or empty prediction).
- **Recommended Solution:** Either deprecate/remove the dead `server.py` endpoint cleanly or wire it to `include_words_best.pt` / `v2` inference using the shared `135`-feature contract.
- **Estimated Complexity:** Medium | **Dependencies:** `tools/isl-sidecar/`, `lib/services/isl/http_isl_recognition_adapter.dart`

### A7. No Continuous Sign Language Recognition (CSLR) or Grammar-Aware Sentence Construction
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/services/isl/isl_sentence_composer.dart:6-124`; `lib/services/isl/include_gloss_phrases.dart:40-80`; `lib/screens/translate/sign_to_text_screen.dart:96-103`
- **Evidence:** `IslSentenceComposer` is completely unused (`0` callers in `lib/`). `IslPredictionSmoother` (`isl_prediction_smoother.dart`) is also bypassed by screens. `SignToTextScreen` appends raw space-separated words; `VideoCallScreen` calls `IncludeGlossPhrases.toTemplateSentence()` which handles only 5 hardcoded 2-word templates and 3 WH-prefixes. Both recognizers slice fixed isolated windows (`2200ms` / `T=32`), not continuous unsegmented signing streams.
- **Why Limitation & Impact:** Natural connected ISL sentences (often SOV word order) render as disconnected English gloss keywords.
- **Recommended Solution:** First integrate `IslSentenceComposer` for pause-based gloss buffering; later replace `IncludeGlossPhrases` with a tested ISL-gloss-to-English/Hindi translation step.
- **Estimated Complexity:** Medium (composer wiring) / High (real CSLR) | **Dependencies:** `VideoCallScreen`, `SignToTextScreen`, `lib/services/isl/*`

### A8. Provisional Vocabulary & Unvalidated Sign Glossary / Missing Video Assets
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `tools/isl-sidecar/isl_v2/vocabulary_30_provisional.json:3-5`; `lib/services/isl/text_to_sign_reference.dart:20-30, 89`; `lib/services/isl/sign_video_catalog.dart`
- **Evidence:** All 30 signs in `vocabulary_30_provisional.json` and `demo_manifest.json` carry `validated_by_isl_expert: false`. `assets/signs/` contains `.mp4` videos only for letters `a–z` and digits `0–9`; `TextToSignReference` has actual movement notes for only 4 words (`hello`, `thankyou`, `good`, `goodmorning`) and prints a placeholder string for the remaining 258 INCLUDE words.
- **Why Limitation & Impact:** Users cannot visually verify or learn word-level ISL signs for most vocabulary terms, and gloss accuracy lacks deaf/ISL-expert review.
- **Recommended Solution:** Conduct ISL expert sign validation on the target demo vocabulary and add verified video clips or animated sign guides for core words.
- **Estimated Complexity:** Medium (engineering) / High (content creation) | **Dependencies:** `assets/signs/`, `learn_isl_screen.dart`, `text_to_sign_reference.dart`

### A9. Unused Dead Code: `web/gesture_recognizer.js`, `BrowserIslRecognitionAdapter`, `SmoothedIslRecognitionService`
- **Severity:** Low | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `web/index.html:44`; `web/gesture_recognizer.js:161`; `lib/app/sign_talk_app.dart:46-47`; `lib/services/isl/isl_recognition_factory.dart`
- **Evidence:** `web/index.html` downloads/parses `gesture_recognizer.js`, and `SignTalkApp` builds `SmoothedIslRecognitionService(createIslRecognitionAdapter())`, yet both screens instantiate `createIslBrowserRecognizer()` directly and never call `recognizeClip()`.
- **Why Limitation & Impact:** Dead adapter abstractions mislead maintainers about which model path actually executes and increase web startup bundle overhead.
- **Recommended Solution:** Consolidate onto a single clean `IslRecognitionAdapter` / `IslBrowserRecognizer` contract and remove unused JS loads.
- **Estimated Complexity:** Low | **Dependencies:** `SignTalkApp`, `SignToTextScreen`, `VideoCallScreen`, `web/index.html`

---

## Module B — Flutter Application, Permissions & Android Compatibility

### B1. Native Android / iOS Support Is Completely Absent (Web-Only Codebase)
- **Severity:** Critical | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** Repo root (`android/`, `ios/` absent); `lib/services/media/camera_preview_stub.dart`; `lib/services/isl/isl_browser_stub.dart`; `lib/services/isl/browser_isl_adapter_stub.dart`; `lib/services/gesture/gesture_recognizer_stub.dart`; `lib/services/media/video_frame_capture_stub.dart`
- **Evidence:** No `android/`, `ios/`, `AndroidManifest.xml`, `build.gradle`, or `google-services.json` exists. All camera previews (`HtmlElementView`), ISL landmark/BiLSTM pipelines (`@JS('SignTalkIsl')`), and WebRTC DOM renderer hooks (`'video_RTCVideoRenderer-...'` in `webrtc_call_service.dart:888-889`) compile to non-functional stubs off-web.
- **Why Limitation & Impact:** SignTalk cannot be built, installed, or run as a native Android APK/Play Store app without creating the Android project and porting camera + MediaPipe + TFLite/ONNX pipelines.
- **Recommended Solution:** Decide target platform scope cleanly: stabilize Web/PWA first (`P0`/`P1`), then scaffold `android/` (`flutter create . --platforms=android`) and implement native camera + MediaPipe Tasks + TFLite/ONNX runtime (`P2`).
- **Estimated Complexity:** High | **Dependencies:** `pubspec.yaml`, `lib/services/media/*`, `lib/services/isl/*`, `firebase_options`

### B2. Inverted Camera Permission Reporting Bug in Web Preview
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/services/media/camera_preview_web.dart:64-67` (`_CameraPreviewWeb.start`)
- **Evidence:**
  ```dart
  } catch (e) {
    _lastPermissionGranted = _isPermissionError(e);
    _lastError = _lastPermissionGranted == true
        ? 'Camera permission was denied.'
        : 'Could not start camera: $e';
  ```
  When `_isPermissionError(e)` is `true` (camera **denied**), `_lastPermissionGranted` is set to `true`! (`origin/main` PR #9 fixed this in `f49f879` via `final denied = _isPermissionError(e); _lastPermissionGranted = denied ? false : null;`, but local `main` does not yet have it.)
- **Why Limitation & Impact:** `Settings > Permissions` displays `"Granted"` when the user explicitly blocked the camera, and `NoticeCenter.cameraDenied` warning is suppressed.
- **Recommended Solution:** Pull/apply the `origin/main` fix (`denied ? false : null`), report WebRTC call media permissions to `DevicePermissionStatus`, and add unit tests for denied vs hardware-error states.
- **Estimated Complexity:** Low | **Dependencies:** `NoticeCenter`, `SignToTextScreen`, `SpeechToTextScreen`, `SettingsScreen`

### B3. Two Disconnected Contact Systems (`ContactsService` vs `ContactBook`)
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/screens/contacts/contacts_screen.dart:54` (`ContactsService`, `st_contacts_list`); `lib/screens/conversations/contact_list_screen.dart:28` & `lib/app/main_shell.dart:67` (`ContactBook`, `st_contacts_v1`)
- **Evidence:** `ContactsScreen` manages rich `ContactItem` records with hardcoded fake users (`vikram_singh`, simulated request accept, fake search hits for any >=2 char query in `contacts_service.dart:37-304`) and does **not** write to `ContactBook` or `CloudDatabase`. `Chats` (`ContactListScreen`) reads `ContactBook` + Firestore.
- **Why Limitation & Impact:** Adding/removing contacts in `Contacts` doesn't sync to `Chats`, and users can search/add non-existent simulated contacts that fail real WebRTC calls.
- **Recommended Solution:** Merge `ContactsService` and `ContactBook` into one Firestore-backed contact repository (with deterministic local test fixtures only in tests).
- **Estimated Complexity:** Medium | **Dependencies:** `CloudDatabase`, `MainShell`, `ContactsScreen`, `ContactListScreen`, `HomeScreen`

### B4. Fake Audio Call Button in `ConversationsScreen`
- **Severity:** High | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** `lib/screens/conversations/conversations_screen.dart:515-537` (`_ConversationsHeader`)
- **Evidence:** Pressing the Audio Call phone icon only triggers a `ScaffoldMessenger` `SnackBar` (`'Calling $contactName... Ringing...'`) without starting a WebRTC session.
- **Why Limitation & Impact:** Deaf/hard-of-hearing or hearing callers expecting an audio call encounter a non-functional mock action.
- **Recommended Solution:** Either connect the button to `WebRtcCallService` with `video: false` (plus `CallPresence` invite) or remove/hide the placeholder until audio-only calling is implemented.
- **Estimated Complexity:** Medium | **Dependencies:** `WebRtcCallService`, `CallPresence`, `VideoCallScreen`

### B5. Clear Conversation Only Clears In-Memory State (Local Workspace) & Hardcoded Date/Sender Labels
- **Severity:** Medium | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/screens/conversations/conversations_screen.dart:324-345, 365, 824, 865`
- **Evidence:** Local `_showMoreOptions()` clears only widget `_messages`, leaving `ConversationStore` + Firestore intact so cleared chats reappear on re-entry; `_DatePill` hardcodes `'Today, 14 Oct'`; `_TypedBubble` labels incoming peer messages (`fromMe == false`) as `'You (Typed Text)'`; `_SignBubble` omits TTS speak button. *(Note: `origin/main` PR #9 fixed `clearMessages` + `chatDayLabel` in `conversations_screen.dart`, creating a merge conflict with local `fromMe` changes.)*
- **Why Limitation & Impact:** Users lose trust when "cleared" messages reappear or incoming partner texts say `"You (Typed Text)"`.
- **Recommended Solution:** Merge PR #9's `clearMessages`/`chatDayLabel` fixes with local `fromMe` rendering (`fromMe ? 'You' : contactName`).
- **Estimated Complexity:** Low | **Dependencies:** `ConversationStore`, `CloudDatabase`, `ConversationsScreen`

### B6. Unused `captionsEnabled` Preference & Coarse Root `MaterialApp` Rebuilds / Service Disposal Gaps
- **Severity:** Medium | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/services/preferences/sign_talk_preferences.dart:23`; `lib/app/sign_talk_app.dart:50-90`; `lib/app/sign_talk_scope.dart:61-62`
- **Evidence:** `SignTalkPreferences.captionsEnabled` is toggled in `SettingsScreen` (`line 116`) and ignored by `VideoCallScreen`, `SpeechToTextScreen`, and `ConversationsScreen`. `SignTalkApp` wraps `MaterialApp` in a `Listenable.merge` of 10 `ChangeNotifier`s (rebuilding the full app on every keystroke in `ConversationDraft` or log append), fires 8 async `.load()` calls unawaited, and disposes only 3 services in `dispose()`. `SignTalkScope.contactsOf` falls back to `ContactsService()`, risking uninitialized leaks.
- **Why Limitation & Impact:** Excess full-tree rebuilds during real-time calls/dictation and user confusion when disabling captions in Settings has no effect.
- **Recommended Solution:** Wire `captionsEnabled` into caption widgets, replace root `Listenable.merge` with scoped builders, cleanly dispose owned `ChangeNotifier`s, and remove fallback `ContactsService()`.
- **Estimated Complexity:** Medium | **Dependencies:** `SignTalkApp`, `SignTalkScope`, `VideoCallScreen`, `SpeechToTextScreen`

### B7. Browser / Hardware Back Navigation Broken by Manual `MainShell` State Machine & Duplicate Bell UI
- **Severity:** Medium | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/app/main_shell.dart:31-189`; `lib/screens/home/home_screen.dart:193-197`; `lib/screens/settings/settings_screen.dart:55-71`; `lib/widgets/notice_sheet.dart:114-164`
- **Evidence:** Navigation uses manual fields (`_selectedIndex`, `_activeTool`, `_chatContact`, `_videoCallOpen`) without `Navigator` routes or `PopScope`. Pressing Back exits or leaves the web page. `HomeScreen` and `SettingsScreen` use custom notification icons that bypass `NoticeBellButton` (`Settings` opens a static `"You are all caught up"` dialog).
- **Why Limitation & Impact:** Mobile browser users frequently lose active calls or chats when pressing the device Back gesture.
- **Recommended Solution:** Wrap `MainShell` in `PopScope` / nested `Navigator` (or `go_router`) and standardize on `NoticeBellButton` -> `showNoticeSheet`.
- **Estimated Complexity:** Medium | **Dependencies:** `MainShell`, `HomeScreen`, `SettingsScreen`

### B8. Accessibility & Visual Contrast Deficiencies (WCAG & Screen-Reader Gaps)
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/screens/conversations/video_call_screen.dart:869-875`; `lib/screens/home/home_screen.dart:164-232, 307-313`; `lib/app/sign_talk_app.dart:96-99`; `lib/screens/learn/learn_isl_screen.dart:262-316`; `lib/app/main_shell.dart:390-445`
- **Evidence:** Local PiP caption renders at `fontSize: 9` (unreadable); `HomeScreen._RoundIconButton` uses `GestureDetector` without keyboard focus or `Semantics`; avatar, `MainShell._NavItem`, add-contact, send-message, and `LearnIslScreen` video controls lack `Semantics`/`Tooltip`; `HomeScreen._HeroCard` uses `Colors.white70` on gradient `#2F9BF4`; `SignTalkApp` clamps `TextScaler.linear` to `0.9..1.15`, overriding larger OS accessibility font settings.
- **Why Limitation & Impact:** Directly undermines SignTalk's core accessibility mission for Deaf/hard-of-hearing and low-vision/keyboard-only users.
- **Recommended Solution:** Enforce `>= 14–16px` resizable captions, respect `max(userPrefScale, mediaQuery.textScaleFactor)`, replace `GestureDetector` buttons with semantic `IconButton`/`InkWell`, and run contrast checks.
- **Estimated Complexity:** Medium | **Dependencies:** `SignTalkApp`, `HomeScreen`, `MainShell`, `VideoCallScreen`, `LearnIslScreen`

### B9. Silent `catch (_) {}` Blocks & Auth UI Bugs (`auth_screen.dart`, `learn_isl_screen.dart`)
- **Severity:** Low | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/screens/auth/auth_screen.dart:41-54, 896`; `lib/screens/learn/learn_isl_screen.dart:37-65`; `lib/services/speech/text_to_speech_web.dart:26-79`; `lib/services/isl/isl_browser_web.dart:25-145`; `lib/services/webrtc/call_presence.dart:80-243`
- **Evidence:** `auth_screen.dart:896` binds the password visibility tooltip to `_obscureConfirmPassword` instead of `_obscurePassword` and lists duplicate `'Normal person'` / `'Normal'` statuses. Dozens of empty `catch (_) {}` blocks across Web interop (`isl_browser_web.dart`, `call_presence.dart`, `text_to_speech_web.dart`) swallow errors silently. `LearnIslScreen` auto-plays video without a play/pause button and can race `_open()` if clicked rapidly.
- **Recommended Solution:** Fix UI toggles/race condition and route swallowed interop exceptions into `NoticeCenter` / structured error reporting.
- **Estimated Complexity:** Low | **Dependencies:** `AuthScreen`, `LearnIslScreen`, `NoticeCenter`

---

## Module C — Speech Processing, TTS, WebRTC & Signaling Communication

### C1. `VideoCallScreen` vs `WebRtcCallService` Conflict Between Local Workspace and `origin/main` (PR #9)
- **Severity:** Critical | **Status:** `PARTIALLY_IMPLEMENTED` (Blocking Merge)
- **File & Symbol:** `lib/screens/conversations/video_call_screen.dart`; `lib/services/webrtc/webrtc_call_service.dart`; `tools/signaling-server/server.js`
- **Evidence:** `origin/main` (`f49f879`) deleted `WebRtcCallService.releaseMicForSpeechRecognition()`, `restoreMicAfterSpeechRecognition()`, and `sendSpeechCaption()` to replace muted-mic STT with Gemini `Share CC` (`startSharing` / `startBrowserSharing` + Web Audio `CallAudio`). Meanwhile, local uncommitted `video_call_screen.dart` still invokes `releaseMicForSpeechRecognition()`, adds `CallPresence` username calling + `createIslBrowserRecognizer()`, and local `server.js` adds `inboxes`/`register`/`invite`/`chat` without Gemini handlers.
- **Why Limitation & Impact:** Pulling `origin/main` without a manual 3-way merge breaks `VideoCallScreen` compilation or drops either Gemini Live Captions (PR #9) or Username Calling + 262-class ISL (`CallPresence` + `createIslBrowserRecognizer()`).
- **Recommended Solution:** Reconcile both branches intentionally in a dedicated integration PR.
- **Estimated Complexity:** High | **Dependencies:** `VideoCallScreen`, `WebRtcCallService`, `server.js`, `signaling-room.js`, `gesture_detection.dart`

### C2. Speech Recognition Dead End When Camera Fails + Browser Vendor Lock-In
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/screens/translate/speech_to_text_screen.dart:72-117`; `lib/services/speech/speech_recognition_service.dart`; `lib/services/speech/BROWSER_SPEECH_LIMITATIONS.md`
- **Evidence:** Local `SpeechToTextScreen._openCameraAndCaptions()` only calls `_startListening()` `if (started)` (camera started) and provides **no manual Start/Listen button**—only `Pause captions`, `Clear`, `Send`. Moreover, `speech_to_text` relies on Web Speech API (Chrome/Edge HTTPS/localhost only), throws/fails on Firefox/Safari/non-web, stops auto-restart on `_lastError != null` (including `no-speech`), and in local workspace lacks `origin/main`'s `_engineOwners` singleton fix.
- **Why Limitation & Impact:** Hearing users without a webcam or on Safari/Firefox are locked out of Speech-to-Text unless PR #9's uncoupled startup + Gemini fallback (`origin/main` `f49f879`) is merged cleanly.
- **Recommended Solution:** Pull PR #9's uncoupled mic/camera startup + singleton `_engineOwners` fix, add an explicit manual Start/Retry button, and verify Firefox/Safari behavior under Gemini Web Audio vs Web Speech.
- **Estimated Complexity:** Medium | **Dependencies:** `SpeechToTextScreen`, `SpeechRecognitionService`, `tools/signaling-server/gemini.js`

### C3. Minimal Speech Language & Indian Accent Controls (Only `en_US` and `en_IN` Exposed)
- **Severity:** Medium | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/screens/settings/settings_screen.dart:245-256`; `tools/signaling-server/gemini.js:49`
- **Evidence:** Settings only lets users choose `en_US` or `en_IN`. Although `GEMINI_CAPTIONS.md` mentions Hindi/Marathi/mixed-language testing (relying on `inputAudioTranscription: {languageCodes: []}` auto-detection on `origin/main`), local `speech_to_text` and TTS have no Hindi/Marathi/regional selector, and accuracy across regional Indian accents is **untested**.
- **Recommended Solution:** Add locale selection options for Indian English and supported regional languages (`hi_IN`, `mr_IN`, etc.) where supported, and evaluate WER across Indian accents.
- **Estimated Complexity:** Low (UI) / Medium (eval) | **Dependencies:** `SettingsScreen`, `SignTalkPreferences`, `SpeechRecognitionService`, `TextToSpeechService`

### C4. Browser TTS Workarounds Add Latency and Reliability Risks on Mobile Chrome
- **Severity:** Medium | **Status:** `IMPLEMENTED_UNTESTED`
- **File & Symbol:** `lib/services/speech/text_to_speech_service.dart:19-23`; `lib/services/speech/text_to_speech_web.dart:31-42, 70-93`
- **Evidence:** `cancelBrowserSpeech()` deliberately skips `speechSynthesis.cancel()` on Android Chrome due to browser bugs (`lines 31-35`), and `speakViaBrowserWithRetries()` schedules recursive `[150, 350, 700]` ms retries (adding `>1 s` tail latency) requiring synchronous gesture priming.
- **Recommended Solution:** Test across physical Android Chrome devices, avoid silent empty `catch (_) {}` blocks, and surface user-visible feedback if audio playback is blocked.
- **Estimated Complexity:** Medium | **Dependencies:** `TextToSpeechService`, `ConversationsScreen`, `VideoCallScreen`, `SpeechToTextScreen`

### C5. WebRTC STUN-Only Default & Missing TURN Server / Connection Recovery (`restartIce`)
- **Severity:** Critical | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** `lib/services/webrtc/webrtc_call_config.dart:14-39`; `tools/signaling-server/turn.env.example`; `lib/services/webrtc/webrtc_call_service.dart:180-198, 231-240, 405-408`
- **Evidence:** `iceServers()` defaults to `stun:stun.l.google.com:19302` (`TURN_URL` empty by default). `WebRtcCallService` has no WebSocket auto-reconnect on disconnect, no `restartIce()` on `RTCIceConnectionStateDisconnected`, and permanently aborts via `_failMedia()` after the 45-second `_negotiationTimeout`. Furthermore, in local `VideoCallScreen._beginCall()` (`lines 111-127`), `_connect()` starts only if `CallPresence.invite()` returns `delivered == true` within 4s (causing immediate room media setup while ringing, and blocking room joins if peer isn't registered on `CallPresence`).
- **Why Limitation & Impact:** Two-device video calls across mobile carriers, college/corporate Wi-Fi, or symmetric NATs will frequently fail to connect media or drop unrecoverably on transient Wi-Fi switches.
- **Recommended Solution:** Provision a managed TURN server (`coturn` or Cloudflare/Twilio/Metered TURN via `--dart-define`), implement exponential WebSocket reconnect + ICE restart, and wait for callee acceptance before opening PeerConnection/camera.
- **Estimated Complexity:** High | **Dependencies:** `WebRtcCallService`, `CallPresence`, `VideoCallScreen`, deployment secrets

### C6. Gemini Live Caption Hard Constraints on `origin/main` (Single Model, 2-Stream Cap, 9m30s Reset, Same-Origin Lock)
- **Severity:** High | **Status:** `IMPLEMENTED_UNTESTED`
- **File & Symbol:** `origin/main:tools/signaling-server/gemini.js:31-112`; `origin/main:tools/signaling-server/caption-config.js:24-35`; `origin/main:GEMINI_CAPTIONS.md:15, 33`
- **Evidence:** Hardcodes single model `models/gemini-transcribe-live-1` with no fallback; caps simultaneous server-wide Gemini streams at `active = 2` (blocking a 2nd concurrent call or standalone dictation!); forces WS renewal every `570,000 ms` (`9m30s`, risking mid-sentence cutoff); enforces same-origin HTTPS (`allowedCaptionOrigin`), breaking captions if frontend and signaling server are deployed on separate origins (e.g. Firebase Hosting -> Railway).
- **Recommended Solution:** Make stream limits configurable/per-authenticated-user, handle renewal overlap cleanly, and replace naive `Origin === Host` checks with Firebase ID-token auth + allowlisted frontend origins.
- **Estimated Complexity:** Medium | **Dependencies:** `tools/signaling-server/{server.js,gemini.js,caption-config.js}`, `WebRtcCallService`

---

## Module D — Backend, Security, Auth, Privacy & Data Integrity

### D1. Zero Authentication or Authorization on WebSocket Signaling, Presence Inbox, Chat Relay, and Gemini Quota Proxy
- **Severity:** Critical | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** `tools/signaling-server/server.js:107-205`; `tools/signaling-server/signaling-room.js:23-97`; `origin/main:GEMINI_CAPTIONS.md:54`
- **Evidence:** Local `server.js` accepts any unauthenticated WebSocket, has **no `maxPayload`** (`new WebSocket.Server({ server })`), allows any client to call `register(userId)` and overwrite another online user's socket (`inboxes.set`), impersonate or spam `invite`/`chat` (`pendingChats` buffers 30 messages/user in Node RAM), and join predictable rooms (`callRoomFor(a,b)`). On `origin/main`, anyone connecting to the WS can consume the server's `GEMINI_API_KEY` quota (`active >= 2` DoS!).
- **Why Limitation & Impact:** Enables full call/message hijacking, DoS, room eavesdropping/injection, and API quota exhaustion in any public deployment.
- **Recommended Solution:** Verify Firebase Auth ID tokens (`firebase-admin` `auth().verifyIdToken(token)`) on WebSocket handshake, bind `ws.uid` cryptographically from the verified token (never trust client `userId`), enforce `maxPayload`, add per-user rate limits, and authorize room joins.
- **Estimated Complexity:** High | **Dependencies:** `tools/signaling-server/`, `CallPresence`, `WebRtcCallService`, Firebase Admin credentials

### D2. Unauthenticated Public Read on Firestore `/handles/{handle}` Exposes User Emails & UIDs + Unvalidated Role Updates
- **Severity:** Critical | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `firebase/firestore.rules:18-46`; `lib/services/cloud/cloud_database.dart:74-135, 396`
- **Evidence:**
  - Local `firestore.rules:19`: `match /handles/{handle} { allow get: if true; ... }` allows **any unauthenticated client** on the internet to fetch `/handles/{handle}` and read `{uid, email}`!
  - `users/{userId}` `allow create` does not enforce that `handles/{userId}` matches `uid` or protect privileged/type validation on `role`/`authUid`/`email` during `update`.
  - Meanwhile, `origin/main`'s `firestore.rules` still requires `request.auth.token.email == userId + '@signtalk.app'`, breaking Google/Phone/Real-Email users!
- **Why Limitation & Impact:** Direct PII (`email`, `uid`) leak / handle enumeration vulnerability, plus mismatch between local rules and `origin/main` rules.
- **Recommended Solution:** Restrict `/handles/{handle}` reads (or resolve login via a Cloud Function / authenticated rule without returning raw email publicly — e.g. Sign-In by email directly or verified Cloud Function), validate document schema/immutable fields (`authUid`, `createdAt`) in `firestore.rules`, and add Firebase Emulator rules tests.
- **Estimated Complexity:** Medium | **Dependencies:** `firebase/firestore.rules`, `CloudDatabase`, `AuthService`

### D3. Weak Local Password Hashing, Plaintext Legacy Acceptance & Offline Auth Bypass in `AuthService`
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/services/auth/auth_service.dart:28-32, 108-180, 276-348`
- **Evidence:** Hardcodes `'demo_user' / 'SignTalk@123'` and `'demo' / 'demo'`; hashes local passwords in `SharedPreferences` (`localStorage` on web) using single-pass unsalted-per-user SHA-256 (`'signtalk-account-v1:$user:$pw'`); still accepts non-`sha256:` plaintext passwords in `_passwordMatches()`; writes sentinel strings `'google-signin'` / `'phone-signin'` into `_passwordsByUserId`; and in `login()` falls back to local `_passwordsByUserId` if Firebase fails (`if (!cloud.unavailable && !localMatches)`), allowing offline password bypass. Additionally, `CloudDatabase.registerAccount()` (`lines 103-135`) creates the Firebase Auth account before Firestore writes and returns `success: true` on Firestore error, stranding orphaned accounts.
- **Why Limitation & Impact:** Local browser storage leaks weak hashes, users can have broken profiles if Firestore fails during signup, and local/cloud auth state can silently diverge.
- **Recommended Solution:** Remove local credential caching for cloud accounts (rely on Firebase Auth session persistence + explicit demo-only mode), roll back/delete Firebase Auth user on failed profile creation, and remove plaintext legacy fallback.
- **Estimated Complexity:** Medium | **Dependencies:** `AuthService`, `CloudDatabase`, `AuthScreen`

### D4. Privacy Policy UI Explicitly Contradicts Actual Local, Firestore, Server RAM, and Cloud Audio Retention
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/screens/settings/settings_screen.dart:187-190`; `conversation_store.dart:51-52`; `activity_log_service.dart:52`; `server.js:179`; `GEMINI_CAPTIONS.md:52`
- **Evidence:** Settings > Privacy Policy informs users: *"Conversation messages and captions stay in memory until you refresh."* In reality: (1) `ConversationStore` persists up to `200` messages/contact in browser `localStorage` (`st_conversation_messages_v1`) and syncs to Firestore; (2) `ActivityLogService` persists call room IDs and chat previews in `localStorage` (`st_activity_logs`); (3) `server.js` stores up to `30` offline chats in RAM; (4) Web Speech & Gemini Live stream microphone audio to external Google/browser servers (where `GEMINI_CAPTIONS.md` notes Google's free tier may retain/use content for product improvement).
- **Why Limitation & Impact:** Misleads users about privacy and retention, posing compliance and ethical risks for an assistive communication tool.
- **Recommended Solution:** Rewrite the Privacy Policy dialog and onboarding disclosures to state exact storage/cloud retention behavior, and offer a real "Delete Account & Local/Cloud Data" control.
- **Estimated Complexity:** Low | **Dependencies:** `SettingsScreen`, `AuthScreen`, `GEMINI_CAPTIONS.md`

### D5. Dead `tools/auth-server/` Folder & Deleted `lib/services/auth/` HTTP Files Still Tracked Differently Across Branches
- **Severity:** Medium | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `tools/auth-server/{server.js,package.json,README.md,migrations/*}` (0 bytes); `lib/services/auth/{auth_api.dart,auth_http_client*.dart,auth_redirect*.dart}` (0 bytes on `origin/main`, `D` locally)
- **Evidence:** `tools/auth-server/README.md` and `lib/services/auth/auth_api.dart` (on `origin/main`) are empty 0-byte leftover stubs from an abandoned custom Node auth server migration replaced by Firebase Auth.
- **Recommended Solution:** Commit removal of the dead `tools/auth-server/` and 0-byte `lib/services/auth/` stubs cleanly once reconciled with `origin/main`.
- **Estimated Complexity:** Low | **Dependencies:** Git cleanup

### D6. Hardcoded Firebase Config & Temporary Cloudflare Tunnel URLs in Source
- **Severity:** Medium | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `lib/services/cloud/firebase_keys.dart:1-9`; `lib/services/webrtc/sign_talk_public_demo_config.dart:7-10`; `lib/services/isl/isl_sidecar_config.dart:5-8`
- **Evidence:** Hardcodes Firebase config (`projectId: 'signtalk-bcdf6'`, API key) and stale/ephemeral quick-tunnel domains (`highway-advisor-starts-provinces.trycloudflare.com` -> `dear-tariff-tulsa-midi.trycloudflare.com`).
- **Recommended Solution:** Keep only `--dart-define` / runtime environment config for signaling/sidecar URLs, remove stale tunnel mappings, and lock Firebase project security via proper `firestore.rules` and App Check.
- **Estimated Complexity:** Low | **Dependencies:** `webrtc_call_config.dart`, `cloud_database.dart`

---

## Module E — Testing, Build & Deployment Readiness

### E1. Zero Automated Tests for WebRTC, CallPresence, Speech/TTS, Firebase Rules, or Real Browser E2E
- **Severity:** Critical | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** `test/*`; `tools/signaling-server/test/*`; absence of `integration_test/`
- **Evidence:** All 60 passing Flutter tests run in Dart VM with mocked `SharedPreferences` (`SharedPreferences.setMockInitialValues({})`). `test/cloud_database_test.dart` only tests static helpers (`normalizePhone`, `documentId`) while `CloudDatabase.ready` is `false`. **Zero** tests cover `WebRtcCallService`, `CallPresence`, `VideoCallScreen`, `SpeechRecognitionService`, `TextToSpeechService`, live/emulated Firestore rules, or Chrome E2E. Local `tools/signaling-server` tests cover only `5` unit assertions on `signaling-room.js` (zero tests for `server.js`, `register`, `invite`, `chat`, `pendingChats`); `origin/main`'s Playwright smoke scripts mock Gemini/media and aren't run in CI.
- **Why Limitation & Impact:** Core communication flows (calling, captions, Firebase sync, permissions) can silently regress on every commit—as evidenced by PR #9 breaking local `VideoCallScreen` API assumptions without test failures locally.
- **Recommended Solution:** Add mocked WebSocket/PeerConnection unit tests for `WebRtcCallService`, `CallPresence`, `SpeechRecognitionService`, and `server.js`, run Firebase Emulator tests for `firestore.rules`, and add Playwright browser E2E tests.
- **Estimated Complexity:** High | **Dependencies:** `test/`, `tools/signaling-server/test/`, `firebase/firestore.rules`

### E2. Prebuilt `build/web/` Committed to Git & Missing Multi-Stage Docker Build
- **Severity:** High | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `.gitignore:36` (`!/build/web/`); `Dockerfile:6` (`COPY build/web ./public`)
- **Evidence:** `223` compiled build files (including `main.dart.js`, >125k lines diff per rebuild) are tracked in Git. `Dockerfile` copies `build/web` verbatim instead of building Flutter Web in Docker. Both `origin/main` and local uncommitted workspace modified `build/web/main.dart.js`, creating guaranteed merge conflicts.
- **Why Limitation & Impact:** Stale or conflicted JS/WASM builds can be deployed to Railway even after Dart source fixes, and every merge triggers massive binary/minified diffs.
- **Recommended Solution:** Build `flutter build web --release` inside a multi-stage `Dockerfile` (or CI artifact step) and ignore `build/` in `.gitignore`.
- **Estimated Complexity:** Medium | **Dependencies:** `Dockerfile`, `.gitignore`, Railway build pipeline

### E3. Absence of CI/CD Pipelines, Health Verification, Structured Logging & Error Monitoring
- **Severity:** High | **Status:** `CONFIRMED_MISSING`
- **File & Symbol:** Missing `.github/`; `tools/signaling-server/server.js:94-98`; `fly.toml:12-13`
- **Evidence:** No `.github/workflows/` exists (`docs/PROFESSOR_EVALUATION_REPORT.md:128` claims Railway auto-deploy on `main` without CI gates). `/health` returns static `200 OK` without checking WS/memory/Gemini state. `fly.toml` runs inside a `256mb` VM with no Prometheus/Sentry/Crashlytics monitoring and `console.log` plain-text logs.
- **Why Limitation & Impact:** Broken merges reach production without automated gates, and production crashes or memory growth (`pendingChats`, orphaned WS rooms) go unnoticed.
- **Recommended Solution:** Add GitHub Actions (`flutter analyze`, `flutter test`, `npm test`, `node --test web/v2/test_v2_js.mjs`, `pytest`), enrich `/healthz`, add structured JSON logging + Sentry/Crashlytics, and document deployment invariants.
- **Estimated Complexity:** Medium | **Dependencies:** `.github/workflows/`, `tools/signaling-server/server.js`, `lib/main.dart`

### E4. Documentation Contradictions vs Actual Code State
- **Severity:** Low | **Status:** `PARTIALLY_IMPLEMENTED`
- **File & Symbol:** `README.md:27` (*"Live ISL recognition is not connected"*); `docs/PROFESSOR_EVALUATION_REPORT.md`
- **Evidence:** `README.md` still states `"Live ISL recognition is not connected"`, whereas `SignToTextScreen` and local `VideoCallScreen` load the 262-class `SignTalkIsl` browser model (`web/isl_recognizer.js`), while `web/v2/` lives separately as an experimental harness. Meanwhile `settings_screen.dart:187` also misstates storage retention.
- **Recommended Solution:** Update `README.md` and `docs/` after branch reconciliation to state exact supported platforms, experimental 262-class vs `v2` status, and privacy disclosures accurately.
- **Estimated Complexity:** Low | **Dependencies:** `README.md`, `docs/*`
