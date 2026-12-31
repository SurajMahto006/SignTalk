"""Schema definitions and validation helpers for the SignTalk v2 ISL data pipeline."""
from __future__ import annotations

import hashlib
import json
import math
import re
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[3]
CONTRACT_PATH = REPO_ROOT / "web" / "v2" / "contract.json"
VOCAB_PATH = Path(__file__).resolve().parent / "vocabulary_30_provisional.json"

ALLOWED_SOURCES = frozenset({"include_pkl", "webcam_recorded", "idle_recorded"})
ALLOWED_EXTRACTORS = frozenset(
    {"mediapipe_holistic_include_v1", "mediapipe_tasks_dual_v1"}
)
ALLOWED_SPLIT_ELIGIBILITY = frozenset(
    {"trainable_signer_split", "legacy_include_train", "legacy_include_eval_only"}
)


def load_contract(path: Path = CONTRACT_PATH) -> dict[str, Any]:
    """Load the canonical shared preprocessing contract JSON."""
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def load_vocabulary(path: Path = VOCAB_PATH) -> dict[str, Any]:
    """Load the provisional 30-sign + IDLE vocabulary registry."""
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def normalize_gloss_key(value: str) -> str:
    """Normalize whitespace/casing to match CSV glosses with Pose_Signs folders."""
    return re.sub(r"\s+", "", value).lower()


def build_label_lookup(vocab: dict[str, Any] | None = None) -> dict[str, dict[str, Any]]:
    """Map normalized label and exact label to vocabulary class entry."""
    vocab = vocab or load_vocabulary()
    lookup: dict[str, dict[str, Any]] = {}
    for entry in vocab["classes"]:
        lookup[entry["label"]] = entry
        lookup[normalize_gloss_key(entry["label"])] = entry
        if entry.get("include_folder"):
            lookup[normalize_gloss_key(entry["include_folder"])] = entry
    return lookup


def compute_clip_fingerprint(clip_payload: dict[str, Any]) -> str:
    """Compute a deterministic content hash over landmark coordinates, timestamps, and masks."""
    frames = clip_payload.get("frames", [])
    compact = []
    for frame in frames:
        compact.append(
            {
                "pose": [[round(float(c), 5) for c in pt] for pt in frame["pose"]],
                "left_hand": [[round(float(c), 5) for c in pt] for pt in frame["left_hand"]],
                "right_hand": [[round(float(c), 5) for c in pt] for pt in frame["right_hand"]],
                "joint_valid": list(frame["joint_valid"]),
            }
        )
    digest_input = json.dumps(
        {
            "frame_width": clip_payload.get("frame_width"),
            "frame_height": clip_payload.get("frame_height"),
            "timestamps_ms": [round(float(t), 3) for t in clip_payload.get("timestamps_ms", [])],
            "frames": compact,
        },
        separators=(",", ":"),
        sort_keys=True,
    ).encode("utf-8")
    return hashlib.sha256(digest_input).hexdigest()[:16]


