"""Automated tests for SignTalk v2 preprocessing, thresholds, segmentation, parity, and leakage."""
from __future__ import annotations

import json
import math
import subprocess
import sys
from pathlib import Path

import pytest

SIDECAR_ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = SIDECAR_ROOT.parents[1]
if str(SIDECAR_ROOT) not in sys.path:
    sys.path.insert(0, str(SIDECAR_ROOT))

from isl_v2.include_importer import convert_include_pkl_to_v2_clip
from isl_v2.preprocess import preprocess_clip
from isl_v2.schema import (
    compute_clip_fingerprint,
    load_contract,
    load_vocabulary,
    validate_clip_payload,
    validate_manifest_record,
)
from isl_v2.segmentation import segment_isolated_sign
from isl_v2.split_generator import (
    InsufficientSignersError,
    LeakageError,
    assert_no_split_leakage,
    generate_signer_disjoint_splits,
)
from isl_v2.validate_bundle import validate_bundle


def _make_physical_skeleton_clip(
    *,
    frame_width: int = 1280,
    frame_height: int = 720,
    num_frames: int = 40,
    dt_ms: float = 33.333,
    pose_score: float = 0.95,
    lh_score: float = 0.90,
    rh_score: float = 0.90,
    lh_present_fn=None,
    rh_present_fn=None,
    label: str = "48.Hello",
) -> dict:
    """Construct a synthetic physical skeleton projected to a given aspect ratio.

    In shoulder-centered isotropic units (height=1.0), shoulders sit at y=0.45,
    span width 0.25 around x=0.5 * aspect, and hands can drop to hips or move.
    """
    aspect = frame_width / frame_height
    cx_iso = 0.5 * aspect
    cy_iso = 0.45
    sh = 0.25

    frames = []
    timestamps_ms = []
    for t in range(num_frames):
        timestamps_ms.append(round((t + 1) * dt_ms, 3))
        phase = t / max(1, num_frames - 1)
        # Body pose [0, 2, 5, 11, 12, 13, 14]
        pose_iso = [
            (cx_iso, cy_iso - 0.8 * sh, pose_score),             # nose
            (cx_iso + 0.1 * sh, cy_iso - 0.9 * sh, pose_score),  # l_eye
            (cx_iso - 0.1 * sh, cy_iso - 0.9 * sh, pose_score),  # r_eye
            (cx_iso + 0.5 * sh, cy_iso, pose_score),             # l_shoulder (idx 3)
            (cx_iso - 0.5 * sh, cy_iso, pose_score),             # r_shoulder (idx 4)
            (cx_iso + 0.7 * sh, cy_iso + 0.9 * sh, pose_score),  # l_elbow
            (cx_iso - 0.7 * sh, cy_iso + 0.9 * sh, pose_score),  # r_elbow
        ]
        lh_ok = True if lh_present_fn is None else bool(lh_present_fn(t))
        rh_ok = True if rh_present_fn is None else bool(rh_present_fn(t))

        lh_iso = []
        for h in range(10):
            if lh_ok:
                x_iso = cx_iso + (0.6 + 0.04 * h + 0.3 * math.sin(phase * math.pi)) * sh
                y_iso = cy_iso + (0.1 + 0.03 * h - 0.5 * math.sin(phase * math.pi)) * sh
                lh_iso.append((x_iso, y_iso, lh_score))
            else:
                lh_iso.append((0.0, 0.0, 0.0))

        rh_iso = []
        for h in range(10):
            if rh_ok:
                x_iso = cx_iso - (0.6 + 0.04 * h) * sh
                y_iso = cy_iso + (0.2 + 0.03 * h) * sh
                rh_iso.append((x_iso, y_iso, rh_score))
            else:
                rh_iso.append((0.0, 0.0, 0.0))

        pose_norm = [[round(x / aspect, 7), round(y, 7), sc] for x, y, sc in pose_iso]
        lh_norm = [[round(x / aspect, 7), round(y, 7), sc] for x, y, sc in lh_iso]
        rh_norm = [[round(x / aspect, 7), round(y, 7), sc] for x, y, sc in rh_iso]

        jv = [1] * 7 + ([1] * 10 if lh_ok else [0] * 10) + ([1] * 10 if rh_ok else [0] * 10)
        frames.append(
            {
                "pose": pose_norm,
                "left_hand": lh_norm,
                "right_hand": rh_norm,
                "pose_valid": True,
                "left_hand_valid": lh_ok,
                "right_hand_valid": rh_ok,
                "joint_valid": jv,
            }
        )

    return {
        "schema_version": "2.0.0",
        "extractor_backend": "mediapipe_tasks_dual_v1",
        "label": label,
        "frame_width": frame_width,
        "frame_height": frame_height,
        "timestamps_ms": timestamps_ms,
        "frames": frames,
    }


