"""Score include_words_best.pt on the cached INCLUDE test split.

Uses the same features, 32-frame cap, and CallSignModel as training.
Writes experiment-results/include_words_test_metrics.json.
Does not train or change the live recognizer.
"""

from __future__ import annotations

import json
import sys
import time
from pathlib import Path

import torch

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

from train_combined_signs import (  # noqa: E402
    CallSignModel,
    Example,
    OUT_DIR,
    apply_include_only,
    batches,
)

CKPT = OUT_DIR / "include_words_best.pt"
CACHE = OUT_DIR / "features.pt"
REPORT = OUT_DIR / "include_words_test_metrics.json"
BATCH = 32


def macro_prf(confusion: list[list[int]]) -> tuple[float, float, float, list[dict[str, float]]]:
    per_class = []
    precisions = []
    recalls = []
    f1s = []
    n = len(confusion)
    for label in range(n):
        tp = float(confusion[label][label])
        support = float(sum(confusion[label]))
        predicted = float(sum(confusion[row][label] for row in range(n)))
        precision = tp / predicted if predicted else 0.0
        recall = tp / support if support else 0.0
        f1 = (2 * precision * recall / (precision + recall)) if (precision + recall) else 0.0
        precisions.append(precision)
        recalls.append(recall)
        f1s.append(f1)
        per_class.append(
            {
                "support": int(support),
                "precision": precision,
                "recall": recall,
                "f1": f1,
            }
        )
    return (
        float(sum(precisions) / n),
        float(sum(recalls) / n),
        float(sum(f1s) / n),
        per_class,
    )


def load_cached_include_test() -> tuple[list[str], list[Example], dict]:
    cached = torch.load(CACHE, map_location="cpu", weights_only=False)
    names = list(cached["labels"])
    train_data = [
        Example(row["features"], int(row["label"]), row["source"]) for row in cached["train"]
    ]
    test_data = [
        Example(row["features"], int(row["label"]), row["source"]) for row in cached["test"]
    ]
    cache_info = {
        "cached_train": len(train_data),
        "cached_test": len(test_data),
        "cached_labels": len(names),
    }
    train_data, test_data, names = apply_include_only(train_data, test_data, names)
    return names, test_data, cache_info


def main() -> int:
    if not CKPT.is_file():
        print(f"Missing checkpoint: {CKPT}")
        return 1
    if not CACHE.is_file():
        print(f"Missing feature cache: {CACHE}")
        return 1

    blob = torch.load(CKPT, map_location="cpu", weights_only=False)
    names, test_data, cache_info = load_cached_include_test()
    ckpt_labels = [str(name) for name in blob["labels"]]
    if ckpt_labels != names:
        print("Checkpoint labels do not match INCLUDE-only labels from features.pt")
        return 2

    model = CallSignModel(len(names))
    model.load_state_dict(blob["state"])
    model.eval()
    device = torch.device("cpu")
    model.to(device)

    confusion = torch.zeros((len(names), len(names)), dtype=torch.int64)
    correct = 0
    elapsed: list[float] = []
    started_all = time.perf_counter()
    with torch.no_grad():
        for frames, lengths, targets, _sources in batches(test_data, False, BATCH, device):
            t0 = time.perf_counter()
            logits = model(frames, lengths)
            elapsed.append((time.perf_counter() - t0) / max(len(targets), 1))
            pred = logits.argmax(dim=1)
            match = pred.eq(targets)
            correct += int(match.sum().item())
            for index in range(len(targets)):
                truth = int(targets[index].item())
                guess = int(pred[index].item())
                confusion[truth, guess] += 1
    confusion = confusion.cpu().tolist()
    wall = time.perf_counter() - started_all
    total = len(test_data)
    accuracy = correct / total if total else 0.0
    macro_p, macro_r, macro_f1, per_class = macro_prf(confusion)
    for index, row in enumerate(per_class):
        row["label"] = names[index]

    supports = [row["support"] for row in per_class]
    zero_support = [row["label"] for row in per_class if row["support"] == 0]
    payload = {
        "checkpoint": "tools/isl-sidecar/experiment-results/combined_call_lstm/include_words_best.pt",
        "feature_cache": "tools/isl-sidecar/experiment-results/combined_call_lstm/features.pt",
        "metrics_computed": True,
        "model": "CallSignModel INCLUDE-only",
        "epoch": blob.get("epoch"),
        "include_only": blob.get("include_only"),
        "checkpoint_val_accuracy": blob.get("val_accuracy"),
        "classes": len(names),
        "samples": total,
        "correct": correct,
        "top1_accuracy": accuracy,
        "macro_precision": macro_p,
        "macro_recall": macro_r,
        "macro_f1": macro_f1,
        "inference_seconds_per_clip_mean": (sum(elapsed) / len(elapsed)) if elapsed else None,
        "inference_seconds_per_clip_median": (sorted(elapsed)[len(elapsed) // 2] if elapsed else None),
        "wall_seconds": wall,
        "batch_size": BATCH,
        "device": "cpu",
        "zero_support_classes": zero_support,
        "support_min": min(supports) if supports else 0,
        "support_max": max(supports) if supports else 0,
        "cache_info": cache_info,
        "per_class": per_class,
    }
    REPORT.write_text(json.dumps(payload, indent=2), encoding="utf-8")
    print(f"checkpoint epoch {blob.get('epoch')} classes {len(names)} samples {total}")
    print(f"top1_accuracy {accuracy:.6f} ({correct}/{total})")
    print(f"macro_precision {macro_p:.6f}")
    print(f"macro_recall {macro_r:.6f}")
    print(f"macro_f1 {macro_f1:.6f}")
    print(
        "seconds_per_clip_mean "
        f"{payload['inference_seconds_per_clip_mean']:.6f} wall {wall:.2f}s"
    )
    print(f"wrote {REPORT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
