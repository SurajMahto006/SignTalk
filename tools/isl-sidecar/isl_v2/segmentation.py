"""Isolated-sign temporal segmentation before T=32 resampling (SignTalk v2)."""
from __future__ import annotations

import math
from typing import Any

from .schema import load_contract


def _f32(val: float) -> float:
    return float(val)


def _valid_raw_pt(pt: list[float], min_score: float, zero_eps: float) -> bool:
    x, y, s = pt[0], pt[1], pt[2]
    if not (math.isfinite(x) and math.isfinite(y) and math.isfinite(s)):
        return False
    if abs(x) <= zero_eps and abs(y) <= zero_eps:
        return False
    return s >= min_score


def segment_isolated_sign(
    clip: dict[str, Any],
    contract: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Propose [start_idx, end_idx] sign boundaries on unresampled raw frames.

    IDLE clips and ultra-short sequences keep the full [0, T-1] range.
    Active frames are identified from shoulder-normalized wrist speed (across
    consecutive valid hand frames only) or wrist elevation above resting hips.
    """
    contract = contract or load_contract()
    th = contract["thresholds"]
    seg_cfg = contract["segmentation"]

    frames = clip["frames"]
    timestamps_ms = clip["timestamps_ms"]
    t_len = len(frames)
    if t_len == 0:
        raise ValueError("Cannot segment clip with 0 frames")

    label = clip.get("label")
    min_seg_frames = int(th["min_segment_frames"])
    min_seg_ms = float(th["min_segment_duration_ms"])
    if label == "IDLE" or t_len <= min_seg_frames:
        return {
            "start_idx": 0,
            "end_idx": t_len - 1,
            "start_ms": float(timestamps_ms[0]),
            "end_ms": float(timestamps_ms[-1]),
            "method": "full_clip_bypass",
        }

    aspect = float(clip["frame_width"]) / float(clip["frame_height"])
    pose_min = float(th["pose_visibility_min"])
    hand_min = float(th["hand_confidence_min"])
    zero_eps = float(th["zero_sentinel_epsilon"])
    min_sh_iso = float(th["min_shoulder_dist_iso"])
    min_sh_frames = int(th["min_valid_shoulder_frames"])

    sh_centers: list[tuple[float, float]] = []
    sh_dists: list[float] = []

    for frame in frames:
        jv = frame.get("joint_valid")
        lsh = frame["pose"][3]
        rsh = frame["pose"][4]
        ok3 = (jv[3] == 1 if jv else True) and _valid_raw_pt(lsh, pose_min, zero_eps)
        ok4 = (jv[4] == 1 if jv else True) and _valid_raw_pt(rsh, pose_min, zero_eps)
        if ok3 and ok4:
            x3, y3 = lsh[0] * aspect, lsh[1]
            x4, y4 = rsh[0] * aspect, rsh[1]
            dist = math.hypot(x3 - x4, y3 - y4)
            if dist >= min_sh_iso:
                sh_centers.append(((x3 + x4) * 0.5, (y3 + y4) * 0.5))
                sh_dists.append(dist)

    if len(sh_dists) < min_sh_frames:
        return {
            "start_idx": 0,
            "end_idx": t_len - 1,
            "start_ms": float(timestamps_ms[0]),
            "end_ms": float(timestamps_ms[-1]),
            "method": "full_clip_insufficient_shoulders",
        }

    cy = sum(c[1] for c in sh_centers) / len(sh_centers)
    sh_scale = max(sum(sh_dists) / len(sh_dists), min_sh_iso)

    speed_thresh = float(seg_cfg["active_speed_iso_per_sec"])
    raise_margin = float(seg_cfg["wrist_raise_margin_iso"])
    pad_pre_ms = float(seg_cfg["pad_pre_ms"])
    pad_post_ms = float(seg_cfg["pad_post_ms"])

    active = [False] * t_len
    prev_wrists: list[tuple[float, float] | None] = [None, None]

    for t, frame in enumerate(frames):
        jv = frame.get("joint_valid")
        dt_s = (float(timestamps_ms[t]) - float(timestamps_ms[t - 1])) / 1000.0 if t > 0 else 0.0
        wrists = (
            (0, frame["left_hand"][0], bool(frame.get("left_hand_valid", True)), 7),
            (1, frame["right_hand"][0], bool(frame.get("right_hand_valid", True)), 17),
        )
        cur_wrists: list[tuple[float, float] | None] = [None, None]
        for slot, pt, h_flag, j_idx in wrists:
            ok = h_flag and (jv[j_idx] == 1 if jv else True) and _valid_raw_pt(pt, hand_min, zero_eps)
            if not ok:
                continue
            wx, wy = pt[0] * aspect, pt[1]
            cur_wrists[slot] = (wx, wy)
            # Hand raised to chest height or higher relative to shoulder midpoint.
            if (wy - cy) / sh_scale <= raise_margin:
                active[t] = True
            prev_pt = prev_wrists[slot]
            if prev_pt is not None and dt_s > 0.0:
                speed = math.hypot(wx - prev_pt[0], wy - prev_pt[1]) / (sh_scale * dt_s)
                if speed >= speed_thresh:
                    active[t] = True
        prev_wrists = cur_wrists

    active_indices = [i for i, flag in enumerate(active) if flag]
    if not active_indices:
        return {
            "start_idx": 0,
            "end_idx": t_len - 1,
            "start_ms": float(timestamps_ms[0]),
            "end_ms": float(timestamps_ms[-1]),
            "method": "full_clip_no_motion_peak",
        }

    first_active = active_indices[0]
    last_active = active_indices[-1]
    target_start_ms = float(timestamps_ms[first_active]) - pad_pre_ms
    target_end_ms = float(timestamps_ms[last_active]) + pad_post_ms

    start_idx = first_active
    while start_idx > 0 and float(timestamps_ms[start_idx - 1]) >= target_start_ms:
        start_idx -= 1

    end_idx = last_active
    while end_idx < t_len - 1 and float(timestamps_ms[end_idx + 1]) <= target_end_ms:
        end_idx += 1

    seg_len = end_idx - start_idx + 1
    seg_dur = float(timestamps_ms[end_idx]) - float(timestamps_ms[start_idx])
    if seg_len < min_seg_frames or seg_dur < min_seg_ms:
        return {
            "start_idx": 0,
            "end_idx": t_len - 1,
            "start_ms": float(timestamps_ms[0]),
            "end_ms": float(timestamps_ms[-1]),
            "method": "full_clip_min_segment_fallback",
        }

    return {
        "start_idx": start_idx,
        "end_idx": end_idx,
        "start_ms": float(timestamps_ms[start_idx]),
        "end_ms": float(timestamps_ms[end_idx]),
        "method": "auto_activity",
    }
