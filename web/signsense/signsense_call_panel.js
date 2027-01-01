/**
 * SignSence Live Call Panel & WebSocket Bridge for precompiled SignTalk Web.
 *
 * When the native Dart VideoCallScreen (compiled with updated lib/) is active,
 * it sets `globalThis.__signTalkNativeSignSenseUi = true` and this module stays
 * dormant with zero UI or socket interference.
 *
 * When running against a precompiled build/web/main.dart.js bundle, this module
 * attaches SignSence controls, local signing preview, unified ISL + Speech-to-Text
 * caption overlay/history, and rich `isl_caption` WebSocket relay directly onto
 * the active WebRTC call screen using SignTalk's existing signaling WebSocket.
 */

(function () {
  if (globalThis.__signTalkSignSensePanelInstalled) return;
  globalThis.__signTalkSignSensePanelInstalled = true;

  // Lightweight observer of SignTalk's existing room WebSocket (never creates a second connection).
  const NativeWebSocket = globalThis.WebSocket;
  let activeCallSocket = null;
  let activeRoomId = null;
  let activeParticipantId = null;
  let lastSignaledRemoteAt = 0;
  let lastReceivedSeq = -1;
  let lastReceivedKey = '';
  let lastReceivedAt = 0;

  const state = {
    inCall: false,
    islEnabled: false,
    remoteEnabled: false,
    captionsVisible: true,
    showHistory: false,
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
      return true;
    } catch (_) {
      return false;
    }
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
      lastReceivedSeq = -1;
      lastReceivedKey = '';
      return;
    }
    if (msg.type === 'peer_left' || msg.type === 'peer_joined') {
      lastReceivedSeq = -1;
      lastReceivedKey = '';
      return;
    }
    if (msg.type === 'call_ended' || msg.type === 'call_cancelled') {
      lastReceivedSeq = -1;
      lastReceivedKey = '';
      disableIsl();
      disableRemoteIsl();
      return;
    }
    if (msg.type === 'isl_caption') {
      const from = msg.participantId || msg.from;
      if (from && activeParticipantId && from === activeParticipantId) return;
      if (msg.roomId && activeRoomId && msg.roomId !== activeRoomId) return;
      const text = (msg.text || msg.sentence || msg.word || '').trim();
      if (!text) return;
      const isFinal = msg.isFinal !== false;
      const now = Date.now();
      if (isFinal) {
        if (Number.isSafeInteger(msg.seq) && msg.seq <= lastReceivedSeq) return;
        const key = `${text.toLowerCase()}|${msg.timestamp || ''}`;
        if (key === lastReceivedKey && now - lastReceivedAt < 1500) return;
        if (Number.isSafeInteger(msg.seq)) lastReceivedSeq = msg.seq;
        lastReceivedKey = key;
        lastReceivedAt = now;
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

  // Wrap WebSocket constructor to observe existing signaling traffic without modifying payloads.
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

      ws.addEventListener('close', () => {
        if (activeCallSocket === ws) {
          activeCallSocket = null;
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

  function findRtcVideos() {
    return [...document.querySelectorAll('video[id^="video_RTCVideoRenderer-"]')];
  }

  function getLocalVideoId() {
    const videos = findRtcVideos().filter((v) => v.srcObject != null || v.readyState >= 1);
    if (videos.length === 0) return '';
    return videos[videos.length - 1].id;
  }

  function getRemoteVideoId() {
    const videos = findRtcVideos();
    if (videos.length >= 2) return videos[0].id;
    return '';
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
      setStatus('Error', 'SignSence recognizer script not loaded', 'error');
      return;
    }
    state.islEnabled = true;
    setStatus('Initializing model', 'Loading SignSence Hybrid weights…', 'busy');
    isl.setEngine(state.engine);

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
      setStatus('Error', initRes?.error || 'Model failed to initialize', 'error');
      return;
    }

    const vidId = getLocalVideoId();
    const startRes = isl.start(vidId);
    if (!startRes?.ok) {
      setStatus('Error', startRes?.error || 'Waiting for call camera', 'error');
      return;
    }

    if (state.els.previewCanvas) {
      isl.setPreviewCanvas?.('local', state.els.previewCanvas);
    }

    setStatus('Recognizing signs', `${initRes.mode || 'SignSence Hybrid'} (${initRes.vocabSize || 45} signs)`, 'ok');

    if (state.pollTimer) clearInterval(state.pollTimer);
    state.pollTimer = setInterval(() => {
      if (!state.islEnabled) return;
      const hit = isl.consume();
      if (!hit || hit.status === 'idle') return;
      if (hit.status === 'error') {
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
    }, 100);
  }

  function disableIsl() {
    state.islEnabled = false;
    state.localPartial = '';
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
    renderPanel();
  }

  function fmtTime(ms) {
    const d = new Date(ms);
    return d.toTimeString().slice(0, 8);
  }

  function ensurePanelDom() {
    if (state.root) return;
    const style = document.createElement('style');
    style.textContent = `
      #st-signsense-root {
        position: fixed;
        top: 12px;
        left: 12px;
        z-index: 2147483000;
        width: 300px;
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
        <button data-el="capBtn">Hide CC</button>
        <button data-el="histBtn">History</button>
        <button data-el="clearBtn">Clear</button>
      </div>
      <div class="st-row" style="margin-bottom:4px;">
        <select data-el="engineSelect" title="ISL Engine">
          <option value="signsense">SignSence Hybrid (45)</option>
          <option value="include_lstm">Legacy BiLSTM (262)</option>
        </select>
        <label style="display:inline-flex;align-items:center;gap:4px;font-size:10px;color:#cbd5e1;cursor:pointer;">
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
    els.remoteToggle.addEventListener('change', (e) => {
      if (e.target.checked) enableRemoteIsl();
      else disableRemoteIsl();
    });
  }

  function renderPanel() {
    if (!state.root || isNativeDartUi()) return;
    state.root.style.display = state.inCall ? 'block' : 'none';
    if (!state.inCall) return;

    const { dot, stage, detail, toggleBtn, capBtn, histBtn, previewWrap, captionsBox, engineSelect, remoteToggle } = state.els;
    dot.className = `st-dot ${state.statusTone}`;
    stage.textContent = state.statusLabel;
    detail.textContent = state.statusDetail;
    toggleBtn.textContent = state.islEnabled ? 'Disable ISL' : 'Enable ISL';
    toggleBtn.className = state.islEnabled ? 'danger' : 'primary';
    capBtn.textContent = state.captionsVisible ? 'Hide CC' : 'Show CC';
    histBtn.textContent = state.showHistory ? 'Compact' : `History (${state.history.length})`;
    engineSelect.value = state.engine;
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
    if (active && !state.inCall) {
      state.inCall = true;
      ensurePanelDom();
      renderPanel();
    } else if (!active && state.inCall) {
      state.inCall = false;
      disableIsl();
      disableRemoteIsl();
      renderPanel();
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

  // Debug / test hook
  globalThis.SignTalkSignSensePanel = {
    enableIsl,
    disableIsl,
    clearCaptions,
    getState: () => ({
      inCall: state.inCall,
      islEnabled: state.islEnabled,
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
