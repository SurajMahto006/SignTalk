/**
 * SignTalk signaling server for two-person WebRTC rooms.
 * Run: cd tools/signaling-server && npm install && npm start
 */
const fs = require('fs');
const http = require('http');
const path = require('path');
const WebSocket = require('ws');
const room = require('./signaling-room');
const { freeTierConfig, allowedCaptionOrigin } = require('./caption-config');
const { createCaptions } = require('./gemini');

const host = process.env.SIGNALING_HOST || '127.0.0.1';
const port = Number(process.env.PORT || process.env.SIGNALING_PORT || 8765);
const staticDir = path.resolve(
  process.env.STATIC_DIR || path.join(__dirname, '..', '..', 'build', 'web'),
);
const staticEnabled = fs.existsSync(path.join(staticDir, 'index.html'));
const rooms = new Map();
const inboxes = new Map();
const pendingChats = new Map();
const MAX_PENDING_INBOXES = 500;
const RATE_WINDOW_MS = 10000;
const RATE_MAX_MESSAGES = 80;

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.wav': 'audio/wav',
  '.mp4': 'video/mp4',
  '.mp3': 'audio/mpeg',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.map': 'application/json',
  '.bin': 'application/octet-stream',
  '.tflite': 'application/octet-stream',
  '.task': 'application/octet-stream',
  '.txt': 'text/plain; charset=utf-8',
};

function insideRoot(root, filePath) {
  const rootWithSep = root.endsWith(path.sep) ? root : root + path.sep;
  return filePath === root || filePath.startsWith(rootWithSep);
}

function serveStatic(req, res) {
  if (!staticEnabled || (req.method !== 'GET' && req.method !== 'HEAD')) return false;
  let urlPath = '/';
  try {
    urlPath = decodeURIComponent((req.url || '/').split('?')[0]);
  } catch (_) {
    res.writeHead(400);
    res.end('Bad request');
    return true;
  }
  if (urlPath.split(/[\\/]/).some(part => part.toLowerCase().startsWith('.env'))) {
    res.writeHead(404);
    res.end();
    return true;
  }
  if (urlPath.includes('\0')) {
    res.writeHead(400);
    res.end('Bad request');
    return true;
  }
  if (!urlPath.startsWith('/')) urlPath = `/${urlPath}`;
  let filePath = path.resolve(staticDir, `.${urlPath}`);
  if (!insideRoot(staticDir, filePath)) {
    res.writeHead(403);
    res.end('Forbidden');
    return true;
  }
  let exists = fs.existsSync(filePath) && fs.statSync(filePath).isFile();
  if (!exists && fs.existsSync(filePath) && fs.statSync(filePath).isDirectory()) {
    filePath = path.join(filePath, 'index.html');
    exists = fs.existsSync(filePath);
  }
  if (!exists) {
    if (path.extname(urlPath)) {
      res.writeHead(404);
      res.end('Not found');
      return true;
    }
    filePath = path.join(staticDir, 'index.html');
    if (!fs.existsSync(filePath)) return false;
  }
  const type = MIME[path.extname(filePath).toLowerCase()] || 'application/octet-stream';
  const cache = path.extname(filePath).toLowerCase() === '.html' ? 'no-cache' : 'public, max-age=3600';
  res.writeHead(200, { 'Content-Type': type, 'Cache-Control': cache });
  if (req.method === 'HEAD') {
    res.end();
    return true;
  }
  fs.createReadStream(filePath).pipe(res);
  return true;
}

const server = http.createServer((req, res) => {
  const pathOnly = (req.url || '/').split('?')[0];
  if (req.method === 'GET' && (pathOnly === '/health' || pathOnly === '/healthz')) {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('SignTalk signaling server OK\n');
    return;
  }
  if (!serveStatic(req, res)) {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('SignTalk signaling server OK\n');
  }
});

const wss = new WebSocket.Server({ server, maxPayload: 256 * 1024 });

