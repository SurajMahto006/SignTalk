/**
 * Live INCLUDE Indian Sign Language recognizer (262 words).
 * Pose + hands -> pretrained OpenHands 4-layer BiLSTM + Temporal Attention, running in browser.
 * Supports dual channels: local (user's camera) and remote (incoming peer video).
 */
import {
  FilesetResolver,
  HandLandmarker,
  PoseLandmarker,
} from 'https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14';
import { logitsFromFeatures, tensorsFromPack, topPrediction } from './include/lstm_math.js';

const WASM_BASE = 'https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14/wasm';
const POSE_URL =
  'https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task';
const HAND_URL =
  'https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task';

const POSE_INDEXES = [0, 2, 5, 11, 12, 13, 14];
const HAND_INDEXES = [0, 4, 5, 8, 9, 12, 13, 16, 17, 20];
const FRAME_MS = 60;
const WINDOW_MS = 2200;
const MIN_FRAMES = 8;
const MIN_HAND_FRAMES = 3;
let minConfidence = 0.25;
const STRONG_CONFIDENCE = 0.42;
const UNCERTAIN_FLOOR = 0.14;
const REPEAT_MS = 1400;

let visionInstance = null;
let visionPromise = null;
let weights = null;
let labels = null;
let initError = null;
let initPromise = null;

function makeChannel() {
  return {
    preferredId: null,
    videoEl: null,
    rafId: null,
    lastFrameMs: 0,
    lastInferMs: 0,
    lastDetectTs: 0,
    pending: null,
    lastWord: '',
    lastWordAt: 0,
    candidateWord: '',
    candidateHits: 0,
    history: [],
    pose: null,
    hands: null,
    detectorPromise: null,
    detectorError: null,
  };
}

const channels = {
  local: makeChannel(),
  remote: makeChannel(),
};

function isValidPreferredId(id) {
  return typeof id === 'string' && id.length > 0 && !id.endsWith('-null') && !id.endsWith('-undefined');
}

function resolvePreviewVideo(channelKey, preferredId) {
  const otherKey = channelKey === 'local' ? 'remote' : 'local';
  const otherEl = channels[otherKey].videoEl;

  if (isValidPreferredId(preferredId)) {
    const el = document.getElementById(preferredId);
    if (el && el.tagName === 'VIDEO' && el !== otherEl) return el;
  }

  const rtcVideos = [...document.querySelectorAll('video[id^="video_RTCVideoRenderer-"]')].filter(
    (v) => v !== otherEl && (v.readyState >= 1 || v.srcObject != null),
  );

  if (channelKey === 'remote') {
    const allRtc = [...document.querySelectorAll('video[id^="video_RTCVideoRenderer-"]')];
    if (allRtc.length >= 2) {
      const first = allRtc[0];
      if (first !== otherEl) return first;
    }
    return rtcVideos.length > 0 ? rtcVideos[0] : null;
  }

  if (rtcVideos.length > 0) {
    return rtcVideos[rtcVideos.length - 1];
  }

  const standalone = document.getElementById('signtalk-camera-preview');
  if (standalone && standalone.tagName === 'VIDEO' && standalone !== otherEl) {
    return standalone;
  }
  return null;
}

async function ensureVisionAndWeights() {
  if (visionInstance && weights && labels) return true;
  if (initError) return false;
  if (!visionPromise) {
    visionPromise = (async () => {
      visionInstance = await FilesetResolver.forVisionTasks(WASM_BASE);
      const [manifestRes, weightRes] = await Promise.all([
        fetch('include/lstm_manifest.json'),
        fetch('include/lstm_weights.bin'),
      ]);
      const manifest = await manifestRes.json();
      const buffer = await weightRes.arrayBuffer();
      weights = tensorsFromPack(manifest, buffer);
      labels = manifest.labels;
      console.info(`[SignTalkISL] INCLUDE weights ready (${labels.length} words, threshold ${minConfidence})`);
      return true;
    })().catch((e) => {
      initError = String(e);
      console.error('[SignTalkISL] base init failed', e);
      return false;
    });
  }
  return visionPromise;
}

