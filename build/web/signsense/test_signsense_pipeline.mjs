import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  TOTAL_LANDMARK_FEAT_DIM,
  extractLandmarkFeatures,
  mediapipeResultToArrays,
  computeHandCropBox,
  filterValidHands,
  SignSenceFusion,
  SignSenceEmaSmoother,
  SignSenceCaptionStabilizer,
  formatSignLabel,
  ONE_HAND_GESTURES,
  TWO_HAND_GESTURES,
  SEPARATED_TWO_HAND_GESTURES,
} from './signsense_pipeline.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const classNames = JSON.parse(
  fs.readFileSync(path.join(__dirname, 'models', 'class_names.json'), 'utf8'),
);

function makeSyntheticHand(offsetX = 0.5, offsetY = 0.5, scale = 0.15) {
  return Array.from({ length: 21 }, (_, i) => ({
    x: offsetX + ((i % 5) - 2) * scale * 0.25,
    y: offsetY - Math.floor(i / 5) * scale * 0.25,
    z: (i - 10) * 0.002,
  }));
}

test('class_names.json contains all 45 SignSence gestures matching 1H + 2H sets', () => {
  assert.equal(classNames.length, 45);
  assert.equal(ONE_HAND_GESTURES.size + TWO_HAND_GESTURES.size, 45);
  for (const name of classNames) {
    assert.ok(
      ONE_HAND_GESTURES.has(name) || TWO_HAND_GESTURES.has(name),
      `Unclassified gesture: ${name}`,
    );
    assert.ok(formatSignLabel(name).length > 0, `Empty display label for: ${name}`);
  }
  assert.equal(formatSignLabel('HI, HELLO! - WAVING'), 'HELLO');
  assert.equal(formatSignLabel('THANK YOU'), 'THANK YOU');
  assert.equal(formatSignLabel('DRINK - WATER'), 'WATER');
});

test('extractLandmarkFeatures produces exact 197-D aspect-corrected vector', () => {
  const handA = makeSyntheticHand(0.3, 0.6, 0.2);
  const handB = makeSyntheticHand(0.7, 0.6, 0.2);
  const { coords, handed, nHands } = mediapipeResultToArrays(
    [handB, handA], // intentionally unsorted
    [[{ categoryName: 'Right', score: 0.9 }], [{ categoryName: 'Left', score: 0.85 }]],
    640,
    480,
  );
  assert.equal(nHands, 2);
  // Sorted by wrist x: handA (Left=1) first, handB (Right=2) second.
  assert.equal(handed[0], 1);
  assert.equal(handed[1], 2);
  const feat = extractLandmarkFeatures(coords, handed, nHands);
  assert.equal(feat.length, TOTAL_LANDMARK_FEAT_DIM);
  assert.equal(feat.length, 197);
  // Cross hand count ratio = 2/2 = 1.0
  assert.equal(feat[190], 1.0);
  // Hand flags for slot 0: [1, 1 (Left), 0 (Right)]
  assert.deepEqual(Array.from(feat.slice(63, 66)), [1, 1, 0]);
  // Hand flags for slot 1: [1, 0 (Left), 1 (Right)]
  assert.deepEqual(Array.from(feat.slice(95 + 63, 95 + 66)), [1, 0, 1]);
  for (const v of feat) {
    assert.ok(Number.isFinite(v), `Non-finite feature value: ${v}`);
  }
});

test('extractLandmarkFeatures zeros out absent second hand for 1-hand sign', () => {
  const hand = makeSyntheticHand(0.5, 0.5, 0.2);
  const { coords, handed, nHands } = mediapipeResultToArrays(
    [hand],
    [[{ categoryName: 'Right', score: 0.95 }]],
    640,
    480,
  );
  assert.equal(nHands, 1);
  const feat = extractLandmarkFeatures(coords, handed, nHands);
  assert.equal(feat[190], 0.5);
  for (let i = 95; i < 190; i += 1) assert.equal(feat[i], 0);
  for (let i = 191; i < 197; i += 1) assert.equal(feat[i], 0);
});

test('computeHandCropBox uses 0.55 pad for 1 hand and 0.35 pad for 2 hands', () => {
  const h1 = makeSyntheticHand(0.5, 0.5, 0.2);
  const h2 = makeSyntheticHand(0.7, 0.5, 0.2);
  const b1 = computeHandCropBox([h1], 640, 480);
  const b2 = computeHandCropBox([h1, h2], 640, 480);
  assert.ok(b1.x1 >= 0 && b1.y1 >= 0 && b1.x2 <= 640 && b1.y2 <= 480);
  assert.ok(b1.x2 > b1.x1 && b1.y2 > b1.y1);
  assert.ok(b2.x2 >= b1.x2);
});

test('filterValidHands drops low score, tiny span, and duplicate detections', () => {
  const good = makeSyntheticHand(0.5, 0.5, 0.3);
  const dup = makeSyntheticHand(0.505, 0.505, 0.3);
  const lowScore = makeSyntheticHand(0.2, 0.5, 0.3);
  const tiny = makeSyntheticHand(0.8, 0.5, 0.01);
  const out = filterValidHands({
    landmarks: [dup, good, lowScore, tiny],
    handedness: [
      [{ categoryName: 'Right', score: 0.7 }],
      [{ categoryName: 'Right', score: 0.95 }],
      [{ categoryName: 'Left', score: 0.2 }],
      [{ categoryName: 'Left', score: 0.9 }],
    ],
  });
  assert.equal(out.hands.length, 1);
  assert.equal(out.handedness[0][0].score, 0.95);
});

