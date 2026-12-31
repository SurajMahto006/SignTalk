"""Dataset preparation pipeline for SignTalk v2 (10-class demo + optional multi-signer/IDLE bundles).

Reads AI4Bharat INCLUDE Pose_Signs (.pkl) strictly read-only alongside optional
verified browser-recorded .bundle.json recordings, runs the shared v2 (32, 135)
preprocessing contract, preserves strict train/val/test separation, handles
class imbalance weights, and emits detailed class/signer distribution reports.
"""
from __future__ import annotations

import argparse
import csv
import json
import random
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

import numpy as np

from .include_importer import DEFAULT_INCLUDE_ROOT, convert_include_pkl_to_v2_clip
from .preprocess import preprocess_clip
from .schema import (
    build_label_lookup,
    compute_clip_fingerprint,
    load_contract,
    load_vocabulary,
    normalize_gloss_key,
    validate_clip_payload,
    validate_manifest_record,
)
from .split_generator import LeakageError, generate_signer_disjoint_splits

DEMO_10_CLASSES: tuple[str, ...] = (
    "48.Hello",
    "55.Thankyou",
    "51.GoodMorning",
    "54.Goodnight",
    "49.Howareyou",
    "56.Pleased",
    "3.happy",
    "98.sick",
    "19.House",
    "11.Car",
)

DEFAULT_OUT_DIR = Path(__file__).resolve().parents[1] / "data_v2" / "demo10"


def compute_class_weights(labels: list[int], num_classes: int) -> list[float]:
    """Compute balanced inverse-frequency class weights normalized to mean 1.0."""
    counts = Counter(labels)
    total = len(labels)
    if total == 0 or num_classes == 0:
        return [1.0] * num_classes
    raw = []
    for c in range(num_classes):
        n_c = counts.get(c, 0)
        w = (total / (num_classes * n_c)) if n_c > 0 else 1.0
        raw.append(min(3.0, max(0.5, float(w))))
    mean_w = sum(raw) / len(raw)
    return [round(w / mean_w, 6) for w in raw]


