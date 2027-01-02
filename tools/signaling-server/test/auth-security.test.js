const test = require('node:test');
const assert = require('node:assert/strict');
const { once } = require('node:events');
const WebSocket = require('ws');
const server = require('../server');
const { verifyFirebaseIdToken, verifyHandleOwnership } = require('../auth');
const {
  publicKey,
  signTestFirebaseToken,
  installTestVerifier,
  installTestHandleVerifier,
} = require('./token-helper');

test('verifyFirebaseIdToken validates RS256 signatures and rejects invalid claims', async () => {
  const opts = {
    projectId: 'signtalk-bcdf6',
    getPublicKeys: async () => ({ 'test-kid-1': publicKey }),
  };

  const valid = signTestFirebaseToken('uid-alice');
  const ok = await verifyFirebaseIdToken(valid, opts);
  assert.equal(ok.ok, true);
  assert.equal(ok.uid, 'uid-alice');

  const expired = signTestFirebaseToken('uid-alice', {
    payload: { exp: Math.floor(Date.now() / 1000) - 60 },
  });
  assert.equal((await verifyFirebaseIdToken(expired, opts)).ok, false);

  const wrongAud = signTestFirebaseToken('uid-alice', {
    payload: { aud: 'other-project' },
  });
  assert.equal((await verifyFirebaseIdToken(wrongAud, opts)).ok, false);

  const wrongIss = signTestFirebaseToken('uid-alice', {
    payload: { iss: 'https://evil.example/signtalk-bcdf6' },
  });
  assert.equal((await verifyFirebaseIdToken(wrongIss, opts)).ok, false);

  const tampered = valid.slice(0, -4) + 'AAAA';
  assert.equal((await verifyFirebaseIdToken(tampered, opts)).ok, false);

  assert.equal((await verifyFirebaseIdToken('not-a-jwt', opts)).ok, false);
});

test('verifyHandleOwnership binds handles persistently and fails closed', async () => {
  assert.equal(
    (await verifyHandleOwnership({
      handle: 'alice.01',
      uid: 'uid-a',
      idToken: 'tok',
      fetchHandleDoc: async () => ({
        status: 200,
        body: { fields: { uid: { stringValue: 'uid-a' } } },
      }),
    })).ok,
    true,
  );

  assert.equal(
    (await verifyHandleOwnership({
      handle: 'alice.01',
      uid: 'uid-b',
      idToken: 'tok',
      fetchHandleDoc: async () => ({ status: 403, body: null }),
    })).ok,
    false,
  );

  assert.equal(
    (await verifyHandleOwnership({
      handle: 'unclaimed',
      uid: 'uid-b',
      idToken: 'tok',
      email: 'b@example.com',
      fetchHandleDoc: async () => ({ status: 404, body: null }),
    })).ok,
    false,
  );

  assert.equal(
    (await verifyHandleOwnership({
      handle: 'legacyuser',
      uid: 'uid-legacy',
      idToken: 'tok',
      email: 'legacyuser@signtalk.app',
      fetchHandleDoc: async () => ({ status: 404, body: null }),
    })).ok,
    true,
  );

  assert.equal(
    (await verifyHandleOwnership({
      handle: 'alice.01',
      uid: 'uid-a',
      idToken: 'tok',
      fetchHandleDoc: async () => {
        throw new Error('network down');
      },
    })).ok,
    false,
  );
});

