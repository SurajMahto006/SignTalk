/**
 * SignTalk signaling server for two-person WebRTC rooms.
 * Run: cd tools/signaling-server && npm install && npm start
 */
const fs = require('fs');
const http = require('http');
const path = require('path');
const WebSocket = require('ws');
const room = require('./signaling-room');
const {
  verifyFirebaseIdToken,
  verifyHandleOwnership,
  hasQueryToken,
  extractRequestToken,
} = require('./auth');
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
const userSockets = new Map();
const lastSeenByUser = new Map();
const inboxOwners = new Map();
const blockedByUser = new Map();
const userPrivacy = new Map();
const actionRateLimits = new Map();
const roomAccess = new Map();
const activeCalls = new Map();
const userActiveCall = new Map();
const recentlyEndedCalls = new Map();
const pendingChats = new Map();
const MAX_PENDING_INBOXES = 500;
const AUTH_TIMEOUT_MS = 5000;
const MAX_PREAUTH_QUEUE = 10;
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
  const headers = {
    'Content-Type': type,
    'Cache-Control': cache,
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'no-referrer',
    'X-Frame-Options': 'SAMEORIGIN',
    'Permissions-Policy': 'camera=(self), microphone=(self), geolocation=()',
  };
  if (path.extname(filePath).toLowerCase() === '.html') {
    headers['Content-Security-Policy'] =
      "default-src 'self'; " +
      "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval' https://cdn.jsdelivr.net https://apis.google.com https://www.gstatic.com; " +
      "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; " +
      "font-src 'self' data: https://fonts.gstatic.com; " +
      "img-src 'self' data: blob: https:; " +
      "media-src 'self' blob: data:; " +
      "connect-src 'self' ws: wss: https:; " +
      "frame-src 'self' https://*.firebaseapp.com https://accounts.google.com; " +
      "object-src 'none'; base-uri 'self'; frame-ancestors 'self';";
  }
  res.writeHead(200, headers);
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
    const body = JSON.stringify({
      status: 'ok',
      service: 'signtalk-signaling',
      uptimeSec: Math.floor(process.uptime()),
      activeRooms: rooms.size,
      registeredInboxes: inboxes.size,
      geminiConfigured: !freeTierConfig().error,
      turnConfigured: Boolean((process.env.TURN_URL || process.env.TURN_URLS || '').trim()),
      staticWebReady: staticEnabled,
    });
    res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(`${body}\n`);
    return;
  }
  if (!serveStatic(req, res)) {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('SignTalk signaling server OK\n');
  }
});

const wss = new WebSocket.Server({ server, maxPayload: 256 * 1024 });

const heartbeatInterval = setInterval(() => {
  for (const client of wss.clients) {
    if (client.isAlive === false) {
      client.terminate();
      continue;
    }
    client.isAlive = false;
    try {
      client.ping();
    } catch (_) {}
  }
}, 25000);
heartbeatInterval.unref();

function sendToUser(userId, payload, exceptWs = null) {
  const targets = room.inboxPeers(userSockets, inboxes, userId);
  if (targets.length === 0) return 0;
  const encoded = typeof payload === 'string' ? payload : JSON.stringify(payload);
  let sent = 0;
  for (const sock of targets) {
    if (sock === exceptWs || sock.readyState !== WebSocket.OPEN) continue;
    try {
      sock.send(encoded);
      sent += 1;
    } catch (_) {}
  }
  return sent;
}

function isBlockedPair(userA, userB) {
  const a = room.normalizeUserId(userA);
  const b = room.normalizeUserId(userB);
  if (!a || !b) return false;
  return Boolean(blockedByUser.get(a)?.has(b) || blockedByUser.get(b)?.has(a));
}

function checkRateLimit(bucketKey, maxCount, windowMs) {
  const now = Date.now();
  const entry = actionRateLimits.get(bucketKey);
  if (!entry || now - entry.start > windowMs) {
    actionRateLimits.set(bucketKey, { start: now, count: 1 });
    return true;
  }
  if (entry.count >= maxCount) return false;
  entry.count += 1;
  return true;
}

