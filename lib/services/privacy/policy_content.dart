class PolicySection {
  const PolicySection({required this.heading, required this.body});

  final String heading;
  final String body;
}

class PolicyDocument {
  const PolicyDocument({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.version,
    required this.effectiveDate,
    required this.sections,
    this.requiresOwnerGovernanceNotice = false,
  });

  final String id;
  final String title;
  final String subtitle;
  final String version;
  final String effectiveDate;
  final List<PolicySection> sections;
  final bool requiresOwnerGovernanceNotice;
}

class FaqItem {
  const FaqItem({
    required this.question,
    required this.answer,
    required this.category,
  });

  final String question;
  final String answer;
  final String category;
}

/// Verified transparency documents grounded in SignTalk's actual implementation.
///
/// Never fabricates legal entities, addresses, grievance officers, emails,
/// unstaffed moderation SLAs, or end-to-end encryption guarantees that do not exist.
class SignTalkPolicies {
  SignTalkPolicies._();

  static const appVersion = '1.0.0+1';
  static const docVersion = 'v1.0 (Pre-Publication Draft)';
  static const lastReviewed = '2027-01-01';

  static const pendingGovernanceNotice =
      'Pre-Publication Legal & Governance Decisions Pending Owner Completion:\n'
      '• Legal entity / project publisher name and physical registered address\n'
      '• Designated Grievance / Data Protection Contact (India DPDPA 2023 & IT Rules 2021)\n'
      '• Minimum user age & verifiable guardian consent policy before public onboarding of minors\n'
      '• Production moderation staffing and formal abuse-response SLA\n\n'
      'Do not represent this draft as legally certified compliance until formal legal review and owner details are completed.';

