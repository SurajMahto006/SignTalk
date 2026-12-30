# SignTalk live captions

The Home speech-to-text and Conversations dictation screens try Gemini first.
If its connection fails during a session, they switch to browser speech
recognition and show the active service. A new session tries Gemini again.
Browser recognition depends on browser support and may also require internet
access. Speech may be sent to the recognition provider. Video-call captions
continue to offer a choice of Gemini or browser recognition.

## Plan and implementation

1. **Capture speech.** Each speaker chooses **Share CC** during a connected two-person call and confirms the disclosure. The browser taps the existing WebRTC microphone track using Web Audio. The worklet in `web/caption_pcm.js` produces 100 ms of mono 16 kHz signed PCM per frame. No local model is installed.
2. **Transcribe in the cloud.** The Flutter call service requests a session with `caption_start`. The Node signaling server opens a separate Gemini WebSocket for that speaker using `tools/signaling-server/gemini.js`. Audio starts flowing after Gemini confirms setup. Automatic language detection is enabled. Each process allows two simultaneous transcription streams.
3. **Show both speakers.** Interim text replaces the current draft. A final result replaces the draft in the same line. The server sends text to both room members with separate labels for the speaker and partner. The bottom of the video shows short rolling captions that expire after six seconds. The text-to-speech composer remains separate.
4. **Stop and recover.** Mute, Stop CC, leaving or losing the peer stops sharing. Unmuting requires a fresh opt-in. A provider error leaves the call available for a retry. The server renews the connection after 9 minutes 30 seconds. A sentence crossing renewal might be cut off.
5. **Validate on two devices.** Test two-way audio and captions, English, Hindi, Marathi, mixed Hindi and English, pauses, overlapping speakers, and a call longer than ten minutes. Check the first visible word and final sentence against what was said. Confirm that muting either person stops their captions and that a new participant cannot receive the previous participant's speech.

## Set up free-tier captions on Windows

1. In [Google AI Studio](https://aistudio.google.com/apikey), create a dedicated project and an API key restricted to the Generative Language API. Verify that the project is on the [Free Tier](https://aistudio.google.com/docs/billing) with no billing account linked. Never enable billing for that project.
2. Open `%LOCALAPPDATA%\SignTalk\.env` on the server PC. Keep the file outside OneDrive and the repository. If setting up a new computer, create the `SignTalk` folder and the file in Local AppData first.
3. Paste your key after the first equals sign. Change the second line to `true` only after verifying the project's billing status.

```dotenv
GEMINI_API_KEY=
GEMINI_FREE_TIER_CONFIRMED=false
```

The server checks this file each time **Share CC** starts. Stop existing streams before changing the key. If either variable is already set in the server environment, the server reads both settings from the environment instead of the file. For containers use runtime secrets for both settings.

The server uses only `gemini-transcribe-live-1`. It stops captions on quota errors and has no fallback model. The confirmation flag records your own check. The API key does not tell SignTalk the Google project's billing tier. A paid project could incur charges for the same model.

## Run a private demo

With Node.js 22 or later, run these commands from the SignTalk repository root in PowerShell. The server serves the existing web build.

```powershell
Set-Location tools/signaling-server
npm.cmd ci
npm.cmd start
```

Open http://127.0.0.1:8765 in two browser profiles. Host and join the same room from Conversations. Wait for the call to connect, then choose **Share CC** on the speaking side. The other person can read captions without enabling their own microphone transcription.

The local server listens on loopback by default. For two physical devices, use a trusted private deployment serving both the web app and signaling over HTTPS and WSS on the same host. The Docker image binds to all interfaces inside the container. Never expose the unauthenticated demo directly to the public internet.

## Verify changes

To rebuild the web app after editing Flutter code, run `flutter pub get` and `flutter build web --release` at the repository root with Flutter 3.47.7. Run `npm.cmd test` in `tools/signaling-server` for the server tests. With Chrome installed and port 8765 free, run `npm.cmd run test:call` there to exercise two browser sessions with simulated media and a fake Gemini service. These tests never use your key.

## Privacy and deployment

Use a [Google AI Studio key](https://aistudio.google.com/apikey) on the server only. Only use a signaling endpoint you trust. The server receives microphone audio for captioning and sends it to Google. SignTalk keeps captions in memory and does not write them to activity logs. [Google's free tier](https://aistudio.google.com/docs/pricing#gemini-transcribe-live-1) may use content for product improvement. Use consenting participants and non-sensitive demo speech.

The current room relay has no user authentication. Anyone with server access can join an available room or consume the caption quota. Keep this demo private. Before public use add authenticated room access, per-user usage limits and provider budget controls. Verify quota and model availability for the target account.

[Gemini live transcription protocol](https://aistudio.google.com/docs/live-api/live-transcribe)