wss.on('connection', (ws, req) => {
  // Keep arbitrary websites from joining a private loopback demo.
  if (host === '127.0.0.1' && req.headers.origin &&
      !allowedCaptionOrigin(req.headers.origin, req.headers.host)) {
    ws.close(1008, 'Untrusted origin');
    return;
  }
  const clientIp = req.socket.remoteAddress;
  console.log(`[signaling] connect from ${clientIp}`);

  const peers = () => room.peersInRoom(rooms, ws.room, ws);
  let captionId;
  const status = state => {
    if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({type: 'caption_status', state, id: captionId}));
  };
  const captions = ws.captions = createCaptions({
    connect: server.connectGemini,
    status,
    caption(text, final) {
      const listeners = peers();
      if (listeners.length !== 1 || ws.readyState !== WebSocket.OPEN) return;
      const event = { type: 'speech_caption', from: ws.participantId, text, final };
      ws.send(JSON.stringify({...event, local: true, id: captionId}));
      listeners[0].send(JSON.stringify(event));
    },
  });

  let standalone = false;
  let standaloneId;
  const standaloneCaptions = createCaptions({
    connect: server.connectGemini,
    status(state) {
      if (ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({type: 'transcription_status', state, id: standaloneId}));
      }
    },
    caption(text, final) {
      if (standalone && ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({type: 'transcription_result', text, final, id: standaloneId}));
      }
    },
  });

  let lastIslFinalKey = '';
  let lastIslFinalAt = 0;
  let lastIslSeq = -1;
  let msgCount = 0;
  let windowStart = Date.now();
  ws.on('message', (raw, binary) => {
    if (binary) {
      if (standalone) return standaloneCaptions.audio(raw);
      if (ws.room && peers().length === 1) captions.audio(raw);
      return;
    }
    const now = Date.now();
    if (now - windowStart > RATE_WINDOW_MS) {
      windowStart = now;
      msgCount = 0;
    }
    msgCount += 1;
    if (msgCount > RATE_MAX_MESSAGES) {
      ws.send(JSON.stringify({ type: 'error', message: 'Rate limit exceeded' }));
      return;
    }
    const msg = room.parseMessage(raw);
    if (!msg || typeof msg.type !== 'string') {
      console.log(`[signaling] ignore invalid JSON from ${clientIp}`);
      return;
    }

    if (msg.type === 'ping') {
      ws.send(JSON.stringify({ type: 'pong' }));
      return;
    }

    if (msg.type === 'register') {
      const result = room.registerInbox(inboxes, ws, msg.userId);
      if (result.error) {
        ws.send(JSON.stringify({ type: 'error', message: result.error }));
        return;
      }
      ws.send(JSON.stringify({ type: 'registered', userId: result.userId }));
      const waiting = pendingChats.get(result.userId) || [];
      pendingChats.delete(result.userId);
      for (const item of waiting) ws.send(JSON.stringify(item));
      return;
    }

    if (msg.type === 'invite') {
      if (!ws.inboxUserId) {
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId: '' }));
        return;
      }
      const peer = room.inboxPeer(inboxes, msg.toUserId);
      const roomId = typeof msg.roomId === 'string' ? msg.roomId.slice(0, 64) : '';
      if (!peer || !roomId) {
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId }));
        return;
      }
      const fromName = String(msg.fromName || ws.inboxUserId || 'Someone').slice(0, 40);
      peer.send(
        JSON.stringify({
          type: 'incoming_call',
          fromUserId: ws.inboxUserId,
          fromName,
          roomId,
        }),
      );
      ws.send(JSON.stringify({ type: 'invite_result', delivered: true, roomId }));
      return;
    }

    if (msg.type === 'chat') {
      const peer = room.inboxPeer(inboxes, msg.toUserId);
      const body = typeof msg.body === 'string' ? msg.body.trim().slice(0, 500) : '';
      if (!body) {
        ws.send(JSON.stringify({ type: 'chat_result', delivered: false, queued: false }));
        return;
      }
      const payload = {
        type: 'chat',
        fromUserId: ws.inboxUserId || '',
        fromName: String(msg.fromName || ws.inboxUserId || 'Someone').slice(0, 40),
        body,
      };
      if (!peer) {
        const id = room.normalizeUserId(msg.toUserId);
        if (id) {
          if (!pendingChats.has(id) && pendingChats.size >= MAX_PENDING_INBOXES) {
            const oldestKey = pendingChats.keys().next().value;
            if (oldestKey !== undefined) pendingChats.delete(oldestKey);
          }
          const list = pendingChats.get(id) || [];
          list.push(payload);
          while (list.length > 30) list.shift();
          pendingChats.set(id, list);
        }
        ws.send(JSON.stringify({ type: 'chat_result', delivered: false, queued: Boolean(id) }));
        return;
      }
      peer.send(JSON.stringify(payload));
      ws.send(JSON.stringify({ type: 'chat_result', delivered: true }));
      return;
    }

    if (msg.type === 'call_response') {
      if (!ws.inboxUserId) return;
      const peer = room.inboxPeer(inboxes, msg.toUserId);
      if (peer) {
        peer.send(
          JSON.stringify({
            type: 'call_response',
            accepted: msg.accepted === true,
            roomId: typeof msg.roomId === 'string' ? msg.roomId.slice(0, 64) : '',
            fromUserId: ws.inboxUserId,
          }),
        );
      }
      return;
    }

    if (msg.type === 'transcription_start') {
      if (ws.room || standalone || !Number.isSafeInteger(msg.id)) return;
      standaloneId = msg.id;
      if (!allowedCaptionOrigin(req.headers.origin, req.headers.host)) {
        return ws.send(JSON.stringify({type: 'transcription_status', state: 'origin', id: standaloneId}));
      }
      const config = freeTierConfig();
      if (config.error) {
        return ws.send(JSON.stringify({type: 'transcription_status', state: config.error, id: standaloneId}));
      }
      standalone = true;
      return standaloneCaptions.start(config.key);
    }
    if (msg.type === 'transcription_stop') {
      standalone = false;
      return standaloneCaptions.stop();
    }

    if (msg.type === 'join') {
      if (ws.room || standalone) return;
      const result = room.handleJoin(rooms, ws, msg);
      if (result.error) {
        ws.send(JSON.stringify({ type: 'error', message: result.error }));
        console.log(`[signaling] join rejected from ${clientIp}: ${result.error}`);
        return;
      }
      console.log(`[signaling] join room=${result.joined} peers=${result.peers}`);
      ws.send(
        JSON.stringify({
          type: 'joined',
          room: result.joined,
          peers: result.peers,
          participantId: ws.participantId,
          role: result.role || ws.role || 'guest',
        }),
      );
      for (const peer of room.peersInRoom(rooms, result.joined, ws)) {
        peer.send(
          JSON.stringify({
            type: 'peer_joined',
            room: result.joined,
            peerId: ws.participantId,
          }),
        );
      }
      return;
    }

    if (!ws.room) {
      console.log(`[signaling] ${msg.type} before join from ${clientIp}`);
      return;
    }

    if (msg.type === 'caption_start') {
      if (!Number.isSafeInteger(msg.id)) return;
      captionId = msg.id;
      if (peers().length !== 1) return status('unavailable');
      if (!allowedCaptionOrigin(req.headers.origin, req.headers.host)) return status('origin');
      const config = freeTierConfig();
      if (config.error) return status(config.error);
      return captions.start(config.key);
    }
    if (msg.type === 'caption_stop') return captions.stop();
    if (msg.type === 'speech_caption') {
      // Legacy client captions may only represent the sending peer.
      if (typeof msg.text === 'string') {
        for (const peer of peers()) peer.send(JSON.stringify({
          type: msg.type, from: ws.participantId, text: msg.text.slice(-240), final: msg.final !== false
        }));
      }
      return;
    }
    if (msg.type === 'isl_caption') {
      const rawText = typeof msg.text === 'string' ? msg.text : '';
      const rawWord = typeof msg.word === 'string' ? msg.word : '';
      const rawSentence = typeof msg.sentence === 'string' ? msg.sentence : '';
      const text = (rawText || rawSentence || rawWord).trim().slice(0, 240);
      const word = (rawWord || text).trim().slice(0, 120);
      const sentence = (rawSentence || text).trim().slice(0, 240);
      if (!text && !word && !sentence) return;

      const isFinal = msg.isFinal !== false;
      const nowMs = Date.now();
      const timestamp = Number.isFinite(msg.timestamp) && msg.timestamp > 0
        ? Math.floor(msg.timestamp)
        : nowMs;
      const seq = Number.isSafeInteger(msg.seq) && msg.seq >= 0 ? msg.seq : undefined;

      // Reject duplicate or out-of-order finalized captions from the same sender.
      if (isFinal) {
        if (seq !== undefined && seq <= lastIslSeq) return;
        const dedupKey = `${text.toLowerCase()}|${timestamp}`;
        if (dedupKey === lastIslFinalKey && nowMs - lastIslFinalAt < 1500) return;
        if (seq !== undefined) lastIslSeq = seq;
        lastIslFinalKey = dedupKey;
        lastIslFinalAt = nowMs;
      }

      const rawLabel = typeof msg.rawLabel === 'string' ? msg.rawLabel.trim().slice(0, 120) : '';
      const confidence = Number.isFinite(msg.confidence)
        ? Math.max(0, Math.min(1, Number(msg.confidence)))
        : 0;
      const handsDetected = Number.isInteger(msg.handsDetected)
        ? Math.max(0, Math.min(2, msg.handsDetected))
        : undefined;
      const source = typeof msg.source === 'string' && msg.source.trim()
        ? msg.source.trim().slice(0, 32)
        : 'signsense';

      const payload = {
        type: 'isl_caption',
        roomId: ws.room,
        participantId: ws.participantId,
        from: ws.participantId,
        text,
        word,
        sentence,
        confidence,
        timestamp,
        isFinal,
        source,
      };
      if (rawLabel) payload.rawLabel = rawLabel;
      if (seq !== undefined) payload.seq = seq;
      if (handsDetected !== undefined) payload.handsDetected = handsDetected;

      const serialized = JSON.stringify(payload);
      console.log(`[signaling] relay isl_caption room=${ws.room} final=${isFinal} source=${source}`);
      for (const peer of peers()) {
        peer.send(serialized);
      }
      return;
    }
    if (!room.canRelay(msg)) {
      console.log(`[signaling] blocked type=${msg.type} from ${clientIp}`);
      return;
    }

    console.log(`[signaling] relay ${msg.type} room=${ws.room}`);
    for (const peer of room.peersInRoom(rooms, ws.room, ws)) {
      peer.send(raw.toString());
    }
  });

  ws.on('close', (code) => {
    standalone = false;
    standaloneCaptions.stop();
    captions.stop();
    const roomId = ws.room;
    room.unregisterInbox(inboxes, ws);
    const left = room.handleLeave(rooms, ws);
    console.log(`[signaling] close from=${clientIp} room=${roomId ?? '(none)'} code=${code}`);
    if (left.notifyPeers && left.room) {
      for (const peer of room.peersInRoom(rooms, left.room, ws)) {
        peer.captions.stop();
        peer.send(
          JSON.stringify({ type: 'peer_left', room: left.room, peers: room.peersInRoom(rooms, left.room, peer).length, role: peer.role }),
        );
      }
    }
  });

  ws.on('error', (err) => {
    console.log(`[signaling] socket error from ${clientIp}: ${err.message}`);
  });
});

module.exports = server;
if (require.main === module) server.listen(port, host, () => {
  console.log(`SignTalk signaling on ws://${host}:${port}`);
});
