/**
 * SignSence Live Call Panel & WebSocket Bridge for precompiled SignTalk Web.
 *
 * When the native Dart VideoCallScreen (compiled with updated lib/) is active,
 * it sets `globalThis.__signTalkNativeSignSenseUi = true` and this module stays
 * dormant with zero UI or socket interference.
 *
 * Provides live in-call controls:
 * - Enable / Disable SignSence ISL (uses existing local WebRTC camera, no second camera)
 * - Flip Camera (front ↔ back via RTCRtpSender.replaceTrack + sensor release + fallback)
 * - Echo guard (keeps local video muted and remote audio strictly single-element)
 * - Bidirectional per-sender ISL caption dedup & sequence tracking
 * - Receiver-side Auto Speak ISL Captions (independent of STT, English/Hindi voices)
 * - Unified ISL + Speech-to-Text caption overlay, History, Hide/Show CC, Clear
 * - Structured [SignTalk][Category][LEVEL] console logging (never logs secrets/tokens)
 */

import { logger } from './signtalk_logger.js';

(function () {
  if (globalThis.__signTalkSignSensePanelInstalled) return;
  globalThis.__signTalkSignSensePanelInstalled = true;

  // Observe SignTalk's existing WebSocket & RTCPeerConnection (never creates a second one).
  const NativeWebSocket = globalThis.WebSocket;
  const NativePeerConnection = globalThis.RTCPeerConnection;
  let activeCallSocket = null;
  let activePeerConnection = null;
  let activeRoomId = null;
  let activeParticipantId = null;
  let lastSignaledRemoteAt = 0;
  let audioSettingsLogged = false;

  // Per-sender sequence/dedup maps so simultaneous A<->B signing never collides.
  const lastReceivedSeqBySender = new Map();
  const lastReceivedKeyBySender = new Map();
  const lastReceivedAtBySender = new Map();

  // Receiver-side ISL TTS deduplication (independent of STT spoken output).
  const lastSpokenIslBySender = new Map(); // sender -> { text, at }
  let islTtsInFlight = false;
  let islTtsQueueDepth = 0;
  let islTtsStartedAt = 0;
  let speechUnlocked = false;
  let cachedVoices = [];
  let lastTtsStatus = 'idle';
  let lastTtsError = null;
  let lastLocalSentSeq = -1;
  let unsubPrediction = null;

  const PREF_AUTO_SPEAK_ISL = 'st_auto_speak_isl';
  const PREF_ISL_TTS_LANG = 'st_isl_tts_lang';

  function loadBoolPref(key, fallback) {
    try {
      const v = globalThis.localStorage?.getItem(key);
      if (v === 'true') return true;
      if (v === 'false') return false;
    } catch (_) {}
    return fallback;
  }

  function loadStrPref(key, fallback) {
    try {
      const v = globalThis.localStorage?.getItem(key);
      if (v && v.trim()) return v.trim();
    } catch (_) {}
    return fallback;
  }

  function savePref(key, value) {
    try {
      globalThis.localStorage?.setItem(key, String(value));
    } catch (_) {}
  }

  const state = {
    inCall: false,
    islEnabled: false,
    remoteEnabled: false,
    captionsVisible: true,
    showHistory: false,
    autoSpeakIsl: loadBoolPref(PREF_AUTO_SPEAK_ISL, true),
    ttsLang: loadStrPref(PREF_ISL_TTS_LANG, 'en-IN'),
    facingFront: true,
    switchingCamera: false,
    engine: 'signsense',
    statusLabel: 'Ready',
    statusDetail: 'Click Enable ISL to start',
    statusTone: 'idle',
    previewVisible: true,
    localPartial: '',
    remotePartial: '',
    history: [], // { id, speaker, isLocal, origin: 'isl'|'speech', text, rawLabel, confidence, timestamp, isFinal }
    nextEntryId: 1,
    pollTimer: null,
    remotePollTimer: null,
    callWatchTimer: null,
    root: null,
    els: {},
  };

  function isNativeDartUi() {
    return globalThis.__signTalkNativeSignSenseUi === true;
  }

  function isAndroidChrome() {
    const ua = (navigator.userAgent || '').toLowerCase();
    return ua.includes('android') && (ua.includes('chrome') || ua.includes('crios'));
  }

  // -------------------------------------------------------------------------
  // Echo guard: keep local video muted and remote audio strictly single-element
  // -------------------------------------------------------------------------
  function findRtcVideos() {
    return [...document.querySelectorAll('video[id^="video_RTCVideoRenderer-"]')];
  }

  function getLocalVideoEl() {
    const videos = findRtcVideos().filter((v) => v.srcObject != null || v.readyState >= 1);
    if (videos.length === 0) return null;
    return videos[videos.length - 1];
  }

  function getRemoteVideoEl() {
    const videos = findRtcVideos();
    if (videos.length >= 2) return videos[0];
    return null;
  }

  function enforceEchoGuards() {
    const localV = getLocalVideoEl();
    if (localV) {
      if (!localV.muted || localV.volume !== 0) {
        localV.muted = true;
        localV.volume = 0;
        logger.debug('Audio', 'Enforced muted=true, volume=0 on local video element');
      }
      if (!audioSettingsLogged && localV.srcObject?.getAudioTracks) {
        const tracks = localV.srcObject.getAudioTracks();
        if (tracks.length > 0 && typeof tracks[0].getSettings === 'function') {
          const s = tracks[0].getSettings();
          audioSettingsLogged = true;
          logger.info('Audio', 'Local audio track settings', {
            echoCancellation: s.echoCancellation,
            noiseSuppression: s.noiseSuppression,
            autoGainControl: s.autoGainControl,
            channelCount: s.channelCount,
            sampleRate: s.sampleRate,
          });
        }
      }
    }

    const remoteAudioEls = [
      ...document.querySelectorAll('audio[id^="audio_RTCVideoRenderer-"]'),
    ];
    // Remove only genuinely stale duplicate audio elements so live audio is never killed
    // regardless of DOM order.
    if (remoteAudioEls.length > 1) {
      for (const el of remoteAudioEls) {
        const tracks = el.srcObject?.getAudioTracks?.() || [];
        const allEnded = tracks.length > 0 && tracks.every((t) => t.readyState === 'ended');
        const isStale = el.paused || !el.srcObject || tracks.length === 0 || allEnded;
        if (isStale) {
          try {
            el.muted = true;
            el.pause();
            el.srcObject = null;
            el.remove();
            logger.warn('Audio', `Removed stale duplicate audio element: ${el.id}`);
          } catch (err) {
            logger.warn('Audio', 'Failed removing stale audio element', { error: err });
          }
        }
      }
    }

    // Keep remote <video> muted whenever a dedicated remote <audio> element exists
    // so remote speech never plays twice.
    const remoteV = getRemoteVideoEl();
    if (remoteV && remoteAudioEls.length >= 1) {
      if (!remoteV.muted || remoteV.volume !== 0) {
        remoteV.muted = true;
        remoteV.volume = 0;
        logger.debug('Audio', 'Muted remote <video> to prevent duplicate audio alongside <audio>');
      }
    }
  }

  // -------------------------------------------------------------------------
  // Receiver-side TTS for finalized incoming ISL captions (English / Hindi)
  // -------------------------------------------------------------------------
  function refreshVoices() {
    try {
      if (!('speechSynthesis' in globalThis)) return [];
      const list = globalThis.speechSynthesis.getVoices?.() || [];
      if (list.length > 0) cachedVoices = list;
      return cachedVoices;
    } catch (err) {
      logger.warn('TTS', 'Could not enumerate speechSynthesis voices', { error: err });
      return cachedVoices;
    }
  }

  if ('speechSynthesis' in globalThis) {
    refreshVoices();
    try {
      globalThis.speechSynthesis.addEventListener?.('voiceschanged', refreshVoices);
    } catch (_) {
      try { globalThis.speechSynthesis.onvoiceschanged = refreshVoices; } catch (_) {}
    }
  }

  function unlockSpeechSynthesis(reason = 'gesture') {
    if (!('speechSynthesis' in globalThis)) {
      lastTtsStatus = 'unavailable';
      return false;
    }
    try {
      const synth = globalThis.speechSynthesis;
      synth.resume?.();
      if (!speechUnlocked) {
        const u = new SpeechSynthesisUtterance('');
        u.volume = 0;
        u.rate = 1;
        u.lang = state.ttsLang;
        synth.speak(u);
        speechUnlocked = true;
        logger.debug('TTS', `Unlocked speechSynthesis from ${reason} (lang=${state.ttsLang})`);
      }
      refreshVoices();
      return true;
    } catch (err) {
      logger.warn('TTS', `Could not unlock speechSynthesis (${reason})`, { error: err });
      return false;
    }
  }

  // Unlock speechSynthesis silently on the first user interaction (Chrome/Android autoplay).
  globalThis.addEventListener?.('pointerdown', () => unlockSpeechSynthesis('pointerdown'), { once: true, passive: true });

  function pickVoice(synth, lang) {
    const voices = refreshVoices();
    if (!voices.length) return null;
    const lower = lang.toLowerCase();
    const prefix = lower.split('-')[0];
    let prefixHit = null;
    let defaultVoice = null;
    for (const v of voices) {
      const vl = (v.lang || '').toLowerCase();
      if (vl === lower) return v;
      if (!prefixHit && vl.startsWith(prefix)) prefixHit = v;
      if (!defaultVoice && v.default) defaultVoice = v;
    }
    return prefixHit || defaultVoice;
  }

  function speakIncomingIslCaption(text, senderKey = 'partner', { forceManual = false } = {}) {
    const clean = typeof text === 'string' ? text.trim() : '';
    if (!clean) return false;

    if (!forceManual) {
      logger.info('TTS', `Incoming final ISL caption: "${clean}" (from=${senderKey})`);
      if (!state.autoSpeakIsl) {
        logger.debug('TTS', 'Auto Speak ISL disabled; skipping speech');
        return false;
      }
      logger.info('TTS', 'Auto Speak ISL enabled');
    }

    if (!('speechSynthesis' in globalThis)) {
      lastTtsStatus = 'unavailable';
      lastTtsError = 'Speech synthesis unavailable in this browser';
      logger.warn('TTS', 'Speech synthesis unavailable in this browser');
      setStatus(state.statusLabel, lastTtsError, 'error');
      return false;
    }

    const now = Date.now();
    if (!forceManual) {
      const prev = lastSpokenIslBySender.get(senderKey);
      if (prev && prev.text.toLowerCase() === clean.toLowerCase() && now - prev.at < 5000) {
        logger.debug('TTS', `Skipped repeated ISL speech "${clean}" from=${senderKey}`);
        return false;
      }
    }

    try {
      const synth = globalThis.speechSynthesis;
      if (synth.paused) synth.resume?.();
      // Safety watchdog: Chrome can occasionally drop speechSynthesis `onend`.
      if (islTtsInFlight && now - islTtsStartedAt > 6000 && !synth.speaking && !synth.pending) {
        logger.warn('TTS', 'Watchdog reset stuck speech state after 6s');
        islTtsInFlight = false;
        islTtsQueueDepth = 0;
      }
      if (!forceManual && (islTtsInFlight || synth.speaking)) {
        if (isAndroidChrome()) {
          logger.debug('TTS', `Skipped overlapping ISL speech on Android: "${clean}"`);
          return false;
        }
        // Cap backlog at 3 distinct finalized captions so rapid signing plays in order
        // without dropping the second sign or building an unbounded queue.
        if (islTtsQueueDepth >= 3) {
          logger.debug('TTS', `TTS queue full (${islTtsQueueDepth}); skipping "${clean}"`);
          return false;
        }
      } else if (forceManual && !isAndroidChrome() && (synth.speaking || synth.pending)) {
        synth.cancel();
        islTtsQueueDepth = 0;
      }

      const u = new SpeechSynthesisUtterance(clean);
      const voice = pickVoice(synth, state.ttsLang);
      if (voice) {
        u.voice = voice;
        u.lang = voice.lang;
        logger.info('TTS', `Selected voice: ${voice.lang} (${voice.name})`);
      } else {
        u.lang = state.ttsLang;
        logger.info('TTS', `Selected voice: ${state.ttsLang} (browser default)`);
      }
      u.rate = isAndroidChrome() ? 0.9 : 0.95;
      u.volume = 1;
      u.pitch = 1;
      islTtsQueueDepth += 1;
      islTtsInFlight = true;
      islTtsStartedAt = now;
      lastTtsError = null;
      lastTtsStatus = 'queued';

      u.onstart = () => {
        lastTtsStatus = 'speaking';
        logger.info('TTS', 'Speech started');
      };
      u.onend = () => {
        islTtsQueueDepth = Math.max(0, islTtsQueueDepth - 1);
        islTtsInFlight = islTtsQueueDepth > 0;
        lastTtsStatus = 'completed';
        logger.info('TTS', 'Speech completed');
      };
      u.onerror = (ev) => {
        islTtsQueueDepth = Math.max(0, islTtsQueueDepth - 1);
        islTtsInFlight = islTtsQueueDepth > 0;
        const code = ev?.error || 'unknown';
        lastTtsStatus = 'error';
        lastTtsError = code;
        logger.error('TTS', `Speech playback failed (${code})`, { text: clean, lang: u.lang });
        if (code === 'not-allowed') {
          setStatus(state.statusLabel, 'Tap "Test TTS" once to allow audio playback', 'busy');
        }
      };

      if (!forceManual) {
        lastSpokenIslBySender.set(senderKey, { text: clean, at: now });
      }
      synth.speak(u);
      if (isAndroidChrome()) synth.resume?.();
      return true;
    } catch (err) {
      islTtsQueueDepth = Math.max(0, islTtsQueueDepth - 1);
      islTtsInFlight = islTtsQueueDepth > 0;
      lastTtsStatus = 'error';
      lastTtsError = String(err?.message || err);
      logger.error('TTS', 'Speech playback failed', { error: err });
      return false;
    }
  }

  // -------------------------------------------------------------------------
  // Flip Camera (front ↔ back via RTCRtpSender.replaceTrack, no call restart)
  // -------------------------------------------------------------------------
  async function flipCamera() {
    if (state.switchingCamera) return;
    if (!navigator.mediaDevices?.getUserMedia) {
      setStatus('Error', 'Camera switching requires HTTPS or localhost', 'error');
      return;
    }
    state.switchingCamera = true;
    renderPanel();

    const nextFront = !state.facingFront;
    const targetFacing = nextFront ? 'user' : 'environment';
    const prevFacing = state.facingFront ? 'user' : 'environment';

    try {
      const devices = navigator.mediaDevices.enumerateDevices
        ? (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === 'videoinput')
        : [];
      if (devices.length === 1) {
        logger.info('Camera', 'Flip skipped: only 1 camera detected on this device');
        setStatus(state.statusLabel, 'Only one camera detected on this device', state.statusTone);
        return;
      }

      const localVideo = getLocalVideoEl();
      const localStream = localVideo?.srcObject;
      const oldVideoTracks = localStream?.getVideoTracks ? localStream.getVideoTracks() : [];
      const prevDeviceId = oldVideoTracks[0]?.getSettings?.()?.deviceId || null;

      // Release previous track first so Android hardware allows opening rear camera.
      for (const t of oldVideoTracks) {
        try {
          if (localStream.removeTrack) localStream.removeTrack(t);
          t.enabled = false;
          t.stop();
        } catch (err) {
          logger.warn('Camera', 'Could not stop previous video track', { error: err });
        }
      }

      const constraintAttempts = [
        { audio: false, video: { facingMode: { exact: targetFacing }, width: { ideal: 640 }, height: { ideal: 480 } } },
        { audio: false, video: { facingMode: { ideal: targetFacing }, width: { ideal: 640 }, height: { ideal: 480 } } },
      ];
      for (const d of devices) {
        if (d.deviceId && d.deviceId !== prevDeviceId) {
          constraintAttempts.push({
            audio: false,
            video: { deviceId: { exact: d.deviceId }, width: { ideal: 640 }, height: { ideal: 480 } },
          });
        }
      }

      let newStream = null;
      let lastErr = null;
      for (const constraints of constraintAttempts) {
        try {
          const s = await navigator.mediaDevices.getUserMedia(constraints);
          if (s.getVideoTracks().length > 0) {
            newStream = s;
            break;
          }
        } catch (err) {
          lastErr = err;
          logger.debug('Camera', `Camera switch attempt failed for ${targetFacing}`, { error: err });
        }
      }

      if (!newStream) {
        logger.error('WebRTC', `Failed to switch camera to ${targetFacing}; restoring ${prevFacing}`, { error: lastErr });
        newStream = await navigator.mediaDevices.getUserMedia({
          audio: false,
          video: prevDeviceId ? { deviceId: { exact: prevDeviceId } } : { facingMode: prevFacing },
        });
        state.statusDetail = 'Could not switch camera; kept previous camera';
      } else {
        state.facingFront = nextFront;
        logger.info('Camera', `Switched camera to ${targetFacing}`);
      }

      const newTrack = newStream.getVideoTracks()[0];
      if (!newTrack) throw new Error('No video track returned from selected camera');
      newTrack.enabled = true;

      if (localStream?.addTrack) {
        localStream.addTrack(newTrack);
      } else if (localVideo) {
        localVideo.srcObject = newStream;
      }

      if (activePeerConnection?.getSenders) {
        const senders = activePeerConnection.getSenders();
        const videoSender = senders.find((s) => s.track?.kind === 'video') ||
          senders.find((s) => s.track === null);
        if (videoSender) {
          await videoSender.replaceTrack(newTrack);
          logger.info('WebRTC', 'Replaced video sender track via replaceTrack()');
        } else {
          logger.warn('WebRTC', 'No video RTCRtpSender found for replaceTrack()');
        }
      }

      // Update local preview mirroring (front = mirrored, rear = unmirrored).
      if (localVideo) {
        localVideo.style.transform = state.facingFront ? 'scaleX(-1)' : 'none';
        localVideo.muted = true;
        localVideo.volume = 0;
      }
      globalThis.SignTalkIsl?.setLocalMirrored?.(state.facingFront);
      enforceEchoGuards();
      setStatus(
        state.statusLabel,
        state.facingFront ? 'Front camera active' : 'Back camera active',
        state.statusTone,
      );
    } catch (err) {
      logger.error('WebRTC', 'Failed to replace camera track', { error: err });
      setStatus('Error', `Camera switch failed: ${err?.message || err}`, 'error');
    } finally {
      state.switchingCamera = false;
      renderPanel();
    }
  }

  // -------------------------------------------------------------------------
  // Captions + WebSocket observation (read-only on signaling, no second socket)
  // -------------------------------------------------------------------------
  function recordCaption({ speaker, isLocal, origin, text, rawLabel, confidence, timestamp, isFinal = true }) {
    const clean = typeof text === 'string' ? text.trim() : '';
    if (!clean) return;
    if (isFinal) {
      state.history.push({
        id: state.nextEntryId++,
        speaker,
        isLocal,
        origin,
        text: clean,
        rawLabel: rawLabel || '',
        confidence: typeof confidence === 'number' ? confidence : null,
        timestamp: timestamp || Date.now(),
        isFinal: true,
      });
      if (state.history.length > 60) state.history.splice(0, state.history.length - 60);
      if (isLocal && origin === 'isl') state.localPartial = '';
      if (!isLocal && origin === 'isl') state.remotePartial = '';
    } else if (origin === 'isl') {
      if (isLocal) state.localPartial = clean;
      else state.remotePartial = clean;
    }
    renderPanel();
  }

  function sendIslCaption(payload) {
    if (!activeCallSocket || activeCallSocket.readyState !== 1 || !activeRoomId) {
      return false;
    }
    const text = (payload.text || payload.sentence || payload.word || '').trim();
    if (!text) return false;
    const msg = {
      type: 'isl_caption',
      roomId: activeRoomId,
      participantId: activeParticipantId || undefined,
      from: activeParticipantId || undefined,
      text,
      word: (payload.word || text).trim(),
      sentence: (payload.sentence || text).trim(),
      confidence: typeof payload.confidence === 'number' ? payload.confidence : 0,
      timestamp: payload.timestamp || Date.now(),
      isFinal: payload.isFinal !== false,
      source: payload.source || state.engine,
    };
    if (payload.rawLabel) msg.rawLabel = payload.rawLabel;
    if (Number.isSafeInteger(payload.seq)) msg.seq = payload.seq;
    if (Number.isInteger(payload.handsDetected)) msg.handsDetected = payload.handsDetected;
    try {
      activeCallSocket.send(JSON.stringify(msg));
      logger.debug('ISL', `Sent isl_caption room=${activeRoomId} final=${msg.isFinal} text="${text}"`);
      return true;
    } catch (err) {
      logger.error('ISL', 'Failed to send isl_caption over WebSocket', { error: err });
      return false;
    }
  }

  function resetDedupMaps() {
    lastReceivedSeqBySender.clear();
    lastReceivedKeyBySender.clear();
    lastReceivedAtBySender.clear();
    lastSpokenIslBySender.clear();
  }

  function handleIncomingSocketMessage(rawData) {
    if (isNativeDartUi() || typeof rawData !== 'string') return;
    let msg;
    try {
      msg = JSON.parse(rawData);
    } catch (_) {
      return;
    }
    if (!msg || typeof msg.type !== 'string') return;

    if (msg.type === 'joined') {
      activeRoomId = msg.room || activeRoomId;
      activeParticipantId = msg.participantId || activeParticipantId;
      resetDedupMaps();
      audioSettingsLogged = false;
      logger.info('Signaling', `Joined room=${activeRoomId} participant=${activeParticipantId}`);
      return;
    }
    if (msg.type === 'peer_left' || msg.type === 'peer_joined') {
      resetDedupMaps();
      return;
    }
    if (msg.type === 'call_ended' || msg.type === 'call_cancelled') {
      resetDedupMaps();
      audioSettingsLogged = false;
      disableIsl();
      disableRemoteIsl();
      return;
    }
    if (msg.type === 'isl_caption') {
      const from = msg.participantId || msg.from || 'partner';
      if (activeParticipantId && from === activeParticipantId) return;
      if (msg.roomId && activeRoomId && msg.roomId !== activeRoomId) return;
      const text = (msg.text || msg.sentence || msg.word || '').trim();
      if (!text) return;
      const isFinal = msg.isFinal !== false;
      const now = Date.now();
      if (isFinal) {
        const lastSeq = lastReceivedSeqBySender.get(from) ?? -1;
        if (Number.isSafeInteger(msg.seq) && msg.seq <= lastSeq) {
          logger.debug('ISL', `Ignored stale/duplicate seq=${msg.seq} from=${from}`);
          return;
        }
        const key = `${text.toLowerCase()}|${msg.timestamp || ''}`;
        const prevKey = lastReceivedKeyBySender.get(from);
        const prevAt = lastReceivedAtBySender.get(from) ?? 0;
        if (key === prevKey && now - prevAt < 1500) {
          logger.debug('ISL', `Ignored duplicate caption "${text}" from=${from}`);
          return;
        }
        if (Number.isSafeInteger(msg.seq)) lastReceivedSeqBySender.set(from, msg.seq);
        lastReceivedKeyBySender.set(from, key);
        lastReceivedAtBySender.set(from, now);
      }
      lastSignaledRemoteAt = now;
      recordCaption({
        speaker: 'Partner',
        isLocal: false,
        origin: 'isl',
        text,
        rawLabel: msg.rawLabel,
        confidence: msg.confidence,
        timestamp: msg.timestamp || now,
        isFinal,
      });
      if (isFinal) {
        speakIncomingIslCaption(text, from);
      }
      return;
    }
    if (msg.type === 'gesture_caption') {
      // Fallback for precompiled main.dart.js when its poll loop grabs a hit first.
      const from = msg.from || msg.participantId || 'partner';
      if (activeParticipantId && from === activeParticipantId) return;
      if (Date.now() - lastSignaledRemoteAt < 1500) return;
      const text = (msg.label || msg.gesture || '').trim();
      if (!text) return;
      recordCaption({
        speaker: 'Partner',
        isLocal: false,
        origin: 'isl',
        text,
        confidence: typeof msg.score === 'number' ? msg.score : null,
        timestamp: Date.now(),
        isFinal: true,
      });
      speakIncomingIslCaption(text, from);
      return;
    }
    if (msg.type === 'speech_caption' && typeof msg.text === 'string' && msg.text.trim()) {
      if (msg.final === false) return;
      recordCaption({
        speaker: msg.local === true ? 'You' : 'Partner',
        isLocal: msg.local === true,
        origin: 'speech',
        text: msg.text.trim(),
        timestamp: Date.now(),
        isFinal: true,
      });
    }
  }

  // Wrap WebSocket constructor to observe existing signaling traffic (never logs tokens).
  if (typeof NativeWebSocket === 'function' && !NativeWebSocket.__signTalkWrapped) {
    const WrappedWebSocket = function (url, protocols) {
      const ws = protocols !== undefined
        ? new NativeWebSocket(url, protocols)
        : new NativeWebSocket(url);

      const origSend = ws.send.bind(ws);
      ws.send = function (data) {
        if (!isNativeDartUi() && typeof data === 'string') {
          try {
            const parsed = JSON.parse(data);
            if (parsed && parsed.type === 'join' && parsed.room) {
              activeCallSocket = ws;
              activeRoomId = parsed.room;
              activeParticipantId = parsed.participantId || activeParticipantId;
            }
          } catch (_) {}
        }
        return origSend(data);
      };

      ws.addEventListener('message', (ev) => {
        if (activeCallSocket === ws || (typeof ev.data === 'string' && ev.data.includes('"isl_caption"'))) {
          handleIncomingSocketMessage(ev.data);
        }
      });

      ws.addEventListener('close', (ev) => {
        if (activeCallSocket === ws) {
          logger.info('Signaling', `Call WebSocket closed (code=${ev?.code ?? '?'})`);
          activeCallSocket = null;
        }
      });

      ws.addEventListener('error', () => {
        if (activeCallSocket === ws) {
          logger.error('Signaling', 'Call WebSocket encountered an error');
        }
      });

      return ws;
    };
    WrappedWebSocket.prototype = NativeWebSocket.prototype;
    Object.defineProperties(WrappedWebSocket, {
      CONNECTING: { value: NativeWebSocket.CONNECTING },
      OPEN: { value: NativeWebSocket.OPEN },
      CLOSING: { value: NativeWebSocket.CLOSING },
      CLOSED: { value: NativeWebSocket.CLOSED },
      __signTalkWrapped: { value: true },
    });
    globalThis.WebSocket = WrappedWebSocket;
  }

  // Observe RTCPeerConnection solely to access RTCRtpSender.replaceTrack for Flip Camera
  // and log ICE/connection state transitions cleanly.
  if (typeof NativePeerConnection === 'function' && !NativePeerConnection.__signTalkWrapped) {
    const WrappedPeerConnection = function (...args) {
      const pc = new NativePeerConnection(...args);
      activePeerConnection = pc;
      pc.addEventListener('iceconnectionstatechange', () => {
        logger.info('WebRTC', `ICE state: ${pc.iceConnectionState}`);
      });
      pc.addEventListener('connectionstatechange', () => {
        logger.info('WebRTC', `Peer connection state: ${pc.connectionState}`);
        if (pc.connectionState === 'closed' && activePeerConnection === pc) {
          activePeerConnection = null;
        }
      });
      return pc;
    };
    WrappedPeerConnection.prototype = NativePeerConnection.prototype;
    Object.setPrototypeOf(WrappedPeerConnection, NativePeerConnection);
    WrappedPeerConnection.__signTalkWrapped = true;
    globalThis.RTCPeerConnection = WrappedPeerConnection;
  }

  // -------------------------------------------------------------------------
  // ISL Recognition lifecycle
  // -------------------------------------------------------------------------
  function getLocalVideoId() {
    return getLocalVideoEl()?.id || '';
  }

  function getRemoteVideoId() {
    return getRemoteVideoEl()?.id || '';
  }

  function setStatus(label, detail, tone = 'idle') {
    state.statusLabel = label;
    state.statusDetail = detail || label;
    state.statusTone = tone;
    renderPanel();
  }

  async function enableIsl() {
    const isl = globalThis.SignTalkIsl;
    if (!isl) {
      logger.error('ISL', 'SignSence recognizer script not loaded');
      setStatus('Error', 'SignSence recognizer script not loaded', 'error');
      return;
    }
    state.islEnabled = true;
    setStatus('Initializing model', 'Loading SignSence Hybrid weights…', 'busy');
    isl.setEngine(state.engine);
    isl.setLocalMirrored?.(state.facingFront);

    const unsub = isl.onStatusChange?.((st) => {
      if (!state.islEnabled) return;
      const map = {
        initializing_model: ['Initializing model', 'Loading .tflite models…', 'busy'],
        loading_mediapipe: ['Loading MediaPipe', 'Preparing HandLandmarker…', 'busy'],
        ready: ['Ready', st.message || 'Ready', 'ready'],
        recognizing: ['Recognizing signs', st.message || 'Recognizing signs', 'ok'],
        processing: ['Processing', st.message || 'Processing…', 'busy'],
        error: ['Error', st.error || st.message || 'Error', 'error'],
      };
      const mapped = map[st.status];
      if (mapped) setStatus(mapped[0], mapped[1], mapped[2]);
    });

    const initRes = await isl.init();
    if (!state.islEnabled) {
      unsub?.();
      return;
    }
    if (!initRes?.ready) {
      unsub?.();
      logger.error('ISL', 'Model failed to initialize', { error: initRes?.error });
      setStatus('Error', initRes?.error || 'Model failed to initialize', 'error');
      return;
    }

    const vidId = getLocalVideoId();
    const startRes = isl.start(vidId);
    if (!startRes?.ok) {
      logger.error('ISL', `Could not attach to local camera element (${vidId})`, { error: startRes?.error });
      setStatus('Error', startRes?.error || 'Waiting for call camera', 'error');
      return;
    }

    if (state.els.previewCanvas) {
      isl.setPreviewCanvas?.('local', state.els.previewCanvas);
    }
    unlockSpeechSynthesis('enable_isl');
    lastLocalSentSeq = -1;

    function handleLocalHit(hit) {
      if (!state.islEnabled || !hit || hit.status === 'idle') return;
      if (hit.status === 'error') {
        logger.error('ISL', 'Recognition loop error', { error: hit.message });
        setStatus('Error', hit.message || 'Recognition error', 'error');
        return;
      }
      if (hit.status === 'tracking') {
        if (state.statusLabel !== 'Recognizing signs') {
          setStatus('Recognizing signs', 'Show a hand sign', 'ok');
        }
        return;
      }
      const text = (hit.text || hit.word || '').trim();
      if (!text) return;
      const conf = hit.confidence ?? hit.score ?? 0;

      if (hit.status === 'uncertain') {
        setStatus('Processing', `${text} (${Math.round(conf * 100)}%) — hold steady`, 'busy');
        state.localPartial = `${text} (${Math.round(conf * 100)}%)`;
        renderPanel();
        return;
      }
      if (hit.status === 'partial' || hit.isFinal === false) {
        setStatus('Processing', `Detecting ${text} (${Math.round(conf * 100)}%)`, 'busy');
        recordCaption({
          speaker: 'You',
          isLocal: true,
          origin: 'isl',
          text,
          rawLabel: hit.rawLabel,
          confidence: conf,
          timestamp: hit.timestamp || Date.now(),
          isFinal: false,
        });
        sendIslCaption({
          text,
          word: text,
          sentence: text,
          rawLabel: hit.rawLabel,
          confidence: conf,
          timestamp: hit.timestamp || Date.now(),
          isFinal: false,
          source: hit.source || state.engine,
          handsDetected: hit.handsDetected,
        });
        return;
      }
      if (hit.status === 'recognized' && hit.isFinal !== false) {
        if (Number.isSafeInteger(hit.seq) && hit.seq <= lastLocalSentSeq) return;
        if (Number.isSafeInteger(hit.seq)) lastLocalSentSeq = hit.seq;
        const sent = sendIslCaption({
          text,
          word: text,
          sentence: text,
          rawLabel: hit.rawLabel,
          confidence: conf,
          timestamp: hit.timestamp || Date.now(),
          isFinal: true,
          seq: hit.seq,
          source: hit.source || state.engine,
          handsDetected: hit.handsDetected,
        });
        recordCaption({
          speaker: 'You',
          isLocal: true,
          origin: 'isl',
          text,
          rawLabel: hit.rawLabel,
          confidence: conf,
          timestamp: hit.timestamp || Date.now(),
          isFinal: true,
        });
        setStatus(
          'Recognizing signs',
          sent ? `Sent "${text}" (${Math.round(conf * 100)}%)` : `Recognized "${text}" (local)`,
          'ok',
        );
      }
    }

    // Subscribe directly to prediction events so main.dart.js's consume() poll
    // never steals SignSence predictions from this panel.
    unsubPrediction?.();
    if (typeof isl.onPrediction === 'function') {
      unsubPrediction = isl.onPrediction((channelKey, ev) => {
        if (channelKey === 'local') handleLocalHit(ev);
      });
    }

    setStatus('Recognizing signs', `${initRes.mode || 'SignSence Hybrid'} (${initRes.vocabSize || 45} signs)`, 'ok');

    if (state.pollTimer) clearInterval(state.pollTimer);
    state.pollTimer = setInterval(() => {
      if (!state.islEnabled) return;
      handleLocalHit(isl.consume());
    }, 100);
  }

  function disableIsl() {
    state.islEnabled = false;
    state.localPartial = '';
    unsubPrediction?.();
    unsubPrediction = null;
    if (state.pollTimer) {
      clearInterval(state.pollTimer);
      state.pollTimer = null;
    }
    const isl = globalThis.SignTalkIsl;
    isl?.setPreviewCanvas?.('local', null);
    isl?.stop?.();
    if (state.els.previewCanvas) {
      const ctx = state.els.previewCanvas.getContext('2d');
      ctx?.clearRect(0, 0, state.els.previewCanvas.width, state.els.previewCanvas.height);
    }
    setStatus('Ready', 'ISL disabled', 'idle');
  }

  function enableRemoteIsl() {
    const isl = globalThis.SignTalkIsl;
    if (!isl) return;
    const remoteId = getRemoteVideoId();
    if (!remoteId) {
      state.remoteEnabled = false;
      renderPanel();
      return;
    }
    state.remoteEnabled = true;
    isl.init().then((res) => {
      if (!state.remoteEnabled || !res?.ready) return;
      isl.startRemote(remoteId);
      if (state.remotePollTimer) clearInterval(state.remotePollTimer);
      state.remotePollTimer = setInterval(() => {
        if (!state.remoteEnabled) return;
        const hit = isl.consumeRemote();
        if (!hit || hit.status !== 'recognized' || hit.isFinal === false) return;
        if (Date.now() - lastSignaledRemoteAt < 3000) return;
        const text = (hit.text || hit.word || '').trim();
        if (!text) return;
        recordCaption({
          speaker: 'Partner',
          isLocal: false,
          origin: 'isl',
          text,
          rawLabel: hit.rawLabel,
          confidence: hit.confidence ?? hit.score ?? 0,
          timestamp: hit.timestamp || Date.now(),
          isFinal: true,
        });
        speakIncomingIslCaption(text, 'remote_video');
      }, 160);
    });
    renderPanel();
  }

  function disableRemoteIsl() {
    state.remoteEnabled = false;
    if (state.remotePollTimer) {
      clearInterval(state.remotePollTimer);
      state.remotePollTimer = null;
    }
    globalThis.SignTalkIsl?.stopRemote?.();
    renderPanel();
  }

  function clearCaptions() {
    state.history = [];
    state.localPartial = '';
    state.remotePartial = '';
    lastSpokenIslBySender.clear();
    renderPanel();
  }

  function fmtTime(ms) {
    const d = new Date(ms);
    return d.toTimeString().slice(0, 8);
  }

  // -------------------------------------------------------------------------
  // Panel UI
  // -------------------------------------------------------------------------
  function ensurePanelDom() {
    if (state.root) return;
    const style = document.createElement('style');
    style.textContent = `
      #st-signsense-root {
        position: fixed;
        top: 12px;
        left: 12px;
        z-index: 2147483000;
        width: 312px;
        max-width: calc(100vw - 24px);
        background: rgba(16, 22, 30, 0.92);
        color: #eef2f6;
        border: 1px solid rgba(255,255,255,0.16);
        border-radius: 12px;
        padding: 10px;
        font: 12px/1.35 system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
        box-shadow: 0 8px 24px rgba(0,0,0,0.45);
        backdrop-filter: blur(8px);
      }
      #st-signsense-root .st-row { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }
      #st-signsense-root .st-dot { width: 8px; height: 8px; border-radius: 99px; background: #64748b; flex: 0 0 auto; }
      #st-signsense-root .st-dot.ok { background: #38d39f; }
      #st-signsense-root .st-dot.busy { background: #f5b942; }
      #st-signsense-root .st-dot.ready { background: #38bdf8; }
      #st-signsense-root .st-dot.error { background: #f87171; }
      #st-signsense-root button, #st-signsense-root select {
        background: #1f2937;
        color: #eef2f6;
        border: 1px solid #334155;
        border-radius: 6px;
        padding: 4px 8px;
        font-size: 11px;
        font-weight: 600;
        cursor: pointer;
      }
      #st-signsense-root button.primary { background: #1f9d73; border-color: #1f9d73; color: #fff; }
      #st-signsense-root button.danger { background: #b91c1c; border-color: #b91c1c; color: #fff; }
      #st-signsense-root .st-preview {
        margin-top: 8px;
        width: 100%;
        height: 110px;
        border-radius: 8px;
        background: #0b0f14;
        border: 1px solid #263140;
        position: relative;
        overflow: hidden;
      }
      #st-signsense-root .st-preview canvas { width: 100%; height: 100%; display: block; }
      #st-signsense-root .st-captions {
        margin-top: 8px;
        max-height: 140px;
        overflow-y: auto;
        background: rgba(8, 12, 17, 0.85);
        border: 1px solid #263140;
        border-radius: 8px;
        padding: 6px 8px;
      }
      #st-signsense-root .st-cap-row { margin-bottom: 4px; display: flex; gap: 5px; align-items: flex-start; }
      #st-signsense-root .st-badge {
        font-size: 9px;
        font-weight: 700;
        padding: 1px 5px;
        border-radius: 4px;
        border: 1px solid;
        flex: 0 0 auto;
      }
      #st-signsense-root .st-badge.isl { color: #38d39f; border-color: rgba(56,211,159,0.5); background: rgba(56,211,159,0.14); }
      #st-signsense-root .st-badge.speech { color: #38bdf8; border-color: rgba(56,189,248,0.5); background: rgba(56,189,248,0.14); }
    `;
    document.head.appendChild(style);

    const root = document.createElement('div');
    root.id = 'st-signsense-root';
    root.style.display = 'none';
    root.innerHTML = `
      <div class="st-row" style="justify-content:space-between;margin-bottom:6px;">
        <div class="st-row">
          <span class="st-dot" data-el="dot"></span>
          <strong data-el="title">SignSence ISL</strong>
        </div>
        <span data-el="stage" style="color:#cbd5e1;font-size:10px;">Ready</span>
      </div>
      <div data-el="detail" style="color:#94a3b8;font-size:10px;margin-bottom:6px;">Click Enable ISL to start</div>
      <div class="st-row" style="margin-bottom:6px;">
        <button data-el="toggleBtn" class="primary">Enable ISL</button>
        <button data-el="flipBtn" title="Switch front/back camera">Flip Cam</button>
        <button data-el="capBtn">Hide CC</button>
        <button data-el="histBtn">History</button>
        <button data-el="clearBtn">Clear</button>
      </div>
      <div class="st-row" style="margin-bottom:4px;">
        <select data-el="engineSelect" title="ISL Engine">
          <option value="signsense">SignSence Hybrid (45)</option>
          <option value="include_lstm">Legacy BiLSTM (262)</option>
        </select>
        <select data-el="ttsLangSelect" title="ISL Speech Language">
          <option value="en-IN">TTS: English (IN)</option>
          <option value="en-US">TTS: English (US)</option>
          <option value="hi-IN">TTS: Hindi (hi-IN)</option>
        </select>
      </div>
      <div class="st-row" style="margin-bottom:4px;font-size:10px;color:#cbd5e1;">
        <label style="display:inline-flex;align-items:center;gap:4px;cursor:pointer;">
          <input type="checkbox" data-el="autoSpeakToggle" /> Auto Speak ISL
        </label>
        <button data-el="testTtsBtn" title="Test speech synthesis & unlock audio" style="padding:2px 6px;font-size:10px;">Test TTS</button>
        <label style="display:inline-flex;align-items:center;gap:4px;cursor:pointer;margin-left:auto;">
          <input type="checkbox" data-el="remoteToggle" /> Remote video
        </label>
      </div>
      <div class="st-preview" data-el="previewWrap" style="display:none;">
        <canvas data-el="previewCanvas" width="280" height="110"></canvas>
      </div>
      <div class="st-captions" data-el="captionsBox" style="display:none;"></div>
    `;
    document.body.appendChild(root);

    const els = {};
    root.querySelectorAll('[data-el]').forEach((el) => {
      els[el.getAttribute('data-el')] = el;
    });
    state.root = root;
    state.els = els;

    els.toggleBtn.addEventListener('click', () => {
      if (state.islEnabled) disableIsl();
      else enableIsl();
    });
    els.flipBtn.addEventListener('click', () => {
      void flipCamera();
    });
    els.capBtn.addEventListener('click', () => {
      state.captionsVisible = !state.captionsVisible;
      renderPanel();
    });
    els.histBtn.addEventListener('click', () => {
      state.showHistory = !state.showHistory;
      renderPanel();
    });
    els.clearBtn.addEventListener('click', clearCaptions);
    els.engineSelect.addEventListener('change', (e) => {
      const wasEnabled = state.islEnabled;
      disableIsl();
      state.engine = e.target.value;
      globalThis.SignTalkIsl?.setEngine?.(state.engine);
      if (wasEnabled) enableIsl();
      renderPanel();
    });
    els.ttsLangSelect.addEventListener('change', (e) => {
      state.ttsLang = e.target.value;
      savePref(PREF_ISL_TTS_LANG, state.ttsLang);
      logger.info('TTS', `ISL Auto Speak language changed to ${state.ttsLang}`);
    });
    els.autoSpeakToggle.addEventListener('change', (e) => {
      state.autoSpeakIsl = e.target.checked;
      savePref(PREF_AUTO_SPEAK_ISL, state.autoSpeakIsl);
      if (state.autoSpeakIsl) unlockSpeechSynthesis('toggle_auto_speak');
      logger.info('TTS', `Auto Speak ISL Captions set to ${state.autoSpeakIsl}`);
    });
    els.testTtsBtn.addEventListener('click', () => {
      unlockSpeechSynthesis('test_tts_btn');
      const sample = state.ttsLang.startsWith('hi') ? 'नमस्ते, आवाज़ काम कर रही है' : 'Hello, sign speech is working';
      const ok = speakIncomingIslCaption(sample, '__manual_test__', { forceManual: true });
      setStatus(state.statusLabel, ok ? `Testing TTS (${state.ttsLang})…` : 'TTS unavailable in this browser', ok ? 'ok' : 'error');
    });
    els.remoteToggle.addEventListener('change', (e) => {
      if (e.target.checked) enableRemoteIsl();
      else disableRemoteIsl();
    });
  }

  function renderPanel() {
    if (!state.root || isNativeDartUi()) return;
    state.root.style.display = state.inCall ? 'block' : 'none';
    if (!state.inCall) return;

    const {
      dot, stage, detail, toggleBtn, flipBtn, capBtn, histBtn,
      previewWrap, captionsBox, engineSelect, ttsLangSelect,
      autoSpeakToggle, remoteToggle,
    } = state.els;
    dot.className = `st-dot ${state.statusTone}`;
    stage.textContent = state.statusLabel;
    detail.textContent = state.statusDetail;
    toggleBtn.textContent = state.islEnabled ? 'Disable ISL' : 'Enable ISL';
    toggleBtn.className = state.islEnabled ? 'danger' : 'primary';
    flipBtn.textContent = state.switchingCamera ? 'Switching…' : (state.facingFront ? 'Flip Cam' : 'Front Cam');
    flipBtn.disabled = state.switchingCamera;
    capBtn.textContent = state.captionsVisible ? 'Hide CC' : 'Show CC';
    histBtn.textContent = state.showHistory ? 'Compact' : `History (${state.history.length})`;
    engineSelect.value = state.engine;
    ttsLangSelect.value = state.ttsLang;
    autoSpeakToggle.checked = state.autoSpeakIsl;
    remoteToggle.checked = state.remoteEnabled;
    previewWrap.style.display = state.islEnabled && state.previewVisible ? 'block' : 'none';

    const hasContent = state.history.length > 0 || state.localPartial || state.remotePartial;
    if (!state.captionsVisible || !hasContent) {
      captionsBox.style.display = 'none';
      return;
    }
    captionsBox.style.display = 'block';
    captionsBox.textContent = '';

    const items = state.showHistory ? state.history.slice(-12) : state.history.slice(-2);
    for (const item of items) {
      const row = document.createElement('div');
      row.className = 'st-cap-row';
      const badge = document.createElement('span');
      badge.className = `st-badge ${item.origin}`;
      badge.textContent = item.origin === 'isl' ? 'ISL' : 'Speech-to-Text';
      const body = document.createElement('span');
      body.style.flex = '1';
      const confText = item.confidence != null && item.confidence > 0 ? ` (${Math.round(item.confidence * 100)}%)` : '';
      body.textContent = `${item.speaker}: ${item.text}${confText}`;
      const ts = document.createElement('span');
      ts.style.color = '#64748b';
      ts.style.fontSize = '9px';
      ts.textContent = fmtTime(item.timestamp);
      row.append(badge, body, ts);
      captionsBox.appendChild(row);
    }

    if (state.remotePartial) {
      const row = document.createElement('div');
      row.className = 'st-cap-row';
      row.style.opacity = '0.75';
      const badge = document.createElement('span');
      badge.className = 'st-badge isl';
      badge.textContent = 'ISL';
      const body = document.createElement('span');
      body.textContent = `Partner: ${state.remotePartial}…`;
      row.append(badge, body);
      captionsBox.appendChild(row);
    }

    if (state.localPartial) {
      const row = document.createElement('div');
      row.className = 'st-cap-row';
      row.style.opacity = '0.75';
      const badge = document.createElement('span');
      badge.className = 'st-badge isl';
      badge.textContent = 'ISL';
      const body = document.createElement('span');
      body.textContent = `You: ${state.localPartial}…`;
      row.append(badge, body);
      captionsBox.appendChild(row);
    }

    captionsBox.scrollTop = captionsBox.scrollHeight;
  }

  function tickWatchCall() {
    if (isNativeDartUi()) {
      if (state.root) state.root.style.display = 'none';
      return;
    }
    const videos = findRtcVideos();
    const active = videos.length > 0;
    if (active) {
      enforceEchoGuards();
    }
    if (active && !state.inCall) {
      state.inCall = true;
      state.facingFront = true;
      audioSettingsLogged = false;
      ensurePanelDom();
      renderPanel();
      logger.info('WebRTC', 'Live call detected; SignSence panel attached');
    } else if (!active && state.inCall) {
      state.inCall = false;
      audioSettingsLogged = false;
      disableIsl();
      disableRemoteIsl();
      renderPanel();
      logger.info('WebRTC', 'Call ended; SignSence panel detached and resources released');
    }
  }

  globalThis.addEventListener('DOMContentLoaded', () => {
    state.callWatchTimer = setInterval(tickWatchCall, 500);
  });
  if (document.readyState !== 'loading') {
    state.callWatchTimer = setInterval(tickWatchCall, 500);
  }
  globalThis.addEventListener('beforeunload', () => {
    if (state.callWatchTimer) clearInterval(state.callWatchTimer);
    disableIsl();
    disableRemoteIsl();
  });

  // Public debug/test hook
  globalThis.SignTalkSignSensePanel = {
    enableIsl,
    disableIsl,
    flipCamera,
    clearCaptions,
    speakText: (text, { forceManual = true } = {}) =>
      speakIncomingIslCaption(text, '__manual_api__', { forceManual }),
    getTtsStatus: () => ({
      supported: 'speechSynthesis' in globalThis,
      unlocked: speechUnlocked,
      inFlight: islTtsInFlight,
      lastStatus: lastTtsStatus,
      lastError: lastTtsError,
      voiceCount: refreshVoices().length,
      autoSpeakIsl: state.autoSpeakIsl,
      ttsLang: state.ttsLang,
    }),
    setAutoSpeakIsl: (enabled) => {
      state.autoSpeakIsl = Boolean(enabled);
      savePref(PREF_AUTO_SPEAK_ISL, state.autoSpeakIsl);
      renderPanel();
      return state.autoSpeakIsl;
    },
    setTtsLang: (lang) => {
      state.ttsLang = String(lang || 'en-IN');
      savePref(PREF_ISL_TTS_LANG, state.ttsLang);
      renderPanel();
      return state.ttsLang;
    },
    getState: () => ({
      inCall: state.inCall,
      islEnabled: state.islEnabled,
      facingFront: state.facingFront,
      autoSpeakIsl: state.autoSpeakIsl,
      ttsLang: state.ttsLang,
      engine: state.engine,
      statusLabel: state.statusLabel,
      roomId: activeRoomId,
      participantId: activeParticipantId,
      historyCount: state.history.length,
      history: [...state.history],
    }),
    sendIslCaption,
  };
})();