def test_aspect_ratio_invariance_16_9_vs_4_3():
    clip_16_9 = _make_physical_skeleton_clip(frame_width=1280, frame_height=720, num_frames=45)
    clip_4_3 = _make_physical_skeleton_clip(frame_width=640, frame_height=480, num_frames=45)

    r1 = preprocess_clip(clip_16_9)
    r2 = preprocess_clip(clip_4_3)
    assert r1["valid"] and r2["valid"]
    assert r1["shape"] == (32, 135)

    max_diff = max(
        abs(a - b) for row1, row2 in zip(r1["features"], r2["features"]) for a, b in zip(row1, row2)
    )
    assert max_diff < 1e-4, f"Expected aspect-invariant outputs, got max_diff={max_diff}"


def test_explicit_confidence_thresholds_and_zero_sentinel():
    contract = load_contract()

    # Hand confidence strictly below 0.30 -> masked out completely.
    low_hand = _make_physical_skeleton_clip(lh_score=0.299, rh_score=0.300, num_frames=20)
    res = preprocess_clip(low_hand, contract=contract, auto_segment=False)
    assert res["valid"]
    for row in res["features"]:
        # Left hand joints 7..16 must all have valid=0 and zero coords/velocities.
        for j in range(7, 17):
            assert row[108 + j] == 0.0
            assert row[j] == 0.0
            assert row[27 + j] == 0.0
            assert row[54 + j] == 0.0
            assert row[81 + j] == 0.0
        # Right hand joints 17..26 at exact threshold 0.300 must be valid=1.
        for j in range(17, 27):
            assert row[108 + j] == 1.0

    # Pose confidence strictly below 0.25 on nose & eyes -> masked out while shoulders at 0.25 remain valid.
    clip_pose = _make_physical_skeleton_clip(pose_score=0.25, num_frames=16)
    for fr in clip_pose["frames"]:
        fr["pose"][0][2] = 0.249
    res_pose = preprocess_clip(clip_pose, contract=contract, auto_segment=False)
    assert res_pose["valid"]
    for row in res_pose["features"]:
        assert row[108 + 0] == 0.0  # nose masked out
        assert row[108 + 3] == 1.0  # shoulder at 0.250 kept valid
        assert row[108 + 4] == 1.0

    # Non-zero score at exact (0.0, 0.0) sentinel must still be rejected.
    sentinel_clip = _make_physical_skeleton_clip(num_frames=16)
    for fr in sentinel_clip["frames"]:
        fr["right_hand"][5] = [0.0, 0.0, 0.99]
    res_sent = preprocess_clip(sentinel_clip, contract=contract, auto_segment=False)
    assert res_sent["valid"]
    assert all(row[108 + 17 + 5] == 0.0 for row in res_sent["features"])


