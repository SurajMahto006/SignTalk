/**
 * Browser pure-JS runtime inference and real-time decision logic for SignTalk v2.
 * Executes BiLSTMAttentionV2 weights exported by isl_v2/export_v2_weights.py on
 * exact (32, 135) features produced by web/v2/preprocess.js.
 */
import { preprocessClip } from "./preprocess.js";

// Empirically derived from all 209 10-class INCLUDE clips:
//   min mean_speed = 0.2788 sh/s, min span = 0.3849 sh, min seg_dur_ms = 1400 ms.
export const DERIVED_MIN_MEAN_WRIST_SPEED_ISO_PER_SEC = 0.14;
export const DERIVED_MIN_WRIST_SPAN_ISO = 0.18;
export const DERIVED_MIN_ACTIVE_SIGN_DURATION_MS = 1100;
export const DEFAULT_WINDOW_MS = 3500;
export const DEFAULT_SETTLE_MS = 120;
export const DEFAULT_MAX_SETTLE_WAIT_MS = 2200;

export function tensorsFromPack(manifest, buffer) {
  const view = new Float32Array(buffer);
  const tensors = {};
  for (const spec of manifest.tensors) {
    const start = spec.offset / 4;
    tensors[spec.name] = view.subarray(start, start + spec.length);
  }
  return tensors;
}

function gemvInto(out, weights, rows, cols, vector, bias) {
  for (let r = 0; r < rows; r += 1) {
    const row = r * cols;
    let sum = bias ? bias[r] : 0;
    for (let c = 0; c < cols; c += 1) {
      sum += weights[row + c] * vector[c];
    }
    out[r] = sum;
  }
}

function addScaled(out, weights, rows, cols, vector) {
  for (let r = 0; r < rows; r += 1) {
    const row = r * cols;
    let sum = out[r];
    for (let c = 0; c < cols; c += 1) {
      sum += weights[row + c] * vector[c];
    }
    out[r] = sum;
  }
}

export function logitsFromFeaturesV2(frames, frameCount, weights, manifest) {
  const hidden = manifest?.hidden || 128;
  const numLayers = manifest?.layers || 4;
  const gate = hidden * 4;
  let seq = frames;
  const seqLen = frameCount;
  let inputSize = manifest?.inputSize || 135;

  const gates = new Float32Array(gate);
  const h = new Float32Array(hidden);
  const c = new Float32Array(hidden);

  for (let layer = 0; layer < numLayers; layer += 1) {
    const next = new Float32Array(seqLen * hidden * 2);
    for (const reverse of [false, true]) {
      const suffix = `l${layer}${reverse ? "_reverse" : ""}`;
      const wIh = weights[`rnn.weight_ih_${suffix}`];
      const wHh = weights[`rnn.weight_hh_${suffix}`];
      const bIh = weights[`rnn.bias_ih_${suffix}`];
      const bHh = weights[`rnn.bias_hh_${suffix}`];
      h.fill(0);
      c.fill(0);
      const hs = new Float32Array(seqLen * hidden);
      for (let step = 0; step < seqLen; step += 1) {
        const t = reverse ? seqLen - 1 - step : step;
        gemvInto(gates, wIh, gate, inputSize, seq.subarray(t * inputSize, (t + 1) * inputSize), bIh);
        addScaled(gates, wHh, gate, hidden, h);
        for (let i = 0; i < gate; i += 1) gates[i] += bHh[i];
        for (let i = 0; i < hidden; i += 1) {
          const ig = 1 / (1 + Math.exp(-gates[i]));
          const fg = 1 / (1 + Math.exp(-gates[hidden + i]));
          const gg = Math.tanh(gates[hidden * 2 + i]);
          const og = 1 / (1 + Math.exp(-gates[hidden * 3 + i]));
          c[i] = fg * c[i] + ig * gg;
          h[i] = og * Math.tanh(c[i]);
        }
        hs.set(h, t * hidden);
      }
      const destOffset = reverse ? hidden : 0;
      for (let t = 0; t < seqLen; t += 1) {
        next.set(hs.subarray(t * hidden, (t + 1) * hidden), t * hidden * 2 + destOffset);
      }
    }
    seq = next;
    inputSize = hidden * 2;
  }

  const width = hidden * 2;
  const hT = seq.subarray((seqLen - 1) * width, seqLen * width);
  const fc1 = weights["attn_fc1.weight"];
  const scoreFirst = new Float32Array(seqLen * width);
  for (let t = 0; t < seqLen; t += 1) {
    gemvInto(
      scoreFirst.subarray(t * width, (t + 1) * width),
      fc1,
      width,
      width,
      seq.subarray(t * width, (t + 1) * width),
      null,
    );
  }
  const score = new Float32Array(seqLen);
  let maxScore = -Infinity;
  for (let t = 0; t < seqLen; t += 1) {
    let sum = 0;
    const row = t * width;
    for (let i = 0; i < width; i += 1) sum += scoreFirst[row + i] * hT[i];
    score[t] = sum;
    if (sum > maxScore) maxScore = sum;
  }
  let denom = 0;
  for (let t = 0; t < seqLen; t += 1) {
    score[t] = Math.exp(score[t] - maxScore);
    denom += score[t];
  }
  const context = new Float32Array(width);
  for (let t = 0; t < seqLen; t += 1) {
    const w = score[t] / denom;
    const row = t * width;
    for (let i = 0; i < width; i += 1) context[i] += seq[row + i] * w;
  }
  const pre = new Float32Array(width * 2);
  pre.set(context, 0);
  pre.set(hT, width);
  const fc2 = weights["attn_fc2.weight"];
  const attention = new Float32Array(width);
  gemvInto(attention, fc2, width, width * 2, pre, null);
  for (let i = 0; i < width; i += 1) attention[i] = Math.tanh(attention[i]);

  const fcW = weights["fc.weight"];
  const fcB = weights["fc.bias"];
  const numClass = fcB.length;
  const logits = new Float32Array(numClass);
  gemvInto(logits, fcW, numClass, width, attention, fcB);
  return logits;
}

