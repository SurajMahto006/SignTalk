"""Reproducible training, evaluation, plotting, and model comparison for SignTalk v2."""
from __future__ import annotations

import argparse
import json
import random
import time
from pathlib import Path
from typing import Any

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import torch
from sklearn.metrics import accuracy_score, classification_report, confusion_matrix, precision_recall_fscore_support
from torch import nn
from torch.utils.data import DataLoader, TensorDataset

from .dataset_prep import DEFAULT_OUT_DIR as DEFAULT_DATA_DIR
from .export_v2_weights import export_bilstm_v2_to_web
from .models_v2 import build_model

DEFAULT_RESULTS_DIR = Path(__file__).resolve().parents[1] / "experiment-results" / "v2_demo10"


def set_seed(seed: int) -> None:
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)
    if torch.cuda.is_available():
        torch.cuda.manual_seed_all(seed)


def augment_v2_batch(x: torch.Tensor) -> torch.Tensor:
    """Apply mild mask-preserving scale & spatial jitter ONLY to valid coordinate channels.

    Feature layout per frame (135):
      x: [0..26], y: [27..53], dx: [54..80], dy: [81..107], valid: [108..134]
    """
    out = x.clone()
    b_size = out.shape[0]
    mask = out[:, :, 108:135]  # (B, 32, 27) binary {0, 1}
    scale = (0.94 + 0.12 * torch.rand((b_size, 1, 1), device=out.device))
    shift_x = (-0.03 + 0.06 * torch.rand((b_size, 1, 1), device=out.device))
    shift_y = (-0.03 + 0.06 * torch.rand((b_size, 1, 1), device=out.device))
    noise_x = 0.008 * torch.randn((b_size, out.shape[1], 27), device=out.device)
    noise_y = 0.008 * torch.randn((b_size, out.shape[1], 27), device=out.device)

    nx = (out[:, :, 0:27] * scale + shift_x + noise_x) * mask
    ny = (out[:, :, 27:54] * scale + shift_y + noise_y) * mask
    out[:, :, 0:27] = nx
    out[:, :, 27:54] = ny

    # Recompute masked temporal velocity consistently with contract.
    valid_pair = mask[:, 1:, :] * mask[:, :-1, :]
    out[:, 0, 54:81] = 0.0
    out[:, 0, 81:108] = 0.0
    out[:, 1:, 54:81] = (nx[:, 1:, :] - nx[:, :-1, :]) * valid_pair
    out[:, 1:, 81:108] = (ny[:, 1:, :] - ny[:, :-1, :]) * valid_pair
    return out


def evaluate_split(
    model: nn.Module,
    x_arr: np.ndarray,
    y_arr: np.ndarray,
    labels: list[str],
    device: torch.device,
    loss_fn: nn.Module | None = None,
    batch_size: int = 32,
) -> dict[str, Any]:
    """Compute loss, accuracy, macro P/R/F1, per-class metrics, confusion matrix, latency."""
    model.eval()
    all_preds: list[int] = []
    all_probs: list[float] = []
    total_loss = 0.0
    total_n = len(y_arr)
    t_infer = 0.0

    with torch.no_grad():
        for start in range(0, total_n, batch_size):
            xb = torch.from_numpy(x_arr[start : start + batch_size]).to(device)
            yb = torch.from_numpy(y_arr[start : start + batch_size]).to(device)
            t0 = time.perf_counter()
            logits = model(xb)
            if device.type == "cuda":
                torch.cuda.synchronize(device)
            t_infer += time.perf_counter() - t0
            if loss_fn is not None:
                total_loss += float(loss_fn(logits, yb).item()) * len(yb)
            probs = torch.softmax(logits, dim=1)
            top_p, pred = probs.max(dim=1)
            all_preds.extend(pred.cpu().tolist())
            all_probs.extend(top_p.cpu().tolist())

    y_true = y_arr.tolist()
    acc = float(accuracy_score(y_true, all_preds)) if total_n else 0.0
    mp, mr, mf1, _ = precision_recall_fscore_support(
        y_true, all_preds, labels=list(range(len(labels))), average="macro", zero_division=0
    )
    cm = confusion_matrix(y_true, all_preds, labels=list(range(len(labels))))
    cls_rep = classification_report(
        y_true,
        all_preds,
        labels=list(range(len(labels))),
        target_names=labels,
        output_dict=True,
        zero_division=0,
    )
    per_class = []
    for lbl in labels:
        row = cls_rep[lbl]
        per_class.append(
            {
                "label": lbl,
                "precision": round(float(row["precision"]), 4),
                "recall": round(float(row["recall"]), 4),
                "f1": round(float(row["f1-score"]), 4),
                "support": int(row["support"]),
            }
        )

    return {
        "samples": total_n,
        "loss": round(total_loss / max(1, total_n), 6) if loss_fn is not None else None,
        "accuracy": round(acc, 4),
        "macro_precision": round(float(mp), 4),
        "macro_recall": round(float(mr), 4),
        "macro_f1": round(float(mf1), 4),
        "mean_inference_ms_per_clip": round((t_infer / max(1, total_n)) * 1000.0, 4),
        "mean_top1_confidence": round(float(sum(all_probs) / max(1, len(all_probs))), 4),
        "per_class": per_class,
        "confusion_matrix": cm.tolist(),
    }