def _stratified_train_val_split(
    records: list[dict[str, Any]],
    val_ratio: float,
    seed: int,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Deterministically carve val strictly from train_include rows (never touching test_include.csv)."""
    by_label: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for rec in records:
        by_label[rec["label"]].append(rec)

    rng = random.Random(seed)
    train_out: list[dict[str, Any]] = []
    val_out: list[dict[str, Any]] = []

    for lbl in sorted(by_label.keys()):
        group = sorted(by_label[lbl], key=lambda r: r["clip_id"])
        rng.shuffle(group)
        if len(group) >= 4:
            n_val = max(1, round(len(group) * val_ratio))
            n_val = min(n_val, len(group) - 2)
        elif len(group) >= 2:
            n_val = 1
        else:
            n_val = 0
        val_out.extend(group[:n_val])
        train_out.extend(group[n_val:])

    return train_out, val_out


def _load_recorded_bundles(
    bundle_paths: list[Path],
    target_set: set[str],
    contract: dict[str, Any],
    vocab: dict[str, Any],
) -> tuple[list[dict[str, Any]], list[dict[str, str]]]:
    """Validate and preprocess verified webcam/IDLE collector bundles."""
    accepted: list[dict[str, Any]] = []
    skipped: list[dict[str, str]] = []

    for bpath in bundle_paths:
        if not bpath.is_file():
            skipped.append({"path": str(bpath), "reason": "bundle_not_found"})
            continue
        bundle = json.loads(bpath.read_text(encoding="utf-8"))
        manifest_text = bundle.get("manifest_jsonl", "")
        clips_by_ref = {f"clips/{c['filename']}": c["payload"] for c in (bundle.get("clips") or [])}

        for line in manifest_text.splitlines():
            if not line.strip():
                continue
            rec = json.loads(line)
            lbl = rec.get("label")
            if lbl not in target_set and lbl != "IDLE":
                continue

            rec_errs = validate_manifest_record(rec, vocab=vocab)
            if rec_errs:
                skipped.append({"clip_id": rec.get("clip_id", "?"), "reason": f"manifest:{rec_errs[0]}"})
                continue

            payload = clips_by_ref.get(rec.get("landmark_file"))
            if payload is None:
                skipped.append({"clip_id": rec.get("clip_id", "?"), "reason": "missing_payload"})
                continue

            clip_errs = validate_clip_payload(payload, contract=contract)
            if clip_errs:
                skipped.append({"clip_id": rec["clip_id"], "reason": f"clip:{clip_errs[0]}"})
                continue

            pre = preprocess_clip(payload, contract=contract)
            if not pre["valid"]:
                skipped.append({"clip_id": rec["clip_id"], "reason": f"preprocess:{pre['reason']}"})
                continue

            rec_copy = dict(rec)
            rec_copy["content_hash"] = rec.get("content_hash") or compute_clip_fingerprint(payload)
            rec_copy["_features"] = np.asarray(pre["features"], dtype=np.float32)
            accepted.append(rec_copy)

    return accepted, skipped


def prepare_dataset(
    *,
    classes: tuple[str, ...] = DEMO_10_CLASSES,
    include_root: Path = DEFAULT_INCLUDE_ROOT,
    recorded_bundles: list[Path] | None = None,
    output_dir: Path = DEFAULT_OUT_DIR,
    val_ratio: float = 0.20,
    seed: int = 42,
) -> dict[str, Any]:
    """Prepare validated (N, 32, 135) splits and inspect/distribution reports."""
    contract = load_contract()
    vocab = load_vocabulary()
    lookup = build_label_lookup(vocab)

    canonical_classes: list[str] = []
    for raw_c in classes:
        entry = lookup.get(normalize_gloss_key(raw_c))
        if not entry or entry["is_negative_class"]:
            raise ValueError(f"Unknown or negative class in target sign list: {raw_c!r}")
        canonical_classes.append(entry["label"])

    target_set = set(canonical_classes)
    split_dir = include_root / "Train_Test_Split" / "Train_Test_Split"
    pose_dir = include_root / "Pose_Signs" / "Pose_Signs"
    if not split_dir.is_dir() or not pose_dir.is_dir():
        raise FileNotFoundError(f"INCLUDE dataset directories not found under {include_root}")

    skipped_samples: list[dict[str, str]] = []
    seen_rel_paths: set[str] = set()
    include_train_pool: list[dict[str, Any]] = []
    include_eval_pool: list[dict[str, Any]] = []

    for csv_name, bucket, elig in (
        ("train_include.csv", include_train_pool, "legacy_include_train"),
        ("test_include.csv", include_eval_pool, "legacy_include_eval_only"),
    ):
        csv_path = split_dir / csv_name
        with csv_path.open("r", encoding="utf-8", newline="") as f:
            for row in csv.DictReader(f):
                entry = lookup.get(normalize_gloss_key(row["Word"]))
                if not entry or entry["label"] not in target_set:
                    continue

                rel_mov = row["FilePath"].replace("\\", "/")
                rel_pkl = str(Path(rel_mov).with_suffix(".pkl")).replace("\\", "/")
                if rel_pkl in seen_rel_paths:
                    skipped_samples.append({"clip_id": rel_pkl, "reason": "duplicate_include_path"})
                    continue
                seen_rel_paths.add(rel_pkl)

                pkl_path = pose_dir / rel_pkl
                if not pkl_path.is_file():
                    skipped_samples.append({"clip_id": rel_pkl, "reason": "missing_pkl"})
                    continue

                try:
                    clip_payload = convert_include_pkl_to_v2_clip(pkl_path, contract=contract)
                    clip_payload["label"] = entry["label"]
                    pre = preprocess_clip(clip_payload, contract=contract)
                except Exception as exc:
                    skipped_samples.append({"clip_id": rel_pkl, "reason": f"corrupt_or_invalid:{exc}"})
                    continue

                if not pre["valid"]:
                    skipped_samples.append({"clip_id": rel_pkl, "reason": f"preprocess:{pre['reason']}"})
                    continue

                content_hash = compute_clip_fingerprint(clip_payload)
                clip_id = f"include_pkl:{elig}:{entry['label']}:{Path(rel_pkl).stem}:{content_hash}"
                bucket.append(
                    {
                        "clip_id": clip_id,
                        "label": entry["label"],
                        "source": "include_pkl",
                        "signer_id": "unknown_include_legacy",
                        "session_id": f"include:{Path(rel_pkl).parent.name}",
                        "extractor_backend": "mediapipe_holistic_include_v1",
                        "split_eligibility": elig,
                        "content_hash": content_hash,
                        "_features": np.asarray(pre["features"], dtype=np.float32),
                    }
                )

    inc_train_recs, inc_val_recs = _stratified_train_val_split(
        include_train_pool, val_ratio=val_ratio, seed=seed
    )
    inc_test_recs = include_eval_pool

    # Optional multi-signer / IDLE recorded bundles processed with strict signer isolation.
    rec_bundles = recorded_bundles or []
    recorded_recs, rec_skipped = _load_recorded_bundles(rec_bundles, target_set, contract, vocab)
    skipped_samples.extend(rec_skipped)

    rec_splits: dict[str, list[dict[str, Any]]] = {"train": [], "val": [], "test": []}
    recorded_signers = sorted({r["signer_id"] for r in recorded_recs})
    limitations: list[str] = [
        "AI4Bharat INCLUDE CSVs do not provide signer IDs; INCLUDE clips use signer_id='unknown_include_legacy'.",
        "All 10 INCLUDE class labels are provisional (validated_by_isl_expert=false) pending ISL-expert review.",
        "Indian alphabet/digit dataset (Downloads/Indian) is kept strictly separate and excluded.",
    ]

    if recorded_recs:
        if len(recorded_signers) >= 3:
            res = generate_signer_disjoint_splits(recorded_recs, val_ratio=0.2, test_ratio=0.2, seed=seed, vocab=vocab)
            rec_splits["train"] = res["splits"]["train"]
            rec_splits["val"] = res["splits"]["val"]
            rec_splits["test"] = res["splits"]["test_signer_held_out"]
            limitations.extend(res["report"]["limitations"])
        else:
            # Never split a signer across train/val/test: keep <= 2 signers in train only & flag limitation.
            rec_splits["train"] = recorded_recs
            limitations.append(
                f"Only {len(recorded_signers)} recorded signer(s) supplied (<3 required for 3-way signer split); "
                "all recorded clips kept in train without held-out recorded test leakage."
            )
    else:
        limitations.append(
            "No browser-recorded webcam or IDLE bundles were supplied; IDLE class not fabricated, "
            "and test split consists solely of held-out INCLUDE test_include.csv clips."
        )

    # Assert strict signer separation for all non-legacy signers across splits.
    split_records = {
        "train": inc_train_recs + rec_splits["train"],
        "val": inc_val_recs + rec_splits["val"],
        "test": inc_test_recs + rec_splits["test"],
    }

    signers_real = {
        s: {r["signer_id"] for r in recs if r["signer_id"] != "unknown_include_legacy"}
        for s, recs in split_records.items()
    }
    for a, b in (("train", "val"), ("train", "test"), ("val", "test")):
        overlap = signers_real[a] & signers_real[b]
        if overlap:
            raise LeakageError(f"Real signer overlap between {a} and {b}: {sorted(overlap)}")

    clip_sets = {s: {r["clip_id"] for r in recs} for s, recs in split_records.items()}
    for a, b in (("train", "val"), ("train", "test"), ("val", "test")):
        if clip_sets[a] & clip_sets[b]:
            raise LeakageError(f"Clip ID overlap between {a} and {b}")

    # Only include IDLE label if real IDLE recordings exist in train/val/test.
    has_real_idle = any(r["label"] == "IDLE" for recs in split_records.values() for r in recs)
    label_names = list(canonical_classes) + (["IDLE"] if has_real_idle else [])
    label_to_id = {lbl: idx for idx, lbl in enumerate(label_names)}
    display_names = [
        next((c["display_name"] for c in vocab["classes"] if c["label"] == lbl), lbl)
        for lbl in label_names
    ]

    output_dir.mkdir(parents=True, exist_ok=True)
    arrays_to_save: dict[str, Any] = {}
    for s_name, recs in split_records.items():
        if recs:
            x_arr = np.stack([r["_features"] for r in recs], axis=0).astype(np.float32)
            y_arr = np.asarray([label_to_id[r["label"]] for r in recs], dtype=np.int64)
        else:
            x_arr = np.zeros((0, int(contract["target_frames"]), int(contract["feature_dim"])), dtype=np.float32)
            y_arr = np.zeros((0,), dtype=np.int64)
        arrays_to_save[f"X_{s_name}"] = x_arr
        arrays_to_save[f"y_{s_name}"] = y_arr

    train_y = arrays_to_save["y_train"].tolist()
    class_weights = compute_class_weights(train_y, len(label_names))

    npz_path = output_dir / "prepared_dataset.npz"
    np.savez_compressed(
        npz_path,
        **arrays_to_save,
        class_weights=np.asarray(class_weights, dtype=np.float32),
    )

    per_class_report: dict[str, Any] = {}
    for lbl in label_names:
        per_class_report[lbl] = {}
        for s_name, recs in split_records.items():
            sub = [r for r in recs if r["label"] == lbl]
            signers = sorted({r["signer_id"] for r in sub})
            per_class_report[lbl][s_name] = {
                "samples": len(sub),
                "known_signer_count": len([x for x in signers if x != "unknown_include_legacy"]),
                "signers": signers,
            }

    metadata = {
        "schema_version": "2.0.0",
        "validated_by_isl_expert": False,
        "validation_status": "provisional_pending_isl_expert_review",
        "feature_shape": [int(contract["target_frames"]), int(contract["feature_dim"])],
        "seed": seed,
        "val_ratio": val_ratio,
        "labels": label_names,
        "display_names": display_names,
        "label_to_id": label_to_id,
        "class_weights": {lbl: class_weights[idx] for idx, lbl in enumerate(label_names)},
        "split_counts": {s_name: len(recs) for s_name, recs in split_records.items()},
        "real_signer_disjoint_verified": True,
        "skipped_count": len(skipped_samples),
        "skipped_samples": skipped_samples[:25],
        "per_class_distribution": per_class_report,
        "limitations": limitations,
    }
    report_path = output_dir / "dataset_report.json"
    report_path.write_text(json.dumps(metadata, indent=2), encoding="utf-8")

    # Save clean split manifests (without heavy numpy arrays) for auditability.
    for s_name, recs in split_records.items():
        with (output_dir / f"{s_name}_manifest.jsonl").open("w", encoding="utf-8") as mf:
            for r in recs:
                clean = {k: v for k, v in r.items() if k != "_features"}
                mf.write(json.dumps(clean) + "\n")

    return {
        "npz_path": str(npz_path),
        "report_path": str(report_path),
        "report": metadata,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Prepare 10-class SignTalk v2 dataset splits & reports.")
    parser.add_argument("--include-root", type=Path, default=DEFAULT_INCLUDE_ROOT)
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_OUT_DIR)
    parser.add_argument("--recorded-bundles", type=Path, nargs="*", default=[])
    parser.add_argument("--val-ratio", type=float, default=0.20)
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args(argv)

    res = prepare_dataset(
        include_root=args.include_root,
        recorded_bundles=args.recorded_bundles,
        output_dir=args.output_dir,
        val_ratio=args.val_ratio,
        seed=args.seed,
    )
    print(json.dumps(
        {
            "npz_path": res["npz_path"],
            "report_path": res["report_path"],
            "split_counts": res["report"]["split_counts"],
            "num_classes": len(res["report"]["labels"]),
            "skipped_count": res["report"]["skipped_count"],
        },
        indent=2,
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

