const test = require('node:test');
const assert = require('node:assert/strict');
const {once, EventEmitter} = require('node:events');
const WebSocket = require('ws');
const server = require('../server');

test('standalone transcription returns speech without a call room', {timeout: 5000}, async t => {
  process.env.GEMINI_API_KEY = 'test-key';
  process.env.GEMINI_FREE_TIER_CONFIRMED = 'true';
  let provider;
  server.connectGemini = () => {
    provider = new EventEmitter();
    provider.bufferedAmount = 0;
    provider.send = () => {};
    provider.close = () => { provider.closed = true; };
    setImmediate(() => { provider.emit('open'); provider.emit('message', '{"setupComplete":{}}'); });
    return provider;
  };
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const client = new WebSocket(`ws://127.0.0.1:${server.address().port}`, {origin: 'http://localhost:8765'});
  t.after(() => { client.terminate(); server.close(); });
  await once(client, 'open');
  client.send(JSON.stringify({type: 'transcription_start', id: 1}));
  let [message] = await once(client, 'message');
  assert.equal(JSON.parse(message).state, 'ready');
  provider.emit('message', JSON.stringify({serverContent: {inputTranscription: {text: 'Hello'}}}));
  [message] = await once(client, 'message');
  assert.equal(JSON.parse(message).text, 'Hello');
  client.send(JSON.stringify({type: 'transcription_stop'}));
  client.close();
  await once(client, 'close');
  assert.equal(provider.closed, true);
});