export function softmaxTopK(logits, labels, displayNames = null, topK = 3) {
  let maxVal = -Infinity;
  for (let i = 0; i < logits.length; i += 1) {
    if (logits[i] > maxVal) maxVal = logits[i];
  }
  const probs = new Float32Array(logits.length);
  let sum = 0;
  for (let i = 0; i < logits.length; i += 1) {
    const e = Math.exp(logits[i] - maxVal);
    probs[i] = e;
    sum += e;
  }
  const indices = Array.from({ length: logits.length }, (_, i) => i);
  indices.sort((a, b) => probs[b] - probs[a]);

  const items = indices.slice(0, Math.min(topK, indices.length)).map((idx) => {
    const label = labels[idx] || "";
    const cleanDisplay =
      (displayNames && displayNames[idx]) || label.replace(/^\d+\.\s*/, "").replace(/[_]+/g, " ").trim();
    return {
      index: idx,
      label,
      displayName: cleanDisplay,
      confidence: probs[idx] / sum,
    };
  });

  const best = items[0] || { index: 0, label: "", displayName: "", confidence: 0 };
  const secondConf = items[1] ? items[1].confidence : 0;
  return {
    ...best,
    runnerUpConfidence: secondConf,
    margin: best.confidence - secondConf,
    topK: items,
  };
}

export function softmaxTopTwo(logits, labels, displayNames = null) {
  return softmaxTopK(logits, labels, displayNames, 2);
}