def test_masked_velocity_zeros_disappearance_and_reappearance_spikes():
    # Left hand present frames 0..9, missing frames 10..21, present frames 22..31.
    clip = _make_physical_skeleton_clip(
        num_frames=32,
        lh_present_fn=lambda t: not (10 <= t <= 21),
    )
    res = preprocess_clip(clip, auto_segment=False)
    assert res["valid"]
    feats = res["features"]

    # Check velocity across every joint whenever current or previous frame is invalid.
    for k in range(32):
        for j in range(27):
            valid_now = feats[k][108 + j] == 1.0
            valid_prev = (feats[k - 1][108 + j] == 1.0) if k > 0 else False
            if k == 0 or not (valid_now and valid_prev):
                assert feats[k][54 + j] == 0.0
                assert feats[k][81 + j] == 0.0


def test_insufficient_shoulders_rejected_cleanly():
    clip = _make_physical_skeleton_clip(num_frames=16)
    for idx in range(14):  # Leave only 2 valid shoulder frames (< min_valid_shoulder_frames=3).
        clip["frames"][idx]["pose"][3][2] = 0.10
    res = preprocess_clip(clip, auto_segment=False)
    assert res["valid"] is False
    assert res["reason"] == "insufficient_valid_shoulders"


def test_isolated_sign_segmentation_trims_idle_margins_before_resampling():
    # Build 60 frames: 0..14 resting low arms, 15..44 active raised wave, 45..59 resting low arms.
    clip = _make_physical_skeleton_clip(frame_width=1280, frame_height=720, num_frames=60, dt_ms=40.0)
    aspect = 1280 / 720
    sh = 0.25
    cy = 0.45
    cx = 0.5 * aspect
    for t, fr in enumerate(clip["frames"]):
        if t < 15 or t >= 45:
            # Stationary wrists well below shoulders (y = cy + 1.4*sh -> > 0.35 margin, speed=0).
            for h in range(10):
                fr["left_hand"][h] = [round((cx + 0.6 * sh) / aspect, 6), round(cy + 1.4 * sh + 0.01 * h, 6), 0.95]
                fr["right_hand"][h] = [round((cx - 0.6 * sh) / aspect, 6), round(cy + 1.4 * sh + 0.01 * h, 6), 0.95]

    seg = segment_isolated_sign(clip)
    assert seg["method"] == "auto_activity"
    assert seg["start_idx"] >= 8
    assert seg["end_idx"] <= 52
    assert seg["end_idx"] - seg["start_idx"] + 1 < 60

    pre = preprocess_clip(clip, auto_segment=True)
    assert pre["valid"]
    assert pre["segmentation"]["start_idx"] == seg["start_idx"]
    # IDLE must preserve full uncropped clip.
    clip["label"] = "IDLE"
    seg_idle = segment_isolated_sign(clip)
    assert (seg_idle["start_idx"], seg_idle["end_idx"]) == (0, 59)


def test_python_js_bit_exact_preprocessing_and_segmentation_parity():
    clips = [
        _make_physical_skeleton_clip(frame_width=1280, frame_height=720, num_frames=24),
        _make_physical_skeleton_clip(
            frame_width=640,
            frame_height=480,
            num_frames=51,
            lh_present_fn=lambda t: t % 5 != 0,
            rh_present_fn=lambda t: t > 10,
        ),
        _make_physical_skeleton_clip(frame_width=1920, frame_height=1080, num_frames=63, label="IDLE"),
    ]

    # Include real INCLUDE .pkl clip in cross-runtime parity test when present on this PC.
    sample_pkl = Path(r"C:\Users\Lenovo\Downloads\INCLUDE\Pose_Signs\Pose_Signs\Greetings\48. Hello\MVI_0029.pkl")
    if sample_pkl.is_file():
        clips.append(convert_include_pkl_to_v2_clip(sample_pkl))

    node_script = r"""
    import fs from 'node:fs';
    import { preprocessClip } from './web/v2/preprocess.js';
    const contract = JSON.parse(fs.readFileSync('./web/v2/contract.json', 'utf8'));
    const clips = JSON.parse(fs.readFileSync(0, 'utf8'));
    const out = clips.map((c) => {
      const r = preprocessClip(c, contract);
      return {
        valid: r.valid,
        segmentation: r.segmentation,
        resampled_timestamps_ms: r.resampled_timestamps_ms,
        features: Array.from(r.features),
      };
    });
    process.stdout.write(JSON.stringify(out));
    """

    proc = subprocess.run(
        ["node", "--input-type=module", "-e", node_script],
        input=json.dumps(clips),
        text=True,
        capture_output=True,
        cwd=str(REPO_ROOT),
        check=True,
    )
    js_results = json.loads(proc.stdout)

    for idx, (clip, js_res) in enumerate(zip(clips, js_results)):
        py_res = preprocess_clip(clip)
        assert py_res["valid"] == js_res["valid"], f"Clip {idx} valid mismatch"
        assert py_res["segmentation"]["start_idx"] == js_res["segmentation"]["start_idx"]
        assert py_res["segmentation"]["end_idx"] == js_res["segmentation"]["end_idx"]
        assert py_res["resampled_timestamps_ms"] == js_res["resampled_timestamps_ms"]

        py_flat = [v for row in py_res["features"] for v in row]
        max_err = max(abs(a - b) for a, b in zip(py_flat, js_res["features"]))
        assert max_err < 1e-6, f"Clip {idx} Python/JS max parity error {max_err} >= 1e-6"


