"""Shared v2 Python preprocessing pipeline matching web/v2/preprocess.js bit-for-bit."""
from __future__ import annotations

import math
import struct
from typing import Any

from .schema import load_contract
from .segmentation import segment_isolated_sign


def _f32(val: float) -> float:
    return struct.unpack("f", struct.pack("f", float(val)))[0]


def _flatten_frame_joints(
    frame: dict[str, Any],
    pose_min: float,
    hand_min: float,
    zero_eps: float,
) -> tuple[list[float], list[float], list[int]]:
    """Extract normalized [0..1] x, y for 27 joints plus explicit binary joint_valid."""
    xs = [0.0] * 27
    ys = [0.0] * 27
    valid = [0] * 27
    declared_jv = frame.get("joint_valid")

    def _check(idx: int, pt: list[float], gate: bool, min_score: float) -> None:
        if not gate:
            return
        if declared_jv is not None and declared_jv[idx] == 0:
            return
        x, y, sc = float(pt[0]), float(pt[1]), float(pt[2])
        if not (math.isfinite(x) and math.isfinite(y) and math.isfinite(sc)):
            return
        if abs(x) <= zero_eps and abs(y) <= zero_eps:
            return
        if sc < min_score:
            return
        xs[idx] = x
        ys[idx] = y
        valid[idx] = 1

    pose_gate = bool(frame.get("pose_valid", True))
    lh_gate = bool(frame.get("left_hand_valid", True))
    rh_gate = bool(frame.get("right_hand_valid", True))

    for i, pt in enumerate(frame["pose"]):
        # Note: pose_valid summarizes shoulder validity; non-shoulder joints still respect individual visibility.
        gate = (pose_gate if i in (3, 4) else True)
        _check(i, pt, gate, pose_min)
    for i, pt in enumerate(frame["left_hand"]):
        _check(7 + i, pt, lh_gate, hand_min)
    for i, pt in enumerate(frame["right_hand"]):
        _check(17 + i, pt, rh_gate, hand_min)

    return xs, ys, valid


def resample_index(k: int, source_len: int, target_frames: int) -> int:
    """Deterministic half-up nearest frame mapping identical in Python and JS."""
    if source_len <= 1:
        return 0
    return int(math.floor((k * (source_len - 1)) / (target_frames - 1) + 0.5))