export function computeWristMotionMetrics(features, resampledTimestampsMs, featureDim = 135) {
  const numSteps = resampledTimestampsMs.length;
  let speedSum = 0;
  let speedCount = 0;
  let lMinX = Infinity, lMaxX = -Infinity, lMinY = Infinity, lMaxY = -Infinity, lCnt = 0;
  let rMinX = Infinity, rMaxX = -Infinity, rMinY = Infinity, rMaxY = -Infinity, rCnt = 0;

  for (let t = 0; t < numSteps; t += 1) {
    const base = t * featureDim;
    const mLw = features[base + 108 + 7] > 0.5;
    const mRw = features[base + 108 + 17] > 0.5;
    if (mLw) {
      const x = features[base + 7];
      const y = features[base + 27 + 7];
      if (x < lMinX) lMinX = x;
      if (x > lMaxX) lMaxX = x;
      if (y < lMinY) lMinY = y;
      if (y > lMaxY) lMaxY = y;
      lCnt += 1;
    }
    if (mRw) {
      const x = features[base + 17];
      const y = features[base + 27 + 17];
      if (x < rMinX) rMinX = x;
      if (x > rMaxX) rMaxX = x;
      if (y < rMinY) rMinY = y;
      if (y > rMaxY) rMaxY = y;
      rCnt += 1;
    }
    if (t > 0) {
      const dtSec = (resampledTimestampsMs[t] - resampledTimestampsMs[t - 1]) / 1000.0;
      if (dtSec > 0) {
        const prevBase = (t - 1) * featureDim;
        const lPair = mLw && features[prevBase + 108 + 7] > 0.5;
        const rPair = mRw && features[prevBase + 108 + 17] > 0.5;
        if (lPair || rPair) {
          const sLw = lPair ? Math.hypot(features[base + 54 + 7], features[base + 81 + 7]) / dtSec : 0;
          const sRw = rPair ? Math.hypot(features[base + 54 + 17], features[base + 81 + 17]) / dtSec : 0;
          speedSum += Math.max(sLw, sRw);
          speedCount += 1;
        }
      }
    }
  }

  const lSpan = lCnt >= 2 ? Math.hypot(lMaxX - lMinX, lMaxY - lMinY) : 0;
  const rSpan = rCnt >= 2 ? Math.hypot(rMaxX - rMinX, rMaxY - rMinY) : 0;
  return {
    meanWristSpeed: speedCount > 0 ? speedSum / speedCount : 0,
    maxWristSpan: Math.max(lSpan, rSpan),
  };
}

function summarizeSliceTelemetry(frames, timestamps = [], seg = null) {
  const totalFrames = frames.length;
  const startIdx = seg ? seg.start_idx : 0;
  const endIdx = seg ? seg.end_idx : Math.max(0, totalFrames - 1);
  const slice = totalFrames > 0 ? frames.slice(startIdx, endIdx + 1) : [];

  let validLeftHandFrames = 0;
  let validRightHandFrames = 0;
  let validHandFrames = 0;
  let validLeftElbowFrames = 0;
  let validRightElbowFrames = 0;
  let leftPoseWristFrames = 0;
  let leftFallbackFrames = 0;
  let rightPoseWristFrames = 0;
  let rightFallbackFrames = 0;

  for (const fr of slice) {
    if (fr.left_hand_valid) validLeftHandFrames += 1;
    if (fr.right_hand_valid) validRightHandFrames += 1;
    if (fr.left_hand_valid || fr.right_hand_valid) validHandFrames += 1;
    if (fr.joint_valid && fr.joint_valid[5] === 1) validLeftElbowFrames += 1;
    if (fr.joint_valid && fr.joint_valid[6] === 1) validRightElbowFrames += 1;
    const assoc = fr.association;
    if (assoc) {
      if (assoc.left_method === "bipartite" || assoc.left_method === "single_wrist_proximity") {
        leftPoseWristFrames += 1;
      } else if (assoc.left_method === "handedness_fallback") {
        leftFallbackFrames += 1;
      }
      if (assoc.right_method === "bipartite" || assoc.right_method === "single_wrist_proximity") {
        rightPoseWristFrames += 1;
      } else if (assoc.right_method === "handedness_fallback") {
        rightFallbackFrames += 1;
      }
    }
  }
  const latest = frames[totalFrames - 1] || null;
  const totalDurationMs =
    timestamps.length > 1 ? Math.max(0, Number(timestamps[timestamps.length - 1]) - Number(timestamps[0])) : 0;
  return {
    windowFrames: slice.length,
    totalBufferedFrames: totalFrames,
    totalDurationMs,
    validHandFrames,
    validLeftHandFrames,
    validRightHandFrames,
    leftPoseWristFrames,
    leftFallbackFrames,
    rightPoseWristFrames,
    rightFallbackFrames,
    latestAssociation: latest?.association || null,
    validElbows: {
      leftLatest: Boolean(latest?.joint_valid?.[5] === 1),
      rightLatest: Boolean(latest?.joint_valid?.[6] === 1),
      leftFrames: validLeftElbowFrames,
      rightFrames: validRightElbowFrames,
    },
  };
}

/**
 * Shared segmentation -> preprocessing -> motion gate -> model forward -> threshold check.
 * Used identically by Isolated Capture mode and Continuous SlidingSignRecognizer.
 */
