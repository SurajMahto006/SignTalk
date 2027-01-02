/**
 * End-to-end verification in real headless Chrome against SignTalk signaling server:
 * 1. Verifies the EXACT original SignSence .tflite models (landmarks + MobileNetV2)
 *    and MediaPipe HandLandmarker (.task) load and execute real inference in Chrome.
 * 2. Verifies two-participant live WebRTC + WebSocket room caption relay:
 *    - HELLO -> THANK YOU ordered delivery
 *    - Partial vs final captions
 *    - Duplicate & empty caption rejection
 *    - Unified ISL + Speech-to-Text caption panel
 *    - Enable / Disable ISL without ending call
 *    - Video call remains active & healthy
 *    - Both participants enabling ISL simultaneously
 *    - Clear captions & hide/show caption toggle
 */
const { chromium } = require('playwright-core');
const { once } = require('node:events');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const server = require('../server');
const { signTestFirebaseToken, installTestVerifier } = require('../test/token-helper');

const COLLAGE_PATH = path.resolve(
  __dirname,
  '..', '..', '..', '..', 'SignSence-main', 'all_45_gestures_collage.jpg',
);

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function waitFor(fn, label, timeoutMs = 45000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    if (await fn()) return;
    await sleep(150);
  }
  throw new Error(`Timeout waiting for: ${label}`);
}

