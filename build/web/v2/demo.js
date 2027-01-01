/**
 * Browser controller for SignTalk v2 real-time webcam demo:
 * Supports Continuous (3500ms sliding + auto-segmentation) and
 * Isolated Capture (explicit Start -> End -> segmentIsolatedSign -> classify) modes.
 */
import {
  FilesetResolver,
  HandLandmarker,
  PoseLandmarker,
} from "https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14";
import { extractDualTasksFrame } from "./tasks_extractor.js";
import {
  DEFAULT_WINDOW_MS,
  SlidingSignRecognizer,
  buildIsolatedCaptureExport,
  classifyIsolatedClip,
  formatDiagnosticHud,
  tensorsFromPack,
} from "./v2_inference.js";

const WASM_BASE = "https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14/wasm";
const POSE_URL =
  "https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task";
const HAND_URL =
  "https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task";

const videoEl = document.getElementById("webcam");
const canvasEl = document.getElementById("overlay");
const ctx = canvasEl.getContext("2d");

const startBtn = document.getElementById("startBtn");
const stopBtn = document.getElementById("stopBtn");
const captureModeSelect = document.getElementById("captureModeSelect");
const isolatedControls = document.getElementById("isolatedControls");
const isoStartBtn = document.getElementById("isoStartBtn");
const isoEndBtn = document.getElementById("isoEndBtn");
const isoCancelBtn = document.getElementById("isoCancelBtn");
const isoDownloadBtn = document.getElementById("isoDownloadBtn");
const pillIsoStatus = document.getElementById("pillIsoStatus");

const clearHistBtn = document.getElementById("clearHistBtn");
const mirrorPreviewCheck = document.getElementById("mirrorPreviewCheck");
const mirroredInputCheck = document.getElementById("mirroredInputCheck");

const threshSlider = document.getElementById("threshSlider");
const smoothSlider = document.getElementById("smoothSlider");
const cooldownSlider = document.getElementById("cooldownSlider");
const threshVal = document.getElementById("threshVal");
const smoothVal = document.getElementById("smoothVal");
const cooldownVal = document.getElementById("cooldownVal");

const pillModel = document.getElementById("pillModel");
const pillMode = document.getElementById("pillMode");
const pillFps = document.getElementById("pillFps");
const pillLatency = document.getElementById("pillLatency");
const pillPose = document.getElementById("pillPose");
const pillHands = document.getElementById("pillHands");
const statusBadge = document.getElementById("statusBadge");
const predLabel = document.getElementById("predLabel");
const predMeta = document.getElementById("predMeta");
const historyOut = document.getElementById("historyOut");
const diagHudCheck = document.getElementById("diagHudCheck");
const diagHudOut = document.getElementById("diagHudOut");

let contract = null;
let loadedManifest = null;
let loadedWeights = null;
let recognizer = null;
let poseLandmarker = null;
let handLandmarker = null;
let mediaStream = null;
let rafId = null;
let lastVideoTime = -1;
let lastDetectTs = 0;
let lastInferAt = 0;
let frameTimes = [];
const historyLines = [];

let captureMode = "continuous";
let isoCapturing = false;
let isoFrames = [];
let isoTimestamps = [];
let isoRawFrames = [];
let isoWidth = 640;
let isoHeight = 480;
let lastIsolatedExport = null;
let lastClassifiedResult = null;
let lastMediapipeConfig = null;
let lastLiveHudAt = 0;

function applyMirrorStyle() {
  const tx = mirrorPreviewCheck.checked ? "scaleX(-1)" : "none";
  videoEl.style.transform = tx;
  canvasEl.style.transform = tx;
}
applyMirrorStyle();
mirrorPreviewCheck.addEventListener("change", applyMirrorStyle);

function setPill(el, text, level = "") {
  el.textContent = text;
  el.classList.remove("ok", "warn", "bad");
  if (level) el.classList.add(level);
}

