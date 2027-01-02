/**
 * Shared v2 JavaScript preprocessing pipeline matching Python isl_v2/preprocess.py.
 */
import { segmentIsolatedSign } from "./segmentation.js";

function f32(val) {
  return Math.fround(val);
}

function flattenFrameJoints(frame, poseMin, handMin, zeroEps) {
  const xs = new Float64Array(27);
  const ys = new Float64Array(27);
  const valid = new Uint8Array(27);
  const declaredJv = frame.joint_valid || null;

  function check(idx, pt, gate, minScore) {
    if (!gate) return;
    if (declaredJv !== null && declaredJv[idx] === 0) return;
    const x = Number(pt[0]);
    const y = Number(pt[1]);
    const sc = Number(pt[2]);
    if (!Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(sc)) return;
    if (Math.abs(x) <= zeroEps && Math.abs(y) <= zeroEps) return;
    if (sc < minScore) return;
    xs[idx] = x;
    ys[idx] = y;
    valid[idx] = 1;
  }

  const poseGate = frame.pose_valid !== false;
  const lhGate = frame.left_hand_valid !== false;
  const rhGate = frame.right_hand_valid !== false;

  for (let i = 0; i < frame.pose.length; i += 1) {
    const gate = (i === 3 || i === 4) ? poseGate : true;
    check(i, frame.pose[i], gate, poseMin);
  }
  for (let i = 0; i < frame.left_hand.length; i += 1) {
    check(7 + i, frame.left_hand[i], lhGate, handMin);
  }
  for (let i = 0; i < frame.right_hand.length; i += 1) {
    check(17 + i, frame.right_hand[i], rhGate, handMin);
  }

  return { xs, ys, valid };
}

export function resampleIndex(k, sourceLen, targetFrames) {
  if (sourceLen <= 1) return 0;
  return Math.floor((k * (sourceLen - 1)) / (targetFrames - 1) + 0.5);
}