  static const privacyPolicy = PolicyDocument(
    id: 'privacy_policy',
    title: 'Privacy Policy',
    subtitle: 'How SignTalk collects, processes, stores and protects information',
    version: docVersion,
    effectiveDate: lastReviewed,
    requiresOwnerGovernanceNotice: true,
    sections: [
      PolicySection(
        heading: '1. Scope & Verified Operation',
        body:
            'SignTalk is an accessibility-focused web communication application connecting deaf, hard-of-hearing, and hearing users through chat, WebRTC video/audio calling, captions, and browser-based Indian Sign Language (ISL) recognition (v$appVersion).\n\n'
            'This policy describes SignTalk\'s actual verified software behavior and clearly separates implemented technical controls from operational decisions still required prior to public production release.',
      ),
      PolicySection(
        heading: '2. Information We Collect',
        body:
            'Depending on how you use SignTalk, the following categories of information are processed:\n'
            '• Registration & Account Data: Unique @username handle, display name, community role, optional profile photo URL (from Google Sign-In), email address or phone number (stored securely in Firebase Authentication and private user documents /users/{userId}).\n'
            '• Discovery Profile (/public_profiles/{username}): Username, display name, role, avatar URL, Firebase UID, and online/last-seen status (controlled by your Privacy settings; email and phone numbers are never stored in public_profiles).\n'
            '• Contacts & Requests (/contact_requests): Mutual connection requests between accepted users.\n'
            '• Conversations & Messages (/conversations): Message text, provenance tag (typed, recognizedSign, or spoken), timestamps, reply references, reactions, stars, delete-for-me/everyone flags, and inline call summary cards.\n'
            '• Call History Metadata (/calls): Caller/recipient IDs, media type (audio or video), timestamps (initiated, ringing, connected, ended), terminal outcome (completed, declined, missed, cancelled, unavailable, busy, failed), and duration. Call audio and video media are never recorded by SignTalk.\n'
            '• Safety & Block Lists (/blocks, /safety_reports, /feedback_reports): Blocked accounts, abuse report category, target identifier, optional short description or explicitly attached single-message snippet, and bug/feedback notes.',
      ),
      PolicySection(
        heading: '3. How Information Is Used & Legal Basis (India Privacy Context)',
        body:
            'SignTalk processes personal data strictly to deliver user-requested communication features (authentication, contact discovery, signaling, real-time messaging, call history sync, safety enforcement, and accessibility preferences) and to honor explicit modular choices you enable or withdraw in Settings.\n\n'
            'For Indian users, core design follows data-minimization and purpose-limitation principles aligned with the Digital Personal Data Protection Act, 2023 (DPDPA). Where optional processing applies (such as online status visibility, diagnostic sharing, or optional experimental external AI), SignTalk separates each toggle cleanly instead of bundling blanket consent. Formal legal review and designation of an Indian Grievance Officer remain required before commercial or broad public launch.',
      ),
      PolicySection(
        heading: '4. Storage, Third-Party Infrastructure & International Processing',
        body:
            'SignTalk relies on the following verified infrastructure providers, which may process data on servers outside India (including US/global cloud regions):\n'
            '• Google Firebase Authentication & Cloud Firestore (project signtalk-bcdf6): Stores account credentials, user profiles, contacts, shared chat messages, call metadata, privacy settings, block lists, and submitted reports.\n'
            '• Node.js WebSocket Signaling Server (hosted via Render or configured WSS endpoint): Relays ephemeral WebRTC SDP offers/answers, ICE candidates, call invites, and live captions while in memory; stores no permanent copies of chats or media.\n'
            '• WebRTC Peer Media & STUN/TURN: Audio and video travel encrypted via DTLS-SRTP directly between browsers whenever network conditions allow, or through Google public STUN / configured TURN relays when NAT traversal requires it.\n'
            '• Google Cloud Storage / jsDelivr CDN: Serves public MediaPipe Tasks Vision WASM runtime and static landmark weights for in-browser execution.\n'
            '• Browser Speech APIs: Speech-to-Text on Chrome/Edge uses the browser\'s Web Speech API, which may transmit microphone audio to the browser vendor\'s speech servers according to your browser\'s privacy policy.\n'
            '• Optional Unpaid Gemini API: Disabled by default on private calls (ALLOW_UNPAID_GEMINI_DEMO_CAPTIONS=false) so private call audio is NOT sent to external unpaid generative AI services.',
      ),
      PolicySection(
        heading: '5. Camera & Microphone Access',
        body:
            'Camera and microphone permissions are requested only when you start camera sign recognition, microphone speech dictation, or a live WebRTC call. Camera frames used for ISL recognition stay inside your browser\'s memory and are not uploaded or stored by SignTalk. Turning off Camera or Microphone stops or mutes capture on the local track, and ending a call stops capture tracks cleanly.',
      ),
      PolicySection(
        heading: '6. Who Can Access Your Information',
        body:
            '• Your email/phone and private settings (/users, /user_privacy, /handles): Restricted by Firestore rules to your verified Firebase UID.\n'
            '• Your messages: Restricted to the two accepted participants in a mutual conversation.\n'
            '• Your blocks (/blocks): Readable only by you; enforced across Firestore rules and WebSocket signaling.\n'
            '• Your safety/feedback reports (/safety_reports, /feedback_reports): Readable only by you via client rules, plus authorized project/database administrators in Firebase Console.\n'
            '• Note on E2EE: Firestore chat storage uses HTTPS transport encryption and provider encryption at rest, NOT application-level end-to-end encryption.',
      ),
      PolicySection(
        heading: '7. Data Retention & Deletion',
        body:
            '• Ephemeral signaling room state, SDP/ICE payloads, and active call locks exist only in server RAM during active sessions and expire on disconnect/termination.\n'
            '• Account profiles, messages, call metadata, and privacy preferences remain stored until you clear them or delete your account.\n'
            '• Account deletion requires recent authentication and removes your private profile, released @username handle, public discovery profile, privacy settings doc, local browser cache, and Firebase Auth account. However, shared message copies visible in the other participant\'s conversation thread, shared canonical /calls entries, and immutable safety reports may persist where another user\'s copy or safety audit trail applies.',
      ),
      PolicySection(
        heading: '8. Your Rights & Controls',
        body:
            'Inside Settings -> Account & preferences -> Privacy and Trust & transparency -> Your Data, you can:\n'
            '• View and edit your display name and community role\n'
            '• Hide your online status, last seen timestamp, search discoverability, and incoming contact requests\n'
            '• Restrict calls to accepted contacts only and block/unblock accounts\n'
            '• Withdraw optional external AI or diagnostic consent at any time\n'
            '• Export your personal data in JSON format\n'
            '• Clear local cached data, clear account-specific activity logs, or delete your account.',
      ),
      PolicySection(
        heading: '9. Children\'s Privacy & Contact',
        body:
            'SignTalk is currently operated as a final-year research and beta communication application without an implemented parental-verification gate. Do not onboard children below applicable statutory age limits without finalizing age gating and guardian consent rules.\n\n'
            'Grievance & Privacy Contact Details: Pending formal owner designation before public publication. During beta testing, use Trust & transparency -> Safety & Reporting or Support -> Send Feedback.',
      ),
    ],
  );

