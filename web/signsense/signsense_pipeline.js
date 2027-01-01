/**
 * SignSence exact recognition pipeline ported from SignSence-main/app.py.
 * Pure ES module (no DOM dependency) so it runs identically in browsers and Node tests.
 *
 * Preserves:
 * - 197-D aspect-corrected 3D hand landmark feature vector (95 * 2 + 7)
 * - Exact landmark indices, angle triples, wrist/tip distances, handedness flags
 * - Exact hand-crop bounding box (padRatio: 0.35 for 2H, 0.55 for 1H, min side 64)
 * - Exact valid-hand filtering (minScore=0.45, minSpan=0.04, dedupDist=0.03)
 * - Exact 1-hand / 2-hand gesture masking (including overlapping 2-hand allowance)
 * - Exact adaptive confidence-weighted fusion (LM + MobileNetV2 CNN)
 * - EMA probability smoothing + caption stabilization (partial vs final, dedup, order)
 */

export const IMAGE_SIZE = 224;
export const WRIST = 0;
export const FINGERTIPS = [4, 8, 12, 16, 20];
export const MCP_JOINTS = [5, 9, 13, 17];
export const ANGLE_TRIPLES = [
  [1, 2, 3], [2, 3, 4],       // Thumb
  [0, 5, 6], [5, 6, 8],       // Index
  [0, 9, 10], [9, 10, 12],    // Middle
  [0, 13, 14], [13, 14, 16],  // Ring
  [0, 17, 18], [17, 18, 20],  // Pinky
];
export const ADJ_TIPS = [
  [4, 8], [8, 12], [12, 16], [16, 20], [4, 12], [4, 16], [4, 20],
];
export const WRIST_DIST_IDX = [...FINGERTIPS, ...MCP_JOINTS];
export const HAND_FEAT_DIM = 63 + 3 + 9 + 7 + 10 + 3; // 95 per hand
export const TOTAL_LANDMARK_FEAT_DIM = HAND_FEAT_DIM * 2 + 7; // 197 total

export const DEFAULT_THRESHOLD = 0.45;
export const DEFAULT_LANDMARK_WEIGHT = 0.72;
export const DEFAULT_EMA_ALPHA = 0.55;
export const DEFAULT_SAMPLE_INTERVAL_MS = 100;

export const TWO_HAND_GESTURES = new Set([
  'APPLAUSE - CLAPPING',
  'GRATITUDE - PRAYING HANDS',
  'GREET, FIGHT - FIST IN PALM',
  'HANDSHAKE',
  'HEART HANDS',
  'HELP - ASSIST',
  'HUG GESTURE',
  'JOY, SURPRISE - BOTH HANDS RAISED',
  'SHRUG - IDK - OPEN PALMS',
  'SLEEP - REST',
  'STOP - WAIT',
  'THANK YOU',
  'TIME OUT - T-SIGN',
]);

// Always clearly separated (never valid on 1-hand detections).
export const SEPARATED_TWO_HAND_GESTURES = new Set([
  'HUG GESTURE',
  'JOY, SURPRISE - BOTH HANDS RAISED',
  'SHRUG - IDK - OPEN PALMS',
]);

// Overlapping 2-hand gestures where MediaPipe often tracks only 1 hand when hands touch.
export const OVERLAPPING_TWO_HAND_GESTURES = new Set(
  [...TWO_HAND_GESTURES].filter((g) => !SEPARATED_TWO_HAND_GESTURES.has(g)),
);

export const ONE_HAND_GESTURES = new Set([
  'AGREEMENT - PALM DOWN',
  'BECKON - COME HERE',
  'CALL ME',
  'DRINK - WATER',
  'EAT - FOOD',
  'EXCUSE ME - GENTLE STOP',
  'FIST - PROTEST & POWER',
  'GOOD LUCK - CROSSED FINGERS',
  'HI, HELLO! - WAVING',
  'I, ME - POINTING AT SELF',
  'LOVE YOU',
  'LOVE, HOPE - FINGER HEART',
  'NO - REFUSAL',
  'OK HAND',
  'PICKING UP',
  'PINCH - SMALL AMOUNT',
  'POINTING DIRECTIONAL',
  'POINTING DOWN',
  'POINTING FORWARD - YOU',
  'QUESTION - SINGLE FINGER UP',
  'QUIET - HUSH - SHH',
  'RAISED HAND - STOP',
  'RECEIVING - OPEN PALM UP',
  'ROCK ON',
  'SALUTE',
  'SORRY - APOLOGY',
  'STRENGTH - FLEX',
  'THINKING - PONDERING',
  'THUMBS DOWN',
  'THUMBS UP',
  'VICTORY',
  'WISH TO PROSPER - SPLIT FINGERS',
]);

