"""Strict signer-disjoint train/val/test split generator for SignTalk v2.

Enforces pairwise signer separation, content-hash uniqueness, and strict
isolation of legacy AI4Bharat INCLUDE data (legacy test_include.csv is never
eligible for training, validation, or checkpoint selection).
"""
from __future__ import annotations

import argparse
import json
import random
from collections import defaultdict
from pathlib import Path
from typing import Any

from .schema import load_vocabulary, validate_manifest_record


class LeakageError(ValueError):
    """Raised when legacy eval contamination or cross-split leakage is detected."""


class InsufficientSignersError(ValueError):
    """Raised when fewer than 3 distinct signers are available for a 3-way split."""


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8") as f:
        for line_no, line in enumerate(f, start=1):
            stripped = line.strip()
            if not stripped:
                continue
            try:
                records.append(json.loads(stripped))
            except json.JSONDecodeError as exc:
                raise ValueError(f"Invalid JSONL at {path}:{line_no}: {exc}") from exc
    return records


def _select_best_signer_subset(
    candidate_signers: list[str],
    all_signer_labels: dict[str, set[str]],
    target_count: int,
    rng: random.Random,
    *,
    protect_rare_from_leaving: list[str] | None = None,
) -> list[str]:
    """Deterministically select target_count signers for val/test without starving remaining train coverage."""
    remaining = list(candidate_signers)
    rng.shuffle(remaining)
    selected: list[str] = []
    covered: set[str] = set()
    selected_set: set[str] = set()
    universe = list(protect_rare_from_leaving) if protect_rare_from_leaving else list(candidate_signers)

    while len(selected) < target_count and remaining:
        best_idx = 0
        best_score = (-10**9, -1, -1)
        for i, sid in enumerate(remaining):
            # Coverage still remaining for train if we take sid out.
            leftover = [s for s in universe if s != sid and s not in selected_set]
            train_cov = len(set().union(*(all_signer_labels[s] for s in leftover))) if leftover else 0
            gain = len(all_signer_labels[sid] - covered)
            total = len(all_signer_labels[sid])
            score = (train_cov, gain, total)
            if score > best_score:
                best_score = score
                best_idx = i
        chosen = remaining.pop(best_idx)
        selected.append(chosen)
        selected_set.add(chosen)
        covered |= all_signer_labels[chosen]

    return sorted(selected)


def assert_no_split_leakage(
    splits: dict[str, list[dict[str, Any]]],
    legacy_eval_records: list[dict[str, Any]] | None = None,
) -> None:
    """Assert zero signer, clip_id, or content_hash leakage across splits and legacy eval."""
    required_keys = ("train", "val", "test_signer_held_out")
    for k in required_keys:
        if k not in splits:
            raise LeakageError(f"Missing required split key: {k}")

    signers_by_split: dict[str, set[str]] = {}
    clips_by_split: dict[str, set[str]] = {}
    hashes_by_split: dict[str, set[str]] = {}

    for s_name in required_keys:
        s_signers: set[str] = set()
        s_clips: set[str] = set()
        s_hashes: set[str] = set()
        for rec in splits[s_name]:
            if rec.get("source") == "include_pkl" or rec.get("split_eligibility") != "trainable_signer_split":
                raise LeakageError(
                    f"Legacy INCLUDE record leaked into {s_name}: {rec.get('clip_id')}"
                )
            if rec.get("never_use_for_model_selection"):
                raise LeakageError(
                    f"Legacy eval-only record leaked into {s_name}: {rec.get('clip_id')}"
                )
            sid = rec.get("signer_id")
            if not sid or sid == "unknown_include_legacy":
                raise LeakageError(f"Invalid signer_id {sid!r} in {s_name}")
            cid = rec.get("clip_id")
            if cid in s_clips:
                raise LeakageError(f"Duplicate clip_id within {s_name}: {cid}")
            ch = rec.get("content_hash")
            s_signers.add(sid)
            s_clips.add(cid)
            if ch:
                if ch in s_hashes:
                    raise LeakageError(f"Duplicate content_hash within {s_name}: {ch}")
                s_hashes.add(ch)
        signers_by_split[s_name] = s_signers
        clips_by_split[s_name] = s_clips
        hashes_by_split[s_name] = s_hashes

    pairs = (
        ("train", "val"),
        ("train", "test_signer_held_out"),
        ("val", "test_signer_held_out"),
    )
    for a, b in pairs:
        overlap_s = signers_by_split[a] & signers_by_split[b]
        if overlap_s:
            raise LeakageError(f"Signer overlap between {a} and {b}: {sorted(overlap_s)}")
        overlap_c = clips_by_split[a] & clips_by_split[b]
        if overlap_c:
            raise LeakageError(f"Clip ID overlap between {a} and {b}: {sorted(overlap_c)}")
        overlap_h = hashes_by_split[a] & hashes_by_split[b]
        if overlap_h:
            raise LeakageError(f"Content hash overlap between {a} and {b}: {sorted(overlap_h)}")

    if legacy_eval_records:
        legacy_cids = {r.get("clip_id") for r in legacy_eval_records}
        legacy_hashes = {r.get("content_hash") for r in legacy_eval_records if r.get("content_hash")}
        for s_name in required_keys:
            if clips_by_split[s_name] & legacy_cids:
                raise LeakageError(f"Legacy eval clip_id found in {s_name}")
            if hashes_by_split[s_name] & legacy_hashes:
                raise LeakageError(f"Legacy eval content_hash found in {s_name}")


