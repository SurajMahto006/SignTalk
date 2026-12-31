/**
 * Isolated-sign temporal segmentation before T=32 resampling (SignTalk v2).
 * Mirrors tools/isl-sidecar/isl_v2/segmentation.py deterministically.
 */

function isValidRawPoint(pt, minScore, zeroEps) {
  if (!Array.isArray(pt) || pt.length < 3) return false;
  const x = Number(pt[0]);
  const y = Number(pt[1]);
  const s = Number(pt[2]);
  if (!Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(s)) return false;
  if (Math.abs(x) <= zeroEps && Math.abs(y) <= zeroEps) return false;
  return s >= minScore;
}

export function segmentIsolatedSign(clip, contract) {
  const th = contract.thresholds;
  const segCfg = contract.segmentation;
  const frames = clip.frames;
  const timestampsMs = clip.timestamps_ms;
  const tLen = frames.length;
  if (tLen === 0) {
    throw new Error("Cannot segment clip with 0 frames");
  }

  const minSegFrames = th.min_segment_frames;
  const minSegMs = th.min_segment_duration_ms;
  if (clip.label === "IDLE" || tLen <= minSegFrames) {
    return {
      start_idx: 0,
      end_idx: tLen - 1,
      start_ms: Number(timestampsMs[0]),
      end_ms: Number(timestampsMs[tLen - 1]),
      method: "full_clip_bypass",
    };
  }

  const aspect = Number(clip.frame_width) / Number(clip.frame_height);
  const poseMin = th.pose_visibility_min;
  const handMin = th.hand_confidence_min;
  const zeroEps = th.zero_sentinel_epsilon;
  const minShIso = th.min_shoulder_dist_iso;
  const minShFrames = th.min_valid_shoulder_frames;

  const shCentersY = [];
  const shDists = [];

  for (let t = 0; t < tLen; t += 1) {
    const frame = frames[t];
    const jv = frame.joint_valid;
    const lsh = frame.pose[3];
    const rsh = frame.pose[4];
    const ok3 = (jv ? jv[3] === 1 : true) && isValidRawPoint(lsh, poseMin, zeroEps);
    const ok4 = (jv ? jv[4] === 1 : true) && isValidRawPoint(rsh, poseMin, zeroEps);
    if (ok3 && ok4) {
      const x3 = lsh[0] * aspect;
      const y3 = lsh[1];
      const x4 = rsh[0] * aspect;
      const y4 = rsh[1];
      const dist = Math.hypot(x3 - x4, y3 - y4);
      if (dist >= minShIso) {
        shCentersY.push((y3 + y4) * 0.5);
        shDists.push(dist);
      }
    }
  }

  if (shDists.length < minShFrames) {
    return {
      start_idx: 0,
      end_idx: tLen - 1,
      start_ms: Number(timestampsMs[0]),
      end_ms: Number(timestampsMs[tLen - 1]),
      method: "full_clip_insufficient_shoulders",
    };
  }

  const cy = shCentersY.reduce((a, b) => a + b, 0) / shCentersY.length;
  const shScale = Math.max(
    shDists.reduce((a, b) => a + b, 0) / shDists.length,
    minShIso,
  );

  const speedThresh = segCfg.active_speed_iso_per_sec;
  const raiseMargin = segCfg.wrist_raise_margin_iso;
  const padPreMs = segCfg.pad_pre_ms;
  const padPostMs = segCfg.pad_post_ms;

  const active = new Array(tLen).fill(false);
  let prevWrists = [null, null];

  for (let t = 0; t < tLen; t += 1) {
    const frame = frames[t];
    const jv = frame.joint_valid;
    const dtSec = t > 0 ? (Number(timestampsMs[t]) - Number(timestampsMs[t - 1])) / 1000.0 : 0.0;
    const curWrists = [null, null];

    const slots = [
      [0, frame.left_hand[0], frame.left_hand_valid !== false, 7],
      [1, frame.right_hand[0], frame.right_hand_valid !== false, 17],
    ];

    for (const [slot, pt, hFlag, jIdx] of slots) {
      const ok = hFlag && (jv ? jv[jIdx] === 1 : true) && isValidRawPoint(pt, handMin, zeroEps);
      if (!ok) continue;
      const wx = pt[0] * aspect;
      const wy = pt[1];
      curWrists[slot] = [wx, wy];
      if ((wy - cy) / shScale <= raiseMargin) {
        active[t] = true;
      }
      const prevPt = prevWrists[slot];
      if (prevPt !== null && dtSec > 0.0) {
        const speed = Math.hypot(wx - prevPt[0], wy - prevPt[1]) / (shScale * dtSec);
        if (speed >= speedThresh) {
          active[t] = true;
        }
      }
    }
    prevWrists = curWrists;
  }

  const activeIndices = [];
  for (let i = 0; i < tLen; i += 1) {
    if (active[i]) activeIndices.push(i);
  }
  if (activeIndices.length === 0) {
    return {
      start_idx: 0,
      end_idx: tLen - 1,
      start_ms: Number(timestampsMs[0]),
      end_ms: Number(timestampsMs[tLen - 1]),
      method: "full_clip_no_motion_peak",
    };
  }

  const firstActive = activeIndices[0];
  const lastActive = activeIndices[activeIndices.length - 1];
  const targetStartMs = Number(timestampsMs[firstActive]) - padPreMs;
  const targetEndMs = Number(timestampsMs[lastActive]) + padPostMs;

  let startIdx = firstActive;
  while (startIdx > 0 && Number(timestampsMs[startIdx - 1]) >= targetStartMs) {
    startIdx -= 1;
  }

  let endIdx = lastActive;
  while (endIdx < tLen - 1 && Number(timestampsMs[endIdx + 1]) <= targetEndMs) {
    endIdx += 1;
  }

  const segLen = endIdx - startIdx + 1;
  const segDur = Number(timestampsMs[endIdx]) - Number(timestampsMs[startIdx]);
  if (segLen < minSegFrames || segDur < minSegMs) {
    return {
      start_idx: 0,
      end_idx: tLen - 1,
      start_ms: Number(timestampsMs[0]),
      end_ms: Number(timestampsMs[tLen - 1]),
      method: "full_clip_min_segment_fallback",
    };
  }

  return {
    start_idx: startIdx,
    end_idx: endIdx,
    start_ms: Number(timestampsMs[startIdx]),
    end_ms: Number(timestampsMs[endIdx]),
    method: "auto_activity",
  };
}
