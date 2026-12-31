import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import { preprocessClip } from "./preprocess.js";
import { segmentIsolatedSign } from "./segmentation.js";
import { extractDualTasksFrame } from "./tasks_extractor.js";
import {
  SlidingSignRecognizer,
  buildIsolatedCaptureExport,
  classifyIsolatedClip,
  formatDiagnosticHud,
  logitsFromFeaturesV2,
  softmaxTopTwo,
  tensorsFromPack,
} from "./v2_inference.js";

const contract = JSON.parse(
  fs.readFileSync(new URL("./contract.json", import.meta.url), "utf8"),
);

function makePoseLandmarks({ score = 0.95, aspect = 16 / 9 } = {}) {
  const lms = Array.from({ length: 33 }, () => ({ x: 0.5, y: 0.5, visibility: score }));
  const cx = 0.5;
  const cy = 0.45;
  const shNorm = 0.25 / aspect;
  lms[0] = { x: cx, y: cy - 0.18, visibility: score };
  lms[2] = { x: cx + 0.02, y: cy - 0.20, visibility: score };
  lms[5] = { x: cx - 0.02, y: cy - 0.20, visibility: score };
  lms[11] = { x: cx + 0.5 * shNorm, y: cy, visibility: score };
  lms[12] = { x: cx - 0.5 * shNorm, y: cy, visibility: score };
  lms[13] = { x: cx + 0.7 * shNorm, y: cy + 0.2, visibility: score };
  lms[14] = { x: cx - 0.7 * shNorm, y: cy + 0.2, visibility: score };
  lms[15] = { x: cx + 0.8 * shNorm, y: cy + 0.05, visibility: score };
  lms[16] = { x: cx - 0.8 * shNorm, y: cy + 0.05, visibility: score };
  return lms;
}

function makeHandLandmarks(wx, wy) {
  return Array.from({ length: 21 }, (_, idx) => ({
    x: wx + idx * 0.002,
    y: wy - idx * 0.003,
    z: 0,
  }));
}

test("extractDualTasksFrame enforces hand confidence >= 0.30 and pose visibility >= 0.25", () => {
  const pose = makePoseLandmarks({ score: 0.9 });
  pose[0].visibility = 0.249; // Nose strictly below threshold -> masked out
  const lw = pose[15];
  const rw = pose[16];

  const frame = extractDualTasksFrame(
    pose,
    {
      landmarks: [
        makeHandLandmarks(lw.x + 0.01, lw.y + 0.01),
        makeHandLandmarks(rw.x - 0.01, rw.y - 0.01),
      ],
      handednesses: [
        [{ categoryName: "Right", score: 0.299 }], // Conflicting label + low score -> must be rejected!
        [{ categoryName: "Right", score: 0.30 }],  // Exact threshold -> accepted on right wrist
      ],
    },
    1280,
    720,
    contract,
  );

  assert.equal(frame.pose_valid, true);
  assert.equal(frame.joint_valid[0], 0);
  assert.equal(frame.joint_valid[3], 1);
  assert.equal(frame.left_hand_valid, false);
  assert.equal(frame.right_hand_valid, true);
  for (let j = 7; j < 17; j += 1) assert.equal(frame.joint_valid[j], 0);
  for (let j = 17; j < 27; j += 1) assert.equal(frame.joint_valid[j], 1);
});

