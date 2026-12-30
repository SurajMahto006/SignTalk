const { chromium } = require('playwright-core');
const { once, EventEmitter } = require('node:events');
const assert = require('node:assert/strict');
const server = require('../server');
// Ignore developer credentials. No live API or physical media devices are used.
process.env.GEMINI_API_KEY = 'fake';
process.env.GEMINI_FREE_TIER_CONFIRMED = 'false';
const sessions=[];
server.connectGemini = () => {
  const s = new EventEmitter();
  sessions.push(s);
  s.frames=0;
  s.send = raw => {
    const msg=JSON.parse(raw);
    if(msg.setup) s.emit('message','{"setupComplete":{}}');
    if(msg.realtimeInput?.audio) {
      const frame=Buffer.from(msg.realtimeInput.audio.data,'base64');
      assert.equal(frame.length,3200);
      if(frame.some(x=>x!==0)) s.frames++;
    }
  };
  s.reply=(text,done)=>s.emit('message',JSON.stringify({serverContent:{[done?'inputTranscription':'interimInputTranscription']:{text}}}));
  s.close=()=>s.closed=true;
  setImmediate(()=>s.emit('open'));
  return s;
};
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
async function waitFor(test) {
  for(let n=0;n<100;n++){if(await test())return;await sleep(100);}
  throw Error('Timeout: '+test);
}
async function dump(p){ console.log((await p.locator('body').ariaSnapshot()).slice(0,1200)); }
async function click(p,keyword){
  const label=p.getByRole('button',{name:keyword}).first();
  await label.click({timeout:15000});
}
let browser;
async function run(){
 server.listen(8765,'127.0.0.1');
 await once(server,'listening');
 browser=await chromium.launch({channel:'chrome',headless:true,args:['--use-fake-device-for-media-stream','--use-fake-ui-for-media-stream','--autoplay-policy=no-user-gesture-required','--mute-audio']});
 async function caller(host) {
   const page=await browser.newPage({viewport:{width:440,height:880}});
   await page.addInitScript(() => {
     // Give each caller independent media tracks, including after a rejoin.
     navigator.mediaDevices.getUserMedia = async constraints => {
       const stream = new MediaStream();
       if (constraints.video) {
         const canvas = document.createElement('canvas');
         canvas.width = 320;
         canvas.height = 240;
         const ctx = canvas.getContext('2d');
         const draw = () => {
           ctx.fillStyle = Math.floor(performance.now() / 200) % 2 ? 'blue' : 'green';
           ctx.fillRect(0, 0, canvas.width, canvas.height);
         };
         draw();
         const video = canvas.captureStream(10).getVideoTracks()[0];
         stream.addTrack(video);
         const timer = setInterval(() => {
           if (video.readyState === 'ended') clearInterval(timer);
           else draw();
         }, 100);
       }
       if (constraints.audio) {
         const context = new AudioContext();
         const oscillator = context.createOscillator();
         const output = context.createMediaStreamDestination();
         oscillator.connect(output);
         oscillator.start();
         await context.resume();
         stream.addTrack(output.stream.getAudioTracks()[0]);
       }
       return stream;
     };
     const PeerConnection = window.RTCPeerConnection;
     window.RTCPeerConnection = class extends PeerConnection {
       constructor(...args) {
         super(...args);
         window.testPeerConnection = this;
       }
     };
     class FakeRecognition {
       start() {
         this.onstart?.({});
         this.timer = setTimeout(() => {
           const alternative = {transcript:'Browser fallback test', confidence:0.99};
           const result = {length:1, item:() => alternative};
           this.onresult?.({results:{length:1, item:() => result}});
         }, 500);
       }
       stop() { clearTimeout(this.timer); this.onend?.({}); }
       abort() { this.stop(); }
     }
     window.webkitSpeechRecognition = FakeRecognition;
   });
   page.setDefaultTimeout(12000);
   page.on('pageerror',e=>console.log('pageerror',e.message.slice(0,200)));
   page.on('console',m=>{if(m.type()==='error' && !m.text().includes('Failed to load resource'))console.log(m.text().slice(0,150))});
   await page.route('**/*',route=>{
      const url=new URL(route.request().url());
      if(url.hostname==='127.0.0.1'||url.hostname==='www.gstatic.com')return route.continue();
      return route.abort();
   });
   await page.goto('http://127.0.0.1:8765');
   await page.locator('flt-semantics-placeholder').evaluate(e=>e.click());
   await page.getByRole('button',{name:/Fill Demo Account/}).waitFor();
   await click(page,/Fill Demo Account/);
   await click(page,/Sign In to SignTalk/);
   await click(page,/Conversations/);
   await click(page,/Video Call/i);
   await click(page,host?/Host call/:/Join call/);
   return page;
 }
 const a=await caller(true),b=await caller(false);
 await click(a,/Share CC/);
 await click(a,/^Gemini/i);
 await waitFor(async()=> (await a.locator('body').ariaSnapshot()).includes('confirm the Gemini Free Tier'));
 assert.equal(sessions.length,0);
 process.env.GEMINI_FREE_TIER_CONFIRMED = 'true';
 await click(a,/Share CC/);
 await click(a,/^Gemini/i);
 await waitFor(()=>sessions[0]?.frames>=3);
 sessions[0].reply('Please wait',false);
 await waitFor(async()=> (await b.locator('body').ariaSnapshot()).includes('Please wait'));
 sessions[0].reply('Please wait here',true);
 await waitFor(async()=> (await b.locator('body').ariaSnapshot()).includes('Please wait here'));

 await click(b,/Share CC/);
 await click(b,/^Gemini/i);
 await waitFor(()=>sessions[1]?.frames>=3);
 sessions[1].reply('On my way',true);
 await waitFor(async()=> (await a.locator('body').ariaSnapshot()).includes('On my way'));
 await click(a,/^Mute/);
 await waitFor(()=>sessions[0]?.closed);
 assert.ok(!sessions[1].closed);
 await click(b,/Stop CC/);
 await waitFor(()=>sessions[1]?.closed);
 await click(a,/^Unmute/);
 await click(a,/Share CC/);
 await click(a,/^Browser/i);
 await waitFor(async()=> (await b.locator('body').ariaSnapshot()).includes('Browser fallback test'));
 console.log('Browser fallback caption received by call partner');
 await click(a,/^Mute/);
 await waitFor(async()=> (await a.locator('body').ariaSnapshot()).includes('Share CC'));
 await click(b,/Share CC/);
 await click(b,/^Gemini/i);
 await waitFor(()=>sessions[2]?.frames>=3);
 await click(a,/^End/);
 await waitFor(()=>sessions[2].closed);
 await click(a,/Video Call/i);
 await click(a,/Host call/);
 const rejoined=a;
 for (const page of [b, rejoined]) {
   await waitFor(() => page.evaluate(async () => {
     const pc = window.testPeerConnection;
     if (!pc || pc.connectionState !== 'connected') return false;
     const received = new Set();
     for (const report of (await pc.getStats()).values()) {
       if (report.type === 'inbound-rtp' && report.bytesReceived > 0) received.add(report.kind);
     }
     return received.has('audio') && received.has('video');
   }));
 }
 await waitFor(()=>sessions[3]?.frames>=3);
 sessions[3].reply('Connected again',true);
 await waitFor(async()=> (await rejoined.locator('body').ariaSnapshot()).includes('Connected again'));
 await click(rejoined,/Share CC/);
 await click(rejoined,/^Browser/i);
 await waitFor(async()=> (await b.locator('body').ariaSnapshot()).includes('Browser fallback test'));
 await click(b,/^End/);
 console.log('Host rejoined: both callers received audio, video and captions using synthetic devices and simulated Gemini.');
}
run().catch(async e=>{ console.log(e.message); process.exitCode=1;
 for(const ctx of browser?.contexts()||[])for(const p of ctx.pages())await dump(p);
 }).finally(async () => {
  server.close();
  server.closeAllConnections();
  await browser?.close();
  process.exit(process.exitCode || 0);
});
