# SignTalk

**Bridging communication through speech, text, and Indian Sign Language.**

SignTalk is an assistive communication application designed to help Indian Sign Language (ISL) users and non-signers communicate more easily. Built with Flutter, the project brings together speech recognition, text-to-speech, text-based assistance, and real-time video communication in a single interface.

## Key Features

- **Speech-to-Text:** Convert spoken input into editable text where browser speech recognition is supported.
- **Text-to-Speech:** Read typed text aloud.
- **Conversation Assistance:** Compose, edit, and share text during communication.
- **Real-Time Video Calling:** WebRTC-based audio/video calling with a lightweight WebSocket signaling server.
- **In-Call Assistance:** Captions and text-to-speech assistance during calls, subject to browser permissions and microphone availability.
- **ISL Integration Architecture:** An adapter-based structure intended to support sign-language recognition as a model becomes available.
- **Responsive Interface:** Flutter Web interface designed for use on desktop and compatible mobile browsers.

## Technology Stack

- Flutter and Dart
- WebRTC (`flutter_webrtc`)
- WebSocket signaling with Node.js
- Browser speech recognition
- Text-to-speech
- Shared preferences for local settings

## Current Development Status

SignTalk is a **Flutter Web** multi-module research prototype (`android/` and `ios/` native targets are not yet included).

- **Authentication & Privacy:** Firebase Authentication (Email/Password, Google Sign-In, Phone OTP) and Cloud Firestore user/contact/message sync are active, with privacy-hardened `/handles/{handle}` rules ([firebase/firestore.rules](firebase/firestore.rules)) and mandatory Firebase ID-token verification on WebSocket signaling ([tools/signaling-server/auth.js](tools/signaling-server/auth.js)). Handle-only login without an email address is disabled to protect email privacy until a dedicated Cloud Function is added.
- **Live ISL Recognition:** Both **Sign to Text** and **Video Call** screens run an experimental **262-class INCLUDE BiLSTM** recognizer in Chrome ([web/isl_recognizer.js](web/isl_recognizer.js)) alongside `assets/signs/` fingerspelling clips (`a–z`, `0–9`).
- **Experimental `v2` Pipeline ([web/v2/](web/v2/), [tools/isl-sidecar/isl_v2/](tools/isl-sidecar/isl_v2/)):** Implements `(32, 135)` aspect-normalized, masked, velocity-augmented ISL recognition and data collection, kept separate from the main Flutter UI until multi-signer webcam and `IDLE` data collection/validation passes (`known_signer_count: 0`, `validated_by_isl_expert: false`, physical Chrome webcam `48.Hello` recognition still requires recorded multi-signer training clips).
- **WebRTC Calls & Gemini Live Captions:** Supports authenticated audio/video calling, bounded WebSocket reconnect & ICE restart recovery, and optional **Gemini Live** speech captions (`tools/signaling-server/gemini.js`). Reliable cross-network calls require a configured TURN server, and end-to-end two-device calling/Gemini captions still require live network verification.

## Configuration & Deployment

### 1. Firebase Security Rules
Deploy the updated Firestore rules before production use:
```bash
firebase deploy --only firestore:rules
```

### 2. Signaling Server Environment (`tools/signaling-server/`)
- `FIREBASE_PROJECT_ID` (defaults to `signtalk-bcdf6`; server verifies Firebase ID tokens against Google X.509 certs and persistent `/handles/{handle}` docs over HTTPS)
- `GEMINI_API_KEY` & `GEMINI_FREE_TIER_CONFIRMED=true` (required for Gemini Live Captions; never commit keys)
- `CAPTION_ALLOWED_ORIGINS` (optional comma-separated `https://` allowlist if frontend & signaling use different origins)

### 3. Build Flutter Web with Optional TURN / Signaling Overrides
```bash
flutter build web --release \
  --dart-define=SIGNALING_URL=wss://your-signaling-host.example \
  --dart-define=TURN_URL=turn:your-turn-host:3478 \
  --dart-define=TURN_USERNAME=your-user \
  --dart-define=TURN_CREDENTIAL=your-password
```

The existing root [Dockerfile](Dockerfile) builds the Node signaling/static server and serves the compiled `build/web` bundle (`PORT=8080`, `SIGNALING_HOST=0.0.0.0`, `/healthz` JSON status endpoint).

## Getting Started

### Prerequisites

- Flutter SDK compatible with the project
- Dart SDK supplied by Flutter
- Node.js and npm for the signaling server
- Chrome or another supported browser

### Run the Flutter web app

```bash
flutter pub get
flutter run -d web-server --web-hostname 0.0.0.0 --web-port 8080
```

### Run the signaling server (separate terminal)

```bash
cd tools/signaling-server
npm install
npm start
```

Open the URL printed by Flutter in your browser. For two-device testing, use the PC's reachable LAN address on the second device and configure the signaling URL appropriately (default local relay: port `8765`). Camera and microphone access may require HTTPS on mobile browsers.

## Testing

Run static analysis and automated tests:

```bash
flutter analyze
flutter test
```

## Project Layout

| Path | Description |
|------|-------------|
| `lib/` | Flutter application (UI, services, WebRTC integration) |
| `test/` | Unit and widget tests |
| `tools/signaling-server/` | WebSocket room relay for WebRTC signaling |
| `stitch_signtalk_accessible_ui_design/` | Stitch UI design reference assets |

## Roadmap

- Connect and validate an ISL recognition model.
- Improve cross-device WebRTC reliability and configure secure deployment.
- Expand sign-language vocabulary and visual signing support.
- Improve accessibility testing, documentation, and automated test coverage.

## Contributing

Contributions, bug reports, and suggestions are welcome. Please describe the problem, expected behavior, and steps to reproduce issues.

## Disclaimer

SignTalk is an educational and development-stage prototype. Its features and supported environments are subject to testing and validation.
