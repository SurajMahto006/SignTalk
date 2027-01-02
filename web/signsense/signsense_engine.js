/**
 * Browser-local SignSence inference engine.
 * Loads the EXACT original SignSence .tflite models unmodified via LiteRT.js
 * and MediaPipe HandLandmarker using the local hand_landmarker.task asset.
 *
 * Zero raw video frames leave the user's device.
 * Zero second camera is opened — reads directly from WebRTC <video> elements.
 */

import {
  FilesetResolver,
  HandLandmarker,
} from 'https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.18/vision_bundle.mjs';
import {
  loadLiteRt,
  loadAndCompile,
  Tensor,
} from 'https://cdn.jsdelivr.net/npm/@litertjs/core@2.6.0/+esm';
import {
  IMAGE_SIZE,
  TOTAL_LANDMARK_FEAT_DIM,
  DEFAULT_THRESHOLD,
  DEFAULT_EMA_ALPHA,
  DEFAULT_SAMPLE_INTERVAL_MS,
  extractLandmarkFeatures,
  mediapipeResultToArrays,
  computeHandCropBox,
  filterValidHands,
  SignSenceFusion,
  SignSenceEmaSmoother,
  SignSenceCaptionStabilizer,
  topKFromProbs,
  rgbaToNormalizedRgb,
  formatSignLabel,
} from './signsense_pipeline.js';
import { logger } from './signtalk_logger.js';

const LITERT_WASM_URL = 'https://cdn.jsdelivr.net/npm/@litertjs/core@2.6.0/wasm/';
const MP_WASM_URL = 'https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.18/wasm';
const MP_MODEL_FALLBACK_URL =
  'https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task';

const HAND_CONNECTIONS = [
  [0, 1], [1, 2], [2, 3], [3, 4],
  [0, 5], [5, 6], [6, 7], [7, 8],
  [5, 9], [9, 10], [10, 11], [11, 12],
  [9, 13], [13, 14], [14, 15], [15, 16],
  [13, 17], [17, 18], [18, 19], [19, 20],
  [0, 17],
];

const BASE_MODELS_PATH = 'signsense/models';

/**
 * LiteRT.js 2.6.0 requires static batch dims in Tensor.shape_signature (it rejects -1
 * even when Tensor.shape[0] is already 1). This specializes dynamic batch wildcards
 * (-1 -> tensor.shape[0]) IN MEMORY ONLY, keeping the original .tflite model files
 * on disk byte-for-byte untouched (same SHA-256 as SignSence-main).
 */
function specializeBatchDimInMemory(arrayBuffer) {
  const copy = arrayBuffer.slice(0);
  const view = new DataView(copy);
  const readU32 = (o) => view.getUint32(o, true);
  const readI32 = (o) => view.getInt32(o, true);
  const readU16 = (o) => view.getUint16(o, true);

  const tableField = (tbl, fieldIdx) => {
    const vtable = tbl - readI32(tbl);
    const vlen = readU16(vtable);
    const pos = 4 + fieldIdx * 2;
    if (pos >= vlen) return 0;
    const off = readU16(vtable + pos);
    return off ? tbl + off : 0;
  };
  const readVecI32Info = (fieldOff) => {
    if (!fieldOff) return null;
    const vec = fieldOff + readU32(fieldOff);
    const len = readU32(vec);
    return { dataOff: vec + 4, len };
  };
  const readVecTables = (fieldOff) => {
    if (!fieldOff) return [];
    const vec = fieldOff + readU32(fieldOff);
    const len = readU32(vec);
    const out = [];
    for (let i = 0; i < len; i += 1) {
      const elemOff = vec + 4 + i * 4;
      out.push(elemOff + readU32(elemOff));
    }
    return out;
  };

  const root = readU32(0);
  const subgraphs = readVecTables(tableField(root, 2)); // Model.subgraphs
  for (const sg of subgraphs) {
    const tensors = readVecTables(tableField(sg, 0)); // SubGraph.tensors
    for (const t of tensors) {
      const shapeInfo = readVecI32Info(tableField(t, 0)); // Tensor.shape
      const sigInfo = readVecI32Info(tableField(t, 7));   // Tensor.shape_signature
      if (!shapeInfo || !sigInfo || shapeInfo.len !== sigInfo.len) continue;
      for (let d = 0; d < sigInfo.len; d += 1) {
        const sigDim = readI32(sigInfo.dataOff + d * 4);
        const shapeDim = readI32(shapeInfo.dataOff + d * 4);
        if (sigDim === -1 && shapeDim > 0) {
          view.setInt32(sigInfo.dataOff + d * 4, shapeDim, true);
        }
      }
    }
  }
  return new Uint8Array(copy);
}