export function evaluateClipWindow(clip, {
  contract,
  manifest,
  weights,
  autoSegment = true,
  confidenceThreshold = 0.60,
  minMargin = 0.12,
  minMeanWristSpeed = DERIVED_MIN_MEAN_WRIST_SPEED_ISO_PER_SEC,
  minWristSpan = DERIVED_MIN_WRIST_SPAN_ISO,
  minActiveDurationMs = DERIVED_MIN_ACTIVE_SIGN_DURATION_MS,
  settleMs = 0,
  maxSettleWaitMs = DEFAULT_MAX_SETTLE_WAIT_MS,
  mode = "continuous",
  nowFn = () => performance.now(),
}) {
  const th = contract.thresholds;
  const frames = clip.frames || [];
  const timestamps = clip.timestamps_ms || [];
  const rawStats = summarizeSliceTelemetry(frames, timestamps);

  if (frames.length < th.min_segment_frames) {
    return {
      stage: "buffering",
      status: "buffering",
      mode,
      label: "IDLE",
      displayName: "Buffering frames...",
      reason: "insufficient_frames",
      confidence: 0,
      margin: 0,
      latencyMs: 0,
      top3: [],
      segmentation: null,
      diagnostics: { ...rawStats, validShoulderFrames: 0, meanWristSpeed: 0, maxWristSpan: 0 },
    };
  }

  const durMs = timestamps[timestamps.length - 1] - timestamps[0];
  if (durMs < th.min_segment_duration_ms) {
    return {
      stage: "buffering",
      status: "buffering",
      mode,
      label: "IDLE",
      displayName: "Buffering window...",
      reason: "insufficient_duration",
      confidence: 0,
      margin: 0,
      latencyMs: 0,
      top3: [],
      segmentation: null,
      diagnostics: { ...rawStats, validShoulderFrames: 0, meanWristSpeed: 0, maxWristSpan: 0 },
    };
  }

  if (rawStats.validHandFrames < (th.min_positive_hand_frames ?? 4)) {
    return {
      stage: "idle",
      status: "idle",
      mode,
      label: "IDLE",
      displayName: "IDLE / No Sign",
      reason: "no_active_hands",
      confidence: 0,
      margin: 0,
      latencyMs: 0,
      top3: [],
      segmentation: null,
      diagnostics: { ...rawStats, validShoulderFrames: 0, meanWristSpeed: 0, maxWristSpan: 0 },
    };
  }

  const pre = preprocessClip(clip, contract, {
    autoSegment,
    respectExistingSegmentation: false,
    enforceMinSegment: true,
  });

  const seg = pre.segmentation || null;
  const segStats = summarizeSliceTelemetry(frames, timestamps, seg);
  const segDiagBase = {
    ...segStats,
    validShoulderFrames: pre.valid_shoulder_frames || 0,
    meanWristSpeed: 0,
    maxWristSpan: 0,
  };

  if (!pre.valid) {
    return {
      stage: "idle",
      status: "idle",
      mode,
      label: "IDLE",
      displayName: "IDLE / Pose Unstable",
      reason: pre.reason,
      confidence: 0,
      margin: 0,
      latencyMs: 0,
      top3: [],
      segmentation: seg,
      diagnostics: segDiagBase,
    };
  }

  // Compute wrist motion strictly on the segmented (32, 135) features, never unsegmented pre-idle.
  const motion = computeWristMotionMetrics(
    pre.features,
    pre.resampled_timestamps_ms,
    contract.feature_dim,
  );
  const diagnostics = {
    ...segDiagBase,
    validShoulderFrames: pre.valid_shoulder_frames,
    meanWristSpeed: motion.meanWristSpeed,
    maxWristSpan: motion.maxWristSpan,
  };

  if (motion.meanWristSpeed < minMeanWristSpeed && motion.maxWristSpan < minWristSpan) {
    return {
      stage: "idle",
      status: "idle",
      mode,
      label: "IDLE",
      displayName: "IDLE / Hands Stationary",
      reason: "stationary_hands",
      confidence: 0,
      margin: 0,
      latencyMs: 0,
      top3: [],
      segmentation: seg,
      diagnostics,
    };
  }

  // Readiness guard (Phase 1): ensure the complete active sign is captured before classification.
  const segDurMs = seg ? seg.end_ms - seg.start_ms : durMs;
  const trailingIdleMs = seg ? timestamps[timestamps.length - 1] - seg.end_ms : 0;
  if (segDurMs < minActiveDurationMs) {
    return {
      stage: "buffering",
      status: "buffering",
      mode,
      label: "IDLE",
      displayName: "Capturing Sign...",
      reason: "incomplete_sign_onset",
      confidence: 0,
      margin: 0,
      latencyMs: 0,
      top3: [],
      segmentation: seg,
      diagnostics,
    };
  }
  if (settleMs > 0 && trailingIdleMs < settleMs && segDurMs < maxSettleWaitMs) {
    return {
      stage: "buffering",
      status: "buffering",
      mode,
      label: "IDLE",
      displayName: "Signing in Progress...",
      reason: "sign_in_progress_awaiting_completion",
      confidence: 0,
      margin: 0,
      latencyMs: 0,
      top3: [],
      segmentation: seg,
      diagnostics,
    };
  }

  const t0 = nowFn();
  const logits = logitsFromFeaturesV2(
    pre.features,
    contract.target_frames,
    weights,
    manifest,
  );
  const top = softmaxTopK(logits, manifest.labels, manifest.displayNames, 3);
  const latencyMs = Math.max(0, nowFn() - t0);

  if (top.label === "IDLE") {
    return {
      stage: "idle",
      status: "idle",
      mode,
      label: "IDLE",
      displayName: "IDLE / No Sign",
      reason: "idle_class",
      confidence: top.confidence,
      margin: top.margin,
      latencyMs,
      top3: top.topK,
      segmentation: seg,
      diagnostics,
    };
  }

  if (top.confidence < confidenceThreshold || top.margin < minMargin) {
    return {
      stage: "unknown",
      status: "unknown",
      mode,
      label: "UNKNOWN",
      displayName: "Unknown / Unrecognized",
      reason: top.confidence < confidenceThreshold ? "below_confidence_threshold" : "below_margin_threshold",
      topCandidate: top.displayName,
      confidence: top.confidence,
      margin: top.margin,
      latencyMs,
      top3: top.topK,
      segmentation: seg,
      diagnostics,
    };
  }

  return {
    stage: "pass",
    status: "recognized",
    mode,
    committed: true,
    label: top.label,
    displayName: top.displayName,
    reason: "passed_thresholds",
    confidence: top.confidence,
    margin: top.margin,
    latencyMs,
    top3: top.topK,
    segmentation: seg,
    diagnostics,
  };
}