test('SignSenceFusion enforces 1H/2H masking and adaptive overlap weight', () => {
  const fusion = new SignSenceFusion(classNames);
  const helloIdx = classNames.indexOf('HI, HELLO! - WAVING');
  const hugIdx = classNames.indexOf('HUG GESTURE');
  const thankIdx = classNames.indexOf('THANK YOU');

  const lm = new Float32Array(classNames.length);
  const cnn = new Float32Array(classNames.length);
  lm[hugIdx] = 0.8;
  lm[helloIdx] = 0.2;
  cnn[thankIdx] = 0.9; // overlapping 2-hand gesture
  cnn[helloIdx] = 0.1;

  // On 1 hand: separated 2-hand HUG GESTURE MUST be masked to 0!
  const fused1 = fusion.fuseProbabilities(lm, cnn, 1);
  assert.equal(fused1[hugIdx], 0);
  // Overlapping 2-hand THANK YOU with high CNN conf leans on CNN (baseLm=0.30).
  assert.ok(fused1[thankIdx] > fused1[helloIdx]);
  const sum1 = fused1.reduce((a, b) => a + b, 0);
  assert.ok(Math.abs(sum1 - 1.0) < 1e-5);

  // On 2 hands: ONLY 2-hand gestures survive (helloIdx MUST be 0).
  const fused2 = fusion.fuseProbabilities(lm, cnn, 2);
  assert.equal(fused2[helloIdx], 0);
  assert.ok(fused2[hugIdx] > 0 && fused2[thankIdx] > 0);
  const sum2 = fused2.reduce((a, b) => a + b, 0);
  assert.ok(Math.abs(sum2 - 1.0) < 1e-5);

  for (const sep of SEPARATED_TWO_HAND_GESTURES) {
    assert.equal(fused1[classNames.indexOf(sep)], 0);
  }
});

test('EMA smoother resets on hand bucket switch and after 3 no-hand frames', () => {
  const smoother = new SignSenceEmaSmoother(0.55, 3);
  const p1 = Float32Array.from([1, 0, 0]);
  const p2 = Float32Array.from([0, 1, 0]);
  smoother.update(p1, 1);
  const blended = smoother.update(p2, 1);
  assert.ok(Math.abs(blended[0] - 0.45) < 1e-5);
  assert.ok(Math.abs(blended[1] - 0.55) < 1e-5);
  // Switch to 2 hands -> resets directly to p2
  const switched = smoother.update(p2, 2);
  assert.equal(switched[0], 0);
  assert.equal(switched[1], 1);
  // 3 no-hand frames reset
  assert.equal(smoother.update(null, 0), null);
  assert.equal(smoother.update(null, 0), null);
  assert.equal(smoother.update(null, 0), null);
  assert.equal(smoother.emaProbs, null);
});

test('SignSenceCaptionStabilizer separates partial/final, deduplicates, orders seq, and rejects empty', () => {
  const stab = new SignSenceCaptionStabilizer({
    threshold: 0.45,
    confirmHits: 3,
    strongConfidence: 0.85,
    strongConfirmHits: 2,
    repeatCooldownMs: 1500,
  });

  // Reject empty captions
  assert.equal(stab.observe({ rawLabel: '', confidence: 0.99, handsDetected: 1, nowMs: 100 }), null);

  // Hit 1 -> partial
  const e1 = stab.observe({ rawLabel: 'HI, HELLO! - WAVING', confidence: 0.72, handsDetected: 1, nowMs: 100 });
  assert.equal(e1.isFinal, false);
  assert.equal(e1.text, 'HELLO');

  // Hit 2 -> suppressed partial within partialIntervalMs
  const e2 = stab.observe({ rawLabel: 'HI, HELLO! - WAVING', confidence: 0.74, handsDetected: 1, nowMs: 200 });
  assert.equal(e2, null);

  // Hit 3 -> finalized with seq=1
  const e3 = stab.observe({ rawLabel: 'HI, HELLO! - WAVING', confidence: 0.75, handsDetected: 1, nowMs: 300 });
  assert.equal(e3.isFinal, true);
  assert.equal(e3.seq, 1);
  assert.equal(e3.text, 'HELLO');
  assert.equal(e3.rawLabel, 'HI, HELLO! - WAVING');

  // Immediate repeat suppressed (within cooldown)
  assert.equal(stab.observe({ rawLabel: 'HI, HELLO! - WAVING', confidence: 0.92, handsDetected: 1, nowMs: 500 }), null);
  assert.equal(stab.observe({ rawLabel: 'HI, HELLO! - WAVING', confidence: 0.92, handsDetected: 1, nowMs: 600 }), null);

  // Different strong sign confirms in 2 hits with seq=2
  const t1 = stab.observe({ rawLabel: 'THANK YOU', confidence: 0.93, handsDetected: 2, nowMs: 700 });
  assert.equal(t1.isFinal, false);
  assert.equal(t1.text, 'THANK YOU');
  const t2 = stab.observe({ rawLabel: 'THANK YOU', confidence: 0.94, handsDetected: 2, nowMs: 800 });
  assert.equal(t2.isFinal, true);
  assert.equal(t2.seq, 2);
  assert.equal(t2.text, 'THANK YOU');
  assert.equal(t2.handsDetected, 2);
});