function drawSkeleton(frame, w, h) {
  canvasEl.width = w;
  canvasEl.height = h;
  ctx.clearRect(0, 0, w, h);
  const drawPts = (pts, offset, color) => {
    ctx.fillStyle = color;
    for (let i = 0; i < pts.length; i += 1) {
      if (frame.joint_valid[offset + i] !== 1) continue;
      const [x, y] = pts[i];
      ctx.beginPath();
      ctx.arc(x * w, y * h, 4.5, 0, Math.PI * 2);
      ctx.fill();
    }
  };
  drawPts(frame.pose, 0, "#38bdf8");
  drawPts(frame.left_hand, 7, "#22c55e");
  drawPts(frame.right_hand, 17, "#f59e0b");
}

function clearIsoCaptureState() {
  isoCapturing = false;
  isoFrames = [];
  isoTimestamps = [];
  isoRawFrames = [];
  const camActive = Boolean(mediaStream);
  isoStartBtn.disabled = !camActive;
  isoEndBtn.disabled = true;
  isoCancelBtn.disabled = true;
  isoDownloadBtn.disabled = !lastIsolatedExport;
  setPill(pillIsoStatus, camActive ? "Isolated: Ready" : "Isolated: Camera off", "");
}

function resetDisplayAndBuffers(labelText = "Ready") {
  if (recognizer) recognizer.reset();
  lastClassifiedResult = null;
  clearIsoCaptureState();
  setPill(statusBadge, "IDLE", "");
  predLabel.textContent = labelText;
  predMeta.textContent = "Confidence: — | Margin: — | Segmentation: —";
  if (diagHudCheck.checked) {
    diagHudOut.textContent = formatDiagnosticHud({
      mode: captureMode,
      status: "idle",
      reason: "reset",
      top3: [],
      diagnostics: { windowFrames: 0, totalBufferedFrames: 0, totalDurationMs: 0 },
    });
  }
}

captureModeSelect.addEventListener("change", () => {
  captureMode = captureModeSelect.value === "isolated" ? "isolated" : "continuous";
  isolatedControls.style.display = captureMode === "isolated" ? "flex" : "none";
  setPill(pillMode, captureMode === "isolated" ? "Mode: Isolated" : "Mode: Continuous", "");
  resetDisplayAndBuffers(
    captureMode === "isolated"
      ? (mediaStream ? "Click 'Start Sign Capture' to record one sign." : "Waiting for camera...")
      : (mediaStream ? "Continuous listening..." : "Waiting for camera..."),
  );
});

function updateControls() {
  threshVal.textContent = Number(threshSlider.value).toFixed(2);
  smoothVal.textContent = String(smoothSlider.value);
  cooldownVal.textContent = String(cooldownSlider.value);
  if (recognizer) {
    recognizer.confidenceThreshold = Number(threshSlider.value);
    recognizer.smoothingHits = Number(smoothSlider.value);
    recognizer.cooldownMs = Number(cooldownSlider.value);
  }
}
threshSlider.addEventListener("input", updateControls);
smoothSlider.addEventListener("input", updateControls);
cooldownSlider.addEventListener("input", updateControls);

clearHistBtn.addEventListener("click", () => {
  historyLines.length = 0;
  historyOut.textContent = "No signs recognized yet.";
});

diagHudCheck.addEventListener("change", () => {
  diagHudOut.style.display = diagHudCheck.checked ? "block" : "none";
});

async function loadModelAssets() {
  const [contractResp, manifestResp, weightsResp] = await Promise.all([
    fetch("./contract.json"),
    fetch("./demo_manifest.json"),
    fetch("./demo_weights.bin"),
  ]);
  if (!contractResp.ok || !manifestResp.ok || !weightsResp.ok) {
    throw new Error("Missing v2 demo model files (run export_v2_weights.py first)");
  }
  contract = await contractResp.json();
  loadedManifest = await manifestResp.json();
  const buffer = await weightsResp.arrayBuffer();
  loadedWeights = tensorsFromPack(loadedManifest, buffer);
  recognizer = new SlidingSignRecognizer({
    contract,
    manifest: loadedManifest,
    weights: loadedWeights,
    windowMs: DEFAULT_WINDOW_MS,
    autoSegment: true,
    confidenceThreshold: Number(threshSlider.value),
    smoothingHits: Number(smoothSlider.value),
    cooldownMs: Number(cooldownSlider.value),
  });
  setPill(pillModel, `Model: ${loadedManifest.words} classes (BiLSTM v2)`, "ok");
}