export class SlidingSignRecognizer {
  constructor({
    contract,
    manifest,
    weights,
    windowMs = DEFAULT_WINDOW_MS,
    autoSegment = true,
    confidenceThreshold = 0.60,
    minMargin = 0.12,
    smoothingHits = 2,
    hysteresisWindow = 3,
    minMeanWristSpeed = DERIVED_MIN_MEAN_WRIST_SPEED_ISO_PER_SEC,
    minWristSpan = DERIVED_MIN_WRIST_SPAN_ISO,
    minActiveDurationMs = DERIVED_MIN_ACTIVE_SIGN_DURATION_MS,
    settleMs = DEFAULT_SETTLE_MS,
    maxSettleWaitMs = DEFAULT_MAX_SETTLE_WAIT_MS,
    cooldownMs = 1500,
    nowFn = () => performance.now(),
  }) {
    this.contract = contract;
    this.manifest = manifest;
    this.weights = weights;
    this.windowMs = windowMs;
    this.autoSegment = autoSegment;
    this.confidenceThreshold = confidenceThreshold;
    this.minMargin = minMargin;
    this.smoothingHits = smoothingHits;
    this.hysteresisWindow = Math.max(hysteresisWindow, smoothingHits);
    this.minMeanWristSpeed = minMeanWristSpeed;
    this.minWristSpan = minWristSpan;
    this.minActiveDurationMs = minActiveDurationMs;
    this.settleMs = settleMs;
    this.maxSettleWaitMs = maxSettleWaitMs;
    this.cooldownMs = cooldownMs;
    this.nowFn = nowFn;

    this.frames = [];
    this.timestamps = [];
    this.frameWidth = 640;
    this.frameHeight = 480;
    this.recentEvaluations = [];
    this.lastCommittedLabel = "";
    this.lastCommittedDisplayName = "";
    this.lastCommittedConfidence = 0;
    this.lastCommittedAt = -Infinity;
  }

