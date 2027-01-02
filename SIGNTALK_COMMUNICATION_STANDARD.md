# SignTalk — Communication, Security and Accessibility Standard

**Version:** 1.0 • **Date:** 1 January 2027
**Purpose:** Engineering requirements, product behaviour, acceptance criteria and architecture for SignTalk's one-to-one communication experience.
**Scope:** Flutter Web on desktop and Android browsers, Firebase Auth and Firestore, the existing Node/WebSocket service on Render, WebRTC, ISL, captions and optional speech services. Native apps, large groups, carrier phone calls and guaranteed background ringing are not current requirements.

This is a proposed engineering standard, not a certification, security audit, claim of implemented features or description of another app's proprietary architecture. Enforce the MUST requirements; SHOULD requirements are recommended unless a documented limitation prevents them. Numeric limits below are proposed starting points, not universal industry rules. Use this file to guide small milestones; do not rewrite the whole app.

## 1. Product principles and references

- Predictability: each user action has one clear resulting state; never simulate success.
- Consent: requests, calls and camera/microphone/caption use require explicit authorization. Permission to access hardware is not permission to share its stream.
- Privacy by default, least privilege and minimal data retention.
- Accessibility first: communication must remain usable without hearing, speaking, or relying entirely on colour.
- Reliability with honest degradation: no infinite spinners, stale green dots, fake receipts, mystery black video or silent failures.
- Low cost: Firebase for persistent state, signaling for control messages, WebRTC for direct media when possible, local recognition where feasible.
- Reference documented public behaviours from [Signal calling](https://support.signal.org/hc/en-us/articles/360007060492-Voice-or-Video-Calling), [WhatsApp privacy controls](https://faq.whatsapp.com/3307102709559968/) and [Meta's messaging safety](https://about.fb.com/news/2024/01/introducing-stricter-message-settings-for-teens-on-instagram-and-facebook/). Use original SignTalk visual design and never infer their internal implementations.

## 2. Account, profile and contacts

### Identity
- Authenticate with Firebase (Google or supported verified credentials). No local password cache, plaintext password fallback, mock Google login or hardcoded production accounts. Store the Firebase UID as the canonical identity; names, email and handles are attributes, not credentials.
- Normalize handles (case, leading @, whitespace), enforce unique valid handles with atomic reservation and handle/profile ownership validation. A rename must not change existing conversation IDs. Release or migrate old reservations safely. Recover partial signup with an idempotent repair step or rollback.
- Separate private account fields from a discovery profile. Authenticated exact handle lookup returns the minimum necessary public alias/avatar/opaque identifier; never disclose private email, phone, or enumerate the user directory. Rate-limit discovery. If handle login requires unsafe public email mapping, prefer email/Google login until a truly safe backend flow is available.
- Same user on multiple devices shares server identity and history; each authenticated session has its own connection/device ID. Logout affects that session, releases media/presence, unsubscribes listeners and removes cached private data on shared devices. Support all-session revocation with recent reauthentication when feasible.

### Contact request state machine
| Event | State and effect |
|---|---|
| A looks up B | Show permitted public profile or generic unavailable; not B's private information |
| A sends request | Create durable PENDING request; show Pending to A and unread request to B |
| B receives request | Notify globally; show real sender and Accept/Decline |
| B accepts | Atomically create bilateral accepted relationship and conversation; both lists update |
| B declines | Close request; show a neutral not-accepted outcome to A; no chat unlocked |
| A withdraws | Close pending request, remove B's actionable notification |
| Duplicate/crossed request | One canonical pair/request; prompt confirmation of the incoming request rather than auto-accept |
| Block/removal | Revoke future permitted calls/messages appropriately; close pending invitations; retain/delete existing history according to explicit policy |

Use a canonical sorted pair identity, transaction/rule-enforced uniqueness, and request IDs. Only recipient can accept/decline and only sender can withdraw. Reject expired, unauthorized, self-directed and duplicate requests. Pending requests persist across refresh, offline and server restart; expiry is a configurable policy (example 7 days). Declined requests are subject to cooldown to prevent harassment. Block status is private; the blocked caller gets a generic unavailable result, not proof of being blocked. Remove all simulated acceptance.

### Quick Call
Initially support exact @handle calling for accepted contacts, with optional verified-number or SignTalk ID later. A privacy setting may allow direct calls from other registered users; default to accepted contacts. Quick Call never grants chat access or automatically creates a relationship. Unregistered numbers cannot receive internet calls; no PSTN/SIM calling promise. Avoid importing address books or storing phone numbers without need and consent.

## 3. Messaging protocol

- Use one shared conversation store. Firestore is the durable source of truth, not an in-memory WebSocket queue or local-only demo store. Fetch the latest 30–50 messages and page backwards, using stable order (server timestamp and unique message ID).
- Assign a stable client-generated message ID for idempotent retries, then reconcile with server-confirmed timestamps. A retry/reconnect must not produce duplicates. Display locally pending messages responsibly, with retry and cancel when possible. Never treat an optimistic UI update as the server accepting the write.
- Validate membership, sender UID, supported type, character/byte lengths, schema, immutable fields and valid edits. Store text safely as text, not HTML. Allow typed, sign-translated and speech-transcribed messages. Preview/edit recognition result before send. Never auto-send partial AI output.
- Sender badge semantics:
  - Queued/sending: local draft/outbox only or server write pending.
  - Sent: durable backend commit acknowledged.
  - Delivered: at least one recipient session explicitly acknowledged fetching the message.
  - Read: recipient explicitly viewed the conversation and read receipts are allowed.
  - Failed: write rejected or retry policy exhausted; retain editable content and retry action.
- A cloud message ID alone does not prove delivery or reading; one check can represent confirmed persistence only. Use compact, monotonic per-conversation delivery/read cursors when practical instead of writes for every message. Do not let clients advance another user's cursor. Privacy settings control read receipts; no fake ticks.
- Optional typing is ephemeral, throttled, expires after inactivity, and is never stored in permanent chat history. It must stop on blur, send or disconnect and be visible only to authorized participants.
- Provide message timestamps, Today/Yesterday separators, sender-specific alignment, unread count, empty state, failed-message indication, copy and accessible speak controls. Don't autoscroll away from older messages being read; show a new-message indicator instead. Keep drafts by conversation, not shared across accounts.
- Define delete-for-me (my view only) separately from delete-for-everyone (authorized sender, explicit policy, deletion event/tombstone). Do not promise deletion of recipient copies or screenshots. For a minimal MVP, implement only operations backed by the data model. Hide unsupported editing, file attachment, read receipt or reaction features rather than fake them.
- On blocked/disconnected relationship, disallow future sends server-side, not just the disabled UI. Keep historical access policy explicit.
- Do not log content or use production chat data for training. Attachments, voice notes and storage are later features; implement limits, authenticated retrieval and media validation before enabling.

## 4. Presence, notifications and multi-device behaviour

**Presence and reachability are separate states.** A foreground user with authenticated connection and fresh activity can be Active now. A background tab may remain reachable but should not claim active foreground use. A disconnected or stale session is offline; never assume a signed-in user is currently online.

- Track independent device sessions. User is active when at least one eligible foreground session is live. Aggregate lastSeen from verified server timestamps; do not overwrite it with a device's untrusted local clock. Privacy default: only accepted contacts; option to hide last seen and online status. Unknown/private presence is not the same as offline.
- Reuse existing CallPresence if sufficient. Prefer RTDB native connection monitoring and onDisconnect for persistent presence when needed; subscribe directly rather than adding Cloud Functions just to mirror it. If staying with authenticated WebSockets, use meaningful heartbeat, last-seen TTL and reconnection; persist final last-seen carefully and treat stale state as unknown after server restart. Example heartbeat 25 s, stale threshold 75 s; adapt for background throttling. Avoid per-heartbeat Firestore writes.
- Root application listens to authenticated request, message and incoming call events on every screen. Badge counts derive from actual unread state. Use event IDs to prevent duplicate popups across reconnects; dismiss when handled on another device.
- Open app: real-time in-app notification and visual ringing are required. Background/closed browser: optional FCM Web Push + HTTPS service worker + permission + trusted sending backend. Store push tokens privately per device, rotate/revoke on logout. Notification payload should be opaque by default (e.g. "New message") and deep link to a fresh authorization/state check. No expired invitation should reopen.
- Browser permission, OS power saving, supported browser and network can limit push or audio playback. Don't promise always-on ringing or native call screen while SignTalk is only a web app. Vibrate in supported contexts only with user permission/preferences; never rely on sound alone.
- Offer mute notifications, unknown-caller restriction, block and report; block checks must be enforced in data and signaling paths.

## 5. Authoritative one-to-one call state machine

Store callId, participant UIDs, type (audio/video), caller/callee, state, version, server creation/expiry/accept/connection/end timestamps, terminal reason, and accepted device/session (minimal metadata). Never use display handles as room credentials. Use cryptographically unpredictable call IDs and authorize membership separately. Server or rule-validated transactions own state transitions; clients emit requests, not arbitrary state writes.

| State | Entry evidence | Caller UI | Recipient UI |
|---|---|---|---|
| CREATED / INVITING | Valid authorized invite persisted | Calling… | None until received |
| RINGING | Eligible recipient session sends alert-presented ACK | Ringing… | Incoming call, Accept / Decline |
| ACCEPTED | Recipient explicitly accepts, atomically claims call | Connecting… | Connecting… |
| CONNECTING | Authorized media setup, SDP/ICE negotiation | Connecting… | Connecting… |
| CONNECTED | Media transport established and both endpoints confirm readiness for negotiated media | Timer + media | Timer + media |
| RECONNECTING | Previously connected media disrupted | Reconnecting… | Reconnecting… |
| ENDED | Valid hangup or terminal outcome | Actual end reason | Actual end reason |

A connection can legitimately have video or mic disabled. Use actual transport and track/render readiness for enabled expected media, not nonzero audio volume (silence is valid). Timer begins when the authoritative connected state is reached; don't wait forever for camera frames that were intentionally disabled. Show separate remote camera-off, media buffering, or audio-only states.

### Terminal outcomes
Terminal state is immutable except an idempotent reconciliation. Store exact internal reason; display user-safe text.

| Scenario | Internal reason | Visible outcome |
|---|---|---|
| No alert ACK before delivery deadline | UNREACHABLE | Couldn't reach / User unavailable |
| Alert presented, no answer before ring deadline | NO_ANSWER | No answer; recipient missed call |
| Explicit decline | DECLINED | Call declined; not missed |
| Caller cancels before acceptance | CANCELLED | Cancelled; dismiss recipient alert |
| Recipient has active call | BUSY | On another call, if policy permits disclosure |
| Block or unauthorized | POLICY_REJECTED | Unavailable; don't disclose block |
| Accepted, media never establishes | CONNECT_FAILED | Couldn't connect; retry |
| Previously connected, recovery fails | NETWORK_LOST | Connection lost |
| Either side ends active call | HANGUP | Ended; duration |
| Other device accepted/declined | HANDLED_ELSEWHERE | Dismiss stale incoming UI |

Proposed starting timers: delivery/wake 60–75 s, ring 35 s after initial ACK (bounded by an absolute invitation expiry), media negotiation 25 s, recovery 20–30 s. Start timers from authoritative events; no endless ringing. Check expiry even when background throttles timers. These values are product choices, not copied industry defaults. Show an explicit backend-starting state on cold start.

### Races, duplicates and lifecycle
1. **Both users call simultaneously:** atomically enforce one active call per participant and pair. Choose one canonical valid call (first committed allowed invite, deterministic tie-break); collapse or cancel the second. Show the surviving invitation; require explicit acceptance, do not auto-enable media. Never create two duplicate rooms. Separately use perfect negotiation for SDP offer collisions.
2. **Recipient accepts on two devices:** first valid atomic claim wins; notify all other devices "Answered elsewhere", release previews. Caller communicates with winning device only. If recipient declines on one device, policy closes call on all devices.
3. **Accept vs cancellation, decline vs accept, timeout vs accept:** compare expected version and non-terminal state transactionally. First valid action wins; reject stale events and close any UI that lost the race.
4. **Caller or callee refreshes:** reconcile active call/invitation from durable state; if media cannot safely resume require rejoin or end clearly. No surprise automatic camera access.
5. **Another caller during active call:** MVP returns busy and optional missed-attempt history. Do not mix streams. Call waiting/group calls are later.
6. **Offline client returns:** fetch current state; expired call becomes history, never starts ringing.
7. **Logout/block/account deletion:** enforce policy and invalidate future invites; stop local media and end applicable active call. Closing app or abrupt disconnect may need timeout reconciliation.
8. **End on either side:** reliably notify peer via authoritative state and signaling, stop ring/caption timers, release media, clear room and subscriptions, finalize duration once. If signaling drops but media remains healthy, show signaling degraded and reconcile rather than falsely ending a working call.
9. **History:** one final entry per call ID, incoming/outgoing/missed/declined/cancelled/failed/answered outcome, server times and duration only for connected sessions. Redial creates a fresh ID. Both sides have authorized access.

## 6. WebRTC connection reliability and current blank remote video

The observed local preview + blank remote feed means capture works locally, not that media is connected. Investigation must distinguish signaling, ICE, track reception, decoding and rendering. Do not assume TURN alone fixes everything.

- Create peer connection and share media only after explicit call acceptance. Install onTrack/ICE listeners before negotiation. Add local tracks appropriately; support streamless onTrack by assembling a remote MediaStream from tracks. Attach the remote stream to the actual renderer and keep renderer lifecycle independent of MediaPipe/ISL; local preview is muted to avoid echo.
- Exchange authenticated SDP offer/answer and trickled ICE only between authorized selected peers in that call. Buffer early candidates until remote description is set, handle stale generations/duplicates, maintain sequence and use deterministic polite/impolite roles for offer glare. Do not persist/log entire SDP, candidates or their IP addresses unnecessarily.
- Use STUN for public candidate discovery; direct connections are preferred. TURN is the real relay fallback for restrictive NAT/firewalls, not a substitute WebSocket tunnel. When available use authenticated, scoped, expiring credentials fetched from a trusted service; never embed static TURN secrets in a public Flutter build. Use verified relay availability and quota; do not use unknown open relays.
- On ICE failure/disconnection use bounded reconnection, ICE restart and fresh candidate exchange; reconnect signaling using exponential backoff/jitter and refreshed credentials. Avoid renegotiation loops; reject old call IDs and stale sequence versions.
- Provide call quality indicator from real stats (selected candidate type, RTT, loss, bitrate, inbound frames, transport state). Detect inbound bytes increasing with zero decoded/displayed frames, or zero inbound bytes. Handle autoplay rejection with a user-tap prompt, audio-output selection only where supported, permissions rejected, device busy/unplugged, and hardware errors. Never hide failures behind the active timer.
- Adaptive quality: begin around 480p/20–24 fps when feasible, 360p as low-data, increase/adjust based on observed conditions and actual ISL quality. Preserve hands and upper body; user-selectable audio-only fallback must not silently remove essential video for deaf signers. Pause nonessential ML compute if it harms rendering; preserve a clear status.
- Check PC and Android on same Wi-Fi, then Wi-Fi versus cellular; test both calling directions. Inspect getStats on both devices. Direct vs relay candidate identifies network path; inbound bytes/frames and actual display isolate renderer/autoplay faults.
- WebRTC encrypted RTP transport protects media in transit using its peer connection security mechanisms. Authenticated signaling and secure endpoint identity are critical. Do not label app as equivalently E2EE to Signal without verified identity/key management and a complete threat model.

References: [WebRTC peer connections](https://webrtc.org/getting-started/peer-connections/), [TURN](https://webrtc.org/getting-started/turn-server), [perfect negotiation](https://developer.mozilla.org/en-US/docs/Web/API/WebRTC_API/Perfect_negotiation), [getStats](https://developer.mozilla.org/en-US/docs/Web/API/RTCPeerConnection/getStats), [session lifetime](https://developer.mozilla.org/en-US/docs/Web/API/WebRTC_API/Session_lifetime).

## 7. Call screen and camera/microphone privacy

| Control | MUST behaviour |
|---|---|
| Incoming invite | Show caller identity, type, time-sensitive accept/decline, visual alert anywhere inside app; no capture |
| Accept video | Explicitly request/activate allowed camera and mic; if unavailable show error and offer appropriate audio-only or text alternatives |
| Accept audio | Mic only, no camera; user can explicitly enable camera later |
| Optional local preview | Labeled Local preview, never transmit while ringing; provide cancel/stop |
| Camera off | Immediately stop sending video; stop/release owned capture and ISL processing on that source, clear preview; peer sees camera-off placeholder rather than stale/black video |
| Camera on | Explicit action reacquires a fresh track, updates sender/renderer and status; don't enable on remote request |
| Mic mute | Disable outgoing audio, stop caption capture/loops using that mic; display muted on both sides; unmute only by user action |
| Switch camera | Release replaced track, attach fresh track safely, handle errors with truthful status |
| Speaker/audio route | Expose actual platform-supported controls; never claim unsupported browser routing |
| Screen share (if supported) | Separate explicit browser picker, visible sharing indicator and stop; no hidden background capture |
| Hang up / app exits | Stop all owned tracks, peer connections, analysis/caption processors, renderer streams, listeners and timers; release permission use; clear sensitive buffers |

A disabled track sends silence/black frames; stopping the track releases its association with the source and the hardware can shut down when the last track releases it. Stop cloned/analysis tracks as well. Do not promise that the OS permission grant is revoked; the browser controls permissions, and other apps/tabs may still use hardware. Offer a full microphone-off release mode if desired, and release on hangup in all cases. Distinguish explicit camera-off from temporarily interrupted media.

Design: remote video is primary, local PiP movable within safe bounds (never covers controls or signing hands); large mute/camera/hangup controls, caller identity and duration, clear connection/camera/mic status, caption panel adjustable in size, audio and visual alerts, non-color-only states, keyboard/TalkBack semantics. No giant nonfunctional decoration. On desktop optionally show side chat; on mobile hide main navigation during full-screen call and keep call state when returning to another screen through an intentional minimized UI. Incoming controls are obvious and focus-managed. Browser back/refresh must not leave capture running. Never record by default; no recording feature until both-participant consent, visible recording status, protected storage and deletion exist.

References: [track mute/enable](https://developer.mozilla.org/en-US/docs/Web/API/MediaStreamTrack/enabled), [track stop](https://developer.mozilla.org/en-US/docs/Web/API/MediaStreamTrack/stop), [WCAG 2.2](https://www.w3.org/TR/WCAG22/).

## 8. ISL, captions and AI: SignTalk's differentiator

- Keep the production recognizer and v2 experimental pipeline separate until live multi-signer validation. No dataset/model rewrite for reliability work.
- Process ISL frames locally when possible. Only process sources explicitly enabled for recognition; don't separately open a camera/mic if the call already has a permitted stream. Respect camera-off immediately. Stop when call/feature ends. Do not save frames, landmarks linked to identity, or clips unless users explicitly opt into a separate research collection process with purpose, retention and deletion controls.
- Show interim vs final sign/speech results distinctly, clearly labeled as machine-generated estimates. Provide UNKNOWN/IDLE rather than force a sign. Keep typed text and manual communication available. Show speaker attribution only when known; never confuse local and remote captions. No automatic speech/share/send of unconfirmed output.
- Captions need adjustable size, contrast, placement and hide/show controls. Include caption on/off status, no overflow at 320px, no interruption of core media on recognition errors or quota failures. Signers may prefer video quality over high audio quality.
- Important: Google Gemini unpaid terms restrict sensitive/personal/confidential data submission and allow use of inputs/outputs to improve services and possible human review. They also have age and geographic restrictions. **Do not route real private call audio through the free Gemini API.** Keep existing Gemini integration behind a clearly labeled test/demo feature flag for synthetic/public non-sensitive test material only, with authorized adults in supported regions. Consent alone does not override provider restrictions. Before any private cloud-caption feature, review current applicable terms and use a suitable permitted service with appropriate privacy protections. Browser speech recognition can also be remote depending on browser; never call it local without verification.
- Default private mode: typed communication, local ISL and genuinely on-device speech where supported. If suitable on-device STT is unavailable, state that captions are unavailable instead of silently uploading private audio. Separate transcription consent and share-caption decision; disclose what leaves the device, who receives it, retention and any limitations. A muted mic must never continue feeding a hidden transcription path. No automatic transcript storage.
- Speech-to-text errors, TTS failures and model quota exhaustion must never stop the base video/audio connection.

Reference: [Gemini API terms](https://ai.google.dev/gemini-api/terms). This is a privacy-critical change to the existing Gemini approach; preserve code behind a disabled-by-default gate, not the unsafe default behaviour.

## 9. Data flow, privacy, retention and honest user communication

| Data | Proposed destination | Access and retention |
|---|---|---|
| Google identity/email | Firebase Auth/private account | Authorized owner and necessary service; no public handle-email map |
| Public handle/name/avatar | Minimal discovery profile | Authenticated, policy-limited search |
| Contacts/requests | Firestore | Pair participants, explicit state/expiry |
| Messages and receipts | Firestore | Conversation participants; durable, user controls history/deletion |
| Presence | Existing verified socket/RTDB | Authorized contacts only; short-lived sessions, last seen per privacy policy |
| Call invitation/status/history | Firestore metadata | Participants only; defined expiry/history |
| SDP and ICE | Authenticated WSS | Participants only; transient control-plane data |
| Audio/video | Direct encrypted WebRTC, optionally TURN | Peer media; relay sees encrypted packets and network metadata, not app recordings |
| Sign recognition | Device | No retained images/landmarks by default |
| Speech captions | Local if verified; optional separately approved processor | No transcript retention by default; no private free Gemini audio |
| Diagnostic events | Redacted backend/client logs | Limited maintainers, short retention, no payloads/tokens/raw media |

Encryption in transit (HTTPS/WSS) and provider encryption at rest do not equal E2EE chat. Plaintext messages in Firestore are accessible to authorized backend/admin systems; advertise honestly. Independent, audited end-to-end messaging would require a mature cryptographic protocol/library, authenticated identity keys, device linking/key changes, secure backups, and recovery. No homemade crypto. P2P IP exposure is possible; an optional relay-only mode can hide direct peer IP at higher bandwidth cost when suitable TURN is available. Never promise anonymity, prevention of screenshots, or complete compromise resistance. See [WhatsApp IP protection](https://faq.whatsapp.com/2635108359972899/) for the relay concept.

Publish a clear Privacy Policy: purpose/fields collected, storage/providers/regions where known, permissions, third-party processing, user controls, contact channel, retention, account/data deletion, and limits. Make proposed retention configurable and actually enforce it (e.g., expired invites immediately invalid; clear old ephemeral state in bounded cleanup; 7–14 day redacted diagnostics if feasible; chat/call history until user deletion or disclosed lifecycle). Firebase TTL deletes may require billing; use bounded authorized cleanup instead or disclose retained metadata. Delete Account flow needs recent authentication, revoke sessions, release handle, remove private profile/device data, and clear local state; explain shared messages/copies separately. Do not claim legal compliance without a jurisdictional and implementation review.

## 10. Security and abuse safeguards

| Threat / failure | Required safeguard and proof |
|---|---|
| Account impersonation | Verify Firebase ID token issuer/audience/signature/expiry, use verified UID on every socket; invalid/expired rejected. Handle token rotation and session expiry; use supported Admin SDK revocation checks where appropriate. Never trust client IDs/roles. |
| Unauthorized Firestore data | Deny by default, field allowlists, UID/member/relationship checks, immutable actor fields, authorized transitions, server timestamps; emulator tests with two users, stranger and unauthenticated client. Server Admin SDK bypasses rules, so server separately enforces authorization. |
| Room hijack / fake call | Unpredictable call IDs, membership and accepted-device binding; every event authorized; reject joining another call even if ID known. |
| Cross-site WS / injection | HTTPS/WSS, origin allowlist at upgrade, short first-message auth timeout, JSON schema, strict supported types, escaped user text; no query-string tokens. Origin alone is not authentication. |
| Floods/DoS | Limit per IP/UID/socket/global connections, pending invites, bytes, message types and frequency, caption concurrency; bounded buffers, backpressure, idle cleanup and exponential backoff. Rate-limit lookup/calls server-side; don't use abusive keepalive traffic. |
| Replay / duplicates | Stable event ID, call/request version, expiry, idempotency and atomic transitions; reject events from closed calls. |
| Credential leakage | Secrets only in trusted server environment, never client web bundle or Git; rotate if exposed; no auth/SDP/audio/chat logs. Firebase public app config is not a private credential and rules remain essential. |
| XSS / clickjacking / unsafe links | Safe text rendering, strong CSP and security headers tested with Flutter/Firebase, restrictive frame ancestors and permissions policy; no arbitrary HTML, unsafe URL schemes or remote file execution. |
| Untrusted client / billing abuse | Firebase App Check as optional extra barrier, not replacement for Auth/rules; enforce quotas and safe error handling. No unlimited anonymous Gemini proxy. |
| Dependency/supply-chain failures | Pin working Flutter/Node versions, lockfile, dependency vulnerability checks, maintain patches, secret scanning, no blindly updated major SDK. |
| Shared-device / account deletion | clear local user caches, logout subscriptions, release camera/mic, revoke push tokens; don't expose previous account data. |
| Harassment | Opt-in unknown calls, block/mute/report, cooldown and per-user limits, privacy-respecting status; no automatic re-dial/spam. |

Optional starter limits (tune from tests, not standards): one active call per user; 3 invites/minute with cooldown; 20 exact handle searches/minute; text <= 4 KiB; signaling event payload cap <= 256 KiB with tighter type caps; explicit connection/global memory limits. Caption audio has separate bounded limits. Do not create expensive Firestore reads for every heartbeat or raw PCM packet. Use metrics rather than sensitive logs. A failed authentication or private-data access must fail closed, not switch to demo mode.

References: [OWASP WebSocket security](https://cheatsheetseries.owasp.org/cheatsheets/WebSocket_Security_Cheat_Sheet.html), [Firebase token verification](https://firebase.google.com/docs/auth/admin/verify-id-tokens), [RTDB rules](https://firebase.google.com/docs/database/security), [App Check](https://firebase.google.com/products/app-check).

## 11. Low-cost architecture: smart, not insecure

Reuse current stack rather than adding a new server for every feature:

    Flutter Web A     <--- encrypted WebRTC media --->     Flutter Web B
          |                     (TURN only if needed)             |
          +--- Firebase Auth / durable Firestore state -----------+
          +--- Authenticated WSS Node on Render (SDP/ICE) --------+
          +--- Optional RTDB presence / supported FCM push -------+

- Use Firestore as durable agreement for connection requests, conversations, message state and call invitations/history. Reuse existing collection schema where possible. Signaling relays ephemeral events, not all media, not the only record of message/invite. Durable state is authoritative after restart. Use a server-checked transition or a correctly rule-validated transaction to claim participant call locks atomically. Expired locks must be reclaimable. Don't trust arbitrary client-written call flags.
- Existing Node on Render serves static Flutter build and signaling, verifies identity, validates event roles, keeps minimal bounded transient rooms. Store no sole copy of critical data in process RAM. Cold start/restart gracefully reconnect/re-auth and reconcile Firestore; no false online statuses. No paid service or quota-evasion keep-alive scheme without approval.
- For optional presence, directly use RTDB onDisconnect and per-device sessions if current presence can't meet requirements; avoid unnecessary cloud functions. Validate contact access using an appropriate RTDB authorization data model; do not assume Firestore rules protect RTDB. Prefer no additional database if existing verified presence meets the requirements.
- Free-tier capacity planning, as documented at review time: Firestore free quota includes 50k reads/day, 20k writes/day, 20k deletes/day, 1 GiB stored. RTDB Spark includes 100 simultaneous connections, 1 GB stored, 10 GB downloaded/month. Render free services can idle after 15 minutes without inbound HTTP/WebSocket messages and need a cold start; Render describes free instances as unsuitable for production. Verify actual account plans before deploying. Never promise 24/7 uptime, unlimited users, or unrestricted calls on these plans.
- Example: 20 users each sending 50 messages/day = 1,000 message writes/day before metadata, indexes/reads/receipts. One Firestore presence heartbeat per 25 s for 20 users online 8 hours/day alone would be 23,040 writes: above the daily quota. Thus keep presence ephemeral or use RTDB. Pagination, bounded listeners and read/delivery cursors matter. No global full-collection listener or frequent polling.
- STUN-only is inexpensive but cannot guarantee cross-network connectivity. Budget-conscious TURN: evaluate a legitimate free/limited relay or authorized self-hosted coturn on suitable existing network infrastructure; verify actual TCP/UDP ports, credentials, bandwidth, privacy and service terms. Render's HTTP/WSS web service is not automatically a TURN relay. No anonymous public TURN servers. Never proxy all video over Node WebSockets. If no suitable relay is available, clearly report restricted-network failure and support retry/different network/text fallback. No claim of mobile-network reliability until tested.
- Example media budget: 500 kbps each direction for 30 minutes ≈ 225 MB aggregate media sent, plus audio/protocol overhead; when relayed, roughly that much ingress and separately egress at TURN, depending on accounting. Direct P2P avoids this media bandwidth at the application backend.
- Local model inference for ISL, adaptive bitrate, lazy model loading and compression/caching of public static assets; ensure deploy builds update caches/version safely, no private data in service worker cache. Optional captions degrade gracefully without paid APIs; no secrets embedded in build.
- Monitor Firebase quota, active sockets/rooms, memory, errors, connection times, TURN usage. Add actual readiness /healthz, pinned SDK CI and tested release build. Do not ship debugging logs, raw recordings or training data in release image.
- If limits approach, cap new calls, queue or refuse optional operations with a clear explanation; never drop existing messages silently. Require approval for billing changes.

References: [Firestore quotas](https://firebase.google.com/docs/firestore/quotas), [Firebase pricing](https://firebase.google.com/pricing), [Firebase presence](https://firebase.google.com/docs/firestore/solutions/presence), [RTDB onDisconnect](https://firebase.google.com/docs/database/web/offline-capabilities), [Render free service](https://render.com/docs/free), [Render WebSocket idle policy](https://render.com/changelog/free-web-services-now-remain-active-while-receiving-websocket-messages), [Web Push](https://firebase.google.com/docs/cloud-messaging/web/receive-messages).

## 12. UI, accessibility and feedback standard

- Original consistent SignTalk logo, restrained neutral/blue style; distinct mobile and desktop layouts rather than shrinking a desktop card. Use responsive constraints, SafeArea, viewport/keyboard adaptation, no clipped words, no fake metrics or graphics. Home should expose core communication actions immediately.
- Mobile chat: separate contact and chat views; compact header, avatar/display name, truthful presence, real calls, fixed composer, left/right bubbles, internal timestamp. Desktop: searchable list with split-pane chat, max-width bubbles. Show empty, loading, offline, permission denied, unavailable and error/retry states intentionally.
- Call controls at least 48dp recommended target (product target, not identical to WCAG minimum), legible labels/tooltips, focus order and screen reader names, contrast aim WCAG AA, text resize without clipping, keyboard navigation and visible focus. Don't communicate only through colour or sound.
- Notifications support visual ring, optional audible/haptic alerts and respectful settings. Use accessible modal semantics; don't dismiss without a reachable decline action.
- Call background/minimized banner makes active capture unmistakable. If no background support, warn and end reliably on exit instead of silent ghost calling.
- Translated sign/speech messages labeled subtly, allow playback only when user requests or explicitly enables it; support correction. Avoid excessive animation and keep video unobstructed for hands/face. Captions adjustable and readable, not 9px. Test both themes if supported.
- Use short human-readable errors: "Couldn't reach this user", "Camera permission denied — open browser settings", "Video couldn't connect — try a different network", "Message not sent — retry", "Captions unavailable; call is still connected". Offer a next action. Don't leak raw server errors or sensitive details.
- Features to defer until reliable: group calls, screen share, file media, voice notes, message reactions, disappearing messages, phone dialer, native OS background calling. Never show dead buttons.

## 13. Verification: minimum release gate

Treat these as acceptance criteria; document actual pass/fail/not run. Unit/widget tests do not prove live multi-device operation.

| Priority | Scenario | Expected result |
|---|---|---|
| P0 | Two fresh Google accounts, exact handles | Request received both directions; only genuine recipient accepts; chat unlocked both sides |
| P0 | Unauthenticated/stranger, wrong UID, expired token, guessed room | Rejected without sensitive data or impersonation |
| P0 | Send/retry/refresh/offline sync | One durable message, correct order/history, truthful receipts |
| P0 | Caller invokes, no recipient ACK | Calling then unavailable, never falsely ringing |
| P0 | Recipient rings, declines / waits | Declined vs no answer; alerts dismissed on both sides |
| P0 | Simultaneous A/B calls, rapid repeat, accept/cancel, timeout/accept, two tabs accept | One call, one winner, no ghost rooms |
| P0 | PC↔Android same Wi-Fi then separate Wi-Fi/cellular | Bidirectional audio/video or explicit failure; inspect ICE and stats, not just screens |
| P0 | Camera off/on, mute/unmute, switch camera, browser permission denied | Correct remote status, no unauthorized capture/transcription, media recovery or explicit fallback |
| P0 | Hangup/logout/refresh/block/abrupt close | Cleanup, consistent terminal state, no camera/mic left running by app |
| P0 | Render cold start/restart, Wi-Fi loss and network switch | reconnect/reconcile; no stale ringing, data loss, fake presence |
| P0 | Firebase rules emulator, unauthorized accept/read/write, known handle lookup | Least privilege enforced; email/phone not exposed |
| P0 | Private call with Gemini/demo disabled or quota failure | No audio sent to unpaid Gemini; base call still works |
| P1 | Presence multi-tab/logout/background, lastSeen/privacy hidden | Accurate aggregation, no stale green dot |
| P1 | Incoming call while Home/Settings/Learn/Translate open | Root alert shown; accepts and routes correctly |
| P1 | Android keyboard, rotation, 320–430 width; desktop 1366/1920 | No overflow, focus accessible, input usable; inspect actual screenshots |
| P1 | Low bandwidth and disabled camera / silent mic | Accurate state, usable fallback; no false failure on intentional mute |
| P1 | ISL and captions on/off | Preview, attribution, no auto-send, no interference with media |
| P1 | Duplicate event, stale version and client clock mismatch | Single valid result; authoritative timestamps |
| P2 | Supported browser background/closed-tab push | Permission, correct destination, expired-event dismissal; limitations disclosed |

Minimal build gate: targeted auth/rules, messaging, call-state/signaling, and widget tests; flutter analyze; one release build pinned to known SDK; two-account manual smoke test; review changed files/secret scan. In CI run broader automated tests once per change set as practical, not after every small edit. Test real different-network media before claiming reliable calls. Record test date, browser/device, network, commit, expected/actual; no private recordings. Do not deploy rules or production config until reviewed and approved.

## 14. Implementation roadmap (do in this order)

**P0 — next: make current communication truthful and functional.**
1. Reproduce actual blank remote feed on both endpoints; instrument sanitized connection/track/stat events; fix confirmed issue and verify same-Wi-Fi plus cross-network test.
2. Implement/review single authoritative call state + recipient ringing ACK + atomic acceptance/cancel/timeout/terminal reason; root listeners; one active call per user and multi-device arbitration; no media before acceptance.
3. Ensure real requests and durable messages, verified UID/authorization, receipt truth. Check actual deployed rules/backends using two fresh accounts.
4. Ensure all camera/mic/analysis/caption cleanup, gate unpaid Gemini private use, and prevent spoofed requests/rooms. Verify security rules with targeted tests.

**P1 — stabilize:** reconnect/ICE restart, presence, call history, responsive call UI and accessibility. Add affordable TURN only if needed and approved; check privacy/availability/quota before configuring. Real-device tests, minimal UI adjustments and useful diagnostics.

**P2 — enhancements:** push notifications for supported web devices, Quick Call subject to privacy controls, audited E2EE design if required, genuinely local speech recognition when feasible, native Android when necessary, additional ISL improvements after data validation. Defer paid services and optional media until core calls work.

### Copyable handoff for Antigravity

Read this standard and inspect only the relevant current code. Do not treat every requirement as a new feature or claim that it is already implemented. Preserve existing working security, Firebase, Render, chat/dashboard UI, ISL models and research. Implement P0 first: diagnose and repair the blank remote video, define authoritative calling/ringing/accept/connecting/end events, race handling, recipient ACK, verified sender/room authorization, actual camera/mic off and cleanup, and ensure private real-call audio never goes to unpaid Gemini. Reuse existing services; apply minimal changes in small reviewable commits. No new paid service, native build, database migration, major dependency upgrade, push/deploy or unrelated redesign without approval. Run targeted tests and one analysis/build; if two physical devices aren't accessible, report exact manual tests and distinguish verified code/test results from missing live verification. For every requirement touched, report implementation file, evidence, test result and remaining risk. Stop on P0 completion; propose P1 separately.

## 15. Project explanation / viva answers

**How are calls connected?** Firebase authenticates each user; the shared backend authorizes and coordinates invite, acceptance and signaling. WebRTC negotiates media between the accepted endpoints, directly where possible or through an authorized TURN relay. The timer depends on actual connection readiness.

**How do you protect users?** Canonical Firebase UID, least-privilege rules, authenticated signaling with origin checks, state-transition authorization, payload/rate limits, explicit media consent, block/report controls, and tests for unauthorized access. These are design and acceptance requirements, not a guarantee against all attacks.

**Where does data go?** Account data stays in Firebase Auth/private profile; durable chats/contact requests/call metadata in authorized Firestore; transient SDP/ICE on authenticated signaling; encrypted call media between peers or via TURN; local ISL on the device. Private free-tier Gemini processing is disabled. Only document actual configured flows after verifying them.

**Do you have end-to-end encryption?** WebRTC media has encrypted transport between negotiated endpoints; Firestore chat is not app-level E2EE just because HTTPS protects transport. Do not claim WhatsApp/Signal-equivalent E2EE or that no provider can access any data. Audited message key management and identity verification would be separate future work.

**How can it be affordable?** Use direct media in one-to-one calls, a small signaling service, Firebase free quota, paginated reads and ephemeral presence. Avoid videos on the application server, avoid paid API calls by default, and cap resource usage. Free hosting sleeps and TURN can cost bandwidth; communicate limitations instead of promising carrier-grade service.

**What happens if something goes wrong?** Distinguish device unavailability, no answer, decline, busy, media negotiation failure and disconnection. Retry/reconcile with bounded timers; keep durable messages and state; stop media and show actionable errors. Actual physical-device validation is required before release claims.

## 16. Privacy, safety & transparency implementation status (Verified)

The following controls are implemented and verified at the code and rule level (`security/p0-hardening`), while distinguishing implemented software behavior from pending legal/operational steps:

- **Per-account privacy controls (`/user_privacy/{authUid}` + `public_profiles` sync + signaling `privacy_sync`)**: Users independently toggle Online Status visibility, Last Seen visibility, Username Search discoverability, Allow Connection Requests, Contacts-Only Calls, Read Receipts preference (not currently broadcast), Optional External AI opt-in (`externalAiEnabled`, additionally build-gated OFF via `ALLOW_UNPAID_GEMINI_DEMO_CAPTIONS=false`), and Optional Bug Diagnostics sharing.
- **Unauthenticated public policies**: `Privacy Policy`, `Terms of Service`, `Community Guidelines`, `Security & Encryption`, `AI & Sign Language Transparency`, `Data Retention Policy`, `Cookie & Local Storage Policy`, `Accessibility Statement`, and `Model & Dataset Acknowledgements` are all readable from the Sign In screen without authenticating, with explicit version/date labels and `Pre-Publication Legal & Governance Decisions Pending Owner Completion` callouts (no fabricated company name, legal address, grievance officer, or moderation SLA).
- **End-to-end blocking & safety reporting (`/blocks/{blockId}`, `/safety_reports/{reportId}`, `/feedback_reports/{reportId}`)**:
  - Blocking enforces access denial across **Firestore rules** (`isNotBlockedUids` in `/contact_requests`, `/conversations/.../messages`, and `/calls`), **WebSocket signaling** (`block_sync` / `isBlockedPair` rejecting `invite`, `chat`, and `presence` updates + per-user invite/chat rate limits), and client UI (`ContactsService`, `MainShell`, `ConversationsScreen`, `VideoCallScreen`).
  - Reporting uses minimized evidence (category, target ID, bounded text <= 1000 chars, optional single reported message snippet <= 280 chars; never whole chats or raw recordings) with owner-only read visibility.
- **Account data management (`Your Data`)**: Authenticated users can update display name/role, export personal account data as downloadable/copyable JSON, clear local browser caches or account activity history cleanly, and delete their account with reauthentication (removing Firebase Auth user, `/users`, `/user_privacy`, `/public_profiles`, `/handles`, and local browser caches while truthfully disclosing retained counterparty copies and shared call records).
- **Speech/Gemini privacy lock**: `SpeechRecognitionService.preferGemini()` and `VideoCallScreen` both require `ALLOW_UNPAID_GEMINI_DEMO_CAPTIONS == true` **and** explicit user opt-in (`externalAiEnabled`); unpaid Gemini processing of private calls remains disabled by default.