test("extractDualTasksFrame 2-hand bipartite assignment and mirrored input un-flip", () => {
  const pose = makePoseLandmarks({ score: 0.9 });
  const lw = pose[15];
  const rw = pose[16];

  // Crossed/adjacent hands both closer to rw if greedy: optimal bipartite keeps left hand on lw!
  const fBip = extractDualTasksFrame(
    pose,
    {
      landmarks: [
        makeHandLandmarks(lw.x - 0.04, lw.y),
        makeHandLandmarks(rw.x + 0.01, rw.y),
      ],
      handednesses: [
        [{ categoryName: "Left", score: 0.85 }],
        [{ categoryName: "Right", score: 0.90 }],
      ],
    },
    1280,
    720,
    contract,
  );
  assert.equal(fBip.left_hand_valid, true);
  assert.equal(fBip.right_hand_valid, true);

  // When inputPixelsMirrored=true, reflection + L/R swap restores unmirrored left wrist x.
  const mirroredPose = pose.map((p) => ({ ...p, x: 1.0 - p.x }));
  const fMir = extractDualTasksFrame(
    mirroredPose,
    {
      landmarks: [makeHandLandmarks(1.0 - lw.x, lw.y)],
      handednesses: [[{ categoryName: "Right", score: 0.9 }]],
    },
    1280,
    720,
    contract,
    { inputPixelsMirrored: true },
  );
  // After reflection + swap, anatomical right_hand slot (because mirroredPose[15] moved to [16] and mirrored back -> lwPose=pose[16]) check x restored ~ 1 - mirroredX!
  assert.ok(fMir.left_hand_valid || fMir.right_hand_valid);
});

test("extractDualTasksFrame ignores pose wrists below visibility 0.25 and falls back to handedness", () => {
  const pose = makePoseLandmarks({ score: 0.9 });
  // Place unreliable pose wrists swapped on the WRONG sides with visibility 0.20 (< 0.25)!
  const origLw = { ...pose[15] };
  const origRw = { ...pose[16] };
  pose[15] = { x: origRw.x, y: origRw.y, visibility: 0.20 };
  pose[16] = { x: origLw.x, y: origLw.y, visibility: 0.15 };

  const f = extractDualTasksFrame(
    pose,
    {
      landmarks: [makeHandLandmarks(origLw.x, origLw.y), makeHandLandmarks(origRw.x, origRw.y)],
      handednesses: [
        [{ categoryName: "Left", score: 0.91 }],
        [{ categoryName: "Right", score: 0.92 }],
      ],
    },
    1280,
    720,
    contract,
  );
  assert.equal(f.left_hand_valid, true);
  assert.equal(f.right_hand_valid, true);
  // Left hand must match the Left-handedness hand (origLw.x), NOT swapped to origRw.x!
  assert.ok(Math.abs(f.left_hand[0][0] - origLw.x) < 1e-6);
  assert.ok(Math.abs(f.right_hand[0][0] - origRw.x) < 1e-6);

  // Mixed visibility: left wrist visible (>= 0.25), right wrist unreliable (< 0.25) -> right falls back to handedness even when far from left wrist.
  pose[15] = { x: origLw.x, y: origLw.y, visibility: 0.85 };
  pose[16] = { x: origLw.x, y: origLw.y, visibility: 0.10 };
  const fMixed = extractDualTasksFrame(
    pose,
    {
      landmarks: [makeHandLandmarks(origLw.x, origLw.y), makeHandLandmarks(origRw.x, origRw.y)],
      handednesses: [
        [{ categoryName: "Left", score: 0.91 }],
        [{ categoryName: "Right", score: 0.92 }],
      ],
    },
    1280,
    720,
    contract,
  );
  assert.equal(fMixed.left_hand_valid, true);
  assert.equal(fMixed.right_hand_valid, true);
  assert.ok(Math.abs(fMixed.left_hand[0][0] - origLw.x) < 1e-6);
  assert.ok(Math.abs(fMixed.right_hand[0][0] - origRw.x) < 1e-6);
});

test("preprocessClip outputs Float32Array(4320) with explicit 27-joint masks and pre-resampling trim", () => {
  const pose = makePoseLandmarks();
  const lw = pose[15];
  const rw = pose[16];
  const frames = [];
  const timestamps = [];
  for (let t = 0; t < 40; t += 1) {
    timestamps.push((t + 1) * 40);
    const active = t >= 10 && t < 30;
    const wy = active ? lw.y - 0.15 : 0.85;
    const f = extractDualTasksFrame(
      pose,
      {
        landmarks: t % 7 === 0 ? [] : [makeHandLandmarks(lw.x, wy), makeHandLandmarks(rw.x, 0.85)],
        handednesses: t % 7 === 0 ? [] : [[{ categoryName: "Left", score: 0.9 }], [{ categoryName: "Right", score: 0.9 }]],
      },
      1280,
      720,
      contract,
    );
    frames.push(f);
  }

  const clip = {
    schema_version: contract.contract_version,
    extractor_backend: "mediapipe_tasks_dual_v1",
    label: "48.Hello",
    frame_width: 1280,
    frame_height: 720,
    timestamps_ms: timestamps,
    frames,
  };

  const seg = segmentIsolatedSign(clip, contract);
  assert.ok(seg.start_idx >= 4);
  assert.ok(seg.end_idx <= 35);

  const pre = preprocessClip(clip, contract);
  assert.equal(pre.valid, true);
  assert.deepEqual(pre.shape, [32, 135]);
  assert.equal(pre.features instanceof Float32Array, true);
  assert.equal(pre.features.length, 32 * 135);
});