def save_training_plots(history: list[dict[str, Any]], out_path: Path, title: str) -> None:
    epochs = [h["epoch"] for h in history]
    tr_loss = [h["train_loss"] for h in history]
    va_loss = [h["val_loss"] for h in history]
    va_acc = [h["val_accuracy"] for h in history]
    va_f1 = [h["val_macro_f1"] for h in history]

    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(11, 4.2))
    ax1.plot(epochs, tr_loss, label="Train Loss")
    ax1.plot(epochs, va_loss, label="Val Loss")
    ax1.set_title(f"{title} — Loss")
    ax1.set_xlabel("Epoch")
    ax1.set_ylabel("Cross-Entropy Loss")
    ax1.legend()
    ax1.grid(alpha=0.3)

    ax2.plot(epochs, va_acc, label="Val Accuracy")
    ax2.plot(epochs, va_f1, label="Val Macro F1")
    ax2.set_title(f"{title} — Validation Metrics")
    ax2.set_xlabel("Epoch")
    ax2.set_ylabel("Score")
    ax2.set_ylim(0.0, 1.05)
    ax2.legend()
    ax2.grid(alpha=0.3)

    fig.tight_layout()
    fig.savefig(out_path, dpi=140)
    plt.close(fig)


def save_confusion_matrix_plot(cm: list[list[int]], labels: list[str], out_path: Path, title: str) -> None:
    arr = np.asarray(cm, dtype=np.int64)
    fig, ax = plt.subplots(figsize=(8.2, 7.2))
    im = ax.imshow(arr, cmap="Blues")
    fig.colorbar(im, ax=ax)
    ax.set_xticks(range(len(labels)))
    ax.set_yticks(range(len(labels)))
    ax.set_xticklabels(labels, rotation=45, ha="right", fontsize=8)
    ax.set_yticklabels(labels, fontsize=8)
    ax.set_xlabel("Predicted Label")
    ax.set_ylabel("True Label")
    ax.set_title(title)

    thresh = arr.max() / 2.0 if arr.size else 0.0
    for i in range(arr.shape[0]):
        for j in range(arr.shape[1]):
            ax.text(
                j,
                i,
                str(arr[i, j]),
                ha="center",
                va="center",
                color="white" if arr[i, j] > thresh else "black",
                fontsize=8,
            )

    fig.tight_layout()
    fig.savefig(out_path, dpi=140)
    plt.close(fig)