def preprocess_clip(
    clip: dict[str, Any],
    contract: dict[str, Any] | None = None,
    *,
    auto_segment: bool = True,
    respect_existing_segmentation: bool = True,
    enforce_min_segment: bool = True,
) -> dict[str, Any]:
    """Preprocess a validated v2 clip into (32, 135) float32 features and masks."""
    contract = contract or load_contract()
    th = contract["thresholds"]
    target_frames = int(contract["target_frames"])
    num_joints = int(contract["num_joints"])
    feature_dim = int(contract["feature_dim"])
    pose_min = float(th["pose_visibility_min"])
    hand_min = float(th["hand_confidence_min"])
    zero_eps = float(th["zero_sentinel_epsilon"])
    min_sh_iso = float(th["min_shoulder_dist_iso"])
    min_sh_frames = int(th["min_valid_shoulder_frames"])
    min_seg_frames = int(th["min_segment_frames"])
    min_seg_ms = float(th["min_segment_duration_ms"])

    frames = clip.get("frames") or []
    timestamps_ms = clip.get("timestamps_ms") or []
    t_total = len(frames)
    if t_total == 0 or len(timestamps_ms) != t_total:
        return {"valid": False, "reason": "empty_or_mismatched_timestamps", "features": []}
    for i, ts in enumerate(timestamps_ms):
        if not isinstance(ts, (int, float)) or not math.isfinite(ts):
            return {"valid": False, "reason": "non_monotonic_timestamps", "features": []}
        if i > 0 and float(ts) <= float(timestamps_ms[i - 1]):
            return {"valid": False, "reason": "non_monotonic_timestamps", "features": []}

    width = float(clip["frame_width"])
    height = float(clip["frame_height"])
    if width <= 0.0 or height <= 0.0:
        return {"valid": False, "reason": "invalid_frame_dimensions", "features": []}
    aspect = _f32(width / height)

    # 1. Temporal segmentation BEFORE resampling.
    seg = clip.get("segmentation") if respect_existing_segmentation else None
    if seg is None:
        if auto_segment:
            seg = segment_isolated_sign(clip, contract=contract)
        else:
            seg = {
                "start_idx": 0,
                "end_idx": t_total - 1,
                "start_ms": float(timestamps_ms[0]),
                "end_ms": float(timestamps_ms[-1]),
                "method": "full_clip_unsegmented",
            }

    s_idx = int(seg["start_idx"])
    e_idx = int(seg["end_idx"])
    if s_idx < 0 or e_idx >= t_total or s_idx > e_idx:
        return {"valid": False, "reason": "invalid_segmentation_bounds", "features": [], "segmentation": seg}

    seg_frames = frames[s_idx : e_idx + 1]
    seg_ts = timestamps_ms[s_idx : e_idx + 1]
    s_len = len(seg_frames)
    seg_dur_ms = float(seg_ts[-1]) - float(seg_ts[0]) if s_len > 1 else 0.0

    if enforce_min_segment and (s_len < min_seg_frames or seg_dur_ms < min_seg_ms):
        return {
            "valid": False,
            "reason": "segment_too_short",
            "features": [],
            "segmentation": seg,
        }

    # 2. Extract joint coords + individual 27-joint validity masks & isotropic projection.
    iso_xs: list[list[float]] = []
    iso_ys: list[list[float]] = []
    valids: list[list[int]] = []

    cx_sum = 0.0
    cy_sum = 0.0
    dist_sum = 0.0
    valid_shoulder_frames = 0

    for frame in seg_frames:
        xs, ys, jv = _flatten_frame_joints(frame, pose_min, hand_min, zero_eps)
        fx = [_f32(xs[j] * aspect) if jv[j] else 0.0 for j in range(num_joints)]
        fy = [_f32(ys[j]) if jv[j] else 0.0 for j in range(num_joints)]
        iso_xs.append(fx)
        iso_ys.append(fy)
        valids.append(jv)

        if jv[3] == 1 and jv[4] == 1:
            dx_sh = fx[3] - fx[4]
            dy_sh = fy[3] - fy[4]
            d_sh = math.hypot(dx_sh, dy_sh)
            if d_sh >= min_sh_iso:
                cx_sum += (fx[3] + fx[4]) * 0.5
                cy_sum += (fy[3] + fy[4]) * 0.5
                dist_sum += d_sh
                valid_shoulder_frames += 1

    if valid_shoulder_frames < min_sh_frames:
        return {
            "valid": False,
            "reason": "insufficient_valid_shoulders",
            "valid_shoulder_frames": valid_shoulder_frames,
            "features": [],
            "segmentation": seg,
        }

    valid_hand_frames = sum(1 for jv in valids if any(jv[7:27]))
    min_pos_hands = int(th.get("min_positive_hand_frames", 4))
    label = clip.get("label")
    if enforce_min_segment and label is not None and label != "IDLE" and valid_hand_frames < min_pos_hands:
        return {
            "valid": False,
            "reason": "insufficient_valid_hands_for_positive_sign",
            "valid_shoulder_frames": valid_shoulder_frames,
            "valid_hand_frames": valid_hand_frames,
            "features": [],
            "segmentation": seg,
        }

    cx = _f32(cx_sum / valid_shoulder_frames)
    cy = _f32(cy_sum / valid_shoulder_frames)
    scale = _f32(max(dist_sum / valid_shoulder_frames, min_sh_iso))

    # 3. Center and scale valid coordinates (invalid coordinates remain strictly 0.0 with mask=0.0).
    norm_xs: list[list[float]] = []
    norm_ys: list[list[float]] = []
    for t in range(s_len):
        fx = iso_xs[t]
        fy = iso_ys[t]
        jv = valids[t]
        norm_xs.append([_f32((fx[j] - cx) / scale) if jv[j] else 0.0 for j in range(num_joints)])
        norm_ys.append([_f32((fy[j] - cy) / scale) if jv[j] else 0.0 for j in range(num_joints)])

    # 4. Deterministic temporal resampling to T = 32 preserving binary masks and timestamps.
    res_indices = [resample_index(k, s_len, target_frames) for k in range(target_frames)]
    res_ts = [float(seg_ts[idx]) for idx in res_indices]
    res_x = [norm_xs[idx] for idx in res_indices]
    res_y = [norm_ys[idx] for idx in res_indices]
    res_m = [valids[idx] for idx in res_indices]

    # 5. Masked temporal velocity + pack (32, 135) float32 tensor.
    features: list[list[float]] = []
    for k in range(target_frames):
        row = [0.0] * feature_dim
        xk = res_x[k]
        yk = res_y[k]
        mk = res_m[k]
        m_prev = res_m[k - 1] if k > 0 else None
        x_prev = res_x[k - 1] if k > 0 else None
        y_prev = res_y[k - 1] if k > 0 else None
        for j in range(num_joints):
            row[j] = _f32(xk[j]) if mk[j] else 0.0
            row[27 + j] = _f32(yk[j]) if mk[j] else 0.0
            if k > 0 and mk[j] == 1 and m_prev[j] == 1:
                row[54 + j] = _f32(xk[j] - x_prev[j])
                row[81 + j] = _f32(yk[j] - y_prev[j])
            else:
                row[54 + j] = 0.0
                row[81 + j] = 0.0
            row[108 + j] = 1.0 if mk[j] == 1 else 0.0
        features.append(row)

    return {
        "valid": True,
        "reason": "ok",
        "shape": (target_frames, feature_dim),
        "valid_shoulder_frames": valid_shoulder_frames,
        "valid_hand_frames": valid_hand_frames,
        "segmentation": seg,
        "resampled_indices": res_indices,
        "resampled_timestamps_ms": res_ts,
        "features": features,
    }