  static const termsOfService = PolicyDocument(
    id: 'terms_of_service',
    title: 'Terms of Service',
    subtitle: 'Conditions for using SignTalk communication features',
    version: docVersion,
    effectiveDate: lastReviewed,
    requiresOwnerGovernanceNotice: true,
    sections: [
      PolicySection(
        heading: '1. Research & Beta Service Nature',
        body:
            'SignTalk is provided on a best-effort basis as an academic/experimental communication platform. Hosting on free-tier infrastructure may sleep after inactivity, experience cold starts, or fail across strict NAT firewalls when a dedicated TURN relay is unavailable. Continuous 24/7 uptime or carrier-grade reliability is not guaranteed.',
      ),
      PolicySection(
        heading: '2. Acceptable Use & Account Responsibility',
        body:
            'You are responsible for keeping your Firebase login credentials secure and using a truthful @username handle. You agree not to impersonate others, harass or threaten participants, spam invites or automated messages, attempt unauthorized access to rooms/Firestore documents, or inject malicious code or media.',
      ),
      PolicySection(
        heading: '3. Sign Language & Caption Disclaimer — No Interpreter Replacement',
        body:
            'SignTalk\'s automated ISL recognition and speech captions are machine-generated assistive estimates intended to support everyday conversation. They can misrecognize signs, miss non-manual facial grammar, or produce inaccurate captions.\n\n'
            'SignTalk is NOT a substitute for certified professional sign language interpreters and must not be relied upon alone for medical, legal, emergency, financial, or safety-critical communications. Always type or confirm critical details independently.',
      ),
      PolicySection(
        heading: '4. No Emergency Services',
        body:
            'SignTalk cannot connect emergency calls (such as 112, 100, 101, 108, 911, or local emergency hotlines). Always use standard telephony or local emergency services for urgent assistance.',
      ),
      PolicySection(
        heading: '5. Account Suspension & Termination',
        body:
            'You may stop using SignTalk or delete your account at any time via Your Data. During research/beta operation, automated blocking and rate limits protect against abuse immediately, while manual administrative moderation is reviewed on a developer best-effort basis without a guaranteed SLA.',
      ),
    ],
  );

