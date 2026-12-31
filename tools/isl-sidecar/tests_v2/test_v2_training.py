"""Automated tests for SignTalk v2 dataset prep, PyTorch models, checkpoints, and browser export."""
from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import numpy as np
import pytest
import torch

SIDECAR_ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = SIDECAR_ROOT.parents[1]
if str(SIDECAR_ROOT) not in sys.path:
    sys.path.insert(0, str(SIDECAR_ROOT))

from isl_v2.dataset_prep import DEMO_10_CLASSES, compute_class_weights, prepare_dataset
from isl_v2.export_v2_weights import export_bilstm_v2_to_web
from isl_v2.models_v2 import BiLSTMAttentionV2, TemporalCNNV2
from isl_v2.train_v2 import augment_v2_batch, train_one_model


def test_model_input_shapes_and_forward_outputs():
    x = torch.randn(4, 32, 135)
    bilstm = BiLSTMAttentionV2(num_classes=10, input_size=135, hidden_size=128, num_layers=4)
    out_lstm = bilstm(x)
    assert out_lstm.shape == (4, 10)

    tcnn = TemporalCNNV2(num_classes=10, input_size=135, channels=96)
    out_cnn = tcnn(x)
    assert out_cnn.shape == (4, 10)


def test_mask_preserving_augmentation_keeps_invalid_joints_zero():
    x = torch.randn(2, 32, 135)
    # Force valid masks to strict binary values, with joint 7 invalid everywhere and joint 17 toggling.
    x[:, :, 108:135] = 1.0
    x[:, :, 108 + 7] = 0.0
    x[:, :10, 108 + 17] = 0.0
    x[:, :, 7] = 0.0
    x[:, :, 27 + 7] = 0.0

    aug = augment_v2_batch(x)
    assert torch.all(aug[:, :, 7] == 0.0)
    assert torch.all(aug[:, :, 27 + 7] == 0.0)
    assert torch.all(aug[:, :, 54 + 7] == 0.0)
    assert torch.all(aug[:, :, 81 + 7] == 0.0)
    # Disappearance/reappearance boundary frame t=10 must have 0 velocity on joint 17.
    assert torch.all(aug[:, 10, 54 + 17] == 0.0)
    assert torch.all(aug[:, 10, 81 + 17] == 0.0)
    assert torch.equal(aug[:, :, 108:135], x[:, :, 108:135])


def test_class_weights_balanced():
    w = compute_class_weights([0, 0, 0, 0, 1], 2)
    assert len(w) == 2
    assert w[1] > w[0]


def test_synthetic_end_to_end_train_checkpoint_export_and_js_parity(tmp_path: Path):
    # Create tiny synthetic .npz strictly to unit-test training, checkpointing, class mapping, & JS parity.
    rng = np.random.default_rng(7)
    labels = list(DEMO_10_CLASSES[:4])
    x_tr = rng.normal(0, 0.2, size=(16, 32, 135)).astype(np.float32)
    y_tr = np.asarray([i % 4 for i in range(16)], dtype=np.int64)
    x_va = rng.normal(0, 0.2, size=(8, 32, 135)).astype(np.float32)
    y_va = np.asarray([i % 4 for i in range(8)], dtype=np.int64)
    x_te = rng.normal(0, 0.2, size=(8, 32, 135)).astype(np.float32)
    y_te = np.asarray([i % 4 for i in range(8)], dtype=np.int64)
    # Give binary masks cleanly.
    for arr in (x_tr, x_va, x_te):
        arr[:, :, 108:135] = 1.0

    data_dir = tmp_path / "data"
    data_dir.mkdir()
    np.savez_compressed(
        data_dir / "prepared_dataset.npz",
        X_train=x_tr,
        y_train=y_tr,
        X_val=x_va,
        y_val=y_va,
        X_test=x_te,
        y_test=y_te,
        class_weights=np.ones(4, dtype=np.float32),
    )
    (data_dir / "dataset_report.json").write_text(
        json.dumps(
            {
                "labels": labels,
                "display_names": [l.split(".")[1] for l in labels],
                "validated_by_isl_expert": False,
                "split_counts": {"train": 16, "val": 8, "test": 8},
                "limitations": ["synthetic unit-test fixture"],
            }
        ),
        encoding="utf-8",
    )

    res_dir = tmp_path / "results"
    report = train_one_model(
        model_type="bilstm",
        data_dir=data_dir,
        results_dir=res_dir,
        epochs=2,
        batch_size=8,
        patience=5,
        device_pref="cpu",
        augment=False,
    )
    ckpt_path = Path(report["checkpoint_path"])
    assert ckpt_path.is_file()
    assert (res_dir / "bilstm" / "loss_curves.png").is_file()
    assert (res_dir / "bilstm" / "confusion_matrix.png").is_file()
    assert (res_dir / "bilstm" / "evaluation_report.json").is_file()

    web_dir = tmp_path / "web_export"
    exp = export_bilstm_v2_to_web(ckpt_path, output_dir=web_dir, prefix="test_demo")
    assert Path(exp["weights_path"]).is_file()
    manifest = json.loads(Path(exp["manifest_path"]).read_text(encoding="utf-8"))
    fixture = json.loads(Path(exp["fixture_path"]).read_text(encoding="utf-8"))
    assert manifest["labels"] == labels
    assert manifest["inputSize"] == 135

    # Verify JS forward pass logitsFromFeaturesV2 matches PyTorch checkpoint logits < 1e-5.
    node_code = f"""
    import fs from 'node:fs';
    import {{ logitsFromFeaturesV2, tensorsFromPack, softmaxTopTwo }} from './web/v2/v2_inference.js';
    const manifest = JSON.parse(fs.readFileSync({json.dumps(str(exp["manifest_path"]))}, 'utf8'));
    const fixture = JSON.parse(fs.readFileSync({json.dumps(str(exp["fixture_path"]))}, 'utf8'));
    const raw = fs.readFileSync({json.dumps(str(exp["weights_path"]))});
    const weights = tensorsFromPack(manifest, raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength));
    const feats = new Float32Array(fixture.input);
    const logits = logitsFromFeaturesV2(feats, 32, weights, manifest);
    const top = softmaxTopTwo(logits, manifest.labels, manifest.displayNames);
    process.stdout.write(JSON.stringify({{ logits: Array.from(logits), top }}));
    """
    proc = subprocess.run(
        ["node", "--input-type=module", "-e", node_code],
        cwd=str(REPO_ROOT),
        text=True,
        capture_output=True,
        check=True,
    )
    js_out = json.loads(proc.stdout)
    max_err = max(abs(a - b) for a, b in zip(fixture["logits"], js_out["logits"]))
    assert max_err < 1e-5, f"PyTorch vs JS BiLSTM logits max_err={max_err}"
    assert js_out["top"]["label"] in labels