  reset() {
    this.frames.length = 0;
    this.timestamps.length = 0;
    this.recentEvaluations.length = 0;
    this.lastCommittedLabel = "";
    this.lastCommittedDisplayName = "";
    this.lastCommittedConfidence = 0;
    this.lastCommittedAt = -Infinity;
  }

  _clearHysteresis() {
    this.recentEvaluations.length = 0;
  }

  _recordEvaluation(label, passed) {
    if (passed) {
      // Phase 2: Never combine confident predictions of different classes across the 3-eval window.
      const prevPassed = this.recentEvaluations.find((e) => e.passed);
      if (prevPassed && prevPassed.label !== label) {
        this.recentEvaluations.length = 0;
      }
    }
    this.recentEvaluations.push({ label, passed });
    while (this.recentEvaluations.length > this.hysteresisWindow) {
      this.recentEvaluations.shift();
    }
    let hits = 0;
    for (const item of this.recentEvaluations) {
      if (item.passed && item.label === label) hits += 1;
    }
    return hits;
  }

  pushFrame(frame, timestampMs, frameWidth = 640, frameHeight = 480) {
    this.frameWidth = frameWidth;
    this.frameHeight = frameHeight;
    const prevTs = this.timestamps[this.timestamps.length - 1];
    const safeTs = prevTs !== undefined && timestampMs <= prevTs ? prevTs + 1 : timestampMs;
    this.frames.push(frame);
    this.timestamps.push(safeTs);

    const cutoff = safeTs - this.windowMs;
    while (this.timestamps.length > 0 && this.timestamps[0] < cutoff) {
      this.timestamps.shift();
      this.frames.shift();
    }
  }

  evaluate(nowMs = null) {
    const now = nowMs !== null ? nowMs : (this.timestamps[this.timestamps.length - 1] || this.nowFn());
    const clip = {
      schema_version: this.contract.contract_version,
      extractor_backend: "mediapipe_tasks_dual_v1",
      frame_width: this.frameWidth,
      frame_height: this.frameHeight,
      timestamps_ms: this.timestamps,
      frames: this.frames,
    };

    const res = evaluateClipWindow(clip, {
      contract: this.contract,
      manifest: this.manifest,
      weights: this.weights,
      autoSegment: this.autoSegment,
      confidenceThreshold: this.confidenceThreshold,
      minMargin: this.minMargin,
      minMeanWristSpeed: this.minMeanWristSpeed,
      minWristSpan: this.minWristSpan,
      minActiveDurationMs: this.minActiveDurationMs,
      settleMs: this.settleMs,
      maxSettleWaitMs: this.maxSettleWaitMs,
      mode: "continuous",
      nowFn: this.nowFn,
    });

    if (res.stage === "buffering" || res.stage === "idle") {
      if (res.stage === "idle") this._clearHysteresis();
      return res;
    }

    if (res.stage === "unknown") {
      this._recordEvaluation(res.topCandidate || res.label, false);
      return res;
    }

    if (res.label === this.lastCommittedLabel && now - this.lastCommittedAt < this.cooldownMs) {
      this._clearHysteresis();
      const cooldownRemainingMs = Math.max(0, this.cooldownMs - (now - this.lastCommittedAt));
      return {
        ...res,
        status: "cooldown",
        committed: false,
        reason: "cooldown_active",
        cooldownRemainingMs,
      };
    }

    const hits = this._recordEvaluation(res.label, true);
    if (hits < this.smoothingHits) {
      return {
        ...res,
        status: "pending",
        committed: false,
        hits,
        needed: this.smoothingHits,
        hysteresisWindow: this.hysteresisWindow,
        reason: "smoothing_pending",
      };
    }

    this.lastCommittedLabel = res.label;
    this.lastCommittedDisplayName = res.displayName;
    this.lastCommittedConfidence = res.confidence;
    this.lastCommittedAt = now;
    this._clearHysteresis();
    return {
      ...res,
      status: "recognized",
      committed: true,
      cooldownRemainingMs: this.cooldownMs,
    };
  }
}

