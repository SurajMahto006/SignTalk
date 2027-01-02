const { test } = require('node:test');
const assert = require('node:assert/strict');
const { once } = require('node:events');
const WebSocket = require('ws');
const server = require('../server');
const {
  signTestFirebaseToken,
  installTestVerifier,
  installTestHandleVerifier,
} = require('./token-helper');

test('signaling server enforces block_sync, privacy_sync, and invite rate limiting', async (t) => {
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
  const bob = new WebSocket(url, { origin: 'http://localhost:8765' });
  sockets.push(alice, bob);
  await Promise.all([once(alice, 'open'), once(bob, 'open')]);

  const aliceMsgs = [];
  const bobMsgs = [];
  alice.on('message', (raw) => aliceMsgs.push(JSON.parse(raw)));
  bob.on('message', (raw) => bobMsgs.push(JSON.parse(raw)));

  alice.send(JSON.stringify({ type: 'auth', token: signTestFirebaseToken('uid-alice') }));
  bob.send(JSON.stringify({ type: 'auth', token: signTestFirebaseToken('uid-bob') }));
  await new Promise((r) => setTimeout(r, 40));
  alice.send(JSON.stringify({ type: 'register', userId: 'alice01' }));
  bob.send(JSON.stringify({ type: 'register', userId: 'bob01' }));
  await new Promise((r) => setTimeout(r, 50));

  // Alice hides online & last seen
  alice.send(JSON.stringify({ type: 'privacy_sync', shareOnline: false, shareLastSeen: false }));
  await new Promise((r) => setTimeout(r, 40));
  bob.send(JSON.stringify({ type: 'presence_query', userIds: ['alice01'] }));
  await new Promise((r) => setTimeout(r, 40));
  const snap = bobMsgs.find((m) => m.type === 'presence_snapshot');
  assert.ok(snap);
  assert.equal(snap.users.alice01.online, false);
  assert.equal(snap.users.alice01.lastSeen, null);

  // Alice blocks Bob -> Bob cannot invite or chat Alice over WebSocket directly
  alice.send(JSON.stringify({ type: 'block_sync', blockedUserIds: ['bob01'] }));
  await new Promise((r) => setTimeout(r, 40));
  bob.send(JSON.stringify({ type: 'invite', toUserId: 'alice01', roomId: 'call-blocked-123456' }));
  bob.send(JSON.stringify({ type: 'chat', toUserId: 'alice01', body: 'Blocked attempt' }));
  await new Promise((r) => setTimeout(r, 50));

  const invRes = bobMsgs.find((m) => m.type === 'invite_result');
  const chatRes = bobMsgs.find((m) => m.type === 'chat_result');
  assert.equal(invRes.delivered, false);
  assert.equal(invRes.reason, 'blocked');
  assert.equal(chatRes.delivered, false);
  assert.equal(chatRes.error, 'Blocked user');
  assert.equal(aliceMsgs.some((m) => m.type === 'incoming_call'), false);
  assert.equal(aliceMsgs.some((m) => m.type === 'chat'), false);

  // Unblocking allows subsequent invite up to rate limit, then throttles >6/min
  alice.send(JSON.stringify({ type: 'block_sync', blockedUserIds: [] }));
  await new Promise((r) => setTimeout(r, 40));
  for (let i = 0; i < 7; i++) {
    bob.send(JSON.stringify({ type: 'invite', toUserId: 'alice01', roomId: `call-rl-${i}-12345` }));
  }
  await new Promise((r) => setTimeout(r, 80));
  const rateLimited = bobMsgs.filter((m) => m.type === 'invite_result' && m.reason === 'rate_limited');
  assert.ok(rateLimited.length >= 1);
});