def test_real_dataset_prep_10_classes_runs_cleanly_if_present(tmp_path: Path):
    include_root = Path(r"C:\Users\Lenovo\Downloads\INCLUDE")
    if not include_root.is_dir():
        pytest.skip("Local INCLUDE dataset not present")
    res = prepare_dataset(include_root=include_root, output_dir=tmp_path / "demo10", seed=42)
    rep = res["report"]
    assert len(rep["labels"]) == 10
    assert rep["split_counts"]["train"] > 100
    assert rep["split_counts"]["val"] >= 20
    assert rep["split_counts"]["test"] == 40
    assert rep["skipped_count"] == 0
    assert rep["real_signer_disjoint_verified"] is True


def test_exported_isolated_capture_replays_with_python_and_js_parity(tmp_path: Path):
    """Exported isolated capture JSON validates under Python schema, compares unmirrored vs
    pre-mirrored replay, and produces identical features & PyTorch vs JS predictions."""
    import torch
    from isl_v2.models_v2 import BiLSTMAttentionV2
    from isl_v2.preprocess import preprocess_clip
    from isl_v2.schema import load_contract, validate_clip_payload

    ckpt_path = REPO_ROOT / "tools" / "isl-sidecar" / "experiment-results" / "v2_demo10" / "bilstm" / "best_model.pt"
    weights_bin = REPO_ROOT / "web" / "v2" / "demo_weights.bin"
    manifest_json = REPO_ROOT / "web" / "v2" / "demo_manifest.json"
    if not ckpt_path.is_file() or not weights_bin.is_file() or not manifest_json.is_file():
        pytest.skip("Trained v2 demo10 artifacts not present")

    node_script = """
    import fs from 'node:fs';
    import { extractDualTasksFrame } from './web/v2/tasks_extractor.js';
    import { buildIsolatedCaptureExport, classifyIsolatedClip, tensorsFromPack } from './web/v2/v2_inference.js';

    const contract = JSON.parse(fs.readFileSync('./web/v2/contract.json', 'utf8'));
    const manifest = JSON.parse(fs.readFileSync('./web/v2/demo_manifest.json', 'utf8'));
    const raw = fs.readFileSync('./web/v2/demo_weights.bin');
    const weights = tensorsFromPack(manifest, raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength));

    function makeExport(mirroredPixels) {
      const frames = [];
      const ts = [];
      const rawFrames = [];
      for (let t = 0; t < 40; t += 1) {
        const pose = Array.from({ length: 33 }, () => ({ x: 0.5, y: 0.5, visibility: 0.95 }));
        const cx = 0.5, cy = 0.38, sh = 0.14;
        pose[0] = { x: cx, y: cy - 0.14, visibility: 0.95 };
        pose[2] = { x: cx + 0.02, y: cy - 0.16, visibility: 0.95 };
        pose[5] = { x: cx - 0.02, y: cy - 0.16, visibility: 0.95 };
        pose[11] = { x: cx + 0.5 * sh, y: cy, visibility: 0.95 };
        pose[12] = { x: cx - 0.5 * sh, y: cy, visibility: 0.95 };
        pose[13] = { x: cx + 0.65 * sh, y: cy + 0.18, visibility: 0.95 };
        pose[14] = { x: cx - 0.65 * sh, y: cy + 0.18, visibility: 0.95 };
        pose[15] = { x: cx + 0.7 * sh, y: 0.74, visibility: 0.95 };
        const phase = t >= 8 && t < 32 ? (t - 8) / 23 : 0;
        const rWy = 0.74 - 0.52 * Math.sin(phase * Math.PI);
        pose[16] = { x: cx - 0.7 * sh, y: rWy, visibility: 0.95 };

        const makeHand = (wx, wy) => Array.from({ length: 21 }, (_, j) => ({ x: wx + j * 0.001, y: wy - j * 0.002, z: 0 }));
        let poseIn = pose;
        let handIn = {
          landmarks: [makeHand(pose[15].x, pose[15].y), makeHand(pose[16].x, pose[16].y)],
          handedness: [[{ categoryName: 'Left', score: 0.9 }], [{ categoryName: 'Right', score: 0.92 }]],
        };
        if (mirroredPixels) {
          poseIn = pose.map((p) => ({ ...p, x: 1.0 - p.x }));
          for (const [a, b] of [[1, 4], [2, 5], [11, 12], [13, 14], [15, 16]]) {
            const tmp = poseIn[a]; poseIn[a] = poseIn[b]; poseIn[b] = tmp;
          }
          handIn = {
            landmarks: [
              makeHand(pose[15].x, pose[15].y).map((p) => ({ ...p, x: 1.0 - p.x })),
              makeHand(pose[16].x, pose[16].y).map((p) => ({ ...p, x: 1.0 - p.x })),
            ],
            handedness: [[{ categoryName: 'Right', score: 0.9 }], [{ categoryName: 'Left', score: 0.92 }]],
          };
        }
        const fr = extractDualTasksFrame(poseIn, handIn, 640, 480, contract, { inputPixelsMirrored: mirroredPixels });
        const stamp = (t + 1) * 40;
        frames.push(fr);
        ts.push(stamp);
        rawFrames.push({ timestamp_ms: stamp, pose_landmarks: poseIn, hand_landmarks: handIn.landmarks, handedness: handIn.handedness });
      }
      const clip = { schema_version: contract.contract_version, extractor_backend: 'mediapipe_tasks_dual_v1', frame_width: 640, frame_height: 480, timestamps_ms: ts, frames };
      const res = classifyIsolatedClip(clip, { contract, manifest, weights });
      const exp = buildIsolatedCaptureExport({ contract, manifest, frames, timestampsMs: ts, rawFrames, frameWidth: 640, frameHeight: 480, inputPixelsMirrored: mirroredPixels, classificationResult: res });
      return { exported: exp, jsRes: res };
    }

    process.stdout.write(JSON.stringify({ unmirrored: makeExport(false), mirrored: makeExport(true) }));
    """
    proc = subprocess.run(
        ["node", "--input-type=module", "-e", node_script],
        cwd=str(REPO_ROOT),
        text=True,
        capture_output=True,
        check=True,
    )
    payload = json.loads(proc.stdout)
    contract = load_contract()
    ckpt = torch.load(ckpt_path, map_location="cpu", weights_only=False)
    model = BiLSTMAttentionV2(num_classes=len(ckpt["labels"]), **ckpt["model_config"])
    model.load_state_dict(ckpt["state_dict"])
    model.eval()

    unmir_exp = payload["unmirrored"]["exported"]
    mir_exp = payload["mirrored"]["exported"]
    assert validate_clip_payload(unmir_exp, contract) == []
    assert validate_clip_payload(mir_exp, contract) == []

    pre_unmir = preprocess_clip(unmir_exp, contract, auto_segment=True, respect_existing_segmentation=False)
    pre_mir = preprocess_clip(mir_exp, contract, auto_segment=True, respect_existing_segmentation=False)
    assert pre_unmir["valid"] and pre_mir["valid"]
    np.testing.assert_allclose(pre_unmir["features"], pre_mir["features"], atol=1e-5)

    with torch.no_grad():
        probs = torch.softmax(model(torch.from_numpy(np.asarray(pre_unmir["features"], dtype=np.float32)[None, ...])), dim=-1)[0].numpy()

    js_res_unmir = payload["unmirrored"]["jsRes"]
    js_res_mir = payload["mirrored"]["jsRes"]
    assert js_res_unmir["label"] == js_res_mir["label"]
    for item in js_res_unmir["top3"]:
        py_prob = float(probs[item["index"]])
        assert abs(py_prob - float(item["confidence"])) < 1e-4


