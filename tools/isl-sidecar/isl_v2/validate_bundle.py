"""Validate recorded collector .bundle.json exports against SignTalk v2 schema & preprocessing."""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

from .preprocess import preprocess_clip
from .schema import (
    compute_clip_fingerprint,
    load_contract,
    load_vocabulary,
    validate_clip_payload,
    validate_manifest_record,
)


def validate_bundle(bundle: dict[str, Any]) -> dict[str, Any]:
    """Validate every manifest entry and clip payload in a collector bundle dict."""
    contract = load_contract()
    vocab = load_vocabulary()

    manifest_text = bundle.get("manifest_jsonl", "")
    clips_list = bundle.get("clips") or []
    clips_by_ref = {f"clips/{c['filename']}": c["payload"] for c in clips_list}

    records = [json.loads(line) for line in manifest_text.splitlines() if line.strip()]
    errors: list[str] = []
    summaries: list[dict[str, Any]] = []

    if not records:
        errors.append("bundle has 0 manifest records")

    for rec in records:
        rec_errs = validate_manifest_record(rec, vocab=vocab)
        errors.extend([f"{rec.get('clip_id')}: manifest: {e}" for e in rec_errs])
        payload = clips_by_ref.get(rec.get("landmark_file"))
        if payload is None:
            errors.append(f"{rec.get('clip_id')}: missing clip payload for {rec.get('landmark_file')}")
            continue
        clip_errs = validate_clip_payload(payload, contract=contract)
        errors.extend([f"{rec.get('clip_id')}: clip: {e}" for e in clip_errs])

        pre = preprocess_clip(payload, contract=contract)
        if not pre["valid"]:
            errors.append(f"{rec.get('clip_id')}: preprocess: {pre['reason']}")

        summaries.append(
            {
                "clip_id": rec.get("clip_id"),
                "label": rec.get("label"),
                "source": rec.get("source"),
                "num_frames": len(payload.get("frames", [])),
                "valid": not (rec_errs or clip_errs or not pre["valid"]),
                "content_hash": compute_clip_fingerprint(payload),
                "valid_shoulder_frames": pre.get("valid_shoulder_frames"),
                "valid_hand_frames": pre.get("valid_hand_frames"),
            }
        )

    return {
        "valid": len(errors) == 0,
        "num_records": len(records),
        "num_clips": len(clips_list),
        "errors": errors,
        "clips": summaries,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate a browser collector .bundle.json export.")
    parser.add_argument("bundle_path", type=Path)
    args = parser.parse_args(argv)
    with args.bundle_path.open("r", encoding="utf-8") as f:
        bundle = json.load(f)
    res = validate_bundle(bundle)
    print(json.dumps(res, indent=2))
    return 0 if res["valid"] else 1


if __name__ == "__main__":
    raise SystemExit(main())