async function ensureChannelDetectors(channelKey) {
  const ch = channels[channelKey];
  if (ch.pose && ch.hands) return true;
  if (ch.detectorError) return false;
  if (!ch.detectorPromise) {
    ch.detectorPromise = (async () => {
      const ok = await ensureVisionAndWeights();
      if (!ok || !visionInstance) return false;
      ch.pose = await createWithFallback((delegate) =>
        PoseLandmarker.createFromOptions(visionInstance, {
          baseOptions: { modelAssetPath: POSE_URL, delegate },
          runningMode: 'VIDEO',
          numPoses: 1,
        }),
      );
      ch.hands = await createWithFallback((delegate) =>
        HandLandmarker.createFromOptions(visionInstance, {
          baseOptions: { modelAssetPath: HAND_URL, delegate },
          runningMode: 'VIDEO',
          numHands: 2,
        }),
      );
      console.info(`[SignTalkISL] ${channelKey} MediaPipe detectors ready`);
      return true;
    })().catch((e) => {
      ch.detectorError = String(e);
      console.error(`[SignTalkISL] ${channelKey} detector init failed`, e);
      return false;
    });
  }
  return ch.detectorPromise;
}

async function createWithFallback(factory) {
  const mobile = /Android|iPhone|iPad|Mobile/i.test(navigator.userAgent);
  const order = mobile ? ['CPU', 'GPU'] : ['GPU', 'CPU'];
  let last = null;
  for (const delegate of order) {
    try {
      return await factory(delegate);
    } catch (e) {
      last = e;
    }
  }
  throw last || new Error('model failed');
}

async function ensureInit() {
  if (channels.local.pose && channels.local.hands && weights) return true;
  if (initError) return false;
  if (!initPromise) {
    initPromise = ensureChannelDetectors('local');
  }
  return initPromise;
}

function xy(lm, index) {
  if (!lm || !lm[index]) return { x: 0, y: 0 };
  return { x: lm[index].x, y: lm[index].y };
}

function assignHands(detected, handednesses, leftWrist, rightWrist) {
  const used = new Set();
  function takeByWrist(wrist) {
    let best = null;
    let bestD = 0.48;
    let bestIndex = -1;
    detected.forEach((hand, index) => {
      if (used.has(index)) return;
      const d = Math.hypot(hand[0].x - wrist.x, hand[0].y - wrist.y);
      if (d < bestD) {
        bestD = d;
        best = hand;
        bestIndex = index;
      }
    });
    if (bestIndex >= 0) used.add(bestIndex);
    return best;
  }

  let left = takeByWrist(leftWrist);
  let right = takeByWrist(rightWrist);

  // Fallback to MediaPipe handedness when pose wrists are occluded/noisy
  if ((!left || !right) && Array.isArray(handednesses)) {
    detected.forEach((hand, index) => {
      if (used.has(index)) return;
      const label = handednesses[index]?.[0]?.categoryName;
      if (label === 'Left' && !left) {
        left = hand;
        used.add(index);
      } else if (label === 'Right' && !right) {
        right = hand;
        used.add(index);
      }
    });
  }
  return [left, right];
}

function pushFrame(ch, poseLm, handLms, handednesses) {
  const [left, right] = assignHands(handLms, handednesses, xy(poseLm, 15), xy(poseLm, 16));
  const points = [];
  for (const index of POSE_INDEXES) points.push(xy(poseLm, index));
  for (const index of HAND_INDEXES) points.push(left ? xy(left, index) : { x: 0, y: 0 });
  for (const index of HAND_INDEXES) points.push(right ? xy(right, index) : { x: 0, y: 0 });
  const now = performance.now();
  ch.history.push({ t: now, points, hasHand: Boolean(left || right) });
  const cutoff = now - WINDOW_MS;
  while (ch.history.length && ch.history[0].t < cutoff) ch.history.shift();
}