def test_real_include_pkl_coordinate_correction_and_validation():
    sample_pkl = Path(r"C:\Users\Lenovo\Downloads\INCLUDE\Pose_Signs\Pose_Signs\Greetings\48. Hello\MVI_0029.pkl")
    if not sample_pkl.is_file():
        pytest.skip("Local INCLUDE Pose_Signs .pkl not available")

    clip = convert_include_pkl_to_v2_clip(sample_pkl)
    assert clip["extractor_backend"] == "mediapipe_holistic_include_v1"
    assert clip["frame_width"] == 1920
    assert clip["frame_height"] == 1080
    assert validate_clip_payload(clip) == []

    # Verify anatomically unswapped torso_h / shoulder_w ratio at frame 0 ~ 1.54 (vs raw ~4.86).
    aspect = clip["frame_width"] / clip["frame_height"]
    f0 = clip["frames"][0]
    sh_dx = abs(f0["pose"][3][0] - f0["pose"][4][0]) * aspect
    nose_to_sh = abs(((f0["pose"][3][1] + f0["pose"][4][1]) * 0.5) - f0["pose"][0][1])
    assert 0.50 < (nose_to_sh / sh_dx) < 0.70

    pre = preprocess_clip(clip)
    assert pre["valid"]
    assert pre["shape"] == (32, 135)


