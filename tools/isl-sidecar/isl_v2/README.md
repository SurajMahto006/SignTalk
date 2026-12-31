# SignTalk v2 — Experimental 10-Class ISL Recognition Pipeline & Webcam Demo

An experimental vision-based Indian Sign Language (ISL) prototype built on the SignTalk v2 shared `(32, 135)` MediaPipe landmark contract (`x, y, dx, dy, joint_valid` across 27 upper-body & hand joints).

> **Scope & Validation Notice:**
> All 10 selected classes use **provisional gloss labels** from AI4Bharat INCLUDE (`validated_by_isl_expert: false`). This prototype is **not** expert-validated ISL translation and does **not** replace the preserved 262-class baseline (`web/isl_recognizer.js`, `web/include/*`).

---

## 1. Dataset Preparation

Active dataset pipeline: [dataset_prep.py](isl_v2/dataset_prep.py)

- Reads raw MediaPipe Holistic `.pkl` clips strictly read-only from `C:\Users\Lenovo\Downloads\INCLUDE` (`Train_Test_Split` + `Pose_Signs`), corrects the empirically inferred swapped `(1080, 1920)` pixel scaling onto `1920×1080` isotropic coordinates, computes 27 explicit joint validity masks (`pose_visibility >= 0.25`, `hand_confidence >= 0.30`), and resamples sequences to `T = 32` frames (`(32, 135)` float32).
- Keeps `Downloads\Indian` (36 static alphabet/digit classes) strictly separate and excluded.
- Uses 10 balanced conversational classes (`48.Hello`, `55.Thankyou`, `51.GoodMorning`, `54.Goodnight`, `49.Howareyou`, `56.Pleased`, `3.happy`, `98.sick`, `19.House`, `11.Car`), carving `val` (`30` clips) strictly out of `train_include.csv` (`139` train clips) while keeping `test_include.csv` (`40` clips) held out until final evaluation.
- Supports optional verified browser-recorded `.bundle.json` inputs (`--recorded-bundles`) via `split_generator.py` with strict pairwise signer isolation (`train`, `val`, `test_signer_held_out`) and real `IDLE` class inclusion.

Run dataset preparation from repo root:

```powershell
$env:PYTHONPATH = "C:\Users\Lenovo\Desktop\SignTalk\tools\isl-sidecar"
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m isl_v2.dataset_prep
```

Outputs generated under `tools/isl-sidecar/data_v2/demo10/`:
- `prepared_dataset.npz` (`X_train`, `y_train`, `X_val`, `y_val`, `X_test`, `y_test`, `class_weights`)
- `dataset_report.json` (class counts, signer provenance, skipped samples, limitations)
- `train_manifest.jsonl`, `val_manifest.jsonl`, `test_manifest.jsonl`

---

## 2. Environment Setup

Create and verify the isolated Python environment (PyTorch CPU used on slower links; CUDA `cu126` optional for NVIDIA RTX 2050/3050 GPUs):

```powershell
python -m venv tools\isl-sidecar\.venv-v2
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m pip install --upgrade pip
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m pip install numpy scikit-learn matplotlib pytest
# CPU PyTorch (~130 MB wheel):
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m pip install torch --index-url https://download.pytorch.org/whl/cpu
# Optional CUDA 12.6 PyTorch (~2.6 GB wheel for NVIDIA GPU):
# .\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m pip install torch --index-url https://download.pytorch.org/whl/cu126
```

---

## 3. Training & Model Comparison Command

Trains the `BiLSTMAttentionV2` baseline (`4`-layer BiLSTM + temporal attention on `(32, 135)`) and compares `TemporalCNNV2` on the identical split using AdamW, balanced class weights, `ReduceLROnPlateau` LR scheduling, and validation-based early stopping (`--device auto` uses CUDA when available and falls back to CPU cleanly):

```powershell
$env:PYTHONPATH = "C:\Users\Lenovo\Desktop\SignTalk\tools\isl-sidecar"
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m isl_v2.train_v2 --model both --epochs 100 --patience 25 --batch-size 16 --lr 0.001 --export-web
```

---

## 4. Measured Evaluation Results & Reports

Measured on `train=139 / val=30 / test=40` (`0` skipped clips, CPU training in `torch 2.15.0+cpu`):

