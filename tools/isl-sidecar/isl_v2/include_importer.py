"""Read-only AI4Bharat INCLUDE .pkl importer and validator for SignTalk v2.

Reads raw MediaPipe Holistic .pkl files and Train_Test_Split CSVs strictly
read-only, corrects the swapped OpenCV vid_shape=(H=1080, W=1920) pixel
scaling, preserves explicit 27-joint validity masks, and emits strictly
separated legacy train/eval manifests.
"""
from __future__ import annotations

import argparse
import csv
import io
import json
import math
import pickle
import struct
from pathlib import Path
from typing import Any

from .schema import (
    build_label_lookup,
    compute_clip_fingerprint,
    load_contract,
    load_vocabulary,
    normalize_gloss_key,
    validate_clip_payload,
    validate_manifest_record,
)

DEFAULT_INCLUDE_ROOT = Path(r"C:\Users\Lenovo\Downloads\INCLUDE")
HOLISTIC_POSE_INDICES = (0, 2, 5, 11, 12, 13, 14)
HOLISTIC_HAND_INDICES = (0, 4, 5, 8, 9, 12, 13, 16, 17, 20)
LEFT_HAND_OFFSET = 33
RIGHT_HAND_OFFSET = 54


class _NDArrayStub:
    def __setstate__(self, state: tuple[Any, ...]) -> None:
        self.version, self.shape, self.dtype, self.fortran, self.raw = state


class _DTypeStub:
    def __init__(self, dt: Any) -> None:
        self.dt = dt

    def __setstate__(self, state: Any) -> None:
        self.state = state


def _reconstruct_stub(sub: Any, shape: Any, order: Any) -> _NDArrayStub:
    return _NDArrayStub()


class _RestrictedNumpyUnpickler(pickle.Unpickler):
    """Safely unpickle numpy arrays without importing numpy or arbitrary classes."""

    def find_class(self, module: str, name: str) -> Any:
        if module in ("numpy.core.multiarray", "numpy._core.multiarray") and name == "_reconstruct":
            return _reconstruct_stub
        if module == "numpy" and name == "ndarray":
            return _NDArrayStub
        if module == "numpy" and name == "dtype":
            return lambda dt, align=False, copy=False: _DTypeStub(dt)
        raise pickle.UnpicklingError(f"Disallowed pickle global: {module}.{name}")


def _unpack_float_buffer(arr: _NDArrayStub) -> tuple[float, ...]:
    dt = str(arr.dtype.dt)
    if dt in ("f8", "float64", "<f8"):
        fmt, width = "d", 8
    elif dt in ("f4", "float32", "<f4"):
        fmt, width = "f", 4
    else:
        raise ValueError(f"Unsupported numpy float dtype in .pkl: {dt}")
    count = len(arr.raw) // width
    return struct.unpack("<" + fmt * count, arr.raw)


def load_include_pkl_readonly(pkl_path: Path) -> dict[str, Any]:
    """Load an INCLUDE Pose_Signs .pkl file strictly read-only without numpy."""
    with pkl_path.open("rb") as f:
        raw_bytes = f.read()
    obj = _RestrictedNumpyUnpickler(io.BytesIO(raw_bytes)).load()
    if not isinstance(obj, dict) or "keypoints" not in obj or "confidences" not in obj:
        raise ValueError(f"Invalid INCLUDE .pkl dict keys in {pkl_path}")
    kp_arr: _NDArrayStub = obj["keypoints"]
    cf_arr: _NDArrayStub = obj["confidences"]
    vid_shape = obj.get("vid_shape")
    if not isinstance(vid_shape, (tuple, list)) or len(vid_shape) != 2:
        raise ValueError(f"Missing/invalid vid_shape={vid_shape!r} in {pkl_path}")
    t_dim, v_dim, c_dim = kp_arr.shape
    if v_dim < 75 or c_dim < 2:
        raise ValueError(f"Unexpected keypoints shape {kp_arr.shape} in {pkl_path}")
    if cf_arr.shape[:2] != (t_dim, v_dim):
        raise ValueError(f"Confidences shape {cf_arr.shape} != keypoints {(t_dim, v_dim)} in {pkl_path}")
    return {
        "shape": (int(t_dim), int(v_dim), int(c_dim)),
        "vid_shape": (int(vid_shape[0]), int(vid_shape[1])),
        "keypoints": _unpack_float_buffer(kp_arr),
        "confidences": _unpack_float_buffer(cf_arr),
    }