export function classifyIsolatedClip(clip, {
  contract,
  manifest,
  weights,
  confidenceThreshold = 0.60,
  minMargin = 0.12,
  minMeanWristSpeed = DERIVED_MIN_MEAN_WRIST_SPEED_ISO_PER_SEC,
  minWristSpan = DERIVED_MIN_WRIST_SPAN_ISO,
  nowFn = () => performance.now(),
}) {
  return evaluateClipWindow(clip, {
    contract,
    manifest,
    weights,
    autoSegment: true,
    confidenceThreshold,
    minMargin,
    minMeanWristSpeed,
    minWristSpan,
    minActiveDurationMs: contract.thresholds.min_segment_duration_ms,
    settleMs: 0,
    mode: "isolated",
    nowFn,
  });
}

export function buildIsolatedCaptureExport({
  contract,
  manifest = null,
  frames = [],
  timestampsMs = [],
  rawFrames = [],
  frameWidth = 640,
  frameHeight = 480,
  mirrorPreviewCss = false,
  inputPixelsMirrored = false,
  mediapipeConfig = null,
  classificationResult = null,
  capturedAtIso = new Date().toISOString(),
}) {
  const n = frames.length;
  const durMs = timestampsMs.length > 1 ? Math.max(0, Number(timestampsMs[timestampsMs.length - 1]) - Number(timestampsMs[0])) : 0;
  const meanFps = durMs > 0 && n > 1 ? Number((((n - 1) * 1000) / durMs).toFixed(2)) : 0;
  return {
    schema_version: contract.contract_version,
    extractor_backend: "mediapipe_tasks_dual_v1",
    frame_width: Math.round(Number(frameWidth) || 640),
    frame_height: Math.round(Number(frameHeight) || 480),
    timestamps_ms: [...timestampsMs],
    frames: frames.map((fr) => ({
      pose: fr.pose,
      left_hand: fr.left_hand,
      right_hand: fr.right_hand,
      pose_valid: Boolean(fr.pose_valid),
      left_hand_valid: Boolean(fr.left_hand_valid),
      right_hand_valid: Boolean(fr.right_hand_valid),
      joint_valid: fr.joint_valid,
      ...(fr.association ? { association: fr.association } : {}),
    })),
    raw_frames: rawFrames,
    capture_metadata: {
      mode: "isolated",
      captured_at_iso: capturedAtIso,
      frame_count: n,
      duration_ms: Number(durMs.toFixed(2)),
      mean_fps: meanFps,
      mirror_preview_css: Boolean(mirrorPreviewCss),
      input_pixels_mirrored: Boolean(inputPixelsMirrored),
      contains_pixel_media: false,
      mediapipe_config: mediapipeConfig,
      model_manifest: manifest
        ? {
            architecture: manifest.architecture || "BiLSTMAttentionV2",
            words: manifest.words,
            labels: manifest.labels,
            displayNames: manifest.displayNames,
          }
        : null,
      classification: classificationResult
        ? {
            status: classificationResult.status,
            reason: classificationResult.reason,
            label: classificationResult.label,
            displayName: classificationResult.displayName,
            confidence: classificationResult.confidence,
            margin: classificationResult.margin,
            latencyMs: classificationResult.latencyMs,
            top3: classificationResult.top3 || [],
            segmentation: classificationResult.segmentation || null,
            diagnostics: classificationResult.diagnostics || null,
          }
        : null,
    },
  };
}

function formatHandAssociationLine(assoc, d, winN) {
  const lRaw = assoc?.left_raw_handedness ? `${assoc.left_raw_handedness}(${(assoc.left_score || 0).toFixed(2)})` : "none";
  const rRaw = assoc?.right_raw_handedness ? `${assoc.right_raw_handedness}(${(assoc.right_score || 0).toFixed(2)})` : "none";
  const lMethod = assoc?.left_method || "none";
  const rMethod = assoc?.right_method || "none";
  const lCounts = `pose=${d.leftPoseWristFrames || 0}, fb=${d.leftFallbackFrames || 0}`;
  const rCounts = `pose=${d.rightPoseWristFrames || 0}, fb=${d.rightFallbackFrames || 0}`;
  return [
    `Detected Hands: Left[GREEN]=${lRaw} (${lMethod}) | Right[AMBER]=${rRaw} (${rMethod})`,
    `Association (slice ${winN}f): L[${lCounts}], R[${rCounts}]`,
  ];
}

