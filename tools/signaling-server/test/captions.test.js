const test = require('node:test');
const assert = require('node:assert/strict');
const { once, EventEmitter } = require('node:events');
const WebSocket = require('ws');
const server = require('../server');
const { signTestFirebaseToken, installTestVerifier } = require('./token-helper');

test('two callers share interim and final captions without forwarding audio', {timeout: 5000}, async t => {
  const restoreVerifier = installTestVerifier(server);
  const providers = [];
  server.connectGemini = (url, options) => {
    assert.equal(new URL(url).search, '');
    assert.equal(options.headers['x-goog-api-key'], 'fake-key');
    assert.equal(options.followRedirects, false);
    const provider = new EventEmitter();
    provider.sent = [];
    provider.send = raw => provider.sent.push(JSON.parse(raw));
    provider.close = () => { provider.closed = true; };
    provider.reply = msg => provider.emit('message', JSON.stringify(msg));
    providers.push(provider);
    setImmediate(() => {
      provider.emit('open');
      provider.reply({setupComplete: {}});
    });
    return provider;
  };
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'ws://127.0.0.1:' + server.address().port;
  const clients = [];
  t.after(() => {
    for (const client of clients) client.terminate();
    restoreVerifier();
    server.close();
  });
  async function join(id) {
    const client = new WebSocket(url, { origin: 'http://localhost:8765' });
    clients.push(client);
    await once(client, 'open');
    client.messages = [];
    client.on('message', (raw, binary) => {
      assert.equal(binary, false);
      client.messages.push(JSON.parse(raw));
    });
    client.post = msg => client.send(JSON.stringify(msg));
    client.post({type:'auth', token: signTestFirebaseToken(`uid-${id}`)});
    await once(client, 'message');
    client.post({type:'join', room:'demo', participantId:id});
    await once(client,'message');
    return client;
  }
  process.env.GEMINI_API_KEY = '';
  process.env.GEMINI_FREE_TIER_CONFIRMED = 'false';
  const a = await join('a');
  const [b] = await Promise.all([join('b'),once(a,'message')]);
  const start = {type:'caption_start', id:1};
  a.post(start);
  await once(a,'message');
  assert.equal(a.messages.at(-1).state, 'unconfigured');
  process.env.GEMINI_API_KEY = 'fake-key';
  a.post(start);
  await once(a,'message');
  assert.equal(a.messages.at(-1).state, 'unconfirmed');
  assert.equal(providers.length, 0);
  b.close();
  await once(a,'message');
  process.env.GEMINI_FREE_TIER_CONFIRMED = 'true';
  const [c] = await Promise.all([join('c'),once(a,'message')]);
  c.post(start);
  await once(c,'message');
  assert.equal(c.messages.at(-1).state,'ready');
  const g = providers[0];
  assert.equal(g.sent[0].setup.model,'models/gemini-transcribe-live-1');
  c.send(Buffer.alloc(3200, 5));
  c.post({type:'candidate',candidate:{}});
  await once(a,'message');
  assert.equal(g.sent[1].realtimeInput.audio.mimeType,'audio/pcm;rate=16000');
  for (const field of ['interimInputTranscription','inputTranscription']) {
    g.reply({serverContent:{[field]:{text:'Hello'}}});
    await Promise.all([once(a,'message'),once(c,'message')]);
    assert.equal(a.messages.at(-1).text,'Hello');
    assert.equal(a.messages.at(-1).final,field === 'inputTranscription');
    assert.equal(c.messages.at(-1).local,true);
  }
  c.post({type:'caption_stop'});
  c.post({type:'caption_start',id:2});
  await once(c,'message');
  assert.equal(g.closed,true);
  g.reply({serverContent:{inputTranscription:{text:'late'}}});
  providers[1].reply({error:{code:429,message:'sensitive details'}});
  await once(c,'message');
  assert.equal(c.messages.at(-1).state,'quota');
  assert.ok(providers[1].closed);
  assert.equal(providers.length, 2);
  for (const client of clients) {
    assert.doesNotMatch(JSON.stringify(client.messages), /fake-key|sensitive details/);
  }
  c.post({type:'caption_start',id:3});
  await once(c,'message');
  a.close();
  await once(c,'message');
  assert.equal(c.messages.at(-1).type,'peer_left');
  assert.equal(c.messages.at(-1).peers, 0);
  assert.equal(c.messages.at(-1).role, 'host');
  assert.equal(providers[2].closed,true);
  assert.ok(!c.messages.some(msg => msg.text === 'late'));
});