// Concise, readable caption text mapped from the 45 original SignSence class names.
// The original rawLabel is always preserved in prediction and WebSocket payloads.
export const DISPLAY_LABELS = Object.freeze({
  'AGREEMENT - PALM DOWN': 'AGREE',
  'APPLAUSE - CLAPPING': 'APPLAUSE',
  'BECKON - COME HERE': 'COME HERE',
  'CALL ME': 'CALL ME',
  'DRINK - WATER': 'WATER',
  'EAT - FOOD': 'FOOD',
  'EXCUSE ME - GENTLE STOP': 'EXCUSE ME',
  'FIST - PROTEST & POWER': 'POWER',
  'GOOD LUCK - CROSSED FINGERS': 'GOOD LUCK',
  'GRATITUDE - PRAYING HANDS': 'NAMASTE',
  'GREET, FIGHT - FIST IN PALM': 'GREET',
  'HANDSHAKE': 'HANDSHAKE',
  'HEART HANDS': 'HEART',
  'HELP - ASSIST': 'HELP',
  'HI, HELLO! - WAVING': 'HELLO',
  'HUG GESTURE': 'HUG',
  'I, ME - POINTING AT SELF': 'ME',
  'JOY, SURPRISE - BOTH HANDS RAISED': 'JOY',
  'LOVE YOU': 'LOVE YOU',
  'LOVE, HOPE - FINGER HEART': 'LOVE',
  'NO - REFUSAL': 'NO',
  'OK HAND': 'OK',
  'PICKING UP': 'PICK UP',
  'PINCH - SMALL AMOUNT': 'SMALL',
  'POINTING DIRECTIONAL': 'THERE',
  'POINTING DOWN': 'DOWN',
  'POINTING FORWARD - YOU': 'YOU',
  'QUESTION - SINGLE FINGER UP': 'QUESTION',
  'QUIET - HUSH - SHH': 'QUIET',
  'RAISED HAND - STOP': 'STOP',
  'RECEIVING - OPEN PALM UP': 'RECEIVE',
  'ROCK ON': 'ROCK ON',
  'SALUTE': 'SALUTE',
  'SHRUG - IDK - OPEN PALMS': "I DON'T KNOW",
  'SLEEP - REST': 'SLEEP',
  'SORRY - APOLOGY': 'SORRY',
  'STOP - WAIT': 'WAIT',
  'STRENGTH - FLEX': 'STRONG',
  'THANK YOU': 'THANK YOU',
  'THINKING - PONDERING': 'THINKING',
  'THUMBS DOWN': 'NO GOOD',
  'THUMBS UP': 'GOOD',
  'TIME OUT - T-SIGN': 'TIME OUT',
  'VICTORY': 'VICTORY',
  'WISH TO PROSPER - SPLIT FINGERS': 'PROSPER',
});

export function formatSignLabel(rawLabel) {
  const clean = typeof rawLabel === 'string' ? rawLabel.trim() : '';
  if (!clean) return '';
  return DISPLAY_LABELS[clean] || clean;
}

function norm3(x, y, z) {
  return Math.sqrt(x * x + y * y + z * z);
}

function cosineAngle(norm, a, b, c) {
  const ax = norm[a * 3], ay = norm[a * 3 + 1], az = norm[a * 3 + 2];
  const bx = norm[b * 3], by = norm[b * 3 + 1], bz = norm[b * 3 + 2];
  const cx = norm[c * 3], cy = norm[c * 3 + 1], cz = norm[c * 3 + 2];
  const v1x = ax - bx, v1y = ay - by, v1z = az - bz;
  const v2x = cx - bx, v2y = cy - by, v2z = cz - bz;
  const denom = norm3(v1x, v1y, v1z) * norm3(v2x, v2y, v2z);
  if (denom < 1e-6) return 0;
  const dot = v1x * v2x + v1y * v2y + v1z * v2z;
  return Math.max(-1, Math.min(1, dot / denom));
}