  static const communityGuidelines = PolicyDocument(
    id: 'community_guidelines',
    title: 'Community Guidelines',
    subtitle: 'Expected conduct to keep SignTalk safe, accessible and respectful',
    version: docVersion,
    effectiveDate: lastReviewed,
    sections: [
      PolicySection(
        heading: '1. Respectful & Accessible Communication',
        body:
            'SignTalk brings deaf, hard-of-hearing, and hearing users together. Communicate patiently, respect preferred communication modes (sign, text, captions, voice), and confirm understanding when automated captions look unclear.',
      ),
      PolicySection(
        heading: '2. Zero Tolerance for Abuse & Harm',
        body:
            'You must NOT engage in:\n'
            '• Harassment, stalking, intimidation, or bullying\n'
            '• Hate speech, ableism, or discrimination against any individual or community\n'
            '• Threats of physical harm or psychological abuse\n'
            '• Impersonation of real individuals, organizations, or SignTalk staff\n'
            '• Fraud, phishing, financial scams, or deceptive links\n'
            '• Unwanted repeated calling, connection-request spam, or automated flooding\n'
            '• Non-consensual recording, screenshotting, or redistributing private video/audio/chats without participant consent\n'
            '• Child sexual abuse material, child exploitation, or sexually explicit harassment\n'
            '• Attempting to bypass blocked-user protections or harvest @usernames.',
      ),
      PolicySection(
        heading: '3. Immediate User Self-Protection Tools',
        body:
            'Every user has immediate, enforced controls without waiting for human review:\n'
            '• Block User: Prevents future connection requests, calls, messages, and WebSocket signaling events across both Firestore rules and the signaling server, and removes the blocked contact.\n'
            '• Contacts-Only Calls & Allow Requests toggles: Restrict who can call you or request connections.\n'
            '• Report User / Message / Call: Submits categorized evidence directly to private protected Firestore logs.',
      ),
      PolicySection(
        heading: '4. Honest Disclosure on Moderation Capacity',
        body:
            'SignTalk currently operates as a final-year research/beta platform without a staffed 24/7 trust-and-safety team. Blocking works instantaneously at both UI and backend levels, while submitted safety reports are stored securely for project-owner review without a guaranteed turnaround time or formal appeals desk yet.',
      ),
    ],
  );

  static const securityAndEncryption = PolicyDocument(
    id: 'security_encryption',
    title: 'Security and Encryption',
    subtitle: 'Verified protections, transport security and honest boundaries',
    version: docVersion,
    effectiveDate: lastReviewed,
    sections: [
      PolicySection(
        heading: '1. Authentication & Token Verification',
        body:
            '• Real user accounts authenticate via Google Firebase Authentication (Email/Password, Google Sign-In, and Phone OTP).\n'
            '• Your WebSocket signaling connection sends your Firebase ID token inside the authenticated message payload (never in URL query strings). The signaling server validates RSA-256 signatures, audience, issuer, subject, and expiration against Google\'s official public signing certificates.\n'
            '• Registering a @username handle on the signaling socket checks persistent /handles/{handle} ownership against your Firebase UID before allowing presence or call invites.',
      ),
      PolicySection(
        heading: '2. Transport Encryption vs End-to-End Encryption (Honest Distinction)',
        body:
            '• Live WebRTC Audio & Video: Media streams between peer browsers are encrypted in transit using DTLS-SRTP by WebRTC standards.\n'
            '• Web & Firestore Traffic: App traffic, Firestore API requests, and WebSocket signaling use HTTPS/WSS TLS encryption in transit.\n'
            '• Important Limitation — Not App-Level E2EE Chat: Messages stored in Cloud Firestore are protected by transport TLS, Firebase authentication, and strict Firestore Security Rules (limiting access to the two accepted participants), plus Google Cloud encryption at rest. They are NOT application-level end-to-end encrypted (E2EE), meaning authorized database administrators and cloud infrastructure can access stored plaintext fields.',
      ),
      PolicySection(
        heading: '3. Backend Authorization, Blocking & Rate Limits',
        body:
            '• Firestore Rules enforce deny-by-default rules, strict field allowlists, immutable sender/caller UIDs, sender-only edits/deletes, mutual accepted connection checks before messaging, and server-side block verification (/blocks).\n'
            '• Signaling Server enforces unpredictable random room IDs, room ACL checks on join/relay, atomic call-state transitions, blocked-user invite/chat rejection, per-IP/user rate limits (connection message caps, invite cooldowns, chat throttling), HTTP security headers (X-Content-Type-Options: nosniff, Referrer-Policy: no-referrer, X-Frame-Options: SAMEORIGIN, Permissions-Policy), and Content Security Policy.',
      ),
      PolicySection(
        heading: '4. Network IP Exposure Notice',
        body:
            'Direct peer-to-peer WebRTC connections exchange public/host ICE IP addresses with the accepted call peer so media can travel directly with low latency. A TURN relay-only mode would hide peer IP addresses at higher relay bandwidth cost and is not currently active without a configured relay.',
      ),
    ],
  );