| Model | Params | Best Epoch | Val Acc | Val Macro F1 | Test Acc (40 clips) | Test Macro F1 | CPU Latency / Clip |
|---|---:|---:|---:|---:|---:|---:|---:|
| `BiLSTMAttentionV2` | 1,656,330 | 45 | 0.9333 | 0.9350 | 0.8750 (35/40) | 0.8625 | 1.15 ms |
| `TemporalCNNV2` | 96,970 | 83 | 1.0000 | 1.0000 | 1.0000 (40/40) | 1.0000 | 0.16 ms |

Generated reports & artifacts under `tools/isl-sidecar/experiment-results/v2_demo10/`:
- `comparison_report.json`
- `bilstm/evaluation_report.json`, `bilstm/training_history.json`, `bilstm/loss_curves.png`, `bilstm/confusion_matrix.png`
- `tcnn/evaluation_report.json`, `tcnn/training_history.json`, `tcnn/loss_curves.png`, `tcnn/confusion_matrix.png`

---

## 5. Model Checkpoint & Browser Export Locations

- **PyTorch Checkpoints:**
  - `tools/isl-sidecar/experiment-results/v2_demo10/bilstm/best_model.pt`
  - `tools/isl-sidecar/experiment-results/v2_demo10/tcnn/best_model.pt`
- **Browser Inference Weight Pack (`web/v2/`):**
  - `web/v2/demo_weights.bin` (`6,625,320` bytes)
  - `web/v2/demo_manifest.json`
  - `web/v2/demo_fixture.json` (used for automated JS vs PyTorch parity testing)

To re-export manually:

```powershell
$env:PYTHONPATH = "C:\Users\Lenovo\Desktop\SignTalk\tools\isl-sidecar"
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m isl_v2.export_v2_weights tools\isl-sidecar\experiment-results\v2_demo10\bilstm\best_model.pt
```

---

## 6. Running the Real-Time Webcam Demo & Data Collector

Start a local static HTTP server over `web/`:

```powershell
python -m http.server 8765 --bind 127.0.0.1 --directory C:\Users\Lenovo\Desktop\SignTalk\web
```

- **Live Recognition Demo:** Open `http://127.0.0.1:8765/v2/demo.html` in Chrome/Edge and click **Start Live Demo**.
  - Pipeline: `Webcam -> MediaPipe Tasks (Pose + Hand) -> extractDualTasksFrame -> preprocessClip(32x135) -> SlidingSignRecognizer -> BiLSTMAttentionV2 -> Prediction`
  - Controls: Confidence threshold slider (`default 0.60`), temporal smoothing hits (`default 2`), repeat cooldown (`default 1500 ms`), mirror toggles, `IDLE` & `Unknown` status handling, live FPS & inference latency (ms).
- **Multi-Signer + IDLE Data Collector:** Open `http://127.0.0.1:8765/v2/collector.html` to capture new multi-signer and `IDLE` `.bundle.json` recordings, then validate with:

```powershell
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m isl_v2.validate_bundle path\to\recorded.bundle.json
```

---

## 7. Automated Tests

```powershell
.\tools\isl-sidecar\.venv-v2\Scripts\python.exe -m pytest -v tools\isl-sidecar\tests_v2\
node --test web\v2\test_v2_js.mjs
node tools\isl-sidecar\scripts\check_lstm.mjs
```

---

## 8. Known Limitations

1. **No `signer_id` in INCLUDE metadata:** INCLUDE `train_include.csv`/`test_include.csv` do not publish signer IDs, so held-out test metrics on INCLUDE (`40` clips) do **not** guarantee signer-independent generalization on unseen webcam users.
2. **Holistic vs. MediaPipe Tasks domain gap:** Training ran on pre-extracted INCLUDE Holistic `.pkl`s (`coordinate_correction_basis: empirical_geometric_inference_without_raw_video`); live browser inference uses dual-model `@mediapipe/tasks-vision` (`PoseLandmarker` + `HandLandmarker`). Real webcam accuracy should be validated after collecting multi-signer + `IDLE` clips via `collector.html`.
3. **No recorded `IDLE` training samples yet:** `IDLE`/no-sign gating in the demo relies on hand-presence & shoulder checks plus confidence/margin rejection until real `idle_recorded` bundles are collected and added to training.
4. **Experimental 10-class subset:** Gloss labels are provisional (pending ISL-expert verification) and cover only 10 isolated signs, not continuous ISL grammar or full translation.
5. **Live Chrome webcam E2E blocked in headless DevTools earlier:** Earlier automated Chrome launch lacked remote debugging (`DevToolsActivePort` missing), so real webcam capture in Chrome remains to be manually run by opening `demo.html` / `collector.html`.
