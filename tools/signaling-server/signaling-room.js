/**
 * Room logic for SignTalk signaling (testable without opening sockets).
 */

const MAX_PEERS_PER_ROOM = 2;
const ROOM_ID_PATTERN = /^[a-zA-Z0-9_-]{2,64}$/;

function validateRoomId(room) {
  if (typeof room !== 'string' || !ROOM_ID_PATTERN.test(room.trim())) {
    return { ok: false, message: 'Invalid room ID (use 2–64 chars: letters, numbers, _ -).' };
  }
  return { ok: true, room: room.trim() };
}

function peersInRoom(rooms, roomId, except) {
  const set = rooms.get(roomId);
  if (!set) return [];
  return [...set].filter((ws) => ws !== except && ws.readyState === 1);
}

function handleJoin(rooms, ws, msg) {
  const validated = validateRoomId(msg.room);
  if (!validated.ok) {
    return { error: validated.message };
  }
  const room = validated.room;
  if (!rooms.has(room)) rooms.set(room, new Set());
  const set = rooms.get(room);
  if (set.has(ws)) {
    return { joined: room, peers: peersInRoom(rooms, room, ws).length };
  }
  const others = peersInRoom(rooms, room, ws);
  if (others.length >= MAX_PEERS_PER_ROOM) {
    return { error: 'Room is full (maximum 2 participants).' };
  }
  const role = others.length === 0 ? 'host' : 'guest';
  ws.room = room;
  ws.participantId = msg.participantId ?? null;
  ws.role = role;
  set.add(ws);
  return {
    joined: room,
    peers: others.length,
    role,
  };
}

function handleLeave(rooms, ws) {
  if (!ws.room || !rooms.has(ws.room)) {
    return { notifyPeers: false, peers: 0, room: null };
  }
  const roomId = ws.room;
  const remainingPeers = peersInRoom(rooms, roomId, ws);
  if (remainingPeers.length === 1) remainingPeers[0].role = 'host';
  rooms.get(roomId).delete(ws);
  const remaining = rooms.get(roomId).size;
  if (remaining === 0) rooms.delete(roomId);
  return { notifyPeers: remainingPeers.length > 0, peers: remaining, room: roomId };
}

function parseMessage(raw) {
  try {
    return JSON.parse(raw.toString());
  } catch {
    return null;
  }
}

const ALLOWED_RELAY_TYPES = new Set([
  'offer',
  'answer',
  'candidate',
  'gesture_caption',
  'isl_caption',
  'speech_caption',
]);

function canRelay(msg) {
  return ALLOWED_RELAY_TYPES.has(msg.type);
}

function normalizeUserId(userId) {
  if (typeof userId !== 'string') return null;
  const clean = userId.trim().toLowerCase().replace(/[^a-z0-9_.]/g, '');
  if (clean.length < 2 || clean.length > 32) return null;
  return clean;
}

function registerInbox(inboxes, ws, userId, inboxOwners = null) {
  const id = normalizeUserId(userId);
  if (!id) return { error: 'Invalid user id' };
  const existingWs = inboxes.get(id);
  if (
    existingWs &&
    existingWs !== ws &&
    existingWs.readyState === 1 &&
    existingWs.authUid &&
    ws.authUid &&
    existingWs.authUid !== ws.authUid
  ) {
    return { error: 'User ID is already active under another account' };
  }
  if (inboxOwners && ws.authUid) {
    const ownerUid = inboxOwners.get(id);
    if (ownerUid && ownerUid !== ws.authUid) {
      return { error: 'User ID belongs to another account' };
    }
    if (!ownerUid && inboxOwners.size >= 5000) {
      const oldest = inboxOwners.keys().next().value;
      if (oldest !== undefined) inboxOwners.delete(oldest);
    }
    inboxOwners.set(id, ws.authUid);
  }
  if (ws.inboxUserId && inboxes.get(ws.inboxUserId) === ws) {
    inboxes.delete(ws.inboxUserId);
  }
  ws.inboxUserId = id;
  inboxes.set(id, ws);
  return { ok: true, userId: id };
}

function recordRoomInvite(roomAccess, roomId, fromUserId, toUserId, creatorUid) {
  const validated = validateRoomId(roomId);
  if (!validated.ok) return { error: validated.message };
  const id = validated.room;
  const fromHandle = normalizeUserId(fromUserId);
  const toHandle = normalizeUserId(toUserId);
  if (!fromHandle || !toHandle) return { error: 'Invalid user id' };

  const existing = roomAccess.get(id);
  if (existing) {
    const authorized =
      (creatorUid && existing.uids.has(creatorUid)) ||
      existing.handles.has(fromHandle);
    if (!authorized) {
      return { error: 'Not authorized for this call room' };
    }
    existing.handles.add(fromHandle);
    existing.handles.add(toHandle);
    if (creatorUid) existing.uids.add(creatorUid);
    return { ok: true, room: id };
  }

  if (roomAccess.size >= 1000) {
    const oldest = roomAccess.keys().next().value;
    if (oldest !== undefined) roomAccess.delete(oldest);
  }
  roomAccess.set(id, {
    handles: new Set([fromHandle, toHandle]),
    uids: new Set(creatorUid ? [creatorUid] : []),
  });
  return { ok: true, room: id };
}