  static const aiAndSignTransparency = PolicyDocument(
    id: 'ai_sign_transparency',
    title: 'AI and Sign Language Transparency',
    subtitle: 'How ISL recognition, speech captions and external AI actually work',
    version: docVersion,
    effectiveDate: lastReviewed,
    sections: [
      PolicySection(
        heading: '1. Active ISL Model & Dataset',
        body:
            '• Active Model: Pretrained OpenHands 4-layer BiLSTM with Temporal Attention running directly in JavaScript inside your browser (web/isl_recognizer.js & web/include/lstm_math.js).\n'
            '• Landmark Extraction: Google MediaPipe Tasks Vision (PoseLandmarker lite + HandLandmarker float16) runs via WebAssembly in your browser.\n'
            '• Vocabulary: Trained on the AI4Bharat INCLUDE dataset covering 262 Indian Sign Language gloss classes.\n'
            '• Experimental Pipeline Status: An experimental 10-class SignTalk v2 pipeline exists in research folders (web/v2) for ongoing offline accuracy evaluation and is NOT active inside live calls.',
      ),
      PolicySection(
        heading: '2. Local Processing & Caption Delivery',
        body:
            '• Where Frames Go: Camera video frames are analyzed in memory inside your browser tab to extract pose/hand coordinates (135/42 feature tensors). Neither raw camera images nor skeletal landmarks are saved to disk or sent to SignTalk servers by default.\n'
            '• How Captions Reach Your Peer: Only the recognized English gloss label or edited composer text string (when enabled during an active call or manually sent in chat) is transmitted over the authenticated WebSocket/Firestore channel.\n'
            '• Automatic Sending Disabled in Chat: Sign input in chat inserts an editable preview so you can inspect or fix errors before tapping Send.',
      ),
      PolicySection(
        heading: '3. External AI (Gemini) & Speech Recognition',
        body:
            '• Unpaid Gemini API Disabled on Private Calls: Because unpaid Google Gemini API terms allow human review and model-improvement use of submitted data, ALLOW_UNPAID_GEMINI_DEMO_CAPTIONS is set to false. SignTalk does NOT send your private call audio to Gemini.\n'
            '• Browser Speech-to-Text (STT) & TTS: Live microphone dictation and standalone Speech-to-Text use the browser\'s Web Speech API / speech_to_text, and read-aloud uses browser speechSynthesis. Depending on your browser (e.g., Chrome), Web Speech recognition may stream microphone audio to the browser vendor\'s speech servers rather than staying strictly offline.',
      ),
      PolicySection(
        heading: '4. Known Recognition Limitations',
        body:
            '• Limited to 262 isolated INCLUDE classes — full conversational ISL grammar, regional sign variations across India, compound sentences, and facial expressions (non-manual markers) are not reliably captured.\n'
            '• Incorrect Predictions: Resting hands, cluttered backgrounds, poor lighting, cropped elbows/shoulders, or unfamiliar gestures can trigger false positives or UNKNOWN states.\n'
            '• Not a Replacement for Human Interpreters: Machine outputs are unverified estimates and must never replace qualified ISL interpreters in legal, medical, educational assessment, or emergency contexts.',
      ),
    ],
  );