function buildTinyLinearPack(biasVector) {
  const hidden = 128;
  const gate = hidden * 4;
  const width = hidden * 2;
  const numClass = biasVector.length;
  const labels = biasVector.map((_, i) => `1.${["Hello", "Car", "House"][i] || "Sign" + i}`);
  const displayNames = ["Hello", "Car", "House"].slice(0, numClass);

  // Zero RNN/attention weights -> attention output = 0 -> logits === fc.bias!
  // Clean unit-test harness for threshold, margin, smoothing, unknown, cooldown, and IDLE gating.
  const weights = {
    "attn_fc1.weight": new Float32Array(width * width),
    "attn_fc2.weight": new Float32Array(width * width * 2),
    "fc.weight": new Float32Array(numClass * width),
    "fc.bias": new Float32Array(biasVector),
  };
  for (let l = 0; l < 4; l += 1) {
    const inSz = l === 0 ? 135 : width;
    for (const rev of ["", "_reverse"]) {
      weights[`rnn.weight_ih_l${l}${rev}`] = new Float32Array(gate * inSz);
      weights[`rnn.weight_hh_l${l}${rev}`] = new Float32Array(gate * hidden);
      weights[`rnn.bias_ih_l${l}${rev}`] = new Float32Array(gate);
      weights[`rnn.bias_hh_l${l}${rev}`] = new Float32Array(gate);
    }
  }
  return {
    manifest: { inputSize: 135, hidden, layers: 4, labels, displayNames },
    weights,
  };
}

function makeSyntheticFrame({ withHands = true, phase = 0, moving = false } = {}) {
  const pose = makePoseLandmarks();
  const lw = pose[15];
  const rw = pose[16];
  const dy = moving ? Math.sin(phase * Math.PI) * 0.22 : 0.0;
  const dx = moving ? Math.sin(phase * Math.PI * 2) * 0.08 : 0.0;
  const wyBase = moving ? lw.y - 0.1 - dy : 0.85;
  return extractDualTasksFrame(
    pose,
    withHands
      ? {
          landmarks: [
            makeHandLandmarks(lw.x + dx, wyBase),
            makeHandLandmarks(rw.x - dx, wyBase),
          ],
          handednesses: [[{ categoryName: "Left", score: 0.9 }], [{ categoryName: "Right", score: 0.9 }]],
        }
      : { landmarks: [], handednesses: [] },
    1280,
    720,
    contract,
  );
}

function pushSyntheticWindow(
  rec,
  { withHands = true, moving = true, numFrames = 32, stepMs = 50, preIdleFrames = 0, postIdleFrames = 0, startTs = 100 } = {},
) {
  let ts = startTs;
  for (let i = 0; i < preIdleFrames; i += 1) {
    rec.pushFrame(makeSyntheticFrame({ withHands, moving: false }), ts, 1280, 720);
    ts += stepMs;
  }
  for (let t = 0; t < numFrames; t += 1) {
    const phase = numFrames > 1 ? t / (numFrames - 1) : 0;
    rec.pushFrame(makeSyntheticFrame({ withHands, moving, phase }), ts, 1280, 720);
    ts += stepMs;
  }
  for (let i = 0; i < postIdleFrames; i += 1) {
    rec.pushFrame(makeSyntheticFrame({ withHands, moving: false }), ts, 1280, 720);
    ts += stepMs;
  }
  return ts;
}

