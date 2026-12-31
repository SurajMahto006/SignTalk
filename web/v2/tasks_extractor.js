/**
 * Browser MediaPipe Tasks ('mediapipe_tasks_dual_v1') landmark extraction.
 * Distinct from offline MediaPipe Holistic: PoseLandmarker + HandLandmarker run
 * independently and require explicit optimal wrist matching + confidence gates.
 */

function isFiniteNonZeroPoint(pt, zeroEps) {
  if (!pt) return false;
  const x = Number(pt.x);
  const y = Number(pt.y);
  if (!Number.isFinite(x) || !Number.isFinite(y)) return false;
  return Math.abs(x) > zeroEps || Math.abs(y) > zeroEps;
}

function mirrorSwapPoseIfNeeded(poseLandmarks, inputPixelsMirrored) {
  if (!Array.isArray(poseLandmarks) || !inputPixelsMirrored) return poseLandmarks;
  const swapped = poseLandmarks.map((pt) =>
    pt ? { ...pt, x: 1.0 - Number(pt.x) } : pt,
  );
  // Swap MediaPipe Pose left/right pairs after x -> 1 - x reflection.
  const pairs = [
    [1, 4], [2, 5], [3, 6], [7, 8], [9, 10],
    [11, 12], [13, 14], [15, 16], [17, 18], [19, 20], [21, 22],
  ];
  for (const [a, b] of pairs) {
    if (a < swapped.length && b < swapped.length) {
      const tmp = swapped[a];
      swapped[a] = swapped[b];
      swapped[b] = tmp;
    }
  }
  return swapped;
}

function getRawHandednessList(handResult) {
  return handResult?.handedness || handResult?.handednesses || [];
}

function unmirrorHandResultIfNeeded(handResult, inputPixelsMirrored) {
  if (!inputPixelsMirrored || !handResult) return handResult;
  const landmarks = (handResult.landmarks || []).map((hand) =>
    Array.isArray(hand) ? hand.map((pt) => ({ ...pt, x: 1.0 - Number(pt.x) })) : hand,
  );
  const rawHandedness = getRawHandednessList(handResult);
  const handedness = rawHandedness.map((arr) =>
    Array.isArray(arr)
      ? arr.map((h) => {
          const cat = String(h?.categoryName || "").toLowerCase();
          const flipped = cat === "left" ? "Right" : cat === "right" ? "Left" : h?.categoryName;
          return { ...h, categoryName: flipped };
        })
      : arr,
  );
  return { landmarks, handedness, handednesses: handedness };
}