  static const dataRetentionPolicy = PolicyDocument(
    id: 'data_retention',
    title: 'Data Retention Policy',
    subtitle: 'How long different categories of SignTalk data are kept',
    version: docVersion,
    effectiveDate: lastReviewed,
    sections: [
      PolicySection(
        heading: '1. Ephemeral Session & Signaling State',
        body:
            'WebSocket connection bindings, active call rooms, SDP offers/answers, ICE candidates, and live typing/caption relays remain strictly in server RAM for the duration of the active session or up to connection close. Closed room ACLs and call locks are cleared immediately upon hangup or disconnect.',
      ),
      PolicySection(
        heading: '2. Account, Chat, Contacts & Call History',
        body:
            'User profiles (/users, /public_profiles), connection requests, conversation threads, call logs (/calls), and synced privacy preferences remain stored in Firestore until you edit them, clear conversation history, or complete account deletion. Note that SignTalk runs on Spark/free-tier compatible architecture without paid automated Firestore TTL background sweeps.',
      ),
      PolicySection(
        heading: '3. Local Browser Storage',
        body:
            'Account-scoped offline caches in browser localStorage (st_* keys) persist across page refreshes on the same browser until you click Clear Local Cache, Delete Account, or clear browser site data. Guest/demo credentials stay strictly in volatile memory and are never written to disk.',
      ),
      PolicySection(
        heading: '4. Safety Reports, Blocks & Feedback',
        body:
            '• Block entries (/blocks) persist until you unblock the account or delete your account.\n'
            '• Safety reports and feedback submissions (/safety_reports, /feedback_reports) are write-once records retained so reported abuse evidence cannot be silently erased; minimal fields (no audio/video recordings or full conversation dumps) are stored.',
      ),
    ],
  );

  static const cookieAndLocalStoragePolicy = PolicyDocument(
    id: 'cookies_local_storage',
    title: 'Cookie and Local Storage Policy',
    subtitle: 'What SignTalk stores inside your browser and why',
    version: docVersion,
    effectiveDate: lastReviewed,
    sections: [
      PolicySection(
        heading: '1. Zero Advertising or Cross-Site Tracking Cookies',
        body:
            'SignTalk does NOT run advertising trackers, third-party analytics pixels, social media tracking scripts, or behavioral profiling cookies.',
      ),
      PolicySection(
        heading: '2. Essential Browser Storage Used by SignTalk',
        body:
            'To function offline/across refreshes and keep sessions signed in, the browser stores:\n'
            '• Firebase Authentication IndexedDB: Keeps your verified Firebase auth session tokens and refreshes sign-in state.\n'
            '• Browser localStorage (flutter.st_* keys): Stores accessibility settings (text size, captions, TTS preference, speech locale), account-scoped offline cache of contacts, chat history, last-viewed timestamps, activity/call logs, privacy settings mirror, blocklist mirror, and submitted safety/feedback confirmations.\n'
            '• Public Asset HTTP Cache: Browser caching for SignTalk static assets and MediaPipe WASM/model files fetched from Google/jsDelivr CDNs.',
      ),
      PolicySection(
        heading: '3. How to Clear Browser Storage',
        body:
            'You can clear SignTalk\'s local caches at any time from Settings -> Trust & transparency -> Your Data -> Clear Local Cache, log out to clear active auth state, or clear site data directly in Chrome/browser settings.',
      ),
    ],
  );

  static const accessibilityStatement = PolicyDocument(
    id: 'accessibility_statement',
    title: 'Accessibility Statement',
    subtitle: 'Commitment to deaf, hard-of-hearing, and hearing usability',
    version: docVersion,
    effectiveDate: lastReviewed,
    sections: [
      PolicySection(
        heading: '1. Designed for Multimodal Communication',
        body:
            'SignTalk supports multiple equivalent ways to communicate in every conversation and call: typed text, ISL gesture input (with review before sending), live Speech-to-Text dictation, customizable in-call captions, visual call alerts alongside optional haptic/sound cues, and Text-to-Speech message playback.',
      ),
      PolicySection(
        heading: '2. UI & Ergonomic Practices Implemented',
        body:
            '• Target design goal of WCAG 2.2 Level AA contrast on text/icons and at least 48dp touch targets on primary interactive controls.\n'
            '• Responsive layouts verified down to 320px width phones (including software keyboard insets and landscape views) up to 1920px desktop split-pane workspaces.\n'
            '• Adjustable app text sizing (Small / Medium / Large) combined with operating-system text scaling, semantic tooltips, and keyboard submission/navigation.',
      ),
      PolicySection(
        heading: '3. Known Accessibility Limitations',
        body:
            '• Full screen-reader testing across every Android TalkBack, iOS VoiceOver, and desktop NVDA/JAWS combination has not yet been formally certified by an external auditor.\n'
            '• Automated ISL recognition supports only 262 INCLUDE words without full facial expression grammar.\n'
            'If you encounter any accessibility barrier, please report it through Support -> Report a Bug or Send Feedback.',
      ),
    ],
  );