function singleHandFeatures(pts63, handedCode) {
  let hasAny = false;
  for (let i = 0; i < 63; i += 1) {
    if (pts63[i] !== 0) {
      hasAny = true;
      break;
    }
  }
  const feats = new Float32Array(HAND_FEAT_DIM);
  if (!hasAny) return { feats, scale: 0 };

  const wx = pts63[WRIST * 3];
  const wy = pts63[WRIST * 3 + 1];
  const wz = pts63[WRIST * 3 + 2];

  const rel = new Float32Array(63);
  let scale = 0;
  for (let i = 0; i < 21; i += 1) {
    const dx = pts63[i * 3] - wx;
    const dy = pts63[i * 3 + 1] - wy;
    const dz = pts63[i * 3 + 2] - wz;
    rel[i * 3] = dx;
    rel[i * 3 + 1] = dy;
    rel[i * 3 + 2] = dz;
    const d = norm3(dx, dy, dz);
    if (d > scale) scale = d;
  }
  if (scale < 1e-6) scale = 1.0;

  const norm = new Float32Array(63);
  for (let i = 0; i < 63; i += 1) {
    norm[i] = rel[i] / scale;
    feats[i] = norm[i];
  }

  let off = 63;
  // hand_flags: [present, isLeft, isRight]
  feats[off++] = 1.0;
  feats[off++] = handedCode === 1 ? 1.0 : 0.0;
  feats[off++] = handedCode === 2 ? 1.0 : 0.0;

  // wrist_dists (9)
  for (const idx of WRIST_DIST_IDX) {
    feats[off++] = norm3(norm[idx * 3], norm[idx * 3 + 1], norm[idx * 3 + 2]);
  }

  // tip_dists (7)
  for (const [i, j] of ADJ_TIPS) {
    feats[off++] = norm3(
      norm[i * 3] - norm[j * 3],
      norm[i * 3 + 1] - norm[j * 3 + 1],
      norm[i * 3 + 2] - norm[j * 3 + 2],
    );
  }

  // angles (10)
  for (const [a, b, c] of ANGLE_TRIPLES) {
    feats[off++] = cosineAngle(norm, a, b, c);
  }

  // orient: normalized vector to landmark 9 (middle MCP) (3)
  let ox = norm[9 * 3];
  let oy = norm[9 * 3 + 1];
  let oz = norm[9 * 3 + 2];
  const oNorm = norm3(ox, oy, oz);
  if (oNorm > 1e-6) {
    ox /= oNorm;
    oy /= oNorm;
    oz /= oNorm;
  }
  feats[off++] = ox;
  feats[off++] = oy;
  feats[off++] = oz;

  return { feats, scale };
}

/**
 * Convert (2, 21, 3) landmarks (flat Float32Array of length 126) and handedness codes
 * into the exact 197-D float32 feature vector expected by signsence_landmarks.tflite.
 */
export function extractLandmarkFeatures(coords126, handed2, nHands) {
  const c0 = coords126.subarray(0, 63);
  const c1 = coords126.subarray(63, 126);
  const { feats: f0, scale: s0 } = singleHandFeatures(c0, handed2[0] | 0);
  const { feats: f1, scale: s1 } = singleHandFeatures(c1, handed2[1] | 0);

  const out = new Float32Array(TOTAL_LANDMARK_FEAT_DIM);
  out.set(f0, 0);
  out.set(f1, HAND_FEAT_DIM);

  const crossOff = HAND_FEAT_DIM * 2;
  out[crossOff] = nHands / 2.0;
  if (nHands >= 2 && s0 > 0 && s1 > 0) {
    const meanScale = 0.5 * (s0 + s1);
    const wdx = (c1[WRIST * 3] - c0[WRIST * 3]) / meanScale;
    const wdy = (c1[WRIST * 3 + 1] - c0[WRIST * 3 + 1]) / meanScale;
    const wdz = (c1[WRIST * 3 + 2] - c0[WRIST * 3 + 2]) / meanScale;
    out[crossOff + 1] = wdx;
    out[crossOff + 2] = wdy;
    out[crossOff + 3] = wdz;
    out[crossOff + 4] = norm3(wdx, wdy, wdz);
    out[crossOff + 5] = norm3(
      c1[8 * 3] - c0[8 * 3],
      c1[8 * 3 + 1] - c0[8 * 3 + 1],
      c1[8 * 3 + 2] - c0[8 * 3 + 2],
    ) / meanScale;
    out[crossOff + 6] = norm3(
      c1[4 * 3] - c0[4 * 3],
      c1[4 * 3 + 1] - c0[4 * 3 + 1],
      c1[4 * 3 + 2] - c0[4 * 3 + 2],
    ) / meanScale;
  }

  return out;
}