function featuresFromHistory(ch) {
  if (ch.history.length < MIN_FRAMES) return null;
  let handFrames = 0;
  let sx = 0;
  let sy = 0;
  let dist = 0;
  for (const frame of ch.history) {
    if (frame.hasHand) handFrames++;
    const a = frame.points[3];
    const b = frame.points[4];
    sx += (a.x + b.x) / 2;
    sy += (a.y + b.y) / 2;
    dist += Math.hypot(a.x - b.x, a.y - b.y);
  }
  if (handFrames < MIN_HAND_FRAMES) return null;
  const n = ch.history.length;
  const meanDist = dist / n;
  if (meanDist < 0.02) return null;
  const cx = sx / n;
  const cy = sy / n;
  const scale = 1 / meanDist;
  const out = new Float32Array(n * 54);
  for (let t = 0; t < n; t++) {
    const pts = ch.history[t].points;
    for (let v = 0; v < 27; v++) out[t * 54 + v] = (pts[v].x - cx) * scale;
    for (let v = 0; v < 27; v++) out[t * 54 + 27 + v] = (pts[v].y - cy) * scale;
  }
  return out;
}

function inferChannel(ch) {
  const features = featuresFromHistory(ch);
  if (!features || !weights) {
    ch.candidateWord = '';
    ch.candidateHits = 0;
    return;
  }
  const logits = logitsFromFeatures(features, ch.history.length, weights);
  const top = topPrediction(logits, labels);
  const now = performance.now();

  if (!top.word || top.confidence < UNCERTAIN_FLOOR) {
    ch.candidateWord = '';
    ch.candidateHits = 0;
    ch.pending = {
      status: 'tracking',
      word: '',
      score: top.confidence || 0,
      uncertain: false,
    };
    return;
  }

  if (top.confidence < minConfidence) {
    ch.candidateWord = '';
    ch.candidateHits = 0;
    ch.pending = {
      status: 'uncertain',
      word: top.word,
      rawLabel: top.rawLabel,
      score: top.confidence,
      margin: top.margin,
      uncertain: true,
      message: `Sign '${top.word}' detected with low confidence (${(top.confidence * 100).toFixed(0)}%) — hold sign steady.`,
    };
    return;
  }

  if (top.word === ch.candidateWord) {
    ch.candidateHits += 1;
  } else {
    ch.candidateWord = top.word;
    ch.candidateHits = 1;
  }

  // Require either strong single-window confidence or 2 consecutive stable hits
  if (top.confidence < STRONG_CONFIDENCE && ch.candidateHits < 2) {
    ch.pending = {
      status: 'uncertain',
      word: top.word,
      rawLabel: top.rawLabel,
      score: top.confidence,
      margin: top.margin,
      uncertain: true,
      message: `Detecting '${top.word}' (${(top.confidence * 100).toFixed(0)}%) — hold steady.`,
    };
    return;
  }

  // Suppress rapid duplicate emission of the same word
  if (top.word === ch.lastWord && now - ch.lastWordAt < REPEAT_MS) {
    return;
  }
  ch.lastWord = top.word;
  ch.lastWordAt = now;
  ch.candidateWord = '';
  ch.candidateHits = 0;
  ch.history.length = 0;
  ch.pending = {
    status: 'recognized',
    word: top.word,
    rawLabel: top.rawLabel,
    score: top.confidence,
    margin: top.margin,
    uncertain: false,
  };
}