  static const modelAcknowledgements = PolicyDocument(
    id: 'model_acknowledgements',
    title: 'Model and Dataset Acknowledgements',
    subtitle: 'Research datasets, pretrained architectures, and open libraries',
    version: docVersion,
    effectiveDate: lastReviewed,
    sections: [
      PolicySection(
        heading: '1. Sign Language Dataset & Model',
        body:
            '• AI4Bharat INCLUDE Dataset (50-word/262-word Indian Sign Language video corpus): Used as the foundation for the active 262-class browser ISL word recognizer.\n'
            '• OpenHands 4-Layer BiLSTM + Temporal Attention Architecture: Adapted into lightweight JavaScript matrix inference running locally in browser tabs.\n'
            '• Experimental v2 Research Pipeline (web/v2, tools/isl-sidecar): Separate 10-class prototype preserved offline/behind research demos pending multi-signer validation.',
      ),
      PolicySection(
        heading: '2. Computer Vision, WebRTC & App Frameworks',
        body:
            '• Google MediaPipe Tasks Vision (@mediapipe/tasks-vision): In-browser Pose Landmarker & Hand Landmarker.\n'
            '• Flutter & Dart SDK, Firebase (Auth, Core, Firestore), flutter_webrtc / dart_webrtc, web_socket_channel, speech_to_text, flutter_tts, shared_preferences, http, crypto, video_player, Node.js ws.',
      ),
    ],
  );

  static const List<PolicyDocument> allPublicPolicies = [
    privacyPolicy,
    termsOfService,
    communityGuidelines,
    securityAndEncryption,
    aiAndSignTransparency,
    dataRetentionPolicy,
    cookieAndLocalStoragePolicy,
    accessibilityStatement,
    modelAcknowledgements,
  ];

  static const List<FaqItem> faqItems = [
    FaqItem(
      category: 'Sign Recognition',
      question: 'Why does ISL recognition work best in good lighting with shoulders visible?',
      answer:
          'MediaPipe extracts both upper-body pose (shoulders/elbows) and hand landmarks from your webcam. If elbows or hands leave the frame or lighting is dark, landmark confidence drops and predictions may return UNKNOWN or misclassify.',
    ),
    FaqItem(
      category: 'Privacy & AI',
      question: 'Are my video calls or webcam sign frames saved or sent to external AI?',
      answer:
          'No. Video/audio travel over encrypted WebRTC peer connections without recording. Webcam ISL recognition runs locally in your browser memory without storing frames. Unpaid Gemini live captions are disabled on private calls by default.',
    ),
    FaqItem(
      category: 'Privacy & Safety',
      question: 'What happens when I block someone in SignTalk?',
      answer:
          'Blocking writes to your protected /blocks rule list in Firestore and syncs over the authenticated signaling socket. Blocked users are removed from your active list and cannot call, message, see your presence, or send new contact requests.',
    ),
    FaqItem(
      category: 'Security',
      question: 'Are SignTalk text messages end-to-end encrypted like Signal?',
      answer:
          'No. Transport uses HTTPS/WSS encryption and Firestore Security Rules restrict chats to the two accepted participants, while Google Cloud encrypts data at rest — but messages are not app-level E2EE.',
    ),
    FaqItem(
      category: 'Calling',
      question: 'Why might video fail across two different mobile/Wi-Fi networks?',
      answer:
          'Strict carrier or corporate NAT firewalls can block direct peer-to-peer WebRTC media when only STUN is configured. Configuring a dedicated TURN relay solves strict NAT traversal; otherwise SignTalk falls back to clear error notices and chat.',
    ),
    FaqItem(
      category: 'Your Data',
      question: 'How do I export my data or delete my account?',
      answer:
          'Open Settings -> Trust & transparency -> Your Data. You can download/copy a JSON export of your account data, clear local caches, or permanently delete your account after verifying recent login.',
    ),
  ];
}
