"""Export trained v2 BiLSTMAttentionV2 checkpoint to browser Float32 binary weights."""
from __future__ import annotations

import argparse
import json
import struct
from pathlib import Path
from typing import Any

import torch

from .models_v2 import BiLSTMAttentionV2

DEFAULT_WEB_OUT = Path(__file__).resolve().parents[3] / "web" / "v2"


def _pack_f32(values: list[float]) -> bytes:
    out = bytearray()
    chunk = 8192
    for start in range(0, len(values), chunk):
        part = values[start : start + chunk]
        out.extend(struct.pack("<" + "f" * len(part), *part))
    return bytes(out)


def export_bilstm_v2_to_web(
    checkpoint_path: Path,
    output_dir: Path = DEFAULT_WEB_OUT,
    prefix: str = "demo",
) -> dict[str, Any]:
    """Export a v2 BiLSTMAttentionV2 checkpoint + parity fixture into web/v2/."""
    ckpt = torch.load(checkpoint_path, map_location="cpu", weights_only=False)
    if ckpt.get("model_type") != "bilstm":
        raise ValueError(f"Browser weight exporter currently supports model_type='bilstm', got {ckpt.get('model_type')!r}")

    cfg = ckpt["model_config"]
    labels = list(ckpt["labels"])
    display_names = list(ckpt.get("display_names") or labels)
    input_size = int(cfg["input_size"])
    hidden_size = int(cfg["hidden_size"])
    num_layers = int(cfg["num_layers"])

    model = BiLSTMAttentionV2(
        num_classes=len(labels),
        input_size=input_size,
        hidden_size=hidden_size,
        num_layers=num_layers,
        dropout=0.0,
    )
    model.load_state_dict(ckpt["state_dict"])
    model.eval()
    state = {k: v.detach().float().cpu().contiguous() for k, v in model.state_dict().items()}

    needed: list[str] = []
    for layer in range(num_layers):
        for direction in ("", "_reverse"):
            suffix = f"l{layer}{direction}"
            for part in ("weight_ih", "weight_hh", "bias_ih", "bias_hh"):
                needed.append(f"rnn.{part}_{suffix}")
    needed += ["attn_fc1.weight", "attn_fc2.weight", "fc.weight", "fc.bias"]

    missing = [k for k in needed if k not in state]
    if missing:
        raise ValueError(f"Checkpoint missing expected tensors: {missing}")

    output_dir.mkdir(parents=True, exist_ok=True)
    blob = bytearray()
    tensors = []
    for name in needed:
        arr = state[name]
        flat = arr.reshape(-1).tolist()
        tensors.append(
            {
                "name": name,
                "offset": len(blob),
                "length": len(flat),
                "shape": list(arr.shape),
            }
        )
        blob.extend(_pack_f32(flat))

    weights_path = output_dir / f"{prefix}_weights.bin"
    manifest_path = output_dir / f"{prefix}_manifest.json"
    fixture_path = output_dir / f"{prefix}_fixture.json"

    weights_path.write_bytes(blob)

    manifest = {
        "schemaVersion": "2.0.0",
        "modelType": "bilstm_attention_v2",
        "validatedByIslExpert": bool(ckpt.get("validated_by_isl_expert", False)),
        "words": len(labels),
        "inputSize": input_size,
        "targetFrames": 32,
        "hidden": hidden_size,
        "layers": num_layers,
        "labels": labels,
        "displayNames": display_names,
        "weightsFile": weights_path.name,
        "tensors": tensors,
    }
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")

    gen = torch.Generator().manual_seed(123)
    sample = torch.randn(1, 32, input_size, generator=gen, dtype=torch.float32)
    with torch.no_grad():
        logits = model(sample)[0].tolist()

    fixture_path.write_text(
        json.dumps(
            {
                "frames": 32,
                "inputSize": input_size,
                "input": sample.reshape(-1).tolist(),
                "logits": [float(v) for v in logits],
            }
        ),
        encoding="utf-8",
    )

    return {
        "weights_path": str(weights_path),
        "manifest_path": str(manifest_path),
        "fixture_path": str(fixture_path),
        "bytes": len(blob),
        "num_classes": len(labels),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Export v2 BiLSTM checkpoint for browser inference.")
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_WEB_OUT)
    parser.add_argument("--prefix", type=str, default="demo")
    args = parser.parse_args(argv)
    info = export_bilstm_v2_to_web(args.checkpoint, args.output_dir, args.prefix)
    print(json.dumps(info, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