def train_one_model(
    *,
    model_type: str,
    data_dir: Path = DEFAULT_DATA_DIR,
    results_dir: Path = DEFAULT_RESULTS_DIR,
    epochs: int = 80,
    batch_size: int = 16,
    lr: float = 1e-3,
    weight_decay: float = 1e-2,
    patience: int = 20,
    seed: int = 42,
    device_pref: str = "auto",
    augment: bool = True,
) -> dict[str, Any]:
    """Train one model architecture strictly using train/val; evaluate best checkpoint once on test."""
    set_seed(seed)
    if device_pref == "auto":
        device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    else:
        device = torch.device(device_pref)

    npz = np.load(data_dir / "prepared_dataset.npz")
    report_meta = json.loads((data_dir / "dataset_report.json").read_text(encoding="utf-8"))
    labels: list[str] = list(report_meta["labels"])
    display_names: list[str] = list(report_meta["display_names"])

    x_train, y_train = npz["X_train"], npz["y_train"]
    x_val, y_val = npz["X_val"], npz["y_val"]
    x_test, y_test = npz["X_test"], npz["y_test"]
    class_weights = torch.from_numpy(npz["class_weights"]).float().to(device)

    model_cfg = (
        {"input_size": 135, "hidden_size": 128, "num_layers": 4, "dropout": 0.25}
        if model_type == "bilstm"
        else {"input_size": 135, "channels": 96, "dropout": 0.30}
    )
    model = build_model(model_type, len(labels), model_cfg).to(device)
    param_count = sum(p.numel() for p in model.parameters())

    optimizer = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=weight_decay)
    scheduler = torch.optim.lr_scheduler.ReduceLROnPlateau(
        optimizer, mode="min", factor=0.5, patience=8, min_lr=1e-5
    )
    loss_fn = nn.CrossEntropyLoss(weight=class_weights, label_smoothing=0.05)

    train_loader = DataLoader(
        TensorDataset(torch.from_numpy(x_train), torch.from_numpy(y_train)),
        batch_size=batch_size,
        shuffle=True,
    )

    model_dir = results_dir / model_type
    model_dir.mkdir(parents=True, exist_ok=True)
    ckpt_path = model_dir / "best_model.pt"

    history: list[dict[str, Any]] = []
    best_score = (-1.0, float("inf"))  # (val_macro_f1, -val_loss)
    best_epoch = 0
    best_val_metrics: dict[str, Any] = {}
    stale = 0

    for epoch in range(1, epochs + 1):
        model.train()
        tr_loss_sum = 0.0
        tr_correct = 0
        tr_total = 0

        for xb, yb in train_loader:
            xb = xb.to(device)
            yb = yb.to(device)
            if augment:
                xb = augment_v2_batch(xb)
            optimizer.zero_grad(set_to_none=True)
            logits = model(xb)
            loss = loss_fn(logits, yb)
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            optimizer.step()

            tr_loss_sum += float(loss.item()) * len(yb)
            tr_correct += int(logits.argmax(dim=1).eq(yb).sum().item())
            tr_total += len(yb)

        train_loss = tr_loss_sum / max(1, tr_total)
        train_acc = tr_correct / max(1, tr_total)
        val_res = evaluate_split(model, x_val, y_val, labels, device, loss_fn=loss_fn, batch_size=batch_size)
        val_loss = float(val_res["loss"] if val_res["loss"] is not None else 0.0)
        scheduler.step(val_loss)
        cur_lr = float(optimizer.param_groups[0]["lr"])

        history.append(
            {
                "epoch": epoch,
                "train_loss": round(train_loss, 6),
                "train_accuracy": round(train_acc, 4),
                "val_loss": round(val_loss, 6),
                "val_accuracy": val_res["accuracy"],
                "val_macro_f1": val_res["macro_f1"],
                "lr": cur_lr,
            }
        )

        # Model selection relies STRICTLY on validation split (never test split).
        score = (val_res["macro_f1"], -val_loss)
        if score > best_score:
            best_score = score
            best_epoch = epoch
            best_val_metrics = val_res
            stale = 0
            torch.save(
                {
                    "schema_version": "2.0.0",
                    "model_type": model_type,
                    "model_config": model_cfg,
                    "labels": labels,
                    "display_names": display_names,
                    "validated_by_isl_expert": bool(report_meta.get("validated_by_isl_expert", False)),
                    "epoch": epoch,
                    "val_metrics": {k: v for k, v in val_res.items() if k != "confusion_matrix"},
                    "state_dict": {k: v.detach().cpu() for k, v in model.state_dict().items()},
                },
                ckpt_path,
            )
        else:
            stale += 1
            if stale >= patience:
                break

    # Load best validation checkpoint once for held-out test evaluation.
    best_ckpt = torch.load(ckpt_path, map_location="cpu", weights_only=False)
    model.load_state_dict(best_ckpt["state_dict"])
    test_res = evaluate_split(model, x_test, y_test, labels, device, loss_fn=loss_fn, batch_size=batch_size)

    best_ckpt["test_metrics"] = {k: v for k, v in test_res.items() if k != "confusion_matrix"}
    torch.save(best_ckpt, ckpt_path)

    (model_dir / "training_history.json").write_text(json.dumps(history, indent=2), encoding="utf-8")
    save_training_plots(history, model_dir / "loss_curves.png", f"SignTalk v2 {model_type}")
    save_confusion_matrix_plot(
        test_res["confusion_matrix"],
        labels,
        model_dir / "confusion_matrix.png",
        f"{model_type} Test Confusion Matrix (Acc={test_res['accuracy']:.3f})",
    )

    eval_report = {
        "schema_version": "2.0.0",
        "model_type": model_type,
        "param_count": param_count,
        "device": str(device),
        "gpu_name": torch.cuda.get_device_name(0) if device.type == "cuda" else None,
        "seed": seed,
        "best_epoch": best_epoch,
        "epochs_completed": len(history),
        "checkpoint_path": str(ckpt_path),
        "validated_by_isl_expert": bool(report_meta.get("validated_by_isl_expert", False)),
        "dataset_split_counts": report_meta["split_counts"],
        "val_metrics": best_val_metrics,
        "test_metrics": test_res,
        "limitations": report_meta["limitations"],
    }
    (model_dir / "evaluation_report.json").write_text(json.dumps(eval_report, indent=2), encoding="utf-8")
    return eval_report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Train & evaluate SignTalk v2 models.")
    parser.add_argument("--model", choices=("bilstm", "tcnn", "both"), default="both")
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA_DIR)
    parser.add_argument("--results-dir", type=Path, default=DEFAULT_RESULTS_DIR)
    parser.add_argument("--epochs", type=int, default=80)
    parser.add_argument("--batch-size", type=int, default=16)
    parser.add_argument("--lr", type=float, default=1e-3)
    parser.add_argument("--patience", type=int, default=20)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--device", type=str, default="auto")
    parser.add_argument("--no-augment", action="store_true")
    parser.add_argument("--export-web", action="store_true", help="Export trained BiLSTM weights to web/v2.")
    args = parser.parse_args(argv)

    run_models = ["bilstm", "tcnn"] if args.model == "both" else [args.model]
    reports: dict[str, Any] = {}
    for m in run_models:
        reports[m] = train_one_model(
            model_type=m,
            data_dir=args.data_dir,
            results_dir=args.results_dir,
            epochs=args.epochs,
            batch_size=args.batch_size,
            lr=args.lr,
            patience=args.patience,
            seed=args.seed,
            device_pref=args.device,
            augment=not args.no_augment,
        )

    if len(run_models) == 2:
        comparison = {
            m: {
                "param_count": r["param_count"],
                "best_epoch": r["best_epoch"],
                "val_accuracy": r["val_metrics"]["accuracy"],
                "val_macro_f1": r["val_metrics"]["macro_f1"],
                "test_accuracy": r["test_metrics"]["accuracy"],
                "test_macro_f1": r["test_metrics"]["macro_f1"],
                "test_macro_precision": r["test_metrics"]["macro_precision"],
                "test_macro_recall": r["test_metrics"]["macro_recall"],
                "mean_inference_ms_per_clip": r["test_metrics"]["mean_inference_ms_per_clip"],
            }
            for m, r in reports.items()
        }
        (args.results_dir / "comparison_report.json").write_text(
            json.dumps(comparison, indent=2), encoding="utf-8"
        )

    if args.export_web and "bilstm" in reports:
        export_info = export_bilstm_v2_to_web(Path(reports["bilstm"]["checkpoint_path"]))
        (args.results_dir / "web_export_info.json").write_text(json.dumps(export_info, indent=2), encoding="utf-8")

    print(json.dumps({
        m: {
            "device": r["device"],
            "best_epoch": r["best_epoch"],
            "val_acc": r["val_metrics"]["accuracy"],
            "val_f1": r["val_metrics"]["macro_f1"],
            "test_acc": r["test_metrics"]["accuracy"],
            "test_f1": r["test_metrics"]["macro_f1"],
        }
        for m, r in reports.items()
    }, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