def generate_signer_disjoint_splits(
    records: list[dict[str, Any]],
    *,
    val_ratio: float = 0.20,
    test_ratio: float = 0.20,
    seed: int = 42,
    legacy_eval_records: list[dict[str, Any]] | None = None,
    explicit_signer_assignment: dict[str, str] | None = None,
    vocab: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Partition newly recorded multi-signer + IDLE records into 3 signer-disjoint splits."""
    vocab = vocab or load_vocabulary()
    expected_labels = {c["label"] for c in vocab["classes"]}

    seen_clips: set[str] = set()
    seen_hashes: set[str] = set()
    signer_records: dict[str, list[dict[str, Any]]] = defaultdict(list)
    signer_labels: dict[str, set[str]] = defaultdict(set)

    for rec in records:
        if rec.get("source") == "include_pkl" or rec.get("never_use_for_model_selection"):
            raise LeakageError(
                f"Legacy INCLUDE record rejected from new signer-disjoint splits: {rec.get('clip_id')}"
            )
        errs = validate_manifest_record(rec, vocab=vocab)
        if errs:
            raise ValueError(f"Invalid manifest record {rec.get('clip_id')}: {errs}")

        cid = rec["clip_id"]
        if cid in seen_clips:
            raise LeakageError(f"Duplicate clip_id in input manifest: {cid}")
        seen_clips.add(cid)

        ch = rec.get("content_hash")
        if ch:
            if ch in seen_hashes:
                raise LeakageError(f"Duplicate landmark content_hash across clips: {ch}")
            seen_hashes.add(ch)

        sid = rec["signer_id"]
        signer_records[sid].append(rec)
        signer_labels[sid].add(rec["label"])

    all_signers = sorted(signer_records.keys())
    num_signers = len(all_signers)
    if num_signers < 3:
        raise InsufficientSignersError(
            f"Found {num_signers} signer(s) ({all_signers}); need >= 3 distinct signers for train/val/test."
        )

    if explicit_signer_assignment is not None:
        assignment = dict(explicit_signer_assignment)
        missing = set(all_signers) - set(assignment.keys())
        if missing:
            raise ValueError(f"explicit_signer_assignment missing signers: {sorted(missing)}")
    else:
        rng = random.Random(seed)
        n_test = max(1, round(num_signers * test_ratio))
        n_val = max(1, round(num_signers * val_ratio))
        if n_test + n_val >= num_signers:
            n_test = 1
            n_val = 1

        test_signers = _select_best_signer_subset(
            all_signers, signer_labels, n_test, rng, protect_rare_from_leaving=all_signers
        )
        rem_after_test = [s for s in all_signers if s not in set(test_signers)]
        val_signers = _select_best_signer_subset(
            rem_after_test, signer_labels, n_val, rng, protect_rare_from_leaving=rem_after_test
        )
        train_signers = [s for s in rem_after_test if s not in set(val_signers)]

        assignment = {}
        for s in train_signers:
            assignment[s] = "train"
        for s in val_signers:
            assignment[s] = "val"
        for s in test_signers:
            assignment[s] = "test_signer_held_out"

    splits: dict[str, list[dict[str, Any]]] = {
        "train": [],
        "val": [],
        "test_signer_held_out": [],
    }
    for sid in all_signers:
        target_split = assignment[sid]
        if target_split not in splits:
            raise ValueError(f"Invalid split target {target_split!r} for signer {sid}")
        splits[target_split].extend(signer_records[sid])

    assert_no_split_leakage(splits, legacy_eval_records=legacy_eval_records)

    limitations: list[str] = []
    if num_signers < 6:
        limitations.append(
            f"Only {num_signers} distinct signers available (< 6 recommended minimum, 8+ preferred)."
        )

    split_summary: dict[str, Any] = {}
    split_present: dict[str, set[str]] = {}
    for s_name, s_recs in splits.items():
        present_labels = {r["label"] for r in s_recs}
        split_present[s_name] = present_labels
        missing_labels = sorted(expected_labels - present_labels)
        if missing_labels:
            limitations.append(
                f"Split '{s_name}' missing {len(missing_labels)} vocab labels: {missing_labels[:5]}"
            )
        per_class_counts = {
            lbl: sum(1 for r in s_recs if r["label"] == lbl) for lbl in sorted(present_labels)
        }
        split_summary[s_name] = {
            "num_clips": len(s_recs),
            "num_signers": len({r["signer_id"] for r in s_recs}),
            "signers": sorted({r["signer_id"] for r in s_recs}),
            "num_classes_present": len(present_labels),
            "missing_classes": missing_labels,
            "per_class_counts": per_class_counts,
            "idle_clips": sum(1 for r in s_recs if r["label"] == "IDLE"),
        }

    classes_in_all_three = sorted(
        split_present["train"] & split_present["val"] & split_present["test_signer_held_out"]
    )
    classes_heldout_only = sorted(
        (split_present["val"] | split_present["test_signer_held_out"]) - split_present["train"]
    )
    if classes_heldout_only:
        limitations.append(
            f"Labels present in val/test but missing in train: {classes_heldout_only}"
        )

    report = {
        "schema_version": "2.0.0",
        "seed": seed,
        "total_recorded_clips": len(records),
        "total_signers": num_signers,
        "legacy_eval_separated": True,
        "legacy_eval_count": len(legacy_eval_records) if legacy_eval_records else 0,
        "classes_in_all_three_splits": classes_in_all_three,
        "classes_missing_from_train_present_in_eval": classes_heldout_only,
        "splits": split_summary,
        "limitations": limitations,
    }
    return {"splits": splits, "report": report}


def write_splits(result: dict[str, Any], output_dir: Path) -> None:
    output_dir.mkdir(parents=True, exist_ok=True)
    for s_name, recs in result["splits"].items():
        with (output_dir / f"{s_name}.jsonl").open("w", encoding="utf-8") as f:
            for rec in recs:
                f.write(json.dumps(rec) + "\n")
    with (output_dir / "split_report.json").open("w", encoding="utf-8") as f:
        json.dump(result["report"], f, indent=2)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Generate strict signer-disjoint SignTalk v2 splits.")
    parser.add_argument("--manifest", type=Path, required=True, help="Recorded multi-signer + IDLE JSONL.")
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--legacy-eval", type=Path, default=None, help="Optional legacy_include_eval.jsonl to cross-check isolation.")
    parser.add_argument("--val-ratio", type=float, default=0.20)
    parser.add_argument("--test-ratio", type=float, default=0.20)
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args(argv)

    records = load_jsonl(args.manifest)
    legacy_eval = load_jsonl(args.legacy_eval) if args.legacy_eval else None
    result = generate_signer_disjoint_splits(
        records,
        val_ratio=args.val_ratio,
        test_ratio=args.test_ratio,
        seed=args.seed,
        legacy_eval_records=legacy_eval,
    )
    write_splits(result, args.output_dir)
    print(json.dumps(result["report"], indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