async function fetchAndCompileTflite(url) {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Failed to fetch ${url} (HTTP ${res.status})`);
  const raw = await res.arrayBuffer();
  const specialized = specializeBatchDimInMemory(raw);
  return loadAndCompile(specialized, { accelerator: 'wasm' });
}

export class SignSenceEngine {
  constructor(options = {}) {
    this.modelsBaseUrl = options.modelsBaseUrl || BASE_MODELS_PATH;
    this.sampleIntervalMs = options.sampleIntervalMs ?? DEFAULT_SAMPLE_INTERVAL_MS;
    this.threshold = options.threshold ?? DEFAULT_THRESHOLD;
    this.emaAlpha = options.emaAlpha ?? DEFAULT_EMA_ALPHA;
    this.useCnn = options.useCnn !== false;
    this.localMirrored = true;

    this.classNames = [];
    this.fusion = null;
    this.lmModel = null;
    this.cnnModel = null;
    this.vision = null;
    this.videoLandmarker = null;
    this.imageLandmarker = null;

    this.status = 'stopped';
    this.statusMessage = 'Disabled';
    this.lastError = null;
    this.initPromise = null;
    this.modeLabel = 'Uninitialized';

    this.cropCanvas = typeof document !== 'undefined' ? document.createElement('canvas') : null;
    if (this.cropCanvas) {
      this.cropCanvas.width = IMAGE_SIZE;
      this.cropCanvas.height = IMAGE_SIZE;
      this.cropCtx = this.cropCanvas.getContext('2d', { willReadFrequently: true });
    } else {
      this.cropCtx = null;
    }

    this.channels = {
      local: this._makeChannel('local'),
      remote: this._makeChannel('remote'),
    };
    this.statusListeners = new Set();
    this.predictionListeners = new Set();
  }

  _makeChannel(key) {
    return {
      key,
      active: false,
      preferredId: null,
      videoEl: null,
      rafId: null,
      lastSampleMs: 0,
      lastVideoTime: -1,
      lastDetectTs: 0,
      inFlight: false,
      smoother: new SignSenceEmaSmoother(this.emaAlpha, 3),
      stabilizer: new SignSenceCaptionStabilizer({ threshold: this.threshold }),
      pending: null,
      lastPrediction: null,
      lastLandmarks: [],
      lastCropBoxNorm: null,
      previewCanvas: null,
    };
  }

  onStatusChange(fn) {
    if (typeof fn === 'function') this.statusListeners.add(fn);
    return () => this.statusListeners.delete(fn);
  }

  onPrediction(fn) {
    if (typeof fn === 'function') this.predictionListeners.add(fn);
    return () => this.predictionListeners.delete(fn);
  }

  _setStatus(status, message = '') {
    this.status = status;
    this.statusMessage = message || status;
    for (const fn of this.statusListeners) {
      try {
        fn({ status: this.status, message: this.statusMessage, error: this.lastError });
      } catch (_) {}
    }
  }

  getStatus() {
    return {
      status: this.status,
      message: this.statusMessage,
      error: this.lastError,
      mode: this.modeLabel,
      engine: 'signsense',
      vocabSize: this.classNames.length,
      localActive: this.channels.local.active,
      remoteActive: this.channels.remote.active,
      initialized: Boolean(this.lmModel && this.videoLandmarker),
    };
  }

  setConfidenceThreshold(threshold) {
    if (typeof threshold === 'number' && threshold > 0 && threshold < 1) {
      this.threshold = threshold;
      this.channels.local.stabilizer.threshold = threshold;
      this.channels.remote.stabilizer.threshold = threshold;
    }
    return this.threshold;
  }

  async init() {
    if (this.lmModel && this.videoLandmarker && this.classNames.length > 0) {
      if (this.status === 'stopped' || this.status === 'error') {
        this._setStatus('ready', 'Ready (SignSence Hybrid)');
      }
      return true;
    }
    if (this.initPromise) return this.initPromise;

    this.lastError = null;
    this.initPromise = (async () => {
      try {
        this._setStatus('initializing_model', 'Initializing model');
        const classRes = await fetch(`${this.modelsBaseUrl}/class_names.json`);
        if (!classRes.ok) {
          throw new Error(`Failed to load class_names.json (HTTP ${classRes.status})`);
        }
        this.classNames = await classRes.json();
        this.fusion = new SignSenceFusion(this.classNames);

        await loadLiteRt(LITERT_WASM_URL);
        this.lmModel = await fetchAndCompileTflite(
          `${this.modelsBaseUrl}/signsence_landmarks.tflite`,
        );

        if (this.useCnn) {
          try {
            this.cnnModel = await fetchAndCompileTflite(
              `${this.modelsBaseUrl}/signsence_mobilenetv2.tflite`,
            );
          } catch (cnnErr) {
            logger.warn('ISL', 'MobileNetV2 CNN failed to load; falling back to Landmark MLP only', { error: cnnErr });
            this.cnnModel = null;
          }
        }

        this.modeLabel = this.cnnModel
          ? 'SignSence Hybrid (LM+CNN)'
          : 'SignSence Landmarks (MLP)';

        this._setStatus('loading_mediapipe', 'Loading MediaPipe');
        this.vision = await FilesetResolver.forVisionTasks(MP_WASM_URL);
        this.videoLandmarker = await this._createHandLandmarker('VIDEO');

        this._setStatus('ready', `Ready (${this.modeLabel}, ${this.classNames.length} signs)`);
        logger.info('ISL', `Recognition initialized successfully: ${this.modeLabel}, classes=${this.classNames.length}`);
        return true;
      } catch (err) {
        this.lastError = String(err?.message || err);
        this._setStatus('error', `Error: ${this.lastError}`);
        logger.error('ISL', 'SignSence initialization failed', { error: err });
        this.initPromise = null;
        return false;
      }
    })();

    return this.initPromise;
  }

  async _createHandLandmarker(runningMode) {
    const mobile = /Android|iPhone|iPad|Mobile/i.test(navigator.userAgent);
    const delegates = mobile ? ['CPU', 'GPU'] : ['GPU', 'CPU'];
    const modelUrls = [`${this.modelsBaseUrl}/hand_landmarker.task`, MP_MODEL_FALLBACK_URL];
    let lastErr = null;
    for (const modelAssetPath of modelUrls) {
      for (const delegate of delegates) {
        try {
          return await HandLandmarker.createFromOptions(this.vision, {
            baseOptions: { modelAssetPath, delegate },
            runningMode,
            numHands: 2,
            minHandDetectionConfidence: runningMode === 'VIDEO' ? 0.35 : 0.35,
            minHandPresenceConfidence: runningMode === 'VIDEO' ? 0.35 : 0.35,
            minTrackingConfidence: runningMode === 'VIDEO' ? 0.35 : 0.35,
          });
        } catch (err) {
          lastErr = err;
        }
      }
    }
    throw lastErr || new Error('Could not initialize MediaPipe HandLandmarker.');
  }

  async _ensureImageLandmarker() {
    if (this.imageLandmarker) return this.imageLandmarker;
    if (!this.vision) {
      const ok = await this.init();
      if (!ok) throw new Error(this.lastError || 'Engine init failed');
    }
    this.imageLandmarker = await this._createHandLandmarker('IMAGE');
    return this.imageLandmarker;
  }

  async _runLandmarkModel(feat197) {
    const input = new Tensor(feat197, [1, TOTAL_LANDMARK_FEAT_DIM]);
    let outputs = null;
    try {
      outputs = await this.lmModel.run([input]);
      const outTensor = Array.isArray(outputs) ? outputs[0] : outputs;
      const moved = outTensor.moveTo ? await outTensor.moveTo('wasm') : outTensor;
      const arr = moved.toTypedArray();
      const copy = Float32Array.from(arr);
      if (moved !== outTensor && moved.delete) moved.delete();
      return copy;
    } finally {
      if (input.delete) input.delete();
      if (Array.isArray(outputs)) {
        for (const t of outputs) {
          if (t && t.delete) t.delete();
        }
      } else if (outputs && outputs.delete) {
        outputs.delete();
      }
    }
  }

  async _runCnnModel(sourceEl, cropBox) {
    if (!this.cnnModel || !this.cropCtx) return null;
    const cw = Math.max(1, cropBox.x2 - cropBox.x1);
    const ch = Math.max(1, cropBox.y2 - cropBox.y1);
    this.cropCtx.drawImage(sourceEl, cropBox.x1, cropBox.y1, cw, ch, 0, 0, IMAGE_SIZE, IMAGE_SIZE);
    const imageData = this.cropCtx.getImageData(0, 0, IMAGE_SIZE, IMAGE_SIZE);
    const rgb = rgbaToNormalizedRgb(imageData.data, IMAGE_SIZE * IMAGE_SIZE);
    const input = new Tensor(rgb, [1, IMAGE_SIZE, IMAGE_SIZE, 3]);
    let outputs = null;
    try {
      outputs = await this.cnnModel.run([input]);
      const outTensor = Array.isArray(outputs) ? outputs[0] : outputs;
      const moved = outTensor.moveTo ? await outTensor.moveTo('wasm') : outTensor;
      const arr = moved.toTypedArray();
      const copy = Float32Array.from(arr);
      if (moved !== outTensor && moved.delete) moved.delete();
      return copy;
    } finally {
      if (input.delete) input.delete();
      if (Array.isArray(outputs)) {
        for (const t of outputs) {
          if (t && t.delete) t.delete();
        }
      } else if (outputs && outputs.delete) {
        outputs.delete();
      }
    }
  }

  /**
   * Run the exact SignSence hybrid pipeline on an already-detected MediaPipe result.
   */
  async classifyFromResult(sourceEl, frameW, frameH, mpResult) {
    const t0 = performance.now();
    const { hands, handedness } = filterValidHands(mpResult, {
      minScore: 0.45,
      minSpan: 0.04,
      dedupDist: 0.03,
    });
    const nHands = hands.length;
    if (nHands === 0) {
      return {
        handsDetected: 0,
        probs: null,
        lmProbs: null,
        cnnProbs: null,
        top3: [],
        landmarks: [],
        cropBox: null,
        cropBoxNorm: null,
        latencyMs: Math.round((performance.now() - t0) * 10) / 10,
      };
    }

    const effPad = nHands >= 2 ? 0.35 : 0.55;
    const cropBox = computeHandCropBox(hands, frameW, frameH, effPad);
    const cropBoxNorm = {
      x1: cropBox.x1 / frameW,
      y1: cropBox.y1 / frameH,
      x2: cropBox.x2 / frameW,
      y2: cropBox.y2 / frameH,
    };

    const { coords, handed, nHands: arrHands } = mediapipeResultToArrays(
      hands,
      handedness,
      frameW,
      frameH,
    );
    const feat = extractLandmarkFeatures(coords, handed, arrHands);
    const lmProbs = this.lmModel ? await this._runLandmarkModel(feat) : null;
    const cnnProbs = this.cnnModel ? await this._runCnnModel(sourceEl, cropBox) : null;

    const probs = this.fusion.fuseProbabilities(lmProbs, cnnProbs, arrHands);
    const top3 = topKFromProbs(probs, this.classNames, 3);
    const latencyMs = Math.round((performance.now() - t0) * 10) / 10;

    return {
      handsDetected: arrHands,
      probs,
      lmProbs,
      cnnProbs,
      top3,
      landmarks: hands,
      cropBox,
      cropBoxNorm,
      latencyMs,
      mode: `${this.modeLabel} (${arrHands >= 2 ? '2-Hand Only' : '1-Hand Only'})`,
    };
  }

  /**
   * Direct single-image inference (used for parity testing against SignSence-main).
   */
  async predictOnImage(imageEl) {
    const ok = await this.init();
    if (!ok) throw new Error(this.lastError || 'Init failed');
    const lm = await this._ensureImageLandmarker();
    const w = imageEl.naturalWidth || imageEl.videoWidth || imageEl.width;
    const h = imageEl.naturalHeight || imageEl.videoHeight || imageEl.height;
    const mpResult = lm.detect(imageEl);
    const out = await this.classifyFromResult(imageEl, w, h, mpResult);
    const best = out.top3[0] || null;
    return {
      label: best ? best.label : null,
      rawLabel: best ? best.rawLabel : null,
      confidence: best ? best.confidence : 0,
      uncertain: best ? best.confidence < this.threshold : false,
      handsDetected: out.handsDetected,
      top3: out.top3,
      probs: out.probs ? Array.from(out.probs) : [],
      lmProbs: out.lmProbs ? Array.from(out.lmProbs) : [],
      cnnProbs: out.cnnProbs ? Array.from(out.cnnProbs) : [],
      cropBox: out.cropBoxNorm,
      latencyMs: out.latencyMs,
      mode: out.mode || 'No Hand Detected',
    };
  }

  _resolveVideo(channelKey, preferredId) {
    const otherKey = channelKey === 'local' ? 'remote' : 'local';
    const otherEl = this.channels[otherKey].videoEl;
    const isValidId =
      typeof preferredId === 'string' &&
      preferredId.length > 0 &&
      !preferredId.endsWith('-null') &&
      !preferredId.endsWith('-undefined');

    if (isValidId) {
      const el = document.getElementById(preferredId);
      if (el && el.tagName === 'VIDEO' && el !== otherEl) return el;
      // Wait cleanly for Flutter Web HtmlElementView to mount the requested element ID.
      return null;
    }

    const rtcVideos = [...document.querySelectorAll('video[id^="video_RTCVideoRenderer-"]')].filter(
      (v) => v !== otherEl && (v.readyState >= 1 || v.srcObject != null),
    );
    if (channelKey === 'remote') {
      const allRtc = [...document.querySelectorAll('video[id^="video_RTCVideoRenderer-"]')];
      if (allRtc.length >= 2 && allRtc[0] !== otherEl) return allRtc[0];
      return rtcVideos.length > 0 ? rtcVideos[0] : null;
    }
    if (rtcVideos.length > 0) return rtcVideos[rtcVideos.length - 1];

    const standalone = document.getElementById('signtalk-camera-preview');
    if (standalone && standalone.tagName === 'VIDEO' && standalone !== otherEl) {
      return standalone;
    }
    return null;
  }

  start(videoElementId = null) {
    return this._startChannel('local', videoElementId);
  }

  stop() {
    this._stopChannel('local');
  }

  consume() {
    return this._consumeChannel('local');
  }

  startRemote(videoElementId = null) {
    return this._startChannel('remote', videoElementId);
  }

  stopRemote() {
    this._stopChannel('remote');
  }

  consumeRemote() {
    return this._consumeChannel('remote');
  }

  setLocalMirrored(mirrored) {
    this.localMirrored = Boolean(mirrored);
    return this.localMirrored;
  }

  setPreviewCanvas(channelKey, canvas) {
    const ch = this.channels[channelKey];
    if (ch) ch.previewCanvas = canvas || null;
  }

  _startChannel(channelKey, videoElementId) {
    if (!this.lmModel || !this.videoLandmarker) {
      return { ok: false, error: this.lastError || 'Call init() first.' };
    }
    this._stopChannel(channelKey);
    const ch = this.channels[channelKey];
    ch.preferredId = videoElementId || null;
    ch.videoEl = this._resolveVideo(channelKey, ch.preferredId);
    if (!ch.videoEl) {
      return { ok: false, error: `Video element not found: ${videoElementId || channelKey}` };
    }

    ch.active = true;
    ch.lastSampleMs = 0;
    ch.lastVideoTime = -1;
    ch.inFlight = false;
    ch.smoother.reset();
    ch.stabilizer.threshold = this.threshold;
    ch.stabilizer.reset();
    ch.pending = { status: 'tracking', word: '', text: '', score: 0, confidence: 0, uncertain: false, isFinal: false, source: 'signsense' };
    this._setStatus('recognizing', 'Recognizing signs');
    ch.rafId = requestAnimationFrame(() => this._loop(channelKey));
    return { ok: true, error: null };
  }

  _stopChannel(channelKey) {
    const ch = this.channels[channelKey];
    if (!ch) return;
    ch.active = false;
    if (ch.rafId !== null) {
      cancelAnimationFrame(ch.rafId);
      ch.rafId = null;
    }
    ch.preferredId = null;
    ch.videoEl = null;
    ch.pending = null;
    ch.lastLandmarks = [];
    ch.lastCropBoxNorm = null;
    ch.smoother.reset();
    ch.stabilizer.reset();
    if (ch.previewCanvas) {
      const pctx = ch.previewCanvas.getContext('2d');
      if (pctx) pctx.clearRect(0, 0, ch.previewCanvas.width, ch.previewCanvas.height);
    }
    const anyActive = this.channels.local.active || this.channels.remote.active;
    if (!anyActive && this.lmModel && this.videoLandmarker) {
      this._setStatus('ready', 'Ready');
    }
  }

  _consumeChannel(channelKey) {
    const ch = this.channels[channelKey];
    if (!ch) return { status: 'idle' };
    const out = ch.pending;
    ch.pending = null;
    return out || { status: 'idle' };
  }

  _drawOverlay(ch, mirrored = true) {
    const canvas = ch.previewCanvas;
    if (!canvas || !ch.videoEl) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    const w = canvas.width;
    const h = canvas.height;
    ctx.clearRect(0, 0, w, h);

    const mapX = (x) => (mirrored ? 1 - x : x) * w;
    const mapY = (y) => y * h;

    if (ch.lastCropBoxNorm) {
      const x1 = mapX(ch.lastCropBoxNorm.x1);
      const x2 = mapX(ch.lastCropBoxNorm.x2);
      ctx.strokeStyle = 'rgba(245, 185, 66, 0.9)';
      ctx.lineWidth = 2;
      ctx.strokeRect(
        Math.min(x1, x2),
        mapY(ch.lastCropBoxNorm.y1),
        Math.abs(x2 - x1),
        mapY(ch.lastCropBoxNorm.y2) - mapY(ch.lastCropBoxNorm.y1),
      );
    }

    const palette = [
      { bone: '#38d39f', dot: '#f97316' },
      { bone: '#38bdf8', dot: '#e879f9' },
    ];
    (ch.lastLandmarks || []).forEach((hand, hIdx) => {
      const colors = palette[hIdx % palette.length];
      ctx.strokeStyle = colors.bone;
      ctx.lineWidth = 2;
      for (const [a, b] of HAND_CONNECTIONS) {
        ctx.beginPath();
        ctx.moveTo(mapX(hand[a].x), mapY(hand[a].y));
        ctx.lineTo(mapX(hand[b].x), mapY(hand[b].y));
        ctx.stroke();
      }
      ctx.fillStyle = colors.dot;
      for (const pt of hand) {
        ctx.beginPath();
        ctx.arc(mapX(pt.x), mapY(pt.y), 2.5, 0, Math.PI * 2);
        ctx.fill();
      }
    });
  }

  _loop(channelKey) {
    const ch = this.channels[channelKey];
    if (!ch.active) return;

    if (!ch.videoEl || !ch.videoEl.isConnected) {
      const rebound = this._resolveVideo(channelKey, ch.preferredId);
      if (rebound) ch.videoEl = rebound;
    }

    const video = ch.videoEl;
    if (
      !this.videoLandmarker ||
      !video ||
      !video.isConnected ||
      video.readyState < 2 ||
      video.videoWidth < 16 ||
      video.videoHeight < 16
    ) {
      ch.rafId = requestAnimationFrame(() => this._loop(channelKey));
      return;
    }

    // Stop cleanly if the WebRTC video track ended.
    const stream = video.srcObject;
    if (stream && typeof stream.getVideoTracks === 'function') {
      const tracks = stream.getVideoTracks();
      if (tracks.length > 0 && tracks.every((t) => t.readyState === 'ended')) {
        this._stopChannel(channelKey);
        return;
      }
    }

    const now = performance.now();
    if (
      !ch.inFlight &&
      now - ch.lastSampleMs >= this.sampleIntervalMs &&
      video.currentTime !== ch.lastVideoTime
    ) {
      ch.lastSampleMs = now;
      ch.lastVideoTime = video.currentTime;
      ch.inFlight = true;
      this._processFrame(ch, video, now)
        .catch((err) => {
          console.warn(`[SignSence] Frame error on ${channelKey}:`, err);
          ch.pending = {
            status: 'error',
            message: String(err?.message || err),
            source: 'signsense',
          };
        })
        .finally(() => {
          ch.inFlight = false;
        });
    }

    ch.rafId = requestAnimationFrame(() => this._loop(channelKey));
  }

  async _processFrame(ch, video, nowPerf) {
    const ts = Math.max(Math.round(nowPerf), ch.lastDetectTs + 1);
    ch.lastDetectTs = ts;
    const vw = video.videoWidth;
    const vh = video.videoHeight;

    const mpResult = this.videoLandmarker.detectForVideo(video, ts);
    if (!ch.active) return;

    const res = await this.classifyFromResult(video, vw, vh, mpResult);
    if (!ch.active) return;

    ch.lastLandmarks = res.landmarks;
    ch.lastCropBoxNorm = res.cropBoxNorm;
    this._drawOverlay(ch, ch.key === 'local' ? this.localMirrored : false);

    if (res.handsDetected === 0 || !res.probs) {
      ch.smoother.update(null, 0);
      ch.stabilizer.observeNoHand();
      ch.lastPrediction = {
        handsDetected: 0,
        label: null,
        rawLabel: null,
        confidence: 0,
        top3: [],
        latencyMs: res.latencyMs,
        mode: 'No Hand Detected',
      };
      ch.pending = {
        status: 'tracking',
        word: '',
        text: '',
        score: 0,
        confidence: 0,
        handsDetected: 0,
        uncertain: false,
        isFinal: false,
        source: 'signsense',
      };
      this._setStatus('recognizing', 'Recognizing signs');
      return;
    }

    const smoothed = ch.smoother.update(res.probs, res.handsDetected);
    const top3 = topKFromProbs(smoothed, this.classNames, 3);
    const best = top3[0];
    ch.lastPrediction = {
      handsDetected: res.handsDetected,
      label: best ? best.label : null,
      rawLabel: best ? best.rawLabel : null,
      confidence: best ? best.confidence : 0,
      top3,
      latencyMs: res.latencyMs,
      mode: res.mode,
    };

    const event = best
      ? ch.stabilizer.observe({
          rawLabel: best.rawLabel,
          confidence: best.confidence,
          handsDetected: res.handsDetected,
          nowMs: Date.now(),
          top3,
        })
      : null;

    if (event) {
      event.latencyMs = res.latencyMs;
      event.mode = res.mode;
      ch.pending = event;
      for (const fn of this.predictionListeners) {
        try {
          fn(ch.key, event);
        } catch (_) {}
      }
    }

    if (this.status !== 'recognizing') {
      this._setStatus('recognizing', 'Recognizing signs');
    }
  }

  getLastPrediction(channelKey = 'local') {
    return this.channels[channelKey]?.lastPrediction || null;
  }

  dispose() {
    this._stopChannel('local');
    this._stopChannel('remote');
    try { this.lmModel?.delete?.(); } catch (_) {}
    try { this.cnnModel?.delete?.(); } catch (_) {}
    try { this.videoLandmarker?.close?.(); } catch (_) {}
    try { this.imageLandmarker?.close?.(); } catch (_) {}
    this.lmModel = null;
    this.cnnModel = null;
    this.videoLandmarker = null;
    this.imageLandmarker = null;
    this.initPromise = null;
    this._setStatus('stopped', 'Disabled');
  }
}

export { formatSignLabel };