function segSummaryText(res) {
  if (!res?.segmentation) return "Seg: —";
  const s = res.segmentation;
  const n = s.end_idx - s.start_idx + 1;
  return `Seg: ${s.start_idx}..${s.end_idx} (${n}f, ${Math.round(s.end_ms - s.start_ms)}ms)`;
}

function renderResult(res, liveAssociation = null) {
  if (!res) return;
  if (Array.isArray(res.top3) && res.top3.length > 0) {
    lastClassifiedResult = res;
  }
  pillLatency.textContent = `Latency: ${res.latencyMs ? res.latencyMs.toFixed(1) : "—"} ms`;
  if (diagHudCheck.checked) {
    diagHudOut.textContent = formatDiagnosticHud(res, {
      lastClassified: lastClassifiedResult,
      liveAssociation,
    });
  }
  if (res.status === "recognized") {
    setPill(statusBadge, "RECOGNIZED", "ok");
    predLabel.textContent = res.displayName;
    predMeta.textContent = `Confidence: ${(res.confidence * 100).toFixed(1)}% | Margin: ${(res.margin * 100).toFixed(1)}% | ${segSummaryText(res)}`;
    const stamp = new Date().toLocaleTimeString();
    const tag = res.mode === "isolated" ? "[Isolated]" : "[Cont]";
    historyLines.unshift(`[${stamp}] ${tag} ${res.displayName} (${(res.confidence * 100).toFixed(0)}%)`);
    historyOut.textContent = historyLines.slice(0, 15).join("\n");
  } else if (res.status === "pending") {
    setPill(statusBadge, `HOLD (${res.hits}/${res.needed} in ${res.hysteresisWindow})`, "warn");
    predLabel.textContent = `${res.displayName}?`;
    predMeta.textContent = `Confidence: ${(res.confidence * 100).toFixed(1)}% | Margin: ${(res.margin * 100).toFixed(1)}% | ${segSummaryText(res)}`;
  } else if (res.status === "cooldown") {
    const remSec = typeof res.cooldownRemainingMs === "number" ? (res.cooldownRemainingMs / 1000).toFixed(1) : "—";
    setPill(statusBadge, `COOLDOWN (${remSec}s)`, "ok");
    predLabel.textContent = res.displayName;
    predMeta.textContent = `Cooldown active (${remSec}s left) | Confidence: ${(res.confidence * 100).toFixed(1)}% | ${segSummaryText(res)}`;
  } else if (res.status === "unknown") {
    setPill(statusBadge, "UNKNOWN / LOW CONF", "warn");
    predLabel.textContent = "Unknown / Unrecognized Sign";
    predMeta.textContent = `Top guess: ${res.topCandidate || "—"} (${(res.confidence * 100).toFixed(1)}%, margin ${(res.margin * 100).toFixed(1)}%) | ${segSummaryText(res)}`;
  } else if (res.status === "idle") {
    setPill(statusBadge, "IDLE / NO SIGN", "");
    predLabel.textContent = res.displayName || "IDLE / Ready";
    predMeta.textContent = `${res.reason ? `Gate: ${res.reason}` : "Show a trained sign clearly."} | ${segSummaryText(res)}`;
  } else {
    setPill(statusBadge, "BUFFERING", "");
    predLabel.textContent = res.displayName || "Buffering...";
    predMeta.textContent = `${res.reason || "Collecting complete active stroke..."} | ${segSummaryText(res)}`;
  }
}