function handedCategory(handedEntry) {
  if (!handedEntry) return '';
  if (typeof handedEntry === 'string') return handedEntry;
  if (Array.isArray(handedEntry) && handedEntry.length > 0) {
    return handedEntry[0]?.categoryName ?? handedEntry[0]?.category_name ?? '';
  }
  return handedEntry.categoryName ?? handedEntry.category_name ?? '';
}

function handedScore(handedEntry) {
  if (!handedEntry) return 1.0;
  if (Array.isArray(handedEntry) && handedEntry.length > 0) {
    const s = handedEntry[0]?.score;
    return typeof s === 'number' ? s : 1.0;
  }
  return typeof handedEntry.score === 'number' ? handedEntry.score : 1.0;
}

/**
 * Convert MediaPipe HandLandmarker output to aspect-corrected (coords126, handed2, nHands).
 */
export function mediapipeResultToArrays(
  handLandmarksList,
  handednessList = null,
  frameWidth = 1,
  frameHeight = 1,
) {
  const coords = new Float32Array(2 * 21 * 3);
  const handed = new Int8Array(2);
  if (!handLandmarksList || handLandmarksList.length === 0) {
    return { coords, handed, nHands: 0 };
  }

  const aspect = frameHeight > 0 ? frameWidth / frameHeight : 1.0;
  const nHands = Math.min(handLandmarksList.length, 2);
  const order = Array.from({ length: nHands }, (_, i) => i).sort(
    (a, b) => (handLandmarksList[a]?.[0]?.x ?? 0) - (handLandmarksList[b]?.[0]?.x ?? 0),
  );

  for (let slot = 0; slot < nHands; slot += 1) {
    const hIdx = order[slot];
    const hand = handLandmarksList[hIdx] || [];
    const base = slot * 63;
    for (let lmI = 0; lmI < Math.min(hand.length, 21); lmI += 1) {
      const lm = hand[lmI];
      coords[base + lmI * 3] = lm.x * aspect;
      coords[base + lmI * 3 + 1] = lm.y;
      coords[base + lmI * 3 + 2] = (lm.z ?? 0) * aspect;
    }
    if (handednessList && hIdx < handednessList.length) {
      const cat = handedCategory(handednessList[hIdx]);
      if (cat) {
        handed[slot] = cat === 'Left' ? 1 : 2;
      }
    }
  }

  return { coords, handed, nHands };
}

/**
 * Compute square crop bounding box around all detected hands (exact port of SignSence).
 */
export function computeHandCropBox(
  handLandmarksList,
  frameWidth,
  frameHeight,
  padRatio = null,
) {
  if (!handLandmarksList || handLandmarksList.length === 0) {
    const side = Math.min(frameWidth, frameHeight);
    const x1 = Math.floor((frameWidth - side) / 2);
    const y1 = Math.floor((frameHeight - side) / 2);
    return { x1, y1, x2: x1 + side, y2: y1 + side };
  }

  const effPad = padRatio ?? (handLandmarksList.length >= 2 ? 0.35 : 0.55);
  let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
  for (const hand of handLandmarksList) {
    for (const lm of hand) {
      const px = lm.x * frameWidth;
      const py = lm.y * frameHeight;
      if (px < minX) minX = px;
      if (px > maxX) maxX = px;
      if (py < minY) minY = py;
      if (py > maxY) maxY = py;
    }
  }

  const cx = 0.5 * (minX + maxX);
  const cy = 0.5 * (minY + maxY);
  const side = Math.max(maxX - minX, maxY - minY, 64.0) * (1.0 + 2.0 * effPad);
  const half = 0.5 * side;

  let x1 = Math.max(0, Math.round(cx - half));
  let y1 = Math.max(0, Math.round(cy - half));
  let x2 = Math.min(frameWidth, Math.round(cx + half));
  let y2 = Math.min(frameHeight, Math.round(cy + half));
  if (x2 <= x1 || y2 <= y1) {
    x1 = 0; y1 = 0; x2 = frameWidth; y2 = frameHeight;
  }
  return { x1, y1, x2, y2 };
}