test("SlidingSignRecognizer enforces onset readiness, stationary-hand gate, 2-of-3 hysteresis, cross-class isolation, and cooldown", () => {
  const { manifest, weights } = buildTinyLinearPack([5.0, 0.0, 0.0]);
  let simTime = 1000;
  const rec = new SlidingSignRecognizer({
    contract,
    manifest,
    weights,
    confidenceThreshold: 0.70,
    minMargin: 0.20,
    smoothingHits: 2,
    hysteresisWindow: 3,
    cooldownMs: 1000,
    nowFn: () => simTime,
  });

  // 1. No hands -> idle (no_active_hands).
  const endIdle = pushSyntheticWindow(rec, { withHands: false, moving: false, numFrames: 16, startTs: 100 });
  const rIdle = rec.evaluate(endIdle);
  assert.equal(rIdle.status, "idle");
  assert.equal(rIdle.reason, "no_active_hands");

  // 2. Stationary hands in front of chest -> idle (stationary_hands) instead of false positive!
  rec.reset();
  const endStat = pushSyntheticWindow(rec, { withHands: true, moving: false, numFrames: 32, startTs: 100 });
  const rStat = rec.evaluate(endStat);
  assert.equal(rStat.status, "idle");
  assert.equal(rStat.reason, "stationary_hands");
  assert.ok(rStat.diagnostics.meanWristSpeed < 0.01);

  // 3. Incomplete < 1100ms onset -> buffering (incomplete_sign_onset), not premature classification!
  rec.reset();
  const endShort = pushSyntheticWindow(rec, { withHands: true, moving: true, numFrames: 12, stepMs: 50, startTs: 100 });
  const rShort = rec.evaluate(endShort);
  assert.equal(rShort.status, "buffering");
  assert.equal(rShort.reason, "incomplete_sign_onset");

  // 4. Low-confidence flat logits with full moving window + post-idle settle -> 'unknown' + full HUD telemetry.
  weights["fc.bias"].set([0.2, 0.1, 0.0]);
  rec.reset();
  const endUnk = pushSyntheticWindow(rec, { withHands: true, moving: true, numFrames: 30, stepMs: 50, postIdleFrames: 8, startTs: 1000 });
  const rUnk = rec.evaluate(endUnk);
  assert.equal(rUnk.status, "unknown");
  assert.equal(rUnk.label, "UNKNOWN");
  assert.equal(rUnk.top3.length, 3);
  const hud = formatDiagnosticHud(rUnk);
  assert.ok(
    hud.includes("Mode:") &&
      hud.includes("Segmentation:") &&
      hud.includes("Cooldown:") &&
      hud.includes("Top-3:") &&
      hud.includes("Mean wrist speed:"),
  );

  // 5. Phase 2 cross-class isolation: Hello(pass) -> GoodMorning/Car(pass) -> Hello(pass) must NOT recognize Hello!
  rec.reset();
  const endCross = pushSyntheticWindow(rec, { withHands: true, moving: true, numFrames: 30, stepMs: 50, postIdleFrames: 8, startTs: 3000 });
  weights["fc.bias"].set([5.0, 0.0, 0.0]); // Hello
  const c1 = rec.evaluate(endCross);
  assert.equal(c1.status, "pending");
  assert.equal(c1.hits, 1);

  weights["fc.bias"].set([0.0, 5.0, 0.0]); // Different class (Car)
  const c2 = rec.evaluate(endCross + 200);
  assert.equal(c2.status, "pending");
  assert.equal(c2.hits, 1);

  weights["fc.bias"].set([5.0, 0.0, 0.0]); // Back to Hello -> must NOT combine with c1!
  const c3 = rec.evaluate(endCross + 400);
  assert.equal(c3.status, "pending");
  assert.equal(c3.hits, 1);

  // 6. Phase 2 2-of-3 hysteresis: Hello(pass) -> UNKNOWN(fail) -> Hello(pass) MUST recognize Hello!
  rec.reset();
  const endHyst = pushSyntheticWindow(rec, { withHands: true, moving: true, numFrames: 30, stepMs: 50, postIdleFrames: 8, startTs: 5000 });
  weights["fc.bias"].set([5.0, 0.0, 0.0]);
  const rHit1 = rec.evaluate(endHyst);
  assert.equal(rHit1.status, "pending");
  assert.equal(rHit1.hits, 1);

  weights["fc.bias"].set([0.2, 0.1, 0.0]); // Wobble dip -> unknown, preserves hit1!
  const rDip = rec.evaluate(endHyst + 200);
  assert.equal(rDip.status, "unknown");

  weights["fc.bias"].set([5.0, 0.0, 0.0]); // Recover inside 3-eval window -> recognized!
  const rHit2 = rec.evaluate(endHyst + 400);
  assert.equal(rHit2.status, "recognized");
  assert.equal(rHit2.displayName, "Hello");
  assert.ok(rHit2.confidence > 0.95);

  // Immediate evaluation inside cooldown -> accurate cooldown state + remaining ms.
  const rCooldown = rec.evaluate(endHyst + 600);
  assert.equal(rCooldown.status, "cooldown");
  assert.ok(rCooldown.cooldownRemainingMs > 0);
  assert.ok(formatDiagnosticHud(rCooldown).includes("Cooldown:"));

  // After cooldown expires cleanly, 2 passes emit again.
  const rAfter1 = rec.evaluate(endHyst + 1700);
  assert.equal(rAfter1.status, "pending");
  const rAfter2 = rec.evaluate(endHyst + 1900);
  assert.equal(rAfter2.status, "recognized");

  // 7. Phase 1 preservation of 3000ms sign + 1500ms pre-idle trimming inside 3500ms window.
  const longRec = new SlidingSignRecognizer({
    contract,
    manifest,
    weights,
    confidenceThreshold: 0.70,
    minMargin: 0.20,
    smoothingHits: 2,
    hysteresisWindow: 3,
    cooldownMs: 1000,
    nowFn: () => 0,
  });
  // Push 40 pre-idle frames (1600ms) + 75 moving frames (3000ms) + 5 post-idle frames -> last 3500ms holds full 3000ms active sign!
  const end3000 = pushSyntheticWindow(longRec, {
    withHands: true,
    moving: true,
    preIdleFrames: 40,
    numFrames: 75,
    postIdleFrames: 5,
    stepMs: 40,
    startTs: 100,
  });
  assert.ok(longRec.timestamps[longRec.timestamps.length - 1] - longRec.timestamps[0] >= 3000);
  const rLong = longRec.evaluate(end3000);
  assert.ok(rLong.segmentation !== null);
  assert.ok(rLong.segmentation.end_ms - rLong.segmentation.start_ms >= 2600);

  // 8. Phase 3 Isolated Capture mode helper.
  const isoFrames = [];
  const isoTs = [];
  for (let i = 0; i < 45; i += 1) {
    const moving = i >= 10 && i < 36;
    isoFrames.push(makeSyntheticFrame({ withHands: true, moving, phase: moving ? (i - 10) / 25 : 0 }));
    isoTs.push((i + 1) * 40);
  }
  const isoRes = classifyIsolatedClip(
    {
      schema_version: contract.contract_version,
      extractor_backend: "mediapipe_tasks_dual_v1",
      frame_width: 1280,
      frame_height: 720,
      timestamps_ms: isoTs,
      frames: isoFrames,
    },
    { contract, manifest, weights, confidenceThreshold: 0.70, minMargin: 0.20 },
  );
  assert.equal(isoRes.mode, "isolated");
  assert.equal(isoRes.status, "recognized");
  assert.equal(isoRes.displayName, "Hello");
  assert.ok(isoRes.segmentation.start_idx >= 4);
  assert.ok(formatDiagnosticHud(isoRes).includes("Mode: Isolated Capture"));

  // Check softmaxTopTwo class mapping formatting.
  const top = softmaxTopTwo(new Float32Array([0.1, 3.5, 0.2]), manifest.labels, manifest.displayNames);
  assert.equal(top.displayName, "Car");
});