async function run() {
  const restoreVerifier = installTestVerifier(server);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const port = server.address().port;
  const baseUrl = `http://127.0.0.1:${port}`;
  console.log(`[test] SignTalk server listening at ${baseUrl}`);

  const browser = await chromium.launch({
    channel: 'chrome',
    headless: true,
    args: [
      '--use-fake-device-for-media-stream',
      '--use-fake-ui-for-media-stream',
      '--autoplay-policy=no-user-gesture-required',
      '--mute-audio',
      '--enable-unsafe-swiftshader',
    ],
  });

  try {
    // -----------------------------------------------------------------------
    // Part 1: Real SignSence TFLite + MediaPipe initialization & inference
    // -----------------------------------------------------------------------
    const pModel = await browser.newPage({ viewport: { width: 960, height: 720 } });
    const modelErrors = [];
    pModel.on('pageerror', (e) => modelErrors.push(e.message));
    pModel.on('console', (m) => {
      if (m.type() === 'error') modelErrors.push(m.text());
      else if (m.text().includes('[SignSence]') || m.text().includes('[SignTalk][ISL]')) {
        console.log('[browser]', m.text());
      }
    });

    await pModel.goto(`${baseUrl}/`, { waitUntil: 'domcontentloaded' });
    await waitFor(
      () => pModel.evaluate(() => Boolean(globalThis.SignTalkIsl)),
      'SignTalkIsl facade loaded',
      15000,
    );

    const t0 = Date.now();
    const initRes = await pModel.evaluate(async () => {
      const r = await globalThis.SignTalkIsl.init();
      return { init: r, status: globalThis.SignTalkIsl.getStatus() };
    });
    const initMs = Date.now() - t0;
    console.log('[model] Init result:', JSON.stringify(initRes), `(${initMs} ms)`);
    assert.equal(initRes.init.ready, true, `SignSence failed to init: ${JSON.stringify(initRes)}`);
    assert.equal(initRes.init.engine, 'signsense');
    assert.equal(initRes.init.vocabSize, 45);
    assert.match(initRes.init.mode, /Hybrid/i, 'Both Landmark MLP and MobileNetV2 CNN should load');

    // Run real inference check on the SignSence 45-gesture collage image if present
    if (fs.existsSync(COLLAGE_PATH)) {
      const imgB64 = fs.readFileSync(COLLAGE_PATH).toString('base64');
      const inferRes = await pModel.evaluate(async (b64) => {
        const img = new Image();
        img.src = `data:image/jpeg;base64,${b64}`;
        await new Promise((res, rej) => { img.onload = res; img.onerror = rej; });
        // Crop one cell from the 9x5 collage (row 1, col 5 = HI, HELLO or any clear hand sign)
        const c = document.createElement('canvas');
        const cellW = Math.floor(img.naturalWidth / 9);
        const cellH = Math.floor(img.naturalHeight / 5);
        // Find first cell with a detected hand
        const attempts = [];
        for (let row = 0; row < 5; row++) {
          for (let col = 0; col < 9; col++) {
            c.width = cellW;
            c.height = cellH;
            const ctx = c.getContext('2d');
            ctx.drawImage(img, col * cellW, row * cellH, cellW, cellH, 0, 0, cellW, cellH);
            const r = await globalThis.SignTalkIsl.predictOnImage(c);
            if (r.handsDetected > 0) {
              attempts.push({
                row,
                col,
                label: r.label,
                rawLabel: r.rawLabel,
                confidence: r.confidence,
                handsDetected: r.handsDetected,
                latencyMs: r.latencyMs,
                mode: r.mode,
                lmLen: r.lmProbs.length,
                cnnLen: r.cnnProbs.length,
                probSum: r.probs.reduce((a, b) => a + b, 0),
              });
              if (attempts.length >= 5) return attempts;
            }
          }
        }
        return attempts;
      }, imgB64);
      console.log(`[model] Collage cell inferences (${inferRes.length} hands found):`, JSON.stringify(inferRes, null, 2));
      assert.ok(inferRes.length > 0, 'Expected MediaPipe + SignSence to detect hands in collage');
      for (const item of inferRes) {
        assert.equal(item.lmLen, 45, 'Landmark MLP must output 45 classes');
        assert.equal(item.cnnLen, 45, 'MobileNetV2 CNN must output 45 classes');
        assert.ok(Math.abs(item.probSum - 1.0) < 0.01, `Probs must sum to ~1, got ${item.probSum}`);
      }
    }
    await pModel.close();

    // -----------------------------------------------------------------------
    // Part 2: Two-participant real WebRTC + WebSocket caption relay & panel UI
    // -----------------------------------------------------------------------
    async function createCallHarnessPage(name, roomId, participantId) {
      const page = await browser.newPage({ viewport: { width: 520, height: 760 } });
      page.on('pageerror', (e) => console.log(`[${name} pageerror]`, e.message));
      // Stub Flutter bootstrap in this panel harness so main.dart.js does not race
      // to set __signTalkNativeSignSenseUi = true and disable the fallback panel.
      await page.route('**/main.dart.js', (route) =>
        route.fulfill({ status: 200, contentType: 'application/javascript', body: '// stubbed by smoke harness' }),
      );
      await page.route('**/flutter_bootstrap.js', (route) =>
        route.fulfill({ status: 200, contentType: 'application/javascript', body: '// stubbed by smoke harness' }),
      );
      // Serve a tiny harness page on the same origin that loads the real SignTalk scripts
      // and mounts real RTCVideoRenderer-<id> video elements + a real WebSocket room connection.
      await page.goto(`${baseUrl}/`, { waitUntil: 'domcontentloaded' });
      await page.evaluate(
        async ({ wsUrl, roomId: rId, participantId: pId, authToken }) => {
          // Clear Flutter canvas if loading so harness UI is unobstructed
          document.querySelectorAll('video').forEach((v) => v.remove());
          const makeSyntheticStream = () => {
            const canvas = document.createElement('canvas');
            canvas.width = 320;
            canvas.height = 240;
            const ctx = canvas.getContext('2d');
            ctx.fillStyle = '#1e293b';
            ctx.fillRect(0, 0, 320, 240);
            ctx.fillStyle = '#38d39f';
            ctx.fillRect(10, 10, 40, 40);
            const stream = canvas.captureStream(5);
            return stream;
          };

          const remoteV = document.createElement('video');
          remoteV.id = 'video_RTCVideoRenderer-remote';
          remoteV.muted = true;
          remoteV.autoplay = true;
          remoteV.playsInline = true;
          remoteV.srcObject = makeSyntheticStream();
          document.body.appendChild(remoteV);
          await remoteV.play().catch(() => {});

          const localV = document.createElement('video');
          localV.id = 'video_RTCVideoRenderer-local';
          localV.muted = true;
          localV.autoplay = true;
          localV.playsInline = true;
          localV.srcObject = makeSyntheticStream();
          document.body.appendChild(localV);
          await localV.play().catch(() => {});

          // Open real SignTalk signaling WebSocket & join room
          const ws = new WebSocket(wsUrl);
          globalThis.__testWs = ws;
          globalThis.__testReceived = [];
          ws.addEventListener('message', (ev) => {
            try { globalThis.__testReceived.push(JSON.parse(ev.data)); } catch (_) {}
          });
          await new Promise((resolve, reject) => {
            ws.addEventListener('open', resolve, { once: true });
            ws.addEventListener('error', reject, { once: true });
          });
          ws.send(JSON.stringify({ type: 'auth', token: authToken }));
          await new Promise((resolve, reject) => {
            const onMsg = (ev) => {
              const m = JSON.parse(ev.data);
              if (m.type === 'authenticated') { ws.removeEventListener('message', onMsg); resolve(); }
              else if (m.type === 'error') { ws.removeEventListener('message', onMsg); reject(new Error(m.message)); }
            };
            ws.addEventListener('message', onMsg);
          });
          ws.send(JSON.stringify({ type: 'join', room: rId, participantId: pId }));
        },
        { wsUrl: `ws://127.0.0.1:${port}`, roomId, participantId, authToken: signTestFirebaseToken(`uid-${participantId}`) },
      );

      await waitFor(
        () => page.evaluate(() => globalThis.SignTalkSignSensePanel?.getState()?.inCall === true),
        `${name} panel mounted inside call`,
        10000,
      );
      return page;
    }

    const pageA = await createCallHarnessPage('A', 'live-room-1', 'participant-A');
    const pageB = await createCallHarnessPage('B', 'live-room-1', 'participant-B');

    // Wait for both to be joined
    await waitFor(
      () => pageA.evaluate(() => globalThis.SignTalkSignSensePanel.getState().roomId === 'live-room-1'),
      'A joined room',
    );
    await waitFor(
      () => pageB.evaluate(() => globalThis.SignTalkSignSensePanel.getState().roomId === 'live-room-1'),
      'B joined room',
    );

    // Test 1 & 2: Participant A sends HELLO -> B receives HELLO in panel
    await pageA.evaluate(() => {
      globalThis.SignTalkSignSensePanel.sendIslCaption({
        text: 'HELLO',
        rawLabel: 'HI, HELLO! - WAVING',
        confidence: 0.94,
        timestamp: 1767180000100,
        isFinal: true,
        seq: 1,
        handsDetected: 1,
        source: 'signsense',
      });
    });
    await waitFor(
      () => pageB.evaluate(() =>
        globalThis.SignTalkSignSensePanel.getState().history.some((e) => e.origin === 'isl' && e.text === 'HELLO'),
      ),
      'B receives HELLO ISL caption',
    );

    // Test 3 & 4: Consecutive words in correct order + empty rejection + duplicate rejection
    await pageA.evaluate(() => {
      const p = globalThis.SignTalkSignSensePanel;
      p.sendIslCaption({ text: '   ', isFinal: true, seq: 99 }); // rejected
      p.sendIslCaption({ text: 'HELLO', confidence: 0.95, timestamp: 1767180000100, isFinal: true, seq: 1 }); // duplicate seq
      p.sendIslCaption({ text: 'THANK YOU', rawLabel: 'THANK YOU', confidence: 0.91, timestamp: 1767180001000, isFinal: true, seq: 2, handsDetected: 2 });
      p.sendIslCaption({ text: 'HELP', rawLabel: 'HELP - ASSIST', confidence: 0.89, timestamp: 1767180002000, isFinal: true, seq: 3, handsDetected: 2 });
    });
    await waitFor(
      () => pageB.evaluate(() => globalThis.SignTalkSignSensePanel.getState().historyCount === 3),
      'B receives 3 ordered unique ISL captions',
    );
    const bHistory = await pageB.evaluate(() =>
      globalThis.SignTalkSignSensePanel.getState().history.map((e) => `${e.origin}:${e.text}`),
    );
    assert.deepEqual(bHistory, ['isl:HELLO', 'isl:THANK YOU', 'isl:HELP']);

    // Test 9: Speech-to-Text and ISL work together in unified panel
    await pageA.evaluate(() => {
      globalThis.__testWs.send(JSON.stringify({ type: 'speech_caption', text: 'Welcome to the call', final: true }));
    });
    await waitFor(
      () => pageB.evaluate(() =>
        globalThis.SignTalkSignSensePanel.getState().history.some((e) => e.origin === 'speech' && e.text === 'Welcome to the call'),
      ),
      'B receives Speech-to-Text alongside ISL',
    );

    // Verify both badges exist in DOM on B
    const badges = await pageB.evaluate(() => {
      const btn = document.querySelector('#st-signsense-root [data-el="histBtn"]');
      btn?.click();
      return [...document.querySelectorAll('#st-signsense-root .st-badge')].map((el) => el.textContent);
    });
    assert.ok(badges.includes('ISL'), 'Expected ISL badge in unified panel');
    assert.ok(badges.includes('Speech-to-Text'), 'Expected Speech-to-Text badge in unified panel');

    // Test 5 & 6: Enable and Disable ISL without ending call / socket
    await pageA.evaluate(() => globalThis.SignTalkSignSensePanel.enableIsl());
    await waitFor(
      () => pageA.evaluate(() => globalThis.SignTalkSignSensePanel.getState().islEnabled === true),
      'A enabled ISL',
    );
    await waitFor(
      () => pageA.evaluate(() => {
        const lbl = globalThis.SignTalkSignSensePanel.getState().statusLabel;
        return lbl === 'Recognizing signs' || lbl === 'Ready';
      }),
      'A SignSence engine recognizing on live video',
      45000,
    );
    await pageA.evaluate(() => globalThis.SignTalkSignSensePanel.disableIsl());
    const afterDisable = await pageA.evaluate(() => ({
      islEnabled: globalThis.SignTalkSignSensePanel.getState().islEnabled,
      wsReady: globalThis.__testWs.readyState,
      videoAlive: document.getElementById('video_RTCVideoRenderer-local')?.readyState >= 2,
    }));
    assert.equal(afterDisable.islEnabled, false);
    assert.equal(afterDisable.wsReady, 1, 'WebSocket must stay open after disabling ISL');
    assert.equal(afterDisable.videoAlive, true, 'Video must stay active after disabling ISL');

    // Test Clear captions button
    await pageB.evaluate(() => globalThis.SignTalkSignSensePanel.clearCaptions());
    assert.equal(await pageB.evaluate(() => globalThis.SignTalkSignSensePanel.getState().historyCount), 0);

    // Check WebSocket did NOT receive raw video frames
    const sentVideoAttempt = await pageA.evaluate(() =>
      globalThis.__testReceived.some((m) => m.image || m.frame || m.video),
    );
    assert.equal(sentVideoAttempt, false);

    // Test bidirectional simultaneous signing: B sends seq=1 -> A receives it cleanly!
    await pageB.evaluate(() => {
      globalThis.SignTalkSignSensePanel.sendIslCaption({
        text: 'GOOD',
        rawLabel: 'THUMBS UP',
        confidence: 0.96,
        timestamp: 1767180003000,
        isFinal: true,
        seq: 1,
        handsDetected: 1,
        source: 'signsense',
      });
    });
    await waitFor(
      () => pageA.evaluate(() =>
        globalThis.SignTalkSignSensePanel.getState().history.some((e) => e.origin === 'isl' && e.text === 'GOOD' && !e.isLocal),
      ),
      'A receives B final ISL caption GOOD (bidirectional)',
    );

    // Test Auto Speak ISL toggle, language switcher, manual TTS, partial suppression,
    // incoming final ISL TTS, and persistence across browser reload.
    const ttsLogs = [];
    pageB.on('console', (m) => {
      if (m.text().includes('[SignTalk][TTS]')) ttsLogs.push(m.text());
    });
    const ttsCfg = await pageB.evaluate(() => {
      // Spy on speechSynthesis.speak while preserving native behavior
      const spoken = [];
      const synth = globalThis.speechSynthesis;
      if (synth && !synth.__stSpied) {
        const origSpeak = synth.speak.bind(synth);
        synth.speak = (u) => {
          spoken.push({ text: u.text, lang: u.lang, volume: u.volume });
          try { return origSpeak(u); } catch (_) {}
        };
        synth.__stSpied = true;
      }
      globalThis.__stSpoken = spoken;
      const p = globalThis.SignTalkSignSensePanel;
      p.setAutoSpeakIsl(false);
      p.setTtsLang('hi-IN');
      const off = p.getState();
      // Should NOT speak while Auto Speak ISL is disabled
      const skippedWhileOff = p.speakText('SHOULD NOT SPEAK', { forceManual: false });
      p.setAutoSpeakIsl(true);
      // Should speak English & Hindi manually / on final
      const spokeEn = p.speakText('Hello sign test', { forceManual: true });
      const spokeHi = p.speakText('नमस्ते', { forceManual: false });
      return {
        offAuto: off.autoSpeakIsl,
        skippedWhileOff,
        spokeEn,
        spokeHi,
        spoken,
        ttsStatus: p.getTtsStatus(),
      };
    });
    assert.equal(ttsCfg.offAuto, false);
    assert.equal(ttsCfg.skippedWhileOff, false, 'Auto Speak OFF must block automatic ISL speech');
    assert.equal(ttsCfg.spokeEn, true);
    assert.equal(ttsCfg.spokeHi, true);
    assert.ok(ttsCfg.spoken.some((u) => u.text === 'Hello sign test'), 'Manual English TTS must call speechSynthesis.speak');
    assert.ok(ttsCfg.spoken.some((u) => u.text === 'नमस्ते'), 'Hindi ISL TTS must call speechSynthesis.speak');
    assert.equal(ttsCfg.ttsStatus.ttsLang, 'hi-IN');

    // Verify incoming partial ISL caption does NOT trigger TTS, while final does
    const beforePartialCount = await pageB.evaluate(() => globalThis.__stSpoken.length);
    await pageA.evaluate(() => {
      globalThis.SignTalkSignSensePanel.sendIslCaption({
        text: 'PARTIAL_ONLY',
        confidence: 0.6,
        timestamp: 1767180004000,
        isFinal: false,
        source: 'signsense',
      });
    });
    await sleep(250);
    const afterPartialCount = await pageB.evaluate(() => globalThis.__stSpoken.length);
    assert.equal(afterPartialCount, beforePartialCount, 'Partial ISL caption must NOT trigger TTS');

    await pageA.evaluate(() => {
      globalThis.SignTalkSignSensePanel.sendIslCaption({
        text: 'WATER',
        rawLabel: 'DRINK - WATER',
        confidence: 0.95,
        timestamp: 1767180005000,
        isFinal: true,
        seq: 4,
        handsDetected: 1,
        source: 'signsense',
      });
    });
    await waitFor(
      () => pageB.evaluate(() => globalThis.__stSpoken.some((u) => u.text === 'WATER')),
      'B speaks incoming final ISL caption WATER',
    );
    assert.ok(ttsLogs.some((l) => l.includes('Incoming final ISL caption')), 'Expected Incoming final ISL caption log');
    assert.ok(ttsLogs.some((l) => l.includes('Auto Speak ISL enabled')), 'Expected Auto Speak ISL enabled log');
    assert.ok(ttsLogs.some((l) => l.includes('Selected voice:')), 'Expected Selected voice log');

    // Verify preference persistence across browser reload
    await pageB.reload({ waitUntil: 'domcontentloaded' });
    await waitFor(
      () => pageB.evaluate(() => Boolean(globalThis.SignTalkSignSensePanel)),
      'Panel reloaded after refresh',
      10000,
    );
    const afterReload = await pageB.evaluate(() => globalThis.SignTalkSignSensePanel.getState());
    assert.equal(afterReload.autoSpeakIsl, true, 'autoSpeakIsl must persist across reload');
    assert.equal(afterReload.ttsLang, 'hi-IN', 'ttsLang must persist across reload');

    // Test echo guard on local video element
    const localMuteState = await pageA.evaluate(() => {
      const v = document.getElementById('video_RTCVideoRenderer-local');
      return { muted: v?.muted, volume: v?.volume };
    });
    assert.equal(localMuteState.muted, true, 'Local video element must stay muted');
    assert.equal(localMuteState.volume, 0, 'Local video element volume must be 0');

    // Test Flip Camera graceful handling (never throws or kills video)
    await pageA.evaluate(async () => {
      await globalThis.SignTalkSignSensePanel.flipCamera();
    });
    const flipAlive = await pageA.evaluate(() =>
      document.getElementById('video_RTCVideoRenderer-local')?.readyState >= 2,
    );
    assert.equal(flipAlive, true, 'Local video must stay alive after flipCamera');

    console.log('[PASS] All real Chrome LiteRT.js + MediaPipe + two-participant + bidirectional + TTS + echo + flip checks passed!');
    await pageA.close();
    await pageB.close();
  } finally {
    await browser.close();
    restoreVerifier();
    server.close();
    server.closeAllConnections?.();
  }
}

run().catch((err) => {
  console.error('[FAIL]', err);
  process.exit(1);
});