isoStartBtn.addEventListener("click", () => {
  if (!mediaStream || captureMode !== "isolated") return;
  isoFrames = [];
  isoTimestamps = [];
  isoRawFrames = [];
  isoCapturing = true;
  isoStartBtn.disabled = true;
  isoEndBtn.disabled = false;
  isoCancelBtn.disabled = false;
  isoDownloadBtn.disabled = true;
  setPill(pillIsoStatus, "Isolated: CAPTURING", "warn");
  setPill(statusBadge, "CAPTURING", "warn");
  predLabel.textContent = "Capturing Isolated Sign...";
  predMeta.textContent = "Perform complete sign cleanly, then click 'End & Classify'.";
});

isoCancelBtn.addEventListener("click", () => {
  clearIsoCaptureState();
  setPill(statusBadge, "CANCELLED", "");
  predLabel.textContent = "Capture cancelled.";
  predMeta.textContent = "Click 'Start Sign Capture' to try again.";
});

isoEndBtn.addEventListener("click", () => {
  if (!isoCapturing) return;
  isoCapturing = false;
  isoStartBtn.disabled = false;
  isoEndBtn.disabled = true;
  isoCancelBtn.disabled = true;
  const durMs = isoTimestamps.length > 1 ? Math.round(isoTimestamps[isoTimestamps.length - 1] - isoTimestamps[0]) : 0;
  setPill(pillIsoStatus, `Isolated: Classified (${isoFrames.length}f, ${durMs}ms)`, "ok");

  const clip = {
    schema_version: contract.contract_version,
    extractor_backend: "mediapipe_tasks_dual_v1",
    frame_width: isoWidth,
    frame_height: isoHeight,
    timestamps_ms: [...isoTimestamps],
    frames: isoFrames,
  };
  const res = classifyIsolatedClip(clip, {
    contract,
    manifest: loadedManifest,
    weights: loadedWeights,
    confidenceThreshold: Number(threshSlider.value),
    minMargin: 0.12,
  });
  lastIsolatedExport = buildIsolatedCaptureExport({
    contract,
    manifest: loadedManifest,
    frames: isoFrames,
    timestampsMs: isoTimestamps,
    rawFrames: isoRawFrames,
    frameWidth: isoWidth,
    frameHeight: isoHeight,
    mirrorPreviewCss: mirrorPreviewCheck.checked,
    inputPixelsMirrored: mirroredInputCheck.checked,
    mediapipeConfig: lastMediapipeConfig,
    classificationResult: res,
  });
  isoDownloadBtn.disabled = isoFrames.length === 0;
  renderResult(res);
});