/**
 * Drop low-confidence, tiny/out-of-frame, or duplicate overlapping hand detections.
 */
export function filterValidHands(
  result,
  { minScore = 0.45, minSpan = 0.04, dedupDist = 0.03 } = {},
) {
  const rawHands = result?.landmarks ?? result?.hand_landmarks ?? [];
  const rawHanded = result?.handedness ?? [];
  if (!rawHands.length) return { hands: [], handedness: [] };

  const candidates = [];
  for (let i = 0; i < rawHands.length; i += 1) {
    const lms = rawHands[i];
    if (!lms || lms.length < 21) continue;
    const handed = i < rawHanded.length ? rawHanded[i] : null;
    const score = handedScore(handed);
    if (score < minScore) continue;

    let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
    let sumX = 0, sumY = 0;
    for (let j = 0; j < lms.length; j += 1) {
      const x = lms[j].x;
      const y = lms[j].y;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      sumX += x;
      sumY += y;
    }
    const span = Math.max(maxX - minX, maxY - minY);
    if (span < minSpan) continue;
    const cx = sumX / lms.length;
    const cy = sumY / lms.length;
    if (cx < -0.05 || cx > 1.05 || cy < -0.05 || cy > 1.05) continue;
    candidates.push({ score, cx, cy, lms, handed });
  }

  candidates.sort((a, b) => b.score - a.score);
  const keptHands = [];
  const keptHanded = [];
  const keptCenters = [];
  for (const c of candidates) {
    let dup = false;
    for (const [kx, ky] of keptCenters) {
      if (Math.hypot(c.cx - kx, c.cy - ky) < dedupDist) {
        dup = true;
        break;
      }
    }
    if (dup) continue;
    keptCenters.push([c.cx, c.cy]);
    keptHands.push(c.lms);
    keptHanded.push(c.handed);
  }

  return { hands: keptHands, handedness: keptHanded };
}

/**
 * Exact adaptive fusion + hand-count masking ported from SignSence HybridPredictor.
 */
export class SignSenceFusion {
  constructor(classNames, landmarkWeight = DEFAULT_LANDMARK_WEIGHT) {
    this.classNames = Array.isArray(classNames) ? classNames.map(String) : [];
    this.landmarkWeight = landmarkWeight;
    this.twoHandMask = Float32Array.from(
      this.classNames,
      (name) => (TWO_HAND_GESTURES.has(name) ? 1.0 : 0.0),
    );
    this.oneHandMask = Float32Array.from(
      this.classNames,
      (name) => (SEPARATED_TWO_HAND_GESTURES.has(name) ? 0.0 : 1.0),
    );
    this.overlapIndices = new Set();
    this.classNames.forEach((name, idx) => {
      if (OVERLAPPING_TWO_HAND_GESTURES.has(name)) {
        this.overlapIndices.add(idx);
      }
    });
  }

  applyHandCountMask(probs, nHands) {
    if (!probs || probs.length !== this.classNames.length || nHands <= 0) {
      return probs;
    }
    const mask = nHands >= 2 ? this.twoHandMask : this.oneHandMask;
    const masked = new Float32Array(probs.length);
    let total = 0;
    for (let i = 0; i < probs.length; i += 1) {
      const v = probs[i] * mask[i];
      masked[i] = v;
      total += v;
    }
    if (total > 1e-12) {
      for (let i = 0; i < masked.length; i += 1) masked[i] /= total;
      return masked;
    }
    let count = 0;
    for (let i = 0; i < mask.length; i += 1) count += mask[i];
    if (count > 0) {
      for (let i = 0; i < masked.length; i += 1) masked[i] = mask[i] / count;
      return masked;
    }
    return probs;
  }