export function formatDiagnosticHud(res, hudContext = {}) {
  if (!res) return "Waiting...";
  const d = res.diagnostics || {};
  const elbows = d.validElbows || {};
  const seg = res.segmentation;
  const modeLabel = res.mode === "isolated" ? "Isolated Capture" : "Continuous (3500ms + Auto-Seg)";
  const top3Text =
    Array.isArray(res.top3) && res.top3.length > 0
      ? res.top3.map((x, idx) => `${idx + 1}. ${x.displayName} (${(x.confidence * 100).toFixed(1)}%)`).join(" | ")
      : "— (model skipped: buffering/idle)";
  const marginText = typeof res.margin === "number" ? `${(res.margin * 100).toFixed(1)}%` : "—";
  const reasonText = res.reason || res.status || "—";
  const cooldownText =
    res.status === "cooldown" && typeof res.cooldownRemainingMs === "number"
      ? `${(res.cooldownRemainingMs / 1000).toFixed(2)}s left`
      : "ready";
  const capFrames = d.totalBufferedFrames ?? d.windowFrames ?? 0;
  const capDurMs = typeof d.totalDurationMs === "number" ? Math.round(d.totalDurationMs) : 0;
  const segText = seg
    ? `${seg.start_idx}..${seg.end_idx} (${seg.end_idx - seg.start_idx + 1} active f, ${Math.round(seg.end_ms - seg.start_ms)} ms, ${seg.method})`
    : `— (total ${capFrames} f, ${capDurMs} ms)`;
  const winN = d.windowFrames || 0;
  const elbowText = `L=${elbows.leftLatest ? "OK" : "0"} (${elbows.leftFrames || 0}/${winN}), R=${elbows.rightLatest ? "OK" : "0"} (${elbows.rightFrames || 0}/${winN})`;
  const handText = `L[GREEN]=${d.validLeftHandFrames || 0}/${winN}, R[AMBER]=${d.validRightHandFrames || 0}/${winN}, Sh=${d.validShoulderFrames || 0}/${winN}`;
  const spdText = typeof d.meanWristSpeed === "number" ? d.meanWristSpeed.toFixed(3) : "0.000";
  const spanText = typeof d.maxWristSpan === "number" ? d.maxWristSpan.toFixed(3) : "0.000";
  const assocLines = formatHandAssociationLine(hudContext.liveAssociation || d.latestAssociation, d, winN);

  const lines = [
    `Mode: ${modeLabel} | Cooldown: ${cooldownText} | Capture: ${capFrames} f (${capDurMs} ms)`,
    ...assocLines,
    `Segmentation: ${segText}`,
    `Top-3: ${top3Text}`,
    `Margin: ${marginText} | Gate/Reason: ${reasonText}`,
    `Elbows valid: ${elbowText}`,
    `Hands valid (slice): ${handText}`,
    `Mean wrist speed: ${spdText} sh/s | Max wrist span: ${spanText} sh`,
  ];

  const last = hudContext.lastClassified;
  if (last && last !== res && Array.isArray(last.top3) && last.top3.length > 0) {
    const ld = last.diagnostics || {};
    const lSeg = last.segmentation;
    const lTop3 = last.top3.map((x, idx) => `${idx + 1}. ${x.displayName} (${(x.confidence * 100).toFixed(1)}%)`).join(" | ");
    const lSegText = lSeg
      ? `${lSeg.start_idx}..${lSeg.end_idx} (${lSeg.end_idx - lSeg.start_idx + 1}f, ${Math.round(lSeg.end_ms - lSeg.start_ms)}ms, ${lSeg.method})`
      : "—";
    const lWinN = ld.windowFrames || 0;
    const lTotF = ld.totalBufferedFrames ?? lWinN;
    const lTotDur = typeof ld.totalDurationMs === "number" ? Math.round(ld.totalDurationMs) : 0;
    lines.push(
      `--- Last Classification (${last.mode === "isolated" ? "Isolated" : "Continuous"}: ${last.displayName || last.label}) ---`,
      `Captured: ${lTotF} f (${lTotDur} ms) | Seg: ${lSegText}`,
      `Top-3 (preserved): ${lTop3}`,
      `Hands valid: L[GREEN]=${ld.validLeftHandFrames || 0}/${lWinN}, R[AMBER]=${ld.validRightHandFrames || 0}/${lWinN} | Assoc: L(pose=${ld.leftPoseWristFrames || 0}, fb=${ld.leftFallbackFrames || 0}) R(pose=${ld.rightPoseWristFrames || 0}, fb=${ld.rightFallbackFrames || 0})`,
    );
  }
  return lines.join("\n");
}