def validate_clip_payload(
    clip: dict[str, Any], contract: dict[str, Any] | None = None
) -> list[str]:
    """Validate raw standardized v2 landmark clip payload; return list of error strings."""
    contract = contract or load_contract()
    errors: list[str] = []

    if clip.get("schema_version") != contract["contract_version"]:
        errors.append(
            f"schema_version mismatch: expected {contract['contract_version']}, got {clip.get('schema_version')}"
        )

    extractor = clip.get("extractor_backend")
    if extractor not in ALLOWED_EXTRACTORS:
        errors.append(f"invalid extractor_backend: {extractor}")

    width = clip.get("frame_width")
    height = clip.get("frame_height")
    if not isinstance(width, int) or width <= 0 or not isinstance(height, int) or height <= 0:
        errors.append(f"frame_width/frame_height must be positive ints, got {(width, height)}")

    frames = clip.get("frames")
    timestamps = clip.get("timestamps_ms")
    if not isinstance(frames, list) or not frames:
        errors.append("frames must be a non-empty list")
        return errors

    if not isinstance(timestamps, list) or len(timestamps) != len(frames):
        errors.append(
            f"timestamps_ms length ({len(timestamps) if isinstance(timestamps, list) else None}) "
            f"must equal frames length ({len(frames)})"
        )
    else:
        prev_t = None
        for idx, ts in enumerate(timestamps):
            if not isinstance(ts, (int, float)) or not math.isfinite(ts):
                errors.append(f"non-finite timestamp at frame {idx}: {ts}")
                break
            if prev_t is not None and ts <= prev_t:
                errors.append(f"timestamps_ms must be strictly increasing at index {idx}: {prev_t} -> {ts}")
                break
            prev_t = float(ts)

    n_pose = contract["num_pose_joints"]
    n_hand = contract["num_hand_joints_per_hand"]
    n_joints = contract["num_joints"]

    for idx, frame in enumerate(frames):
        if not isinstance(frame, dict):
            errors.append(f"frame {idx} must be a dict")
            break
        for key, expected_len in (("pose", n_pose), ("left_hand", n_hand), ("right_hand", n_hand)):
            pts = frame.get(key)
            if not isinstance(pts, list) or len(pts) != expected_len:
                errors.append(f"frame {idx}.{key} must have length {expected_len}")
                break
            for pt_idx, pt in enumerate(pts):
                if not isinstance(pt, (list, tuple)) or len(pt) != 3:
                    errors.append(f"frame {idx}.{key}[{pt_idx}] must be [x, y, score]")
                    break
                if any(not isinstance(v, (int, float)) or not math.isfinite(v) for v in pt):
                    errors.append(f"frame {idx}.{key}[{pt_idx}] has non-finite value")
                    break
        for flag in ("pose_valid", "left_hand_valid", "right_hand_valid"):
            if not isinstance(frame.get(flag), bool):
                errors.append(f"frame {idx}.{flag} must be a bool")
                break
        jv = frame.get("joint_valid")
        if not isinstance(jv, list) or len(jv) != n_joints or any(v not in (0, 1) for v in jv):
            errors.append(f"frame {idx}.joint_valid must be list[{n_joints}] of 0/1 ints")
            break
        if errors:
            break

    seg = clip.get("segmentation")
    if seg is not None:
        if not isinstance(seg, dict):
            errors.append("segmentation must be a dict when present")
        else:
            s_idx = seg.get("start_idx")
            e_idx = seg.get("end_idx")
            if (
                not isinstance(s_idx, int)
                or not isinstance(e_idx, int)
                or s_idx < 0
                or e_idx >= len(frames)
                or s_idx > e_idx
            ):
                errors.append(f"invalid segmentation indices ({s_idx}, {e_idx}) for T={len(frames)}")

    return errors


def validate_manifest_record(
    record: dict[str, Any], vocab: dict[str, Any] | None = None
) -> list[str]:
    """Validate one JSONL dataset manifest record; return list of errors."""
    vocab = vocab or load_vocabulary()
    valid_labels = {c["label"] for c in vocab["classes"]}
    valid_idle_tags = set(vocab.get("idle_subtags", []))
    errors: list[str] = []

    for req in (
        "clip_id",
        "label",
        "source",
        "signer_id",
        "session_id",
        "extractor_backend",
        "split_eligibility",
        "landmark_file",
    ):
        if not record.get(req):
            errors.append(f"missing required field: {req}")

    if record.get("label") not in valid_labels:
        errors.append(f"unknown label: {record.get('label')}")

    source = record.get("source")
    if source not in ALLOWED_SOURCES:
        errors.append(f"invalid source: {source}")

    if record.get("extractor_backend") not in ALLOWED_EXTRACTORS:
        errors.append(f"invalid extractor_backend: {record.get('extractor_backend')}")

    elig = record.get("split_eligibility")
    if elig not in ALLOWED_SPLIT_ELIGIBILITY:
        errors.append(f"invalid split_eligibility: {elig}")

    label = record.get("label")
    if source == "include_pkl":
        if label == "IDLE":
            errors.append("include_pkl cannot be labeled IDLE")
        if elig not in ("legacy_include_train", "legacy_include_eval_only"):
            errors.append(f"include_pkl cannot have split_eligibility={elig}")
        if record.get("extractor_backend") != "mediapipe_holistic_include_v1":
            errors.append("include_pkl must use extractor_backend=mediapipe_holistic_include_v1")
    elif source == "idle_recorded":
        if elig != "trainable_signer_split":
            errors.append(f"idle_recorded must have split_eligibility=trainable_signer_split")
        if record.get("signer_id") == "unknown_include_legacy":
            errors.append("idle_recorded cannot reuse unknown_include_legacy signer_id")
        if label != "IDLE":
            errors.append(f"idle_recorded must have label='IDLE', got {label!r}")
        tag = record.get("idle_subtag")
        if tag not in valid_idle_tags:
            errors.append(f"IDLE record missing valid idle_subtag: {tag}")
    elif source == "webcam_recorded":
        if elig != "trainable_signer_split":
            errors.append(f"webcam_recorded must have split_eligibility=trainable_signer_split")
        if record.get("signer_id") == "unknown_include_legacy":
            errors.append("webcam_recorded cannot reuse unknown_include_legacy signer_id")
        if label == "IDLE":
            errors.append("webcam_recorded cannot have label='IDLE'; use source='idle_recorded'")
        if "idle_subtag" in record and record["idle_subtag"] is not None:
            errors.append("non-IDLE webcam_recorded record must not carry idle_subtag")

    return errors