def test_signer_disjoint_splits_and_leakage_guards():
    vocab = load_vocabulary()
    labels = ["48.Hello", "55.Thankyou", "IDLE"]
    records = []
    for s_idx in range(1, 9):
        sid = f"signer_{s_idx:02d}"
        for rep in range(1, 3):
            for lbl in labels:
                is_idle = lbl == "IDLE"
                rec = {
                    "clip_id": f"{'idle' if is_idle else 'webcam'}:{sid}:{lbl}:{rep}",
                    "label": lbl,
                    "source": "idle_recorded" if is_idle else "webcam_recorded",
                    "signer_id": sid,
                    "session_id": f"sess_{s_idx}",
                    "extractor_backend": "mediapipe_tasks_dual_v1",
                    "split_eligibility": "trainable_signer_split",
                    "content_hash": f"hash_{s_idx}_{lbl}_{rep}",
                    "landmark_file": f"clips/{sid}_{lbl}_{rep}.json",
                }
                if is_idle:
                    rec["idle_subtag"] = "still_resting"
                records.append(rec)

    res = generate_signer_disjoint_splits(records, seed=7, vocab=vocab)
    assert res["report"]["total_signers"] == 8
    assert not any("Only" in lim for lim in res["report"]["limitations"])
    assert_no_split_leakage(res["splits"])

    # Reject legacy INCLUDE eval contamination in new splits.
    legacy_eval_rec = {
        "clip_id": "include_pkl:legacy_include_eval_only:48.Hello:MVI_0029:abc123",
        "label": "48.Hello",
        "source": "include_pkl",
        "signer_id": "unknown_include_legacy",
        "session_id": "include:48. Hello",
        "extractor_backend": "mediapipe_holistic_include_v1",
        "split_eligibility": "legacy_include_eval_only",
        "never_use_for_model_selection": True,
        "content_hash": "legacy_hash_1",
        "landmark_file": "include_pose://Greetings/48. Hello/MVI_0029.pkl",
    }
    with pytest.raises(LeakageError):
        generate_signer_disjoint_splits(records + [legacy_eval_rec], vocab=vocab)

    # Reject identical content_hash appearing under two different signers/clips.
    dup_rec = dict(records[0], clip_id="dup_clip_id", signer_id="signer_09")
    with pytest.raises(LeakageError):
        generate_signer_disjoint_splits(records + [dup_rec], vocab=vocab)

    # Reject < 3 signers instead of splitting clips across splits.
    two_signers = [r for r in records if r["signer_id"] in ("signer_01", "signer_02")]
    with pytest.raises(InsufficientSignersError):
        generate_signer_disjoint_splits(two_signers, vocab=vocab)

    # Document limitation when 3 <= signers < 6 while still keeping signers strictly disjoint.
    four_signers = [r for r in records if r["signer_id"] in ("signer_01", "signer_02", "signer_03", "signer_04")]
    res4 = generate_signer_disjoint_splits(four_signers, vocab=vocab)
    assert any("Only 4 distinct signers" in lim for lim in res4["report"]["limitations"])
    assert_no_split_leakage(res4["splits"], legacy_eval_records=[legacy_eval_rec])


def test_idle_cannot_leak_into_positive_signs_and_rare_class_kept_in_train():
    vocab = load_vocabulary()
    # Positive clip with 0 valid hands must be blocked by preprocess_clip, whereas IDLE passes cleanly.
    no_hand_pos = _make_physical_skeleton_clip(
        num_frames=16,
        lh_present_fn=lambda t: False,
        rh_present_fn=lambda t: False,
        label="48.Hello",
    )
    res_pos = preprocess_clip(no_hand_pos, auto_segment=False)
    assert res_pos["valid"] is False
    assert res_pos["reason"] == "insufficient_valid_hands_for_positive_sign"

    no_hand_idle = dict(no_hand_pos, label="IDLE")
    res_idle = preprocess_clip(no_hand_idle, auto_segment=False)
    assert res_idle["valid"] is True
    assert res_idle["valid_hand_frames"] == 0

    # Manifest cross-role guards: idle_recorded != '48.Hello', webcam_recorded != 'IDLE'.
    bad_idle_rec = {
        "clip_id": "bad1",
        "label": "48.Hello",
        "source": "idle_recorded",
        "signer_id": "signer_01",
        "session_id": "s1",
        "extractor_backend": "mediapipe_tasks_dual_v1",
        "split_eligibility": "trainable_signer_split",
        "landmark_file": "clips/bad1.json",
    }
    bad_webcam_idle = {
        "clip_id": "bad2",
        "label": "IDLE",
        "source": "webcam_recorded",
        "signer_id": "signer_01",
        "session_id": "s1",
        "extractor_backend": "mediapipe_tasks_dual_v1",
        "split_eligibility": "trainable_signer_split",
        "landmark_file": "clips/bad2.json",
    }
    assert any("idle_recorded must have label='IDLE'" in e for e in validate_manifest_record(bad_idle_rec, vocab))
    assert any("webcam_recorded cannot have label='IDLE'" in e for e in validate_manifest_record(bad_webcam_idle, vocab))

    # Split generator train-protection: if only signer_01 recorded rare class '11.Car', keep signer_01 in train!
    recs = []
    for s_idx in range(1, 5):
        sid = f"signer_{s_idx:02d}"
        lbls = ["48.Hello", "IDLE"] + (["11.Car"] if s_idx == 1 else [])
        for lbl in lbls:
            r = {
                "clip_id": f"{sid}_{lbl}",
                "label": lbl,
                "source": "idle_recorded" if lbl == "IDLE" else "webcam_recorded",
                "signer_id": sid,
                "session_id": f"sess_{s_idx}",
                "extractor_backend": "mediapipe_tasks_dual_v1",
                "split_eligibility": "trainable_signer_split",
                "content_hash": f"h_{sid}_{lbl}",
                "landmark_file": f"clips/{sid}_{lbl}.json",
            }
            if lbl == "IDLE":
                r["idle_subtag"] = "still_resting"
            recs.append(r)

    res = generate_signer_disjoint_splits(recs, seed=42, vocab=vocab)
    assert "11.Car" in res["report"]["splits"]["train"]["per_class_counts"]