function channelLoop(channelKey) {
  const ch = channels[channelKey];
  if (ch.rafId === null) return;

  if (!ch.videoEl || !ch.videoEl.isConnected) {
    const rebound = resolvePreviewVideo(channelKey, ch.preferredId);
    if (rebound) ch.videoEl = rebound;
  }

  if (!ch.pose || !ch.hands || !ch.videoEl || !ch.videoEl.isConnected || ch.videoEl.readyState < 2 || ch.videoEl.videoWidth === 0) {
    ch.rafId = requestAnimationFrame(() => channelLoop(channelKey));
    return;
  }

  const now = performance.now();
  if (now - ch.lastFrameMs >= FRAME_MS) {
    ch.lastFrameMs = now;
    try {
      const ts = Math.max(Math.round(now), ch.lastDetectTs + 1);
      ch.lastDetectTs = ts;
      const poseResult = ch.pose.detectForVideo(ch.videoEl, ts);
      const handResult = ch.hands.detectForVideo(ch.videoEl, ts);
      const poseLm = poseResult.landmarks && poseResult.landmarks[0];
      if (poseLm) {
        pushFrame(ch, poseLm, handResult.landmarks || [], handResult.handednesses || []);
        if (ch.history.length >= MIN_FRAMES && now - ch.lastInferMs > 200) {
          ch.lastInferMs = now;
          inferChannel(ch);
        }
      } else {
        if (ch.history.length > 0 && now - ch.lastInferMs > 1000) {
          ch.history.shift();
        }
        ch.pending = { status: 'tracking', word: '', score: 0, uncertain: false };
      }
    } catch (e) {
      console.warn(`[SignTalkISL] detectForVideo exception on ${channelKey}:`, e);
      ch.pending = { status: 'error', message: String(e) };
    }
  }
  ch.rafId = requestAnimationFrame(() => channelLoop(channelKey));
}

function startChannel(channelKey, videoElementId) {
  if (!weights) return { ok: false, error: initError || 'Call init() first' };
  stopChannel(channelKey);
  const ch = channels[channelKey];
  ch.preferredId = videoElementId || null;
  ch.videoEl = resolvePreviewVideo(channelKey, ch.preferredId);

  if (!ch.videoEl) {
    return { ok: false, error: `Video element not found: ${videoElementId || channelKey}` };
  }
  if (!ch.pose || !ch.hands) {
    ensureChannelDetectors(channelKey);
  }
  ch.history.length = 0;
  ch.lastFrameMs = 0;
  ch.lastInferMs = 0;
  ch.candidateWord = '';
  ch.candidateHits = 0;
  ch.pending = { status: 'tracking', word: '', score: 0, uncertain: false };
  ch.rafId = requestAnimationFrame(() => channelLoop(channelKey));
  return { ok: true, error: null };
}

function stopChannel(channelKey) {
  const ch = channels[channelKey];
  if (ch.rafId) cancelAnimationFrame(ch.rafId);
  ch.rafId = null;
  ch.preferredId = null;
  ch.videoEl = null;
  ch.pending = null;
  ch.candidateWord = '';
  ch.candidateHits = 0;
  ch.history.length = 0;
}

function consumeChannel(channelKey) {
  const ch = channels[channelKey];
  const out = ch.pending;
  ch.pending = null;
  if (!out) return { status: 'idle' };
  return out;
}

globalThis.SignTalkIsl = {
  async init() {
    const ready = await ensureInit();
    return {
      ready,
      error: ready ? null : initError,
      vocabSize: labels ? labels.length : 0,
    };
  },

  setConfidenceThreshold(threshold) {
    if (typeof threshold === 'number' && threshold > 0 && threshold < 1) {
      minConfidence = threshold;
    }
    return minConfidence;
  },

  getVocabSize() {
    return labels ? labels.length : 0;
  },

  start(videoElementId) {
    return startChannel('local', videoElementId);
  },

  stop() {
    stopChannel('local');
  },

  consume() {
    return consumeChannel('local');
  },

  startRemote(videoElementId) {
    return startChannel('remote', videoElementId);
  },

  stopRemote() {
    stopChannel('remote');
  },

  consumeRemote() {
    return consumeChannel('remote');
  },
};