test('signaling rejects unauthenticated/query-token requests, enforces persistent handle ownership and room ACLs', async (t) => {
  const restoreToken = installTestVerifier(server);
  const restoreHandles = installTestHandleVerifier(server, {
    'alice.sec': 'uid-alice-sec',
    bobsec: 'uid-bob-sec',
    evesec: 'uid-eve-sec',
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'ws://127.0.0.1:' + server.address().port;
  const sockets = [];
  t.after(() => {
    for (const s of sockets) s.terminate();
    restoreHandles();
    restoreToken();
    server.close();
  });

  // 1. Token in URL query string is rejected
  const queryTokenWs = new WebSocket(`${url}/?token=${signTestFirebaseToken('uid-alice-sec')}`, {
    origin: 'http://localhost:8765',
  });
  sockets.push(queryTokenWs);
  const queryMsgP = once(queryTokenWs, 'message');
  const queryCloseP = once(queryTokenWs, 'close');
  const [[queryErr], [queryClose]] = await Promise.all([queryMsgP, queryCloseP]);
  assert.match(JSON.parse(queryErr).message, /query strings/i);
  assert.equal(queryClose, 4001);

  // 2. Unauthenticated client trying to register is rejected & closed (4001)
  const unauth = new WebSocket(url, { origin: 'http://localhost:8765' });
  sockets.push(unauth);
  await once(unauth, 'open');
  const unauthMsgP = once(unauth, 'message');
  const unauthCloseP = once(unauth, 'close');
  unauth.send(JSON.stringify({ type: 'register', userId: 'victim01' }));
  const [[errRaw], [closeCode]] = await Promise.all([unauthMsgP, unauthCloseP]);
  assert.equal(JSON.parse(errRaw).type, 'error');
  assert.match(JSON.parse(errRaw).message, /Authentication required/i);
  assert.equal(closeCode, 4001);

  // 3. Invalid JWT is rejected with 4001
  const badAuth = new WebSocket(url, { origin: 'http://localhost:8765' });
  sockets.push(badAuth);
  await once(badAuth, 'open');
  const badMsgP = once(badAuth, 'message');
  const badCloseP = once(badAuth, 'close');
  badAuth.send(JSON.stringify({ type: 'auth', token: 'invalid.jwt.token' }));
  const [[badErr], [badClose]] = await Promise.all([badMsgP, badCloseP]);
  assert.equal(JSON.parse(badErr).type, 'error');
  assert.equal(badClose, 4001);

  async function connectAuthed(uid) {
    const ws = new WebSocket(url, { origin: 'http://localhost:8765' });
    sockets.push(ws);
    await once(ws, 'open');
    ws.msgs = [];
    ws.on('message', (raw) => ws.msgs.push(JSON.parse(raw)));
    ws.send(JSON.stringify({ type: 'auth', token: signTestFirebaseToken(uid) }));
    await new Promise((r) => setTimeout(r, 40));
    assert.ok(ws.msgs.some((m) => m.type === 'authenticated' && m.uid === uid));
    return ws;
  }

  const alice = await connectAuthed('uid-alice-sec');
  const bob = await connectAuthed('uid-bob-sec');
  const eve = await connectAuthed('uid-eve-sec');

  // 4. Eve cannot claim Alice's persistent handle even BEFORE Alice connects, or an unclaimed handle
  eve.send(JSON.stringify({ type: 'register', userId: 'alice.sec' }));
  eve.send(JSON.stringify({ type: 'register', userId: 'arbitrary_handle' }));
  await new Promise((r) => setTimeout(r, 50));
  assert.equal(eve.msgs.some((m) => m.type === 'registered'), false);
  assert.ok(eve.msgs.some((m) => m.type === 'error' && /another account/i.test(m.message)));

  // Alice and Bob register their verified handles (including dot handle)
  alice.send(JSON.stringify({ type: 'register', userId: 'alice.sec' }));
  bob.send(JSON.stringify({ type: 'register', userId: 'bobsec' }));
  await new Promise((r) => setTimeout(r, 50));
  assert.ok(alice.msgs.some((m) => m.type === 'registered' && m.userId === 'alice.sec'));

  // 5. Eve cannot send chat before registering a handle
  eve.send(JSON.stringify({ type: 'chat', toUserId: 'bobsec', body: 'Spoof' }));
  await new Promise((r) => setTimeout(r, 40));
  assert.ok(eve.msgs.some((m) => m.type === 'chat_result' && m.delivered === false && m.queued === false));
  assert.equal(bob.msgs.some((m) => m.type === 'chat' && m.body === 'Spoof'), false);

  eve.send(JSON.stringify({ type: 'register', userId: 'evesec' }));
  await new Promise((r) => setTimeout(r, 40));

  // 6. Alice invites Bob to a private room; Eve cannot join that room or pair room
  alice.send(JSON.stringify({ type: 'invite', toUserId: 'bobsec', roomId: 'call-secret-room-1' }));
  await new Promise((r) => setTimeout(r, 40));

  eve.send(JSON.stringify({ type: 'join', room: 'call-secret-room-1', participantId: 'fake' }));
  eve.send(JSON.stringify({ type: 'join', room: 'c-alice_sec-bobsec', participantId: 'fake' }));
  await new Promise((r) => setTimeout(r, 40));
  assert.ok(eve.msgs.some((m) => m.type === 'error' && /Not authorized/i.test(m.message)));
  assert.equal(eve.msgs.some((m) => m.type === 'joined'), false);

  // 7. Bob joins authorized room and receives Alice's offer stamped with Alice's server participantId
  alice.send(JSON.stringify({ type: 'join', room: 'call-secret-room-1', participantId: 'p-alice' }));
  bob.send(JSON.stringify({ type: 'join', room: 'call-secret-room-1', participantId: 'p-bob' }));
  await new Promise((r) => setTimeout(r, 50));
  alice.send(JSON.stringify({ type: 'offer', sdp: { type: 'offer', sdp: 'v=0' }, from: 'spoofed-id' }));
  await new Promise((r) => setTimeout(r, 50));
  const relayed = bob.msgs.find((m) => m.type === 'offer');
  assert.ok(relayed);
  assert.equal(relayed.from, 'p-alice');

  // Close prior active invite cleanly before step 8's cancel lifecycle check
  alice.send(JSON.stringify({ type: 'call_cancel', toUserId: 'bobsec', roomId: 'call-secret-room-1' }));
  await new Promise((r) => setTimeout(r, 30));

  // 8. Presence subscription, multi-tab survival, offline broadcast, and call_cancel
  alice.send(JSON.stringify({ type: 'presence_subscribe', userIds: ['bobsec'] }));
  await new Promise((r) => setTimeout(r, 40));
  const snap = alice.msgs.find((m) => m.type === 'presence_snapshot');
  assert.ok(snap);
  assert.equal(snap.users.bobsec.online, true);

  // Second tab for Bob joins and leaves; Bob stays online because tab 1 is open
  const bobTab2 = await connectAuthed('uid-bob-sec');
  bobTab2.send(JSON.stringify({ type: 'register', userId: 'bobsec' }));
  await new Promise((r) => setTimeout(r, 40));
  bobTab2.terminate();
  await new Promise((r) => setTimeout(r, 40));
  assert.equal(alice.msgs.some((m) => m.type === 'presence' && m.userId === 'bobsec' && m.online === false), false);

  // Alice invites Bob with photo & cancels before answer
  alice.send(JSON.stringify({
    type: 'invite',
    toUserId: 'bobsec',
    fromName: 'Alice',
    fromPhotoUrl: 'https://example.com/a.jpg',
    audioOnly: false,
    roomId: 'call-cancel-room',
  }));
  await new Promise((r) => setTimeout(r, 40));
  const incoming = bob.msgs.find((m) => m.roomId === 'call-cancel-room' && m.type === 'incoming_call');
  assert.ok(incoming);
  assert.equal(incoming.fromPhotoUrl, 'https://example.com/a.jpg');
  alice.send(JSON.stringify({ type: 'call_cancel', toUserId: 'bobsec', roomId: 'call-cancel-room' }));
  await new Promise((r) => setTimeout(r, 40));
  assert.ok(bob.msgs.some((m) => m.type === 'call_cancelled' && m.roomId === 'call-cancel-room'));

  // Closing Bob's last socket marks Bob offline immediately
  bob.terminate();
  await new Promise((r) => setTimeout(r, 40));
  assert.ok(alice.msgs.some((m) => m.type === 'presence' && m.userId === 'bobsec' && m.online === false));
});
