const { test } = require('node:test');
const assert = require('node:assert/strict');
const room = require('../signaling-room');

test('validateRoomId rejects invalid ids', () => {
  assert.equal(room.validateRoomId('').ok, false);
  assert.equal(room.validateRoomId('a').ok, false);
  assert.equal(room.validateRoomId('bad room').ok, false);
  assert.equal(room.validateRoomId('valid-room_1').ok, true);
});

test('room full after two peers', () => {
  const rooms = new Map();
  const a = { readyState: 1 };
  const b = { readyState: 1 };
  const c = { readyState: 1 };

  const j1 = room.handleJoin(rooms, a, { room: 'demo', participantId: 'p1', role: 'host' });
  assert.equal(j1.error, undefined);
  assert.equal(j1.role, 'host');
  const j2 = room.handleJoin(rooms, b, { room: 'demo', participantId: 'p2', role: 'host' });
  assert.equal(j2.error, undefined);
  assert.equal(j2.role, 'guest');
  const j3 = room.handleJoin(rooms, c, { room: 'demo', participantId: 'p3' });
  assert.match(j3.error, /full/i);
});

test('parseMessage rejects non-JSON', () => {
  assert.equal(room.parseMessage('not json'), null);
});

test('inbox delivers a call only when that person is connected', () => {
  const inboxes = new Map();
  const caller = { readyState: 1 };
  const callee = { readyState: 1 };
  assert.equal(room.registerInbox(inboxes, caller, 'Suraj006').userId, 'suraj006');
  assert.equal(room.registerInbox(inboxes, callee, 'Priya').userId, 'priya');
  assert.equal(room.inboxPeer(inboxes, 'priya'), callee);
  assert.equal(room.inboxPeer(inboxes, 'nobody'), null);
  room.unregisterInbox(inboxes, callee);
  assert.equal(room.inboxPeer(inboxes, 'priya'), null);
});

test('canRelay allows offer answer candidate gesture_caption isl_caption', () => {
  assert.equal(room.canRelay({ type: 'offer' }), true);
  assert.equal(room.canRelay({ type: 'gesture_caption' }), true);
  assert.equal(room.canRelay({ type: 'isl_caption' }), true);
  assert.equal(room.canRelay({ type: 'speech_caption' }), true);
  assert.equal(room.canRelay({ type: 'join' }), false);
});

for (const leaver of ['host', 'guest']) {
  test(`room retains one host when the ${leaver} immediately rejoins`, () => {
    const rooms = new Map();
    const host = { readyState: 1 };
    const guest = { readyState: 1 };
    const join = ws => room.handleJoin(rooms, ws, { room: 'team' });
    join(host);
    join(guest);
    room.handleLeave(rooms, leaver === 'host' ? host : guest);
    assert.equal((leaver === 'host' ? guest : host).role, 'host');
    assert.equal(join({ readyState: 1 }).role, 'guest');
  });
}

test('buildIceServersFromEnv reads runtime TURN/STUN env vars cleanly', () => {
  const defaults = room.buildIceServersFromEnv({});
  assert.equal(defaults.length, 1);
  assert.ok(Array.isArray(defaults[0].urls));

  const withTurn = room.buildIceServersFromEnv({
    STUN_URL: 'stun:stun.example.com:3478',
    TURN_URLS: 'turn:turn1.example.com:3478,turns:turn1.example.com:5349',
    TURN_USERNAME: 'signtalk',
    TURN_CREDENTIAL: 'secret',
  });
  assert.equal(withTurn.length, 2);
  assert.equal(withTurn[0].urls, 'stun:stun.example.com:3478');
  assert.deepEqual(withTurn[1], {
    urls: ['turn:turn1.example.com:3478', 'turns:turn1.example.com:5349'],
    username: 'signtalk',
    credential: 'secret',
  });
});

test('server CallPresence handles register, queued offline chat, invite, and rejects unregistered invite', async (t) => {
  const { once } = require('node:events');
  const WebSocket = require('ws');
  const server = require('../server');
  const {
    signTestFirebaseToken,
    installTestVerifier,
    installTestHandleVerifier,
  } = require('./token-helper');
  const restoreVerifier = installTestVerifier(server);
  const restoreHandles = installTestHandleVerifier(server, {
    alice01: 'uid-alice',
    bob01: 'uid-bob',
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'ws://127.0.0.1:' + server.address().port;
  const sockets = [];
  t.after(() => {
    for (const s of sockets) s.terminate();
    restoreHandles();
    restoreVerifier();
    server.close();
  });

  const alice = new WebSocket(url, { origin: 'http://localhost:8765' });
  sockets.push(alice);
  await once(alice, 'open');
  alice.send(JSON.stringify({ type: 'auth', token: signTestFirebaseToken('uid-alice') }));
  await once(alice, 'message');

  // Unregistered invite must fail cleanly without spoofing
  alice.send(JSON.stringify({ type: 'invite', toUserId: 'bob01', roomId: 'c-alice-bob01' }));
  const [unregReply] = await once(alice, 'message');
  assert.equal(JSON.parse(unregReply).delivered, false);

  alice.send(JSON.stringify({ type: 'register', userId: 'alice01' }));
  const [regA] = await once(alice, 'message');
  assert.equal(JSON.parse(regA).type, 'registered');

  // Offline chat gets queued
  alice.send(JSON.stringify({ type: 'chat', toUserId: 'bob01', fromName: 'Alice', body: 'Hi Bob' }));
  const [chatRes] = await once(alice, 'message');
  assert.equal(JSON.parse(chatRes).queued, true);

  // When Bob registers, queued message flushes
  const bob = new WebSocket(url, { origin: 'http://localhost:8765' });
  sockets.push(bob);
  await once(bob, 'open');
  const bobMsgs = [];
  bob.on('message', (raw) => bobMsgs.push(JSON.parse(raw)));
  bob.send(JSON.stringify({ type: 'auth', token: signTestFirebaseToken('uid-bob') }));
  bob.send(JSON.stringify({ type: 'register', userId: 'bob01' }));
  await new Promise((r) => setTimeout(r, 80));
  assert.ok(bobMsgs.some((m) => m.type === 'registered'));
  assert.ok(bobMsgs.some((m) => m.type === 'chat' && m.fromUserId === 'alice01' && m.body === 'Hi Bob'));

  // Online invite delivers incoming_call
  alice.send(JSON.stringify({ type: 'invite', toUserId: 'bob01', fromName: 'Alice', roomId: 'c-alice01-bob01' }));
  await new Promise((r) => setTimeout(r, 80));
  assert.ok(bobMsgs.some((m) => m.type === 'incoming_call' && m.fromUserId === 'alice01' && m.roomId === 'c-alice01-bob01'));

  // Health endpoint returns structured JSON status
  const http = require('node:http');
  const healthRes = await new Promise((resolve, reject) => {
    http.get('http://127.0.0.1:' + server.address().port + '/healthz', (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => resolve({ status: res.statusCode, body: JSON.parse(Buffer.concat(chunks).toString('utf8')) }));
    }).on('error', reject);
  });
  assert.equal(healthRes.status, 200);
  assert.equal(healthRes.body.status, 'ok');
  assert.equal(typeof healthRes.body.activeRooms, 'number');
});