def _is_valid_joint(x_raw: float, y_raw: float, score: float, min_score: float, zero_eps: float) -> bool:
    if not (math.isfinite(x_raw) and math.isfinite(y_raw) and math.isfinite(score)):
        return False
    if abs(x_raw) <= zero_eps and abs(y_raw) <= zero_eps:
        return False
    return score >= min_score


def convert_include_pkl_to_v2_clip(
    pkl_path: Path,
    contract: dict[str, Any] | None = None,
    fps_assumed: float = 25.0,
) -> dict[str, Any]:
    """Convert one INCLUDE Holistic .pkl file into a validated v2 clip payload.

    Empirically inferred coordinate mapping (raw source video / scaling script not
    present locally): dividing raw keypoints by (raw_x_scale=1080, raw_y_scale=1920)
    and treating true video aspect as (W=1920, H=1080) restores consistent human
    bone isotropy (palm V/H ratio 2.818 -> 0.946; torso/shoulder 4.86 -> 1.54).
    """
    contract = contract or load_contract()
    extractor_cfg = contract["extractors"]["mediapipe_holistic_include_v1"]
    thresholds = contract["thresholds"]
    pose_min = float(thresholds["pose_visibility_min"])
    hand_min = float(thresholds["hand_confidence_min"])
    zero_eps = float(thresholds["zero_sentinel_epsilon"])

    raw = load_include_pkl_readonly(pkl_path)
    t_dim, v_dim, c_dim = raw["shape"]
    vid_h, vid_w = raw["vid_shape"]
    # Guard against unverified non-1080x1920 layouts if encountered later.
    if (vid_h, vid_w) != (extractor_cfg["raw_x_scale"], extractor_cfg["raw_y_scale"]):
        raw_x_scale = float(vid_h)
        raw_y_scale = float(vid_w)
        true_w = int(vid_w)
        true_h = int(vid_h)
    else:
        raw_x_scale = float(extractor_cfg["raw_x_scale"])
        raw_y_scale = float(extractor_cfg["raw_y_scale"])
        true_w = int(extractor_cfg["true_frame_width"])
        true_h = int(extractor_cfg["true_frame_height"])

    kp = raw["keypoints"]
    cf = raw["confidences"]
    frame_step_ms = 1000.0 / fps_assumed
    timestamps_ms: list[float] = []
    frames: list[dict[str, Any]] = []

    for t in range(t_dim):
        timestamps_ms.append(round((t + 1) * frame_step_ms, 3))
        pose_pts: list[list[float]] = []
        lh_pts: list[list[float]] = []
        rh_pts: list[list[float]] = []
        joint_valid: list[int] = []

        for j in HOLISTIC_POSE_INDICES:
            off = (t * v_dim + j) * c_dim
            xr, yr = kp[off], kp[off + 1]
            sc = float(cf[t * v_dim + j])
            ok = _is_valid_joint(xr, yr, sc, pose_min, zero_eps)
            pose_pts.append([xr / raw_x_scale if ok else 0.0, yr / raw_y_scale if ok else 0.0, sc])
            joint_valid.append(1 if ok else 0)

        for h_idx in HOLISTIC_HAND_INDICES:
            j = LEFT_HAND_OFFSET + h_idx
            off = (t * v_dim + j) * c_dim
            xr, yr = kp[off], kp[off + 1]
            sc = float(cf[t * v_dim + j])
            ok = _is_valid_joint(xr, yr, sc, hand_min, zero_eps)
            lh_pts.append([xr / raw_x_scale if ok else 0.0, yr / raw_y_scale if ok else 0.0, sc])
            joint_valid.append(1 if ok else 0)

        for h_idx in HOLISTIC_HAND_INDICES:
            j = RIGHT_HAND_OFFSET + h_idx
            off = (t * v_dim + j) * c_dim
            xr, yr = kp[off], kp[off + 1]
            sc = float(cf[t * v_dim + j])
            ok = _is_valid_joint(xr, yr, sc, hand_min, zero_eps)
            rh_pts.append([xr / raw_x_scale if ok else 0.0, yr / raw_y_scale if ok else 0.0, sc])
            joint_valid.append(1 if ok else 0)

        # Shoulders are local pose indices 3 and 4.
        pose_valid = bool(joint_valid[3] and joint_valid[4])
        # Wrist joint (index 0 within hand slice) reflects hand detection.
        left_hand_valid = bool(any(joint_valid[7:17]))
        right_hand_valid = bool(any(joint_valid[17:27]))

        frames.append(
            {
                "pose": pose_pts,
                "left_hand": lh_pts,
                "right_hand": rh_pts,
                "pose_valid": pose_valid,
                "left_hand_valid": left_hand_valid,
                "right_hand_valid": right_hand_valid,
                "joint_valid": joint_valid,
            }
        )

    clip = {
        "schema_version": contract["contract_version"],
        "extractor_backend": "mediapipe_holistic_include_v1",
        "coordinate_space_corrected": True,
        "timestamp_source": f"synthetic_{fps_assumed:g}fps_holistic",
        "frame_width": true_w,
        "frame_height": true_h,
        "timestamps_ms": timestamps_ms,
        "segmentation": {
            "start_idx": 0,
            "end_idx": t_dim - 1,
            "start_ms": timestamps_ms[0],
            "end_ms": timestamps_ms[-1],
            "method": "full_clip_include",
        },
        "frames": frames,
    }
    errors = validate_clip_payload(clip, contract=contract)
    if errors:
        raise ValueError(f"Validation failed for converted clip {pkl_path}: {errors[:3]}")
    return clip


