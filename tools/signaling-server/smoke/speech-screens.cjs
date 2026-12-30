const {chromium} = require('playwright-core');
const {once, EventEmitter} = require('node:events');
const assert = require('node:assert/strict');
const server = require('../server');
process.env.GEMINI_API_KEY = 'test-key';
process.env.GEMINI_FREE_TIER_CONFIRMED = 'true';
const sessions = [];
server.connectGemini = () => {
  const socket = new EventEmitter();
  sessions.push(socket);
  socket.bufferedAmount = 0;
  socket.frames = 0;
  socket.send = raw => {
    const event = JSON.parse(raw);
    if (event.setup) setImmediate(() => socket.emit('message', '{"setupComplete":{}}'));
    if (event.realtimeInput?.audio) socket.frames++;
  };
  socket.close = () => { socket.closed = true; };
  socket.reply = (text, final = false) => socket.emit('message', JSON.stringify({serverContent:{[final ? 'inputTranscription' : 'interimInputTranscription']:{text}}}));
  setImmediate(() => socket.emit('open'));
  return socket;
};
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
async function until(fn) { for (let i=0;i<150;i++) { if (await fn()) return; await delay(100); } throw Error('Test timed out'); }
async function click(page, name) { await page.getByRole('button', {name}).first().click({timeout:15000}); }
let browser;
async function main() {
  server.listen(8765,'127.0.0.1'); await once(server,'listening');
  browser = await chromium.launch({channel:'chrome',headless:true,args:['--use-fake-device-for-media-stream','--use-fake-ui-for-media-stream','--autoplay-policy=no-user-gesture-required','--mute-audio']});
  const page = await browser.newPage({viewport:{width:440,height:900}});
  await page.addInitScript(() => {
    const devices = navigator.mediaDevices;
    const getMedia = devices.getUserMedia.bind(devices);
    devices.getUserMedia = async constraints => {
      if (constraints.video) throw new DOMException('Camera denied', 'NotAllowedError');
      const stream = await getMedia(constraints);
      window.testMicrophone = stream.getAudioTracks()[0];
      return stream;
    };
    const NativeSocket = window.WebSocket;
    window.WebSocket = class extends NativeSocket {
      constructor(url, protocols) {
        super(window.simulateOffline ? 'ws://127.0.0.1:1' : url, protocols);
      }
    };
    class FakeRecognition {
      start() {
        window.fakeSpeechStarts = (window.fakeSpeechStarts || 0) + 1;
        this.onstart?.({});
        this.timer = setTimeout(() => {
          const alt = {transcript:'Browser speech test', confidence:0.99};
          this.onresult?.({results:{length:1, item:() => ({length:1, item:() => alt})}});
        }, 500);
      }
      stop() { window.fakeSpeechStops = (window.fakeSpeechStops || 0) + 1; clearTimeout(this.timer); this.onend?.({}); }
      abort() { this.stop(); }
    }
    window.webkitSpeechRecognition = FakeRecognition;
  });
  page.setDefaultTimeout(15000);
  page.on('pageerror', e => console.log('Page error:',e.message));
  await page.route('**/*', route => {
    const host = new URL(route.request().url()).hostname;
    if (host === '127.0.0.1' || host === 'www.gstatic.com') return route.continue();
    return route.abort();
  });
  await page.goto('http://127.0.0.1:8765');
  await page.locator('flt-semantics-placeholder').evaluate(e => e.click());
  await click(page,/Fill Demo Account/); await click(page,/Sign In to SignTalk/);
  await click(page,/Speech to Text/i);
  await until(() => sessions[0]?.frames > 3);
  assert.match(await page.locator('body').ariaSnapshot(), /Camera unavailable/);
  await click(page,/Pause captions/);
  await until(() => sessions[0].closed);
  assert.equal(await page.evaluate(() => window.testMicrophone.readyState), 'ended');
  await click(page,/Resume captions/);
  await until(() => sessions[1]?.frames > 3);
  sessions.shift();
  sessions[0].reply('Hello from the home screen');
  await until(async () => (await page.locator('body').ariaSnapshot()).includes('Hello from the home screen'));
  console.log('Home Gemini partial caption displayed');
  sessions[0].reply('Hello from the home screen', true);
  sessions[0].emit('message', JSON.stringify({error:{code:503}}));
  await until(async () => (await page.locator('body').ariaSnapshot()).includes('Browser speech test'));
  assert.equal(sessions[0].closed, true);
  assert.match(await page.locator('body').ariaSnapshot(), /browser recognition/i);
  console.log('Gemini connection failure switched automatically to browser');
  await click(page,/Pause captions/);
  await until(() => page.evaluate(() => window.fakeSpeechStops > 0));
  const startsAfterPause = await page.evaluate(() => window.fakeSpeechStarts);
  await delay(1000);
  assert.equal(await page.evaluate(() => window.fakeSpeechStarts), startsAfterPause);
  console.log('Home pause stopped browser recognition');
  await click(page,/Conversations/i);
  await click(page,/^Speak$/);
  await page.getByRole('textbox').first().fill('');
  await page.getByRole('textbox').first().press('Enter');
  await until(() => sessions[1]?.frames > 3);
  console.log('Conversation audio frames reached provider');
  sessions[1].reply('Meeting at college', true);
  await delay(500);
  await page.getByRole('textbox').first().press('Enter');
  await until(() => sessions[1]?.closed);
  await until(async () => (await page.locator('body').ariaSnapshot()).includes('Meeting at college'));
  console.log('Conversation Gemini dictation displayed');
  console.log('Sending message stopped microphone session');
  await page.getByRole('textbox').first().fill('');
  await page.getByRole('textbox').first().press('Enter');
  await until(() => sessions[2]?.frames > 3);
  sessions[2].emit('message', JSON.stringify({error:{code:503}}));
  await until(() => page.evaluate(() => window.fakeSpeechStarts >= 2));
  await delay(800);
  await page.getByRole('textbox').first().press('Enter');
  await until(async () => (await page.locator('body').ariaSnapshot()).includes('Spoken Text Browser speech test'));
  console.log('Conversation browser fallback text sent');
  await page.evaluate(() => { window.simulateOffline = true; });
  await click(page,/^Home$/);
  await click(page,/Speech to Text/i);
  await until(async () => (await page.locator('body').ariaSnapshot()).includes('Browser speech test'));
  console.log('Initial connection failure switched automatically to browser');
  await click(page,/Pause captions/);
  await page.evaluate(() => { window.simulateOffline = false; });
  await click(page,/^Home$/);
  await click(page,/Speech to Text/i);
  await until(() => sessions[3]?.frames > 3);
  console.log('A new session tries Gemini again');
  await click(page,/Pause captions/);
}
main().catch(async e => { console.log('Failure:',e.message); process.exitCode=1; if(browser) for(const context of browser.contexts()) for(const p of context.pages()) console.log((await p.locator('body').ariaSnapshot()).slice(0,2500)); })
  .finally(async () => { await browser?.close(); server.closeAllConnections(); server.close(); process.exit(process.exitCode || 0); });