export function extractDualTasksFrame(
  poseLandmarksRaw,
  handResultRaw,
  frameWidth,
  frameHeight,
  contract,
  options = {},
) {
  const { inputPixelsMirrored = false } = options;
  const poseLandmarks = mirrorSwapPoseIfNeeded(poseLandmarksRaw, inputPixelsMirrored);
  const handResult = unmirrorHandResultIfNeeded(handResultRaw, inputPixelsMirrored);

  const th = contract.thresholds;
  const poseIndexes = contract.pose_indexes;
  const handIndexes = contract.hand_indexes;
  const poseMin = th.pose_visibility_min;
  const handMin = th.hand_confidence_min;
  const zeroEps = th.zero_sentinel_epsilon;
  const aspect = Number(frameWidth) / Number(frameHeight);

  const jointValid = new Array(27).fill(0);
  const poseOut = poseIndexes.map(() => [0.0, 0.0, 0.0]);
  const lhOut = handIndexes.map(() => [0.0, 0.0, 0.0]);
  const rhOut = handIndexes.map(() => [0.0, 0.0, 0.0]);

  const hasPose = Array.isArray(poseLandmarks) && poseLandmarks.length >= 17;
  if (hasPose) {
    for (let i = 0; i < poseIndexes.length; i += 1) {
      const lm = poseLandmarks[poseIndexes[i]];
      const vis = lm && typeof lm.visibility === "number" ? lm.visibility : 1.0;
      if (isFiniteNonZeroPoint(lm, zeroEps) && Number.isFinite(vis) && vis >= poseMin) {
        poseOut[i] = [Number(lm.x), Number(lm.y), Number(vis)];
        jointValid[i] = 1;
      } else {
        poseOut[i] = [0.0, 0.0, Number.isFinite(vis) ? Number(vis) : 0.0];
        jointValid[i] = 0;
      }
    }
  }

  let shoulderDistIso = null;
  if (jointValid[3] === 1 && jointValid[4] === 1) {
    const d = Math.hypot(
      (poseOut[3][0] - poseOut[4][0]) * aspect,
      poseOut[3][1] - poseOut[4][1],
    );
    if (d >= th.min_shoulder_dist_iso) {
      shoulderDistIso = d;
    }
  }
  const poseValid = shoulderDistIso !== null;

  const lwPose = hasPose ? poseLandmarks[15] : null;
  const rwPose = hasPose ? poseLandmarks[16] : null;
  const lwVis = lwPose && typeof lwPose.visibility === "number" ? lwPose.visibility : 1.0;
  const rwVis = rwPose && typeof rwPose.visibility === "number" ? rwPose.visibility : 1.0;
  const lwOk = Boolean(lwPose && isFiniteNonZeroPoint(lwPose, zeroEps) && Number.isFinite(lwVis) && lwVis >= poseMin);
  const rwOk = Boolean(rwPose && isFiniteNonZeroPoint(rwPose, zeroEps) && Number.isFinite(rwVis) && rwVis >= poseMin);
  const matchRadiusIso =
    shoulderDistIso !== null
      ? Math.min(0.60, Math.max(0.18, 1.8 * shoulderDistIso))
      : th.max_wrist_match_dist_iso;

  const rawHandednessList = getRawHandednessList(handResultRaw);
  const detectedHands = handResult?.landmarks || [];
  const handednesses = getRawHandednessList(handResult);
  const candidates = [];
  const rejectedHands = [];

  for (let i = 0; i < detectedHands.length; i += 1) {
    const hLms = detectedHands[i];
    if (!Array.isArray(hLms) || hLms.length < 21) continue;
    const hInfo = handednesses[i]?.[0];
    const rawInfo = rawHandednessList[i]?.[0];
    const score = hInfo && typeof hInfo.score === "number" ? Number(hInfo.score) : 0.0;
    const rawCategory = String(rawInfo?.categoryName || hInfo?.categoryName || "unknown").toLowerCase();
    const category = String(hInfo?.categoryName || "").toLowerCase();
    const wrist = hLms[0];

    if (!Number.isFinite(score) || score < handMin || !isFiniteNonZeroPoint(wrist, zeroEps)) {
      rejectedHands.push({
        raw_handedness: rawCategory,
        effective_handedness: category || "unknown",
        score: Number.isFinite(score) ? score : 0.0,
        accepted: false,
        assigned_slot: null,
        method: score < handMin ? "rejected_low_confidence" : "rejected_invalid_wrist",
      });
      continue;
    }

    const dl = lwOk ? Math.hypot((wrist.x - lwPose.x) * aspect, wrist.y - lwPose.y) : Infinity;
    const dr = rwOk ? Math.hypot((wrist.x - rwPose.x) * aspect, wrist.y - rwPose.y) : Infinity;
    candidates.push({
      landmarks: hLms,
      score,
      rawCategory,
      category,
      wristX: Number(wrist.x),
      wristY: Number(wrist.y),
      dl,
      dr,
      assignedSlot: null,
      method: null,
    });
  }

  let leftSlot = null;
  let rightSlot = null;
  const used = new Set();

  if (candidates.length === 2 && lwOk && rwOk) {
    // 2-hand bipartite optimal assignment prevents crossed/adjacent hands overwriting one another.
    const [a, b] = candidates;
    const okAL = a.dl <= matchRadiusIso;
    const okBR = b.dr <= matchRadiusIso;
    const okAR = a.dr <= matchRadiusIso;
    const okBL = b.dl <= matchRadiusIso;
    const cost1 = (okAL ? a.dl : 1e6) + (okBR ? b.dr : 1e6);
    const cost2 = (okAR ? a.dr : 1e6) + (okBL ? b.dl : 1e6);
    if (cost1 <= cost2 && (okAL || okBR)) {
      if (okAL) { a.assignedSlot = "left"; a.method = "bipartite"; leftSlot = a; used.add(0); }
      if (okBR) { b.assignedSlot = "right"; b.method = "bipartite"; rightSlot = b; used.add(1); }
    } else if (cost2 < cost1 && (okAR || okBL)) {
      if (okBL) { b.assignedSlot = "left"; b.method = "bipartite"; leftSlot = b; used.add(1); }
      if (okAR) { a.assignedSlot = "right"; a.method = "bipartite"; rightSlot = a; used.add(0); }
    }
  }

  // Single-wrist or partial-visibility proximity assignment first.
  for (let i = 0; i < candidates.length; i += 1) {
    if (used.has(i)) continue;
    const c = candidates[i];
    if (c.dl <= matchRadiusIso && c.dl <= c.dr && leftSlot === null) {
      c.assignedSlot = "left";
      c.method = "single_wrist_proximity";
      leftSlot = c;
      used.add(i);
    } else if (c.dr <= matchRadiusIso && c.dr < c.dl && rightSlot === null) {
      c.assignedSlot = "right";
      c.method = "single_wrist_proximity";
      rightSlot = c;
      used.add(i);
    }
  }

  // Fallback to MediaPipe handedness for remaining hands when pose wrists are occluded/unreliable/out-of-radius.
  for (let i = 0; i < candidates.length; i += 1) {
    if (used.has(i)) continue;
    const c = candidates[i];
    if (c.category === "left" && (leftSlot === null || c.score > leftSlot.score)) {
      if (leftSlot) {
        leftSlot.assignedSlot = null;
        leftSlot.method = "replaced_by_higher_score_fallback";
      }
      c.assignedSlot = "left";
      c.method = "handedness_fallback";
      leftSlot = c;
      used.add(i);
    } else if (c.category === "right" && (rightSlot === null || c.score > rightSlot.score)) {
      if (rightSlot) {
        rightSlot.assignedSlot = null;
        rightSlot.method = "replaced_by_higher_score_fallback";
      }
      c.assignedSlot = "right";
      c.method = "handedness_fallback";
      rightSlot = c;
      used.add(i);
    }
  }

  let leftHandValid = false;
  if (leftSlot !== null) {
    let validPts = 0;
    for (let i = 0; i < handIndexes.length; i += 1) {
      const lm = leftSlot.landmarks[handIndexes[i]];
      if (isFiniteNonZeroPoint(lm, zeroEps)) {
        lhOut[i] = [Number(lm.x), Number(lm.y), leftSlot.score];
        jointValid[7 + i] = 1;
        validPts += 1;
      }
    }
    leftHandValid = validPts > 0;
  }

  let rightHandValid = false;
  if (rightSlot !== null) {
    let validPts = 0;
    for (let i = 0; i < handIndexes.length; i += 1) {
      const lm = rightSlot.landmarks[handIndexes[i]];
      if (isFiniteNonZeroPoint(lm, zeroEps)) {
        rhOut[i] = [Number(lm.x), Number(lm.y), rightSlot.score];
        jointValid[17 + i] = 1;
        validPts += 1;
      }
    }
    rightHandValid = validPts > 0;
  }

  const detectedSummary = [
    ...candidates.map((c) => ({
      raw_handedness: c.rawCategory,
      effective_handedness: c.category || "unknown",
      score: c.score,
      accepted: true,
      assigned_slot: c.assignedSlot,
      method: c.method || "unassigned",
      dist_left_wrist_iso: Number.isFinite(c.dl) ? Number(c.dl.toFixed(4)) : null,
      dist_right_wrist_iso: Number.isFinite(c.dr) ? Number(c.dr.toFixed(4)) : null,
    })),
    ...rejectedHands,
  ];

  return {
    pose: poseOut,
    left_hand: lhOut,
    right_hand: rhOut,
    pose_valid: poseValid,
    left_hand_valid: leftHandValid,
    right_hand_valid: rightHandValid,
    joint_valid: jointValid,
    association: {
      input_pixels_mirrored: Boolean(inputPixelsMirrored),
      pose_wrists: {
        left_ok: lwOk,
        right_ok: rwOk,
        left_vis: Number.isFinite(lwVis) ? lwVis : 0.0,
        right_vis: Number.isFinite(rwVis) ? rwVis : 0.0,
        match_radius_iso: matchRadiusIso,
      },
      left_method: leftSlot ? leftSlot.method : "none",
      right_method: rightSlot ? rightSlot.method : "none",
      left_raw_handedness: leftSlot ? leftSlot.rawCategory : null,
      left_effective_handedness: leftSlot ? leftSlot.category : null,
      left_score: leftSlot ? leftSlot.score : 0.0,
      right_raw_handedness: rightSlot ? rightSlot.rawCategory : null,
      right_effective_handedness: rightSlot ? rightSlot.category : null,
      right_score: rightSlot ? rightSlot.score : 0.0,
      detected_hands: detectedSummary,
    },
  };
}
