// Sends generated, non-sensitive speech for a live provider check.
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const {once} = require('node:events');
const WebSocket = require('ws');
const server = require('../server');

async function main() {
  const wav = fs.readFileSync(path.join(os.tmpdir(), 'signtalk-speech-test.wav'));
  let rate, channels, bits, samples;
  for (let pos = 12; pos + 8 <= wav.length;) {
    const tag = wav.toString('ascii', pos, pos + 4), size = wav.readUInt32LE(pos + 4);
    if (tag === 'fmt ') { channels = wav.readUInt16LE(pos + 10); rate = wav.readUInt32LE(pos + 12); bits = wav.readUInt16LE(pos + 22); }
    if (tag === 'data') { samples = wav.subarray(pos + 8, pos + 8 + size); break; }
    pos += 8 + size + (size & 1);
  }
  if (!samples || bits !== 16 || !rate || !channels) throw Error('Unsupported test WAV');
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const client = new WebSocket(`ws://127.0.0.1:${server.address().port}`, {origin:'http://localhost:8765'});
  const timeout = setTimeout(() => { console.log('Live test timed out'); client.terminate(); server.close(); process.exitCode=1; }, 30000);
  client.on('message', raw => {
    const msg = JSON.parse(raw);
    if (msg.type === 'transcription_status') {
      console.log('Gemini status:', msg.state);
      if (msg.state !== 'ready') { cleanup(); process.exitCode=1; return; }
      let index=0;
      const count = Math.floor(samples.length / (channels * 2) * 16000 / rate);
      const timer = setInterval(() => {
        if (index > count + 16000) { clearInterval(timer); return; }
        const out = Buffer.alloc(3200);
        for (let i=0; i<1600; i++, index++) {
          const src = Math.floor(index * rate / 16000);
          if (src < samples.length / (channels * 2)) out.writeInt16LE(samples.readInt16LE(src * channels * 2), i*2);
        }
        if (client.readyState === WebSocket.OPEN) client.send(out);
        else clearInterval(timer);
      }, 100);
    }
    if (msg.type === 'transcription_result') {
      console.log(msg.final ? 'Final test transcript:' : 'Interim test transcript:', msg.text);
      if (msg.final && /test|caption/i.test(msg.text)) cleanup();
    }
  });
  function cleanup() { clearTimeout(timeout); client.close(); server.close(); }
  await once(client,'open');
  client.send(JSON.stringify({type:'transcription_start', id:1}));
}
main().catch(() => { console.error('Could not run live Gemini test'); process.exitCode=1; });