function canJoinRoom(roomAccess, roomId, ws) {
  const validated = validateRoomId(roomId);
  if (!validated.ok) return { error: validated.message };
  const id = validated.room;
  const acl = roomAccess.get(id);
  if (acl) {
    const byUid = ws.authUid && acl.uids.has(ws.authUid);
    const byHandle = ws.inboxUserId && acl.handles.has(ws.inboxUserId);
    if (!byUid && !byHandle) {
      return { error: 'Not authorized for this call room' };
    }
    if (ws.authUid) acl.uids.add(ws.authUid);
    return { ok: true, room: id };
  }
  const pairMatch = /^c-([a-z0-9_]{2,32})-([a-z0-9_]{2,32})$/.exec(id);
  if (pairMatch) {
    const handleKey = ws.inboxUserId ? ws.inboxUserId.replace(/\./g, '_') : null;
    if (!handleKey || (handleKey !== pairMatch[1] && handleKey !== pairMatch[2])) {
      return { error: 'Not authorized for this pair room' };
    }
  }
  return { ok: true, room: id };
}

function unregisterInbox(inboxes, ws) {
  if (ws.inboxUserId && inboxes.get(ws.inboxUserId) === ws) {
    inboxes.delete(ws.inboxUserId);
  }
}

function inboxPeer(inboxes, userId) {
  const id = normalizeUserId(userId);
  if (!id) return null;
  const ws = inboxes.get(id);
  if (!ws || ws.readyState !== 1) return null;
  return ws;
}

function addUserSocket(userSockets, userId, ws) {
  const id = normalizeUserId(userId);
  if (!id) return 0;
  let set = userSockets.get(id);
  if (!set) {
    set = new Set();
    userSockets.set(id, set);
  }
  set.add(ws);
  return set.size;
}

function removeUserSocket(userSockets, inboxes, ws) {
  const id = ws.inboxUserId;
  if (!id) return { userId: null, remaining: 0 };
  const set = userSockets.get(id);
  if (!set) return { userId: id, remaining: 0 };
  set.delete(ws);
  if (set.size === 0) {
    userSockets.delete(id);
    return { userId: id, remaining: 0 };
  }
  // Keep inboxes pointing to a live surviving socket for this user.
  const next = [...set].find((sock) => sock.readyState === 1);
  if (next) {
    inboxes.set(id, next);
  }
  return { userId: id, remaining: set.size };
}

function inboxPeers(userSockets, inboxes, userId) {
  const id = normalizeUserId(userId);
  if (!id) return [];
  const set = userSockets.get(id);
  if (set && set.size > 0) {
    return [...set].filter((ws) => ws.readyState === 1);
  }
  const single = inboxPeer(inboxes, id);
  return single ? [single] : [];
}

function parseUrlList(raw) {
  if (typeof raw !== 'string') return [];
  return raw
    .split(',')
    .map((item) => item.trim())
    .filter(Boolean);
}

function buildIceServersFromEnv(env = process.env) {
  const customStun = [
    ...parseUrlList(env.STUN_URLS),
    ...parseUrlList(env.STUN_URL),
  ];
  const stunUrls =
    customStun.length > 0
      ? [...new Set(customStun)]
      : ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'];

  const servers = [{ urls: stunUrls.length === 1 ? stunUrls[0] : stunUrls }];

  const turnUrls = [
    ...new Set([
      ...parseUrlList(env.TURN_URLS),
      ...parseUrlList(env.TURN_URL),
    ]),
  ];
  if (turnUrls.length > 0) {
    const turn = {
      urls: turnUrls.length === 1 ? turnUrls[0] : turnUrls,
    };
    const username =
      typeof env.TURN_USERNAME === 'string' ? env.TURN_USERNAME.trim() : '';
    const credential =
      typeof env.TURN_CREDENTIAL === 'string' ? env.TURN_CREDENTIAL.trim() : '';
    if (username) turn.username = username;
    if (credential) turn.credential = credential;
    servers.push(turn);
  }
  return servers;
}

module.exports = {
  MAX_PEERS_PER_ROOM,
  validateRoomId,
  peersInRoom,
  handleJoin,
  handleLeave,
  parseMessage,
  canRelay,
  normalizeUserId,
  registerInbox,
  unregisterInbox,
  inboxPeer,
  addUserSocket,
  removeUserSocket,
  inboxPeers,
  recordRoomInvite,
  canJoinRoom,
  buildIceServersFromEnv,
};