def import_legacy_include_30(
    include_root: Path = DEFAULT_INCLUDE_ROOT,
    output_dir: Path | None = None,
    write_clips: bool = False,
) -> dict[str, Any]:
    """Read and validate the 30 provisional INCLUDE classes into legacy train/eval manifests.

    Strictly separates train_include.csv ('legacy_include_train') from
    test_include.csv ('legacy_include_eval_only'). Never writes inside include_root.
    """
    contract = load_contract()
    vocab = load_vocabulary()
    lookup = build_label_lookup(vocab)

    split_dir = include_root / "Train_Test_Split" / "Train_Test_Split"
    pose_dir = include_root / "Pose_Signs" / "Pose_Signs"
    if not split_dir.is_dir() or not pose_dir.is_dir():
        raise FileNotFoundError(
            f"Expected INCLUDE splits at {split_dir} and poses at {pose_dir}"
        )

    split_specs = (
        ("train_include.csv", "legacy_include_train"),
        ("test_include.csv", "legacy_include_eval_only"),
    )

    manifests: dict[str, list[dict[str, Any]]] = {
        "legacy_include_train": [],
        "legacy_include_eval_only": [],
    }
    stats = {
        "include_root": str(include_root),
        "total_imported": 0,
        "missing_pkl": 0,
        "validation_errors": [],
        "per_split_counts": {"legacy_include_train": 0, "legacy_include_eval_only": 0},
        "per_class_counts": {},
    }

    seen_rel_paths: set[str] = set()
    for csv_name, eligibility in split_specs:
        csv_path = split_dir / csv_name
        with csv_path.open("r", encoding="utf-8", newline="") as f:
            for row in csv.DictReader(f):
                cls_entry = lookup.get(normalize_gloss_key(row["Word"]))
                if not cls_entry or cls_entry["is_negative_class"]:
                    continue

                rel_mov = row["FilePath"].replace("\\", "/")
                rel_pkl = str(Path(rel_mov).with_suffix(".pkl")).replace("\\", "/")
                if rel_pkl in seen_rel_paths:
                    raise ValueError(f"Duplicate INCLUDE FilePath across CSVs: {rel_pkl}")
                seen_rel_paths.add(rel_pkl)

                pkl_path = pose_dir / rel_pkl
                if not pkl_path.is_file():
                    stats["missing_pkl"] += 1
                    stats["validation_errors"].append(f"Missing pkl: {pkl_path}")
                    continue

                clip_payload = convert_include_pkl_to_v2_clip(pkl_path, contract=contract)
                content_hash = compute_clip_fingerprint(clip_payload)
                label = cls_entry["label"]
                clip_id = f"include_pkl:{eligibility}:{label}:{Path(rel_pkl).stem}:{content_hash}"

                if write_clips and output_dir is not None:
                    clip_out = output_dir / "clips" / eligibility / f"{Path(rel_pkl).with_suffix('.json')}"
                    clip_out.parent.mkdir(parents=True, exist_ok=True)
                    with clip_out.open("w", encoding="utf-8") as cf:
                        json.dump(clip_payload, cf, separators=(",", ":"))
                    landmark_ref = str(clip_out.relative_to(output_dir)).replace("\\", "/")
                else:
                    landmark_ref = f"include_pose://{rel_pkl}"

                record = {
                    "clip_id": clip_id,
                    "label": label,
                    "class_id": cls_entry["id"],
                    "label_validated": False,
                    "source": "include_pkl",
                    "signer_id": "unknown_include_legacy",
                    "session_id": f"include:{Path(rel_pkl).parent.name}",
                    "extractor_backend": "mediapipe_holistic_include_v1",
                    "split_eligibility": eligibility,
                    "never_use_for_model_selection": eligibility == "legacy_include_eval_only",
                    "source_csv": csv_name,
                    "raw_pkl_relpath": rel_pkl,
                    "num_frames": len(clip_payload["frames"]),
                    "content_hash": content_hash,
                    "landmark_file": landmark_ref,
                }
                rec_errors = validate_manifest_record(record, vocab=vocab)
                if rec_errors:
                    stats["validation_errors"].extend(rec_errors)
                    continue

                manifests[eligibility].append(record)
                stats["total_imported"] += 1
                stats["per_split_counts"][eligibility] += 1
                stats["per_class_counts"].setdefault(label, {"legacy_include_train": 0, "legacy_include_eval_only": 0})
                stats["per_class_counts"][label][eligibility] += 1

    if output_dir is not None:
        output_dir.mkdir(parents=True, exist_ok=True)
        for eligibility, filename in (
            ("legacy_include_train", "legacy_include_train.jsonl"),
            ("legacy_include_eval_only", "legacy_include_eval.jsonl"),
        ):
            out_path = output_dir / filename
            with out_path.open("w", encoding="utf-8") as f:
                for rec in manifests[eligibility]:
                    f.write(json.dumps(rec) + "\n")
        with (output_dir / "legacy_include_import_report.json").open("w", encoding="utf-8") as f:
            json.dump(stats, f, indent=2)

    return stats


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate & import 30 provisional INCLUDE classes (read-only).")
    parser.add_argument("--include-root", type=Path, default=DEFAULT_INCLUDE_ROOT)
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "data_v2" / "legacy_include",
    )
    parser.add_argument("--write-clips", action="store_true", help="Also emit standardized v2 clip JSONs.")
    args = parser.parse_args(argv)
    report = import_legacy_include_30(
        include_root=args.include_root,
        output_dir=args.output_dir,
        write_clips=args.write_clips,
    )
    print(json.dumps(
        {
            "total_imported": report["total_imported"],
            "missing_pkl": report["missing_pkl"],
            "per_split_counts": report["per_split_counts"],
            "error_count": len(report["validation_errors"]),
        },
        indent=2,
    ))
    return 0 if not report["validation_errors"] and report["missing_pkl"] == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