function broadcastPresence(userId, online) {
  if (!userId) return;
  const priv = userPrivacy.get(userId) || { shareOnline: true, shareLastSeen: true };
  const effectiveOnline = priv.shareOnline === false ? false : Boolean(online);
  const lastSeen = new Date().toISOString();
  if (!effectiveOnline && priv.shareLastSeen !== false) {
    lastSeenByUser.set(userId, lastSeen);
  }
  const eventPayload = {
    type: 'presence',
    userId,
    online: effectiveOnline,
    lastSeen: priv.shareLastSeen === false ? null : (effectiveOnline ? lastSeen : (lastSeenByUser.get(userId) || lastSeen)),
  };
  const event = JSON.stringify(eventPayload);
  for (const client of wss.clients) {
    if (client.readyState !== WebSocket.OPEN || !client.inboxUserId) continue;
    if (isBlockedPair(userId, client.inboxUserId)) continue;
    if (client.presenceWatch && client.presenceWatch.has(userId)) {
      try {
        client.send(event);
      } catch (_) {}
    }
  }
}

function rejectUnauthenticated(ws, message = 'Authentication required', code = 4001) {
  if (ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify({ type: 'error', message }));
    ws.close(code, message.slice(0, 120));
  }
}

wss.on('connection', (ws, req) => {
  // Keep arbitrary websites from joining a private loopback demo.
  if (host === '127.0.0.1' && req.headers.origin &&
      !allowedCaptionOrigin(req.headers.origin, req.headers.host)) {
    ws.close(1008, 'Untrusted origin');
    return;
  }
  if (hasQueryToken(req)) {
    rejectUnauthenticated(ws, 'Tokens are not permitted in URL query strings');
    return;
  }
  const clientIp = req.socket.remoteAddress;
  ws.isAlive = true;
  ws.on('pong', () => {
    ws.isAlive = true;
  });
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
  let registerPending = null;
  const authState = {
    verified: false,
    pending: false,
    queue: [],
  };
  const authTimer = setTimeout(() => {
    if (!authState.verified && !authState.pending) {
      rejectUnauthenticated(ws, 'Authentication timeout');
    }
  }, AUTH_TIMEOUT_MS);

  async function authenticateSocket(token, notifyClient = false) {
    authState.pending = true;
    try {
      const verify = server.verifyIdToken || verifyFirebaseIdToken;
      const result = await verify(token);
      if (!result || !result.ok || typeof result.uid !== 'string' || !result.uid) {
        authState.pending = false;
        authState.queue.length = 0;
        rejectUnauthenticated(ws, result?.error || 'Invalid Firebase ID token');
        return false;
      }
      authState.verified = true;
      authState.pending = false;
      clearTimeout(authTimer);
      ws.auth = result;
      ws.authUid = result.uid;
      ws.authToken = typeof token === 'string' ? token.trim() : null;
      if (notifyClient && ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({ type: 'authenticated', uid: result.uid }));
      }
      for (const item of authState.queue.splice(0)) {
        if (ws.readyState !== WebSocket.OPEN) break;
        dispatchAuthenticated(item.raw, item.binary);
      }
      return true;
    } catch {
      authState.pending = false;
      authState.queue.length = 0;
      rejectUnauthenticated(ws, 'Authentication failed');
      return false;
    }
  }

  const upgradeToken = extractRequestToken(req);
  if (upgradeToken) {
    authenticateSocket(upgradeToken, false);
  }

  function dispatchAuthenticated(raw, binary) {
    if (registerPending) {
      const next = registerPending.then(() => handleAuthenticatedMessage(raw, binary));
      const queued = next.finally(() => {
        if (registerPending === queued) registerPending = null;
      });
      registerPending = queued;
      return;
    }
    const maybe = handleAuthenticatedMessage(raw, binary);
    if (maybe && typeof maybe.then === 'function') {
      const pending = maybe.finally(() => {
        if (registerPending === pending) registerPending = null;
      });
      registerPending = pending;
    }
  }

  function handleAuthenticatedMessage(raw, binary) {
    if (ws.readyState !== WebSocket.OPEN) return;
    if (binary) {
      if (standalone) return standaloneCaptions.audio(raw);
      if (ws.room && peers().length === 1) captions.audio(raw);
      return;
    }
    const msg = room.parseMessage(raw);
    if (!msg || typeof msg.type !== 'string') {
      console.log(`[signaling] ignore invalid JSON from ${clientIp}`);
      return;
    }

    if (msg.type === 'auth') {
      return;
    }

    if (msg.type === 'ping') {
      ws.send(JSON.stringify({ type: 'pong' }));
      return;
    }

    if (msg.type === 'register') {
      return (async () => {
        const candidateId = room.normalizeUserId(msg.userId);
        if (!candidateId) {
          ws.send(JSON.stringify({ type: 'error', message: 'Invalid user id' }));
          return;
        }
        const verifyOwner = server.verifyHandleOwner || verifyHandleOwnership;
        const ownership = await verifyOwner({
          handle: candidateId,
          uid: ws.authUid,
          idToken: ws.authToken,
          email: ws.auth?.email || null,
        });
        if (ws.readyState !== WebSocket.OPEN) return;
        if (!ownership || !ownership.ok) {
          ws.send(JSON.stringify({
            type: 'error',
            message: ownership?.error || 'Handle does not belong to your verified Firebase account',
          }));
          return;
        }
        const result = room.registerInbox(inboxes, ws, candidateId, inboxOwners);
        if (result.error) {
          ws.send(JSON.stringify({ type: 'error', message: result.error }));
          return;
        }
        const prevCount = (userSockets.get(result.userId)?.size) || 0;
        room.addUserSocket(userSockets, result.userId, ws);
        lastSeenByUser.set(result.userId, new Date().toISOString());
        if (prevCount === 0) {
          broadcastPresence(result.userId, true);
        }
        ws.send(JSON.stringify({ type: 'registered', userId: result.userId }));
        const waiting = pendingChats.get(result.userId) || [];
        pendingChats.delete(result.userId);
        for (const item of waiting) ws.send(JSON.stringify(item));
      })();
    }

    if (msg.type === 'block_sync') {
      if (!ws.inboxUserId) return;
      const list = Array.isArray(msg.blockedUserIds) ? msg.blockedUserIds : [];
      const next = new Set();
      for (const rawId of list.slice(0, 200)) {
        const clean = room.normalizeUserId(rawId);
        if (clean && clean !== ws.inboxUserId) next.add(clean);
      }
      blockedByUser.set(ws.inboxUserId, next);
      broadcastPresence(ws.inboxUserId, false);
      return;
    }

    if (msg.type === 'privacy_sync') {
      if (!ws.inboxUserId) return;
      const shareOnline = msg.shareOnline !== false;
      const shareLastSeen = msg.shareLastSeen !== false;
      userPrivacy.set(ws.inboxUserId, { shareOnline, shareLastSeen });
      if (!shareLastSeen) lastSeenByUser.delete(ws.inboxUserId);
      broadcastPresence(ws.inboxUserId, shareOnline);
      return;
    }

    if (msg.type === 'presence_subscribe' || msg.type === 'presence_query') {
      if (!ws.inboxUserId) return;
      const list = Array.isArray(msg.userIds) ? msg.userIds : [];
      if (!ws.presenceWatch) ws.presenceWatch = new Set();
      const snapshot = {};
      for (const rawId of list.slice(0, 100)) {
        const clean = room.normalizeUserId(rawId);
        if (!clean || isBlockedPair(ws.inboxUserId, clean)) continue;
        if (msg.type === 'presence_subscribe') {
          ws.presenceWatch.add(clean);
        }
        const priv = userPrivacy.get(clean) || { shareOnline: true, shareLastSeen: true };
        const live = priv.shareOnline !== false && room.inboxPeers(userSockets, inboxes, clean).length > 0;
        snapshot[clean] = {
          online: live,
          lastSeen: priv.shareLastSeen === false ? null : (lastSeenByUser.get(clean) || null),
        };
      }
      ws.send(JSON.stringify({ type: 'presence_snapshot', users: snapshot }));
      return;
    }

    if (msg.type === 'invite') {
      if (!ws.inboxUserId) {
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId: '', reason: 'unregistered' }));
        return;
      }
      if (!checkRateLimit(`invite:${ws.inboxUserId}`, 6, 60000)) {
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId: '', reason: 'rate_limited' }));
        return;
      }
      if (isBlockedPair(ws.inboxUserId, msg.toUserId)) {
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId: '', reason: 'blocked' }));
        return;
      }
      const peersForTarget = room.inboxPeers(userSockets, inboxes, msg.toUserId);
      const roomId = typeof msg.roomId === 'string' ? msg.roomId.slice(0, 64) : '';
      if (!roomId) {
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId: '', reason: 'invalid_room' }));
        return;
      }
      if (peersForTarget.length === 0) {
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId, reason: 'offline' }));
        return;
      }
      const callCheck = room.createCallInvite(activeCalls, userActiveCall, {
        roomId,
        callerUserId: ws.inboxUserId,
        callerUid: ws.authUid,
        calleeUserId: msg.toUserId,
      });
      if (!callCheck.ok) {
        ws.send(JSON.stringify({
          type: 'invite_result',
          delivered: false,
          roomId,
          reason: callCheck.reason || 'busy',
          ...(callCheck.existingRoomId ? { existingRoomId: callCheck.existingRoomId } : {}),
          ...(callCheck.error ? { error: callCheck.error } : {}),
        }));
        return;
      }
      const inviteAcl = room.recordRoomInvite(
        roomAccess,
        roomId,
        ws.inboxUserId,
        msg.toUserId,
        ws.authUid,
      );
      if (inviteAcl.error) {
        room.endActiveCallForRoom(activeCalls, userActiveCall, roomId, 'POLICY_REJECTED');
        ws.send(JSON.stringify({ type: 'invite_result', delivered: false, roomId, reason: 'policy', error: inviteAcl.error }));
        return;
      }
      const fromName = String(msg.fromName || ws.inboxUserId || 'Someone').slice(0, 60);
      const fromPhotoUrl = typeof msg.fromPhotoUrl === 'string' ? msg.fromPhotoUrl.slice(0, 500) : '';
      const audioOnly = msg.audioOnly === true;
      const deliveredCount = sendToUser(msg.toUserId, {
        type: 'incoming_call',
        fromUserId: ws.inboxUserId,
        fromName,
        fromPhotoUrl,
        audioOnly,
        roomId: inviteAcl.room,
      });
      if (deliveredCount === 0) {
        room.endActiveCallForRoom(activeCalls, userActiveCall, inviteAcl.room, 'UNREACHABLE');
        roomAccess.delete(inviteAcl.room);
      }
      ws.send(JSON.stringify({
        type: 'invite_result',
        delivered: deliveredCount > 0,
        roomId: inviteAcl.room,
        reason: deliveredCount > 0 ? 'ok' : 'offline',
      }));
      return;
    }

    if (msg.type === 'ringing_ack') {
      if (!ws.inboxUserId) return;
      const roomId = typeof msg.roomId === 'string' ? msg.roomId.slice(0, 64) : '';
      if (!roomId) return;
      const ack = room.acknowledgeRinging(activeCalls, roomId, ws.inboxUserId);
      if (!ack.ok) return;
      sendToUser(ack.call.callerUserId, {
        type: 'call_ringing',
        roomId,
        fromUserId: ws.inboxUserId,
      });
      return;
    }

    if (msg.type === 'call_cancel') {
      if (!ws.inboxUserId) return;
      const roomId = typeof msg.roomId === 'string' ? msg.roomId.slice(0, 64) : '';
      if (roomId && roomAccess.has(roomId)) {
        const access = room.canJoinRoom(roomAccess, roomId, ws);
        if (access.error) return;
        roomAccess.delete(roomId);
      }
      const cancelled = room.cancelActiveCall(activeCalls, userActiveCall, {
        roomId,
        actorUserId: ws.inboxUserId,
        reason: 'CANCELLED',
      });
      if (cancelled.error) return;
      const target = cancelled.call?.calleeUserId || msg.toUserId;
      sendToUser(target, {
        type: 'call_cancelled',
        fromUserId: ws.inboxUserId,
        roomId,
        reason: 'cancelled',
        endedAt: new Date().toISOString(),
      });
      return;
    }

    if (msg.type === 'call_end') {
      const roomId = typeof msg.roomId === 'string'
        ? msg.roomId.slice(0, 64)
        : (ws.room || '');
      if (!roomId) return;
      if (roomAccess.has(roomId)) {
        const access = room.canJoinRoom(roomAccess, roomId, ws);
        if (access.error) return;
      }
  const allowedReasons = new Set(['HANGUP', 'CANCELLED', 'CONNECT_FAILED', 'NETWORK_LOST', 'NO_ANSWER']);
      const rawReason = typeof msg.reason === 'string' ? msg.reason.toUpperCase() : 'HANGUP';
      const reason = allowedReasons.has(rawReason) ? rawReason : 'HANGUP';
      if (recentlyEndedCalls.has(roomId)) return;
      const initiator = ws.inboxUserId || ws.participantId || ws.authUid || '';
      const ended = room.endActiveCallForRoom(activeCalls, userActiveCall, roomId, reason, initiator);
      if (ended && ended.endedNotified) return;
      if (ended) ended.endedNotified = true;
      recentlyEndedCalls.set(roomId, Date.now());
      if (recentlyEndedCalls.size > 500) {
        const oldestKey = recentlyEndedCalls.keys().next().value;
        recentlyEndedCalls.delete(oldestKey);
      }
      roomAccess.delete(roomId);
      const payload = {
        type: 'call_ended',
        callId: roomId,
        roomId,
        reason: ended?.terminalReason || reason,
        initiator: ended?.initiatorUserId || initiator,
        endedAt: new Date(ended?.endedAt || Date.now()).toISOString(),
      };
      for (const peer of room.peersInRoom(rooms, roomId, ws)) {
        peer.captions?.stop();
        if (peer.readyState === WebSocket.OPEN) {
          peer.send(JSON.stringify(payload));
        }
      }
      if (ended) {
        sendToUser(ended.callerUserId, payload, ws);
        sendToUser(ended.calleeUserId, payload, ws);
      } else if (msg.toUserId) {
        sendToUser(msg.toUserId, payload, ws);
      }
      return;
    }

    if (msg.type === 'chat') {
      if (!ws.inboxUserId) {
        ws.send(JSON.stringify({ type: 'chat_result', delivered: false, queued: false, error: 'Register handle before messaging' }));
        return;
      }
      if (!checkRateLimit(`chat:${ws.inboxUserId}`, 40, 30000)) {
        ws.send(JSON.stringify({ type: 'chat_result', delivered: false, queued: false, error: 'Slow down sending messages' }));
        return;
      }
      if (isBlockedPair(ws.inboxUserId, msg.toUserId)) {
        ws.send(JSON.stringify({ type: 'chat_result', delivered: false, queued: false, error: 'Blocked user' }));
        return;
      }
      const body = typeof msg.body === 'string' ? msg.body.trim().slice(0, 500) : '';
      if (!body) {
        ws.send(JSON.stringify({ type: 'chat_result', delivered: false, queued: false }));
        return;
      }
      const payload = {
        type: 'chat',
        fromUserId: ws.inboxUserId,
        fromName: String(msg.fromName || ws.inboxUserId).slice(0, 60),
        body,
      };
      const deliveredCount = sendToUser(msg.toUserId, payload);
      if (deliveredCount === 0) {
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
      ws.send(JSON.stringify({ type: 'chat_result', delivered: true }));
      return;
    }

    if (msg.type === 'call_response') {
      if (!ws.inboxUserId) return;
      const roomId = typeof msg.roomId === 'string' ? msg.roomId.slice(0, 64) : '';
      if (roomId && roomAccess.has(roomId)) {
        const access = room.canJoinRoom(roomAccess, roomId, ws);
        if (access.error) return;
      }
      const accepted = msg.accepted === true;
      let callerTarget = msg.toUserId;
      if (activeCalls.has(roomId)) {
        const tx = room.respondToCall(activeCalls, userActiveCall, {
          roomId,
          actorUserId: ws.inboxUserId,
          accepted,
          responderSocketId: ws,
        });
        if (!tx.ok) {
          ws.send(JSON.stringify({
            type: 'call_cancelled',
            fromUserId: room.normalizeUserId(msg.toUserId) || '',
            roomId,
            reason: tx.alreadyAccepted ? 'handled_elsewhere' : 'ended',
          }));
          return;
        }
        callerTarget = tx.call.callerUserId;
      }
      sendToUser(callerTarget, {
        type: 'call_response',
        accepted,
        roomId,
        fromUserId: ws.inboxUserId,
        reason: accepted ? 'accepted' : 'declined',
        answeredAt: new Date().toISOString(),
      });
      // Dismiss any other open tabs/devices belonging to the recipient without false missed-call alert.
      sendToUser(
        ws.inboxUserId,
        {
          type: 'call_cancelled',
          fromUserId: room.normalizeUserId(callerTarget) || '',
          roomId,
          reason: 'handled_elsewhere',
        },
        ws,
      );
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
      const access = room.canJoinRoom(roomAccess, msg.room, ws);
      if (access.error) {
        ws.send(JSON.stringify({ type: 'error', message: access.error }));
        console.log(`[signaling] join denied from ${clientIp}: ${access.error}`);
        return;
      }
      const result = room.handleJoin(rooms, ws, msg);
      if (result.error) {
        ws.send(JSON.stringify({ type: 'error', message: result.error }));
        console.log(`[signaling] join rejected from ${clientIp}: ${result.error}`);
        return;
      }
      if (!ws.participantId) {
        ws.participantId = ws.authUid;
      }
      const iceServers = room.buildIceServersFromEnv();
      const hasTurn = iceServers.some((entry) => {
        const list = Array.isArray(entry.urls) ? entry.urls : [entry.urls];
        return list.some((u) => typeof u === 'string' && /^turns?:/i.test(u));
      });
      console.log(`[signaling] join room=${result.joined} peers=${result.peers} turn=${hasTurn}`);
      ws.send(
        JSON.stringify({
          type: 'joined',
          room: result.joined,
          peers: result.peers,
          participantId: ws.participantId,
          role: result.role || ws.role || 'guest',
          iceServers,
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

    const sanitized = JSON.stringify({
      ...msg,
      from: ws.participantId || ws.authUid,
    });
    console.log(`[signaling] relay ${msg.type} room=${ws.room}`);
    for (const peer of room.peersInRoom(rooms, ws.room, ws)) {
      peer.send(sanitized);
    }
  }

  ws.on('message', (raw, binary) => {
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

    if (!authState.verified) {
      if (authState.pending) {
        if (authState.queue.length >= MAX_PREAUTH_QUEUE) {
          rejectUnauthenticated(ws, 'Too many pre-auth messages');
          return;
        }
        authState.queue.push({ raw, binary });
        return;
      }
      if (binary) {
        rejectUnauthenticated(ws, 'Authentication required');
        return;
      }
      const msg = room.parseMessage(raw);
      if (!msg || msg.type !== 'auth') {
        rejectUnauthenticated(ws, 'Authentication required');
        return;
      }
      authenticateSocket(msg.token, true);
      return;
    }

    dispatchAuthenticated(raw, binary);
  });

  ws.on('close', (code) => {
    clearTimeout(authTimer);
    ws.authToken = null;
    standalone = false;
    standaloneCaptions.stop();
    captions.stop();
    const roomId = ws.room;
    room.unregisterInbox(inboxes, ws);
    const removed = room.removeUserSocket(userSockets, inboxes, ws);
    if (removed.userId && removed.remaining === 0) {
      broadcastPresence(removed.userId, false);
      const pendingCall = room.getLiveActiveCall(activeCalls, userActiveCall, removed.userId);
      if (pendingCall && (pendingCall.state === 'INVITING' || pendingCall.state === 'RINGING')) {
        const ended = room.endActiveCallForRoom(
          activeCalls,
          userActiveCall,
          pendingCall.roomId,
          pendingCall.callerUserId === removed.userId ? 'CANCELLED' : 'UNREACHABLE',
        );
        if (ended) {
          roomAccess.delete(ended.roomId);
          if (ended.callerUserId === removed.userId) {
            sendToUser(ended.calleeUserId, {
              type: 'call_cancelled',
              fromUserId: ended.callerUserId,
              roomId: ended.roomId,
              reason: 'caller_disconnected',
            });
          } else {
            sendToUser(ended.callerUserId, {
              type: 'call_response',
              accepted: false,
              roomId: ended.roomId,
              fromUserId: ended.calleeUserId,
              reason: 'unreachable',
            });
          }
        }
      }
    }
    const left = room.handleLeave(rooms, ws);
    if (left.room && left.peers === 0) {
      roomAccess.delete(left.room);
      room.endActiveCallForRoom(activeCalls, userActiveCall, left.room, 'HANGUP');
    }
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

server.verifyIdToken = verifyFirebaseIdToken;
server.verifyHandleOwner = verifyHandleOwnership;

module.exports = server;
if (require.main === module) server.listen(port, host, () => {
  console.log(`SignTalk signaling on ws://${host}:${port}`);
});