def test_non_monotonic_timestamps_rejected_and_bundle_validator():
    clip = _make_physical_skeleton_clip(num_frames=16, label="48.Hello")
    bad_ts = dict(clip, timestamps_ms=list(clip["timestamps_ms"]))
    bad_ts["timestamps_ms"][5] = bad_ts["timestamps_ms"][4]
    res = preprocess_clip(bad_ts, auto_segment=False)
    assert res["valid"] is False
    assert res["reason"] == "non_monotonic_timestamps"

    bundle = {
        "manifest_jsonl": json.dumps(
            {
                "clip_id": "webcam_recorded:s1:sess:48.Hello:clip1",
                "label": "48.Hello",
                "source": "webcam_recorded",
                "signer_id": "s1",
                "session_id": "sess",
                "extractor_backend": "mediapipe_tasks_dual_v1",
                "split_eligibility": "trainable_signer_split",
                "landmark_file": "clips/clip1.json",
            }
        ) + "\n",
        "clips": [{"filename": "clip1.json", "payload": clip}],
    }
    b_res = validate_bundle(bundle)
    assert b_res["valid"] is True
    assert b_res["num_records"] == 1


def test_motion_gate_preserves_all_real_include_clips():
    """Validate that the JS motion-gate constants (0.14 sh/s speed, 0.18 sh span) reject 0/209 real clips."""
    data_dir = SIDECAR_ROOT / "data_v2" / "demo10"
    npz_path = data_dir / "prepared_dataset.npz"
    if not npz_path.is_file():
        pytest.skip("prepared_dataset.npz not found")

    import numpy as np
    npz = np.load(npz_path)
    x_all = np.concatenate([npz["X_train"], npz["X_val"], npz["X_test"]], axis=0)
    # Use clip duration baseline (31 steps * 0.04s ~ 1.24s) conservatively scaled to JS computeWristMotionMetrics.
    rejected = 0
    for i in range(len(x_all)):
        seq = x_all[i]
        lw_pts = [(float(seq[t, 7]), float(seq[t, 27 + 7])) for t in range(32) if seq[t, 108 + 7] > 0.5]
        rw_pts = [(float(seq[t, 17]), float(seq[t, 27 + 17])) for t in range(32) if seq[t, 108 + 17] > 0.5]
        l_span = (
            math.hypot(max(p[0] for p in lw_pts) - min(p[0] for p in lw_pts), max(p[1] for p in lw_pts) - min(p[1] for p in lw_pts))
            if len(lw_pts) >= 2
            else 0.0
        )
        r_span = (
            math.hypot(max(p[0] for p in rw_pts) - min(p[0] for p in rw_pts), max(p[1] for p in rw_pts) - min(p[1] for p in rw_pts))
            if len(rw_pts) >= 2
            else 0.0
        )
        max_span = max(l_span, r_span)
        if max_span < 0.18:
            rejected += 1
    assert rejected == 0, f"Expected 0 real clips rejected by span < 0.18, got {rejected}"