  fuseProbabilities(lmProbs, cnnProbs, nHands) {
    if (lmProbs && !cnnProbs) return this.applyHandCountMask(lmProbs, nHands);
    if (!lmProbs && cnnProbs) return this.applyHandCountMask(cnnProbs, nHands);
    if (!lmProbs && !cnnProbs) return null;

    const lm = this.applyHandCountMask(lmProbs, nHands);
    const cnn = this.applyHandCountMask(cnnProbs, nHands);

    let lmConf = 0;
    let cnnConf = 0;
    let cnnTop = 0;
    for (let i = 0; i < lm.length; i += 1) {
      if (lm[i] > lmConf) lmConf = lm[i];
      if (cnn[i] > cnnConf) {
        cnnConf = cnn[i];
        cnnTop = i;
      }
    }

    let baseLm;
    if (nHands >= 2) {
      baseLm = 0.65;
    } else if (this.overlapIndices.has(cnnTop) && cnnConf >= 0.45) {
      baseLm = 0.30;
    } else {
      baseLm = this.landmarkWeight;
    }

    const wLm = baseLm * Math.max(lmConf, 0.05);
    const wCnn = (1.0 - baseLm) * Math.max(cnnConf, 0.05);
    const denom = wLm + wCnn;
    const fused = new Float32Array(lm.length);
    for (let i = 0; i < lm.length; i += 1) {
      fused[i] = (wLm * lm[i] + wCnn * cnn[i]) / denom;
    }
    return this.applyHandCountMask(fused, nHands);
  }
}

/**
 * Exact EMA probability smoother with hand-count bucket reset.
 */
export class SignSenceEmaSmoother {
  constructor(alpha = DEFAULT_EMA_ALPHA, noHandResetFrames = 3) {
    this.alpha = alpha;
    this.noHandResetFrames = noHandResetFrames;
    this.emaProbs = null;
    this.lastHandBucket = 0;
    this.noHandFrames = 0;
  }

  reset() {
    this.emaProbs = null;
    this.lastHandBucket = 0;
    this.noHandFrames = 0;
  }

  update(probs, nHands) {
    if (!probs || nHands <= 0) {
      this.noHandFrames += 1;
      if (this.noHandFrames >= this.noHandResetFrames) {
        this.emaProbs = null;
        this.lastHandBucket = 0;
      }
      return null;
    }
    this.noHandFrames = 0;
    const bucket = nHands >= 2 ? 2 : 1;
    if (bucket !== this.lastHandBucket || !this.emaProbs || this.emaProbs.length !== probs.length) {
      this.emaProbs = Float32Array.from(probs);
      this.lastHandBucket = bucket;
      return this.emaProbs;
    }
    const a = this.alpha;
    const b = 1.0 - a;
    for (let i = 0; i < probs.length; i += 1) {
      this.emaProbs[i] = a * probs[i] + b * this.emaProbs[i];
    }
    return this.emaProbs;
  }
}

export function topKFromProbs(probs, classNames, k = 3) {
  if (!probs || !classNames?.length) return [];
  const indices = Array.from({ length: probs.length }, (_, i) => i);
  indices.sort((a, b) => probs[b] - probs[a]);
  return indices.slice(0, k).map((idx) => ({
    index: idx,
    rawLabel: classNames[idx],
    label: formatSignLabel(classNames[idx]),
    confidence: probs[idx],
  }));
}

/**
 * Converts frame-level smoothed predictions into stable, deduplicated, ordered caption events.
 * Distinguishes partial (isFinal: false) from finalized (isFinal: true) predictions.
 */
