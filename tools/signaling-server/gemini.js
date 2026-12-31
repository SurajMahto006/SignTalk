const WebSocket = require('ws');

const endpoint = 'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent';
let active = 0;

function maxStreams() {
  const configured = Number(process.env.GEMINI_MAX_STREAMS || 4);
  return Number.isFinite(configured) && configured >= 1 ? Math.floor(configured) : 4;
}

// One upstream per consenting speaker. Never forward PCM to the room.
function createCaptions({ status, caption, connect = (url, options) => new WebSocket(url, options) }) {
  let apiKey;
  let socket, timer, idle, ready = false;
  let lastFrame = 0;
  const pending = [];

  function disconnect() {
    clearTimeout(timer);
    clearTimeout(idle);
    ready = false;
    const old = socket;
    socket = null;
    old?.close();
  }

  function stop(reason) {
    if (socket) active--;
    disconnect();
    apiKey = undefined;
    pending.length = 0;
    if (reason) status(reason);
  }

  function watchAudio() {
    clearTimeout(idle);
    idle = setTimeout(() => stop('timeout'), 15000);
  }

  function send(frame) {
    if (socket.bufferedAmount > 64000) return stop('busy');
    socket.send(JSON.stringify({
      realtimeInput: {audio: {mimeType: 'audio/pcm;rate=16000', data: frame.toString('base64')}}
    }));
  }

  function open() {
    const upstream = socket = connect(endpoint, {
      headers: { 'x-goog-api-key': apiKey },
      followRedirects: false,
      handshakeTimeout: 10000,
    });
    timer = setTimeout(() => stop('timeout'), 12000);
    upstream.on('open', () => {
      if (socket !== upstream) return;
      upstream.send(JSON.stringify({setup: {
        model: 'models/gemini-transcribe-live-1',
        generationConfig: {responseModalities: ['TEXT']},
        inputAudioTranscription: {languageCodes: []}
      }}));
    });
    upstream.on('message', raw => {
      if (socket !== upstream) return;
      let event;
      try { event = JSON.parse(raw.toString()); } catch { return stop('error'); }
      if (event?.error?.code === 429 || event?.error?.status === 'RESOURCE_EXHAUSTED') {
        return stop('quota');
      }
      if ([401, 403].includes(event?.error?.code) || ['UNAUTHENTICATED', 'PERMISSION_DENIED'].includes(event?.error?.status)) return stop('credentials');
      if ([400, 404].includes(event?.error?.code) || ['INVALID_ARGUMENT', 'NOT_FOUND'].includes(event?.error?.status)) return stop('configuration');
      if (!event || event.error) return stop('error');
      if (event.setupComplete && !ready) {
        ready = true;
        clearTimeout(timer);
        // Renew before the ten-minute streaming limit.
        timer = setTimeout(renew, 570000);
        watchAudio();
        status('ready');
        for (const frame of pending.splice(0)) {
          if (!ready) break;
          send(frame);
        }
      }
      if (event.goAway) return renew();
      const content = event.serverContent;
      const result = content?.inputTranscription ?? content?.interimInputTranscription;
      if (ready && typeof result?.text === 'string' && result.text.trim()) {
        caption(result.text.trim().slice(-240), !!content.inputTranscription);
      }
    });
    const fail = () => { if (socket === upstream) stop('error'); };
    upstream.on('unexpected-response', (_request, response) => {
      response.resume();
      if (socket === upstream) {
        const code = response.statusCode;
        stop(code === 429 ? 'quota' : [401, 403].includes(code) ? 'credentials' : [400, 404].includes(code) ? 'configuration' : 'error');
      }
    });
    upstream.on('error', fail);
    upstream.on('close', fail);
  }

  function renew() {
    disconnect();
    open();
  }

  return {
    start(key) {
      if (socket) return;
      if (!key) return status('unconfigured');
      if (active >= maxStreams()) return status('busy');
      apiKey = key;
      active++;
      lastFrame = 0;
      open();
    },
    audio(frame) {
      if (!socket || frame.length !== 3200) return;
      // Allow short network bursts, cap sustained rate at real time.
      const now = Date.now();
      if (lastFrame > now + 1000) return;
      lastFrame = Math.max(now, lastFrame) + 100;
      if (ready) {
        watchAudio();
        send(frame);
      } else if (pending.length < 30) {
        pending.push(frame);
      }
    },
    stop
  };
}

module.exports = { createCaptions };