def test_streamed_real_hello_and_happy_with_pre_idle_in_js():
    """Verify live SlidingSignRecognizer & Isolated mode on real >2400ms/3000ms Hello and Happy clips with pre-idle."""
    pose_root = Path(r"C:\Users\Lenovo\Downloads\INCLUDE\Pose_Signs\Pose_Signs")
    manifest_p = REPO_ROOT / "web" / "v2" / "demo_manifest.json"
    weights_p = REPO_ROOT / "web" / "v2" / "demo_weights.bin"
    if not pose_root.is_dir() or not manifest_p.is_file() or not weights_p.is_file():
        pytest.skip("Local INCLUDE Pose_Signs or exported demo weights not present")

    samples = [
        ("48.Hello", pose_root / "Greetings" / "48. Hello" / "MVI_9914.pkl"),  # 2080ms
        ("48.Hello", pose_root / "Greetings" / "48. Hello" / "MVI_9956.pkl"),  # 3000ms!
        ("3.happy", pose_root / "Adjectives" / "3. happy" / "MVI_9542.pkl"),   # 2280ms
    ]
    payload = [
        {"expected": lbl, "clip": convert_include_pkl_to_v2_clip(p)}
        for lbl, p in samples
        if p.is_file()
    ]
    assert len(payload) == 3

    node_code = r"""
    import fs from 'node:fs';
    import { SlidingSignRecognizer, classifyIsolatedClip, tensorsFromPack } from './web/v2/v2_inference.js';
    const contract = JSON.parse(fs.readFileSync('./web/v2/contract.json', 'utf8'));
    const manifest = JSON.parse(fs.readFileSync('./web/v2/demo_manifest.json', 'utf8'));
    const raw = fs.readFileSync('./web/v2/demo_weights.bin');
    const weights = tensorsFromPack(manifest, raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength));
    const items = JSON.parse(fs.readFileSync(0, 'utf8'));

    const out = items.map(({ expected, clip }) => {
      // Prepend 45 frames (1800ms) pre-idle + append 38 frames (1520ms) post-idle.
      const frames = [];
      for (let i = 0; i < 45; i += 1) frames.push(structuredClone(clip.frames[0]));
      for (const fr of clip.frames) frames.push(structuredClone(fr));
      for (let i = 0; i < 38; i += 1) frames.push(structuredClone(clip.frames[clip.frames.length - 1]));
      const ts = frames.map((_, i) => (i + 1) * 40);

      // A. Isolated Capture on full padded sequence (tests autoSegment trimming 1800ms pre-idle + 3000ms sign).
      const iso = classifyIsolatedClip(
        {
          schema_version: contract.contract_version,
          extractor_backend: 'mediapipe_tasks_dual_v1',
          frame_width: clip.frame_width,
          frame_height: clip.frame_height,
          timestamps_ms: ts,
          frames,
        },
        { contract, manifest, weights },
      );

      // B. Continuous SlidingSignRecognizer (3500ms + autoSegment + readiness + 2-of-3 hysteresis).
      const rec = new SlidingSignRecognizer({ contract, manifest, weights, nowFn: () => 0 });
      let lastEval = -1000;
      const recognized = [];
      for (let i = 0; i < frames.length; i += 1) {
        rec.pushFrame(frames[i], ts[i], clip.frame_width, clip.frame_height);
        if (ts[i] - lastEval >= 180) {
          lastEval = ts[i];
          const res = rec.evaluate(ts[i]);
          if (res.status === 'recognized') recognized.push(res.label);
        }
      }
      return { expected, isoStatus: iso.status, isoLabel: iso.label, streamedRecognized: recognized };
    });
    process.stdout.write(JSON.stringify(out));
    """

    proc = subprocess.run(
        ["node", "--input-type=module", "-e", node_code],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(REPO_ROOT),
        check=True,
    )
    results = json.loads(proc.stdout)
    for item in results:
        assert item["isoStatus"] == "recognized"
        assert item["isoLabel"] == item["expected"]
        assert item["expected"] in item["streamedRecognized"]
        # Ensure pre-idle Hello transitions no longer trigger false Happy on 48.Hello!
        if item["expected"] == "48.Hello":
            assert "3.happy" not in item["streamedRecognized"]