export class SignSenceCaptionStabilizer {
  constructor({
    threshold = DEFAULT_THRESHOLD,
    confirmHits = 3,
    strongConfidence = 0.78,
    strongConfirmHits = 2,
    repeatCooldownMs = 1500,
    noHandRearmFrames = 3,
    partialIntervalMs = 250,
  } = {}) {
    this.threshold = threshold;
    this.confirmHits = confirmHits;
    this.strongConfidence = strongConfidence;
    this.strongConfirmHits = strongConfirmHits;
    this.repeatCooldownMs = repeatCooldownMs;
    this.noHandRearmFrames = noHandRearmFrames;
    this.partialIntervalMs = partialIntervalMs;
    this.reset();
  }

  reset() {
    this.candidateRaw = '';
    this.candidateHits = 0;
    this.lastFinalRaw = '';
    this.lastFinalAt = 0;
    this.lastPartialRaw = '';
    this.lastPartialAt = 0;
    this.noHandFrames = 0;
    this.seq = 0;
  }

  observeNoHand() {
    this.noHandFrames += 1;
    this.candidateRaw = '';
    this.candidateHits = 0;
    if (this.noHandFrames >= this.noHandRearmFrames) {
      this.lastFinalRaw = '';
      this.lastPartialRaw = '';
    }
    return null;
  }

  observe({ rawLabel, confidence, handsDetected = 1, nowMs = Date.now(), top3 = [] }) {
    const cleanRaw = typeof rawLabel === 'string' ? rawLabel.trim() : '';
    const text = formatSignLabel(cleanRaw);
    if (!cleanRaw || !text || handsDetected <= 0) {
      return this.observeNoHand();
    }

    this.noHandFrames = 0;

    if (confidence < this.threshold) {
      this.candidateRaw = '';
      this.candidateHits = 0;
      return {
        status: 'uncertain',
        word: text,
        text,
        rawLabel: cleanRaw,
        score: confidence,
        confidence,
        handsDetected,
        top3,
        isFinal: false,
        uncertain: true,
        timestamp: nowMs,
        source: 'signsense',
      };
    }

    // Suppress duplicate partials AND finalized captions until cooldown expires or hands drop/change sign.
    if (cleanRaw === this.lastFinalRaw && nowMs - this.lastFinalAt < this.repeatCooldownMs) {
      this.candidateHits = 0;
      return null;
    }

    if (cleanRaw === this.candidateRaw) {
      this.candidateHits += 1;
    } else {
      this.candidateRaw = cleanRaw;
      this.candidateHits = 1;
    }

    const needed = confidence >= this.strongConfidence
      ? this.strongConfirmHits
      : this.confirmHits;

    if (this.candidateHits < needed) {
      if (cleanRaw !== this.lastPartialRaw || nowMs - this.lastPartialAt >= this.partialIntervalMs) {
        this.lastPartialRaw = cleanRaw;
        this.lastPartialAt = nowMs;
        return {
          status: 'partial',
          word: text,
          text,
          rawLabel: cleanRaw,
          score: confidence,
          confidence,
          handsDetected,
          top3,
          isFinal: false,
          uncertain: false,
          timestamp: nowMs,
          source: 'signsense',
        };
      }
      return null;
    }

    this.seq += 1;
    this.lastFinalRaw = cleanRaw;
    this.lastFinalAt = nowMs;
    this.lastPartialRaw = '';
    this.candidateHits = 0;

    return {
      status: 'recognized',
      seq: this.seq,
      word: text,
      text,
      rawLabel: cleanRaw,
      score: confidence,
      confidence,
      handsDetected,
      top3,
      isFinal: true,
      uncertain: false,
      timestamp: nowMs,
      source: 'signsense',
    };
  }
}

/**
 * Convert an RGBA Uint8ClampedArray (224 * 224 * 4) from Canvas ImageData
 * into float32 RGB normalized by 1/255.0 (exact match to SignSence app.py).
 */
export function rgbaToNormalizedRgb(rgba, pixelCount = IMAGE_SIZE * IMAGE_SIZE) {
  const out = new Float32Array(pixelCount * 3);
  const inv255 = 1.0 / 255.0;
  for (let i = 0, j = 0; i < pixelCount; i += 1, j += 4) {
    out[i * 3] = rgba[j] * inv255;
    out[i * 3 + 1] = rgba[j + 1] * inv255;
    out[i * 3 + 2] = rgba[j + 2] * inv255;
  }
  return out;
}