isoDownloadBtn.addEventListener("click", () => {
  if (!lastIsolatedExport || !lastIsolatedExport.frames?.length) return;
  const stamp = new Date().toISOString().replace(/[:.]/g, "-");
  const blob = new Blob([JSON.stringify(lastIsolatedExport, null, 2)], { type: "application/json" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = `signtalk_v2_isolated_${stamp}.json`;
  document.body.appendChild(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
});

function loop() {
  if (!mediaStream) return;
  if (poseLandmarker && handLandmarker && videoEl.readyState >= 2 && videoEl.currentTime !== lastVideoTime) {
    lastVideoTime = videoEl.currentTime;
    const rawNow = Math.round(performance.now());
    const detectTs = rawNow > lastDetectTs ? rawNow : lastDetectTs + 1;
    lastDetectTs = detectTs;

    frameTimes.push(rawNow);
    while (frameTimes.length > 0 && frameTimes[0] < rawNow - 1000) frameTimes.shift();
    pillFps.textContent = `FPS: ${frameTimes.length.toFixed(1)}`;

    const poseRes = poseLandmarker.detectForVideo(videoEl, detectTs);
    const handRes = handLandmarker.detectForVideo(videoEl, detectTs);
    const w = videoEl.videoWidth || 640;
    const h = videoEl.videoHeight || 480;
    const poseLms = poseRes?.landmarks?.[0] || [];
    const frame = extractDualTasksFrame(poseLms, handRes, w, h, contract, {
      inputPixelsMirrored: mirroredInputCheck.checked,
    });

    drawSkeleton(frame, w, h);
    setPill(pillPose, `Shoulders: ${frame.pose_valid ? "OK" : "MISSING"}`, frame.pose_valid ? "ok" : "bad");
    const assoc = frame.association;
    const lhTag = frame.left_hand_valid ? `L(${assoc?.left_raw_handedness || "?"},GREEN)` : "-";
    const rhTag = frame.right_hand_valid ? `R(${assoc?.right_raw_handedness || "?"},AMBER)` : "-";
    setPill(
      pillHands,
      `Hands: ${lhTag} / ${rhTag}`,
      frame.left_hand_valid || frame.right_hand_valid ? "ok" : "warn",
    );

    if (captureMode === "isolated") {
      if (isoCapturing) {
        const prevTs = isoTimestamps[isoTimestamps.length - 1];
        const safeTs = prevTs !== undefined && detectTs <= prevTs ? prevTs + 1 : detectTs;
        isoWidth = w;
        isoHeight = h;
        isoFrames.push(frame);
        isoTimestamps.push(safeTs);
        isoRawFrames.push({
          timestamp_ms: safeTs,
          pose_landmarks: poseLms.map((p) => ({
            x: Number(p.x),
            y: Number(p.y),
            z: Number(p.z ?? 0),
            visibility: Number(p.visibility ?? 1),
          })),
          hand_landmarks: (handRes?.landmarks || []).map((hand) =>
            hand.map((p) => ({ x: Number(p.x), y: Number(p.y), z: Number(p.z ?? 0) })),
          ),
          handedness: handRes?.handedness || handRes?.handednesses || [],
          association: assoc || null,
        });
        const durMs = Math.round(safeTs - isoTimestamps[0]);
        const durSec = (durMs / 1000).toFixed(2);
        predMeta.textContent = `Captured frames: ${isoFrames.length} (${durSec}s) — click 'End & Classify' when sign finishes.`;
      }
      if (diagHudCheck.checked && rawNow - lastLiveHudAt >= 180) {
        lastLiveHudAt = rawNow;
        const durMs = isoTimestamps.length > 1 ? Math.round(isoTimestamps[isoTimestamps.length - 1] - isoTimestamps[0]) : 0;
        diagHudOut.textContent = formatDiagnosticHud(
          {
            mode: "isolated",
            status: isoCapturing ? "capturing" : "idle",
            reason: isoCapturing ? "isolated_capture_recording" : "isolated_ready_preview",
            top3: [],
            segmentation: lastClassifiedResult?.mode === "isolated" ? lastClassifiedResult.segmentation : null,
            diagnostics: {
              windowFrames: isoFrames.length,
              totalBufferedFrames: isoFrames.length,
              totalDurationMs: durMs,
              validLeftHandFrames: isoFrames.filter((f) => f.left_hand_valid).length,
              validRightHandFrames: isoFrames.filter((f) => f.right_hand_valid).length,
              validShoulderFrames: isoFrames.filter((f) => f.pose_valid).length,
              leftPoseWristFrames: isoFrames.filter((f) => f.association?.left_method === "bipartite" || f.association?.left_method === "single_wrist_proximity").length,
              leftFallbackFrames: isoFrames.filter((f) => f.association?.left_method === "handedness_fallback").length,
              rightPoseWristFrames: isoFrames.filter((f) => f.association?.right_method === "bipartite" || f.association?.right_method === "single_wrist_proximity").length,
              rightFallbackFrames: isoFrames.filter((f) => f.association?.right_method === "handedness_fallback").length,
              validElbows: {
                leftLatest: frame.joint_valid?.[5] === 1,
                rightLatest: frame.joint_valid?.[6] === 1,
                leftFrames: isoFrames.filter((f) => f.joint_valid?.[5] === 1).length,
                rightFrames: isoFrames.filter((f) => f.joint_valid?.[6] === 1).length,
              },
              latestAssociation: assoc || null,
            },
          },
          { lastClassified: lastClassifiedResult, liveAssociation: assoc || null },
        );
      }
    } else {
      recognizer.pushFrame(frame, detectTs, w, h);
      if (rawNow - lastInferAt >= 180) {
        lastInferAt = rawNow;
        renderResult(recognizer.evaluate(rawNow), assoc || null);
      }
    }
  }
  rafId = requestAnimationFrame(loop);
}

startBtn.addEventListener("click", async () => {
  try {
    startBtn.disabled = true;
    if (!recognizer) await loadModelAssets();

    if (!navigator.mediaDevices?.getUserMedia) {
      throw new Error("Browser getUserMedia API unavailable in this context.");
    }
    mediaStream = await navigator.mediaDevices.getUserMedia({ video: { width: 640, height: 480 } });
    videoEl.srcObject = mediaStream;
    await videoEl.play();

    if (!poseLandmarker || !handLandmarker) {
      setPill(pillModel, "Loading MediaPipe Tasks...", "warn");
      const vision = await FilesetResolver.forVisionTasks(WASM_BASE);
      const poseMin = Number(contract.thresholds.pose_visibility_min);
      const handMin = Number(contract.thresholds.hand_confidence_min);
      lastMediapipeConfig = {
        pose_visibility_min: poseMin,
        minPoseDetectionConfidence: poseMin,
        minPosePresenceConfidence: poseMin,
        minPoseTrackingConfidence: poseMin,
        hand_confidence_min: handMin,
        minHandDetectionConfidence: handMin,
        minHandPresenceConfidence: handMin,
        minHandTrackingConfidence: handMin,
        delegate: "GPU",
        runningMode: "VIDEO",
      };
      poseLandmarker = await PoseLandmarker.createFromOptions(vision, {
        baseOptions: { modelAssetPath: POSE_URL, delegate: "GPU" },
        runningMode: "VIDEO",
        numPoses: 1,
        minPoseDetectionConfidence: poseMin,
        minPosePresenceConfidence: poseMin,
        minTrackingConfidence: poseMin,
      });
      handLandmarker = await HandLandmarker.createFromOptions(vision, {
        baseOptions: { modelAssetPath: HAND_URL, delegate: "GPU" },
        runningMode: "VIDEO",
        numHands: 2,
        minHandDetectionConfidence: handMin,
        minHandPresenceConfidence: handMin,
        minTrackingConfidence: handMin,
      });
    }

    setPill(pillModel, `Ready: ${loadedManifest.words} signs (BiLSTM v2)`, "ok");
    stopBtn.disabled = false;
    resetDisplayAndBuffers(
      captureMode === "isolated"
        ? "Click 'Start Sign Capture' to record one sign."
        : "Continuous listening...",
    );
    rafId = requestAnimationFrame(loop);
  } catch (err) {
    const name = err?.name || "";
    const msg =
      name === "NotAllowedError"
        ? "Camera permission denied. Allow camera access and click Start Camera."
        : name === "NotFoundError"
          ? "No webcam found on this device."
          : err.message;
    setPill(statusBadge, "CAMERA ERROR", "bad");
    predLabel.textContent = msg;
    startBtn.disabled = false;
  }
});

stopBtn.addEventListener("click", () => {
  if (rafId) cancelAnimationFrame(rafId);
  rafId = null;
  if (mediaStream) {
    for (const track of mediaStream.getTracks()) track.stop();
    mediaStream = null;
  }
  videoEl.srcObject = null;
  ctx.clearRect(0, 0, canvasEl.width, canvasEl.height);
  stopBtn.disabled = true;
  startBtn.disabled = false;
  resetDisplayAndBuffers("Camera stopped.");
  setPill(statusBadge, "STOPPED", "");
});

loadModelAssets().catch((err) => {
  setPill(pillModel, `Error: ${err.message}`, "bad");
});