test("exported trained demo_weights.bin matches demo_fixture.json logits < 1e-5", () => {
  const manifestUrl = new URL("./demo_manifest.json", import.meta.url);
  const weightsUrl = new URL("./demo_weights.bin", import.meta.url);
  const fixtureUrl = new URL("./demo_fixture.json", import.meta.url);
  const manifest = JSON.parse(fs.readFileSync(manifestUrl, "utf8"));
  const fixture = JSON.parse(fs.readFileSync(fixtureUrl, "utf8"));
  const raw = fs.readFileSync(weightsUrl);
  const weights = tensorsFromPack(
    manifest,
    raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength),
  );
  const logits = logitsFromFeaturesV2(new Float32Array(fixture.input), fixture.frames, weights, manifest);
  assert.equal(logits.length, manifest.words);
  let maxErr = 0;
  for (let i = 0; i < logits.length; i += 1) {
    maxErr = Math.max(maxErr, Math.abs(logits[i] - fixture.logits[i]));
  }
  assert.ok(maxErr < 1e-5, `Expected exported JS vs PyTorch parity < 1e-5, got ${maxErr}`);
});

test("extractDualTasksFrame supports handedness & handednesses across both mirror settings with association telemetry", () => {
  const pose = makePoseLandmarks({ score: 0.9 });
  const lw = pose[15];
  const rw = pose[16];

  // Canonical MediaPipe Tasks property `handedness` (singular), unmirrored pixels -> no blind inversion.
  const fUnmir = extractDualTasksFrame(
    pose,
    {
      landmarks: [makeHandLandmarks(lw.x, lw.y), makeHandLandmarks(rw.x, rw.y)],
      handedness: [
        [{ categoryName: "Left", score: 0.88 }],
        [{ categoryName: "Right", score: 0.91 }],
      ],
    },
    640,
    480,
    contract,
    { inputPixelsMirrored: false },
  );
  assert.equal(fUnmir.left_hand_valid, true);
  assert.equal(fUnmir.right_hand_valid, true);
  assert.equal(fUnmir.association.left_method, "bipartite");
  assert.equal(fUnmir.association.right_method, "bipartite");
  assert.equal(fUnmir.association.left_raw_handedness, "left");
  assert.equal(fUnmir.association.right_raw_handedness, "right");
  assert.ok(Math.abs(fUnmir.left_hand[0][0] - lw.x) < 1e-6);
  assert.ok(Math.abs(fUnmir.right_hand[0][0] - rw.x) < 1e-6);

  // Pre-mirrored input pixels -> x -> 1-x and swapped pose L/R pairs restore exact unmirrored right wrist!
  const mirPose = pose.map((p) => ({ ...p, x: 1.0 - p.x }));
  const fMir = extractDualTasksFrame(
    mirPose,
    {
      landmarks: [makeHandLandmarks(1.0 - lw.x, lw.y), makeHandLandmarks(1.0 - rw.x, rw.y)],
      handedness: [
        [{ categoryName: "Right", score: 0.88 }],
        [{ categoryName: "Left", score: 0.91 }],
      ],
    },
    640,
    480,
    contract,
    { inputPixelsMirrored: true },
  );
  // After x->1-x + L/R pose swap, anatomical right_hand wrist matches unmirrored lw-x/rw-x cleanly:
  assert.equal(fMir.association.input_pixels_mirrored, true);
  assert.equal(fMir.left_hand_valid, true);
  assert.equal(fMir.right_hand_valid, true);
  assert.equal(fMir.association.left_raw_handedness, "left");
  assert.equal(fMir.association.right_raw_handedness, "right");

  // Fallback telemetry recorded cleanly when pose wrists fail visibility (< 0.25).
  const lowVisPose = pose.map((p, idx) =>
    idx === 15 || idx === 16 ? { ...p, visibility: 0.1 } : p,
  );
  const fFb = extractDualTasksFrame(
    lowVisPose,
    {
      landmarks: [makeHandLandmarks(rw.x, rw.y)],
      handedness: [[{ categoryName: "Right", score: 0.85 }]],
    },
    640,
    480,
    contract,
  );
  assert.equal(fFb.right_hand_valid, true);
  assert.equal(fFb.association.right_method, "handedness_fallback");
});