export function preprocessClip(clip, contract, options = {}) {
  const {
    autoSegment = true,
    respectExistingSegmentation = true,
    enforceMinSegment = true,
  } = options;

  const th = contract.thresholds;
  const targetFrames = contract.target_frames;
  const numJoints = contract.num_joints;
  const featureDim = contract.feature_dim;
  const poseMin = th.pose_visibility_min;
  const handMin = th.hand_confidence_min;
  const zeroEps = th.zero_sentinel_epsilon;
  const minShIso = th.min_shoulder_dist_iso;
  const minShFrames = th.min_valid_shoulder_frames;
  const minSegFrames = th.min_segment_frames;
  const minSegMs = th.min_segment_duration_ms;

  const frames = clip.frames || [];
  const timestampsMs = clip.timestamps_ms || [];
  const tTotal = frames.length;
  if (tTotal === 0 || timestampsMs.length !== tTotal) {
    return { valid: false, reason: "empty_or_mismatched_timestamps", features: new Float32Array(0) };
  }
  for (let i = 0; i < tTotal; i += 1) {
    const ts = Number(timestampsMs[i]);
    if (!Number.isFinite(ts) || (i > 0 && ts <= Number(timestampsMs[i - 1]))) {
      return { valid: false, reason: "non_monotonic_timestamps", features: new Float32Array(0) };
    }
  }

  const width = Number(clip.frame_width);
  const height = Number(clip.frame_height);
  if (!(width > 0 && height > 0)) {
    return { valid: false, reason: "invalid_frame_dimensions", features: new Float32Array(0) };
  }
  const aspect = f32(width / height);

  let seg = respectExistingSegmentation ? clip.segmentation || null : null;
  if (seg === null) {
    if (autoSegment) {
      seg = segmentIsolatedSign(clip, contract);
    } else {
      seg = {
        start_idx: 0,
        end_idx: tTotal - 1,
        start_ms: Number(timestampsMs[0]),
        end_ms: Number(timestampsMs[tTotal - 1]),
        method: "full_clip_unsegmented",
      };
    }
  }

  const sIdx = Number(seg.start_idx);
  const eIdx = Number(seg.end_idx);
  if (!Number.isInteger(sIdx) || !Number.isInteger(eIdx) || sIdx < 0 || eIdx >= tTotal || sIdx > eIdx) {
    return { valid: false, reason: "invalid_segmentation_bounds", features: new Float32Array(0), segmentation: seg };
  }

  const segFrames = frames.slice(sIdx, eIdx + 1);
  const segTs = timestampsMs.slice(sIdx, eIdx + 1);
  const sLen = segFrames.length;
  const segDurMs = sLen > 1 ? Number(segTs[sLen - 1]) - Number(segTs[0]) : 0.0;

  if (enforceMinSegment && (sLen < minSegFrames || segDurMs < minSegMs)) {
    return {
      valid: false,
      reason: "segment_too_short",
      features: new Float32Array(0),
      segmentation: seg,
    };
  }

  const isoXs = new Array(sLen);
  const isoYs = new Array(sLen);
  const valids = new Array(sLen);
  let cxSum = 0.0;
  let cySum = 0.0;
  let distSum = 0.0;
  let validShoulderFrames = 0;

  for (let t = 0; t < sLen; t += 1) {
    const { xs, ys, valid } = flattenFrameJoints(segFrames[t], poseMin, handMin, zeroEps);
    const fx = new Float32Array(numJoints);
    const fy = new Float32Array(numJoints);
    for (let j = 0; j < numJoints; j += 1) {
      if (valid[j]) {
        fx[j] = f32(xs[j] * aspect);
        fy[j] = f32(ys[j]);
      }
    }
    isoXs[t] = fx;
    isoYs[t] = fy;
    valids[t] = valid;

    if (valid[3] === 1 && valid[4] === 1) {
      const dxSh = fx[3] - fx[4];
      const dySh = fy[3] - fy[4];
      const dSh = Math.hypot(dxSh, dySh);
      if (dSh >= minShIso) {
        cxSum += (fx[3] + fx[4]) * 0.5;
        cySum += (fy[3] + fy[4]) * 0.5;
        distSum += dSh;
        validShoulderFrames += 1;
      }
    }
  }

  if (validShoulderFrames < minShFrames) {
    return {
      valid: false,
      reason: "insufficient_valid_shoulders",
      valid_shoulder_frames: validShoulderFrames,
      features: new Float32Array(0),
      segmentation: seg,
    };
  }

  let validHandFrames = 0;
  for (let t = 0; t < sLen; t += 1) {
    const jv = valids[t];
    let hasHand = false;
    for (let j = 7; j < 27; j += 1) {
      if (jv[j] === 1) {
        hasHand = true;
        break;
      }
    }
    if (hasHand) validHandFrames += 1;
  }
  const minPosHands = th.min_positive_hand_frames ?? 4;
  const label = clip.label ?? null;
  if (enforceMinSegment && label !== null && label !== "IDLE" && validHandFrames < minPosHands) {
    return {
      valid: false,
      reason: "insufficient_valid_hands_for_positive_sign",
      valid_shoulder_frames: validShoulderFrames,
      valid_hand_frames: validHandFrames,
      features: new Float32Array(0),
      segmentation: seg,
    };
  }

  const cx = f32(cxSum / validShoulderFrames);
  const cy = f32(cySum / validShoulderFrames);
  const scale = f32(Math.max(distSum / validShoulderFrames, minShIso));

  const normXs = new Array(sLen);
  const normYs = new Array(sLen);
  for (let t = 0; t < sLen; t += 1) {
    const fx = isoXs[t];
    const fy = isoYs[t];
    const jv = valids[t];
    const nx = new Float32Array(numJoints);
    const ny = new Float32Array(numJoints);
    for (let j = 0; j < numJoints; j += 1) {
      if (jv[j]) {
        nx[j] = f32((fx[j] - cx) / scale);
        ny[j] = f32((fy[j] - cy) / scale);
      }
    }
    normXs[t] = nx;
    normYs[t] = ny;
  }

  const resIndices = new Array(targetFrames);
  const resTs = new Array(targetFrames);
  for (let k = 0; k < targetFrames; k += 1) {
    const idx = resampleIndex(k, sLen, targetFrames);
    resIndices[k] = idx;
    resTs[k] = Number(segTs[idx]);
  }

  const features = new Float32Array(targetFrames * featureDim);
  for (let k = 0; k < targetFrames; k += 1) {
    const idx = resIndices[k];
    const prevIdx = k > 0 ? resIndices[k - 1] : -1;
    const xk = normXs[idx];
    const yk = normYs[idx];
    const mk = valids[idx];
    const xPrev = k > 0 ? normXs[prevIdx] : null;
    const yPrev = k > 0 ? normYs[prevIdx] : null;
    const mPrev = k > 0 ? valids[prevIdx] : null;
    const base = k * featureDim;

    for (let j = 0; j < numJoints; j += 1) {
      if (mk[j] === 1) {
        features[base + j] = f32(xk[j]);
        features[base + 27 + j] = f32(yk[j]);
        features[base + 108 + j] = 1.0;
        if (k > 0 && mPrev[j] === 1) {
          features[base + 54 + j] = f32(xk[j] - xPrev[j]);
          features[base + 81 + j] = f32(yk[j] - yPrev[j]);
        }
      }
    }
  }

  return {
    valid: true,
    reason: "ok",
    shape: [targetFrames, featureDim],
    valid_shoulder_frames: validShoulderFrames,
    valid_hand_frames: validHandFrames,
    segmentation: seg,
    resampled_indices: resIndices,
    resampled_timestamps_ms: resTs,
    features,
  };
}
