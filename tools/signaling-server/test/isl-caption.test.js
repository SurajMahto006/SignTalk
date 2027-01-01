const test = require('node:test');
const assert = require('node:assert/strict');
const { once } = require('node:events');
const WebSocket = require('ws');
const server = require('../server');
const { signTestFirebaseToken, installTestVerifier } = require('./token-helper');

test('isl_caption rejects unauthenticated senders', { timeout: 5000 }, async (t) => {
  const restoreVerifier = installTestVerifier(server);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'ws://127.0.0.1:' + server.address().port;
  t.after(() => {
    restoreVerifier();
    server.close();
  });

  const ws = new WebSocket(url, { origin: 'http://localhost:8765' });
  await once(ws, 'open');
  const [reply] = await Promise.all([
    once(ws, 'message'),
    Promise.resolve().then(() =>
      ws.send(JSON.stringify({ type: 'isl_caption', text: 'SPOOF', isFinal: true })),
    ),
  ]);
  const parsed = JSON.parse(reply[0].toString());
  assert.equal(parsed.type, 'error');
  assert.match(parsed.message, /auth/i);
  ws.terminate();
});

test('isl_caption relays full SignSence payload scoped to room, deduplicates, orders, rejects empty', { timeout: 5000 }, async (t) => {
  const restoreVerifier = installTestVerifier(server);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'ws://127.0.0.1:' + server.address().port;
  const sockets = [];
  t.after(() => {
    for (const s of sockets) s.terminate();
    restoreVerifier();
    server.close();
  });

  async function join(room, participantId) {
    const ws = new WebSocket(url, { origin: 'http://localhost:8765' });
    sockets.push(ws);
    await once(ws, 'open');
    const msgs = [];
    ws.on('message', (raw) => msgs.push(JSON.parse(raw.toString())));
    ws.send(JSON.stringify({ type: 'auth', token: signTestFirebaseToken(`uid-${participantId}`) }));
    await once(ws, 'message');
    ws.send(JSON.stringify({ type: 'join', room, participantId }));
    await once(ws, 'message');
    return { ws, msgs };
  }

  const a = await join('room-123', 'participant-A');
  const b = await join('room-123', 'participant-B');
  const c = await join('other-room', 'participant-C');
  await new Promise((r) => setTimeout(r, 50));

  a.msgs.length = 0;
  b.msgs.length = 0;
  c.msgs.length = 0;

  // 1. Empty caption must be rejected
  a.ws.send(JSON.stringify({ type: 'isl_caption', text: '   ', word: '', sentence: '' }));

  // 2. Partial prediction (attempts to spoof roomId and participantId)
  a.ws.send(JSON.stringify({
    type: 'isl_caption',
    roomId: 'spoofed-room',
    participantId: 'spoofed-id',
    text: 'HELLO',
    rawLabel: 'HI, HELLO! - WAVING',
    confidence: 0.72,
    timestamp: 1767180000000,
    isFinal: false,
    source: 'signsense',
  }));

  // 3. Finalized prediction seq=1
  a.ws.send(JSON.stringify({
    type: 'isl_caption',
    text: 'HELLO',
    rawLabel: 'HI, HELLO! - WAVING',
    confidence: 0.94,
    timestamp: 1767180000200,
    isFinal: true,
    seq: 1,
    handsDetected: 1,
    source: 'signsense',
  }));

  // 4. Duplicate seq=1 must be dropped
  a.ws.send(JSON.stringify({
    type: 'isl_caption',
    text: 'HELLO',
    confidence: 0.95,
    timestamp: 1767180000300,
    isFinal: true,
    seq: 1,
    source: 'signsense',
  }));

  // 5. Next finalized prediction seq=2
  a.ws.send(JSON.stringify({
    type: 'isl_caption',
    text: 'THANK YOU',
    rawLabel: 'THANK YOU',
    confidence: 0.91,
    timestamp: 1767180001000,
    isFinal: true,
    seq: 2,
    handsDetected: 2,
    source: 'signsense',
  }));

  await new Promise((r) => setTimeout(r, 120));

  // Sender A does NOT receive own echoed captions
  assert.equal(a.msgs.filter((m) => m.type === 'isl_caption').length, 0);
  // Separate room C receives NOTHING
  assert.equal(c.msgs.filter((m) => m.type === 'isl_caption').length, 0);

  // Receiver B receives exactly 3 messages in order with authoritative sender & room
  const rx = b.msgs.filter((m) => m.type === 'isl_caption');
  assert.equal(rx.length, 3);
  assert.equal(rx[0].roomId, 'room-123');
  assert.equal(rx[0].participantId, 'participant-A');
  assert.equal(rx[0].from, 'participant-A');
  assert.equal(rx[0].isFinal, false);
  assert.equal(rx[0].text, 'HELLO');

  assert.equal(rx[1].isFinal, true);
  assert.equal(rx[1].seq, 1);
  assert.equal(rx[1].text, 'HELLO');
  assert.equal(rx[1].rawLabel, 'HI, HELLO! - WAVING');
  assert.equal(rx[1].confidence, 0.94);
  assert.equal(rx[1].handsDetected, 1);
  assert.equal(rx[1].source, 'signsense');

  assert.equal(rx[2].isFinal, true);
  assert.equal(rx[2].seq, 2);
  assert.equal(rx[2].text, 'THANK YOU');
  assert.equal(rx[2].handsDetected, 2);
});