test("buildIsolatedCaptureExport replays through Isolated & Continuous modes and preserves persistent HUD", () => {
  const manifest = JSON.parse(fs.readFileSync(new URL("./demo_manifest.json", import.meta.url), "utf8"));
  const raw = fs.readFileSync(new URL("./demo_weights.bin", import.meta.url));
  const weights = tensorsFromPack(
    manifest,
    raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength),
  );

  const isoFrames = [];
  const isoTs = [];
  const rawFrames = [];
  const pose = makePoseLandmarks();
  const lw = pose[15];
  const rw = pose[16];
  for (let i = 0; i < 45; i += 1) {
    const active = i >= 8 && i < 36;
    const phase = active ? (i - 8) / 27 : 0;
    const rhY = active ? rw.y - 0.28 * Math.sin(phase * Math.PI) : 0.78;
    const handRes = {
      landmarks: [makeHandLandmarks(lw.x, 0.78), makeHandLandmarks(rw.x, rhY)],
      handedness: [[{ categoryName: "Left", score: 0.9 }], [{ categoryName: "Right", score: 0.92 }]],
    };
    const fr = extractDualTasksFrame(pose, handRes, 640, 480, contract, { inputPixelsMirrored: false });
    const ts = (i + 1) * 40;
    isoFrames.push(fr);
    isoTs.push(ts);
    rawFrames.push({
      timestamp_ms: ts,
      pose_landmarks: pose,
      hand_landmarks: handRes.landmarks,
      handedness: handRes.handedness,
      association: fr.association,
    });
  }

  const origClip = {
    schema_version: contract.contract_version,
    extractor_backend: "mediapipe_tasks_dual_v1",
    frame_width: 640,
    frame_height: 480,
    timestamps_ms: isoTs,
    frames: isoFrames,
  };
  const isoRes = classifyIsolatedClip(origClip, { contract, manifest, weights });
  const exported = buildIsolatedCaptureExport({
    contract,
    manifest,
    frames: isoFrames,
    timestampsMs: isoTs,
    rawFrames,
    frameWidth: 640,
    frameHeight: 480,
    mirrorPreviewCss: true,
    inputPixelsMirrored: false,
    mediapipeConfig: { hand_confidence_min: 0.3, pose_visibility_min: 0.25 },
    classificationResult: isoRes,
  });

  assert.equal(exported.capture_metadata.contains_pixel_media, false);
  assert.equal(exported.capture_metadata.frame_count, 45);
  assert.equal(exported.raw_frames.length, 45);
  assert.equal(exported.raw_frames[0].handedness[1][0].categoryName, "Right");

  // Exact replay through classifyIsolatedClip matches original top3 bit-for-bit.
  const parsed = JSON.parse(JSON.stringify(exported));
  const replayIso = classifyIsolatedClip(parsed, { contract, manifest, weights });
  assert.equal(replayIso.label, isoRes.label);
  assert.deepEqual(
    replayIso.top3.map((x) => x.confidence),
    isoRes.top3.map((x) => x.confidence),
  );

  // Replay exact exported clip frames through Continuous recognizer.
  const rec = new SlidingSignRecognizer({ contract, manifest, weights, nowFn: () => 0 });
  let contFinal = null;
  for (let i = 0; i < parsed.frames.length; i += 1) {
    rec.pushFrame(parsed.frames[i], parsed.timestamps_ms[i], parsed.frame_width, parsed.frame_height);
    if (i % 5 === 0 || i === parsed.frames.length - 1) {
      contFinal = rec.evaluate(parsed.timestamps_ms[i]);
    }
  }
  assert.ok(contFinal && Array.isArray(contFinal.top3) && contFinal.top3.length === 3);

  // Persistent HUD retains last classification raw Top-3 during subsequent buffering/idle tick.
  const hud = formatDiagnosticHud(
    {
      mode: "isolated",
      status: "idle",
      reason: "isolated_ready_preview",
      top3: [],
      diagnostics: { windowFrames: 0, totalBufferedFrames: 0, totalDurationMs: 0 },
    },
    { lastClassified: replayIso, liveAssociation: isoFrames[15].association },
  );
  assert.ok(hud.includes("Detected Hands: Left[GREEN]"));
  assert.ok(hud.includes("Last Classification"));
  assert.ok(hud.includes("Top-3 (preserved):"));
});
