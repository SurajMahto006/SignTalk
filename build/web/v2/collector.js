/**
 * SignTalk v2 Browser Isolated-Sign & IDLE Collector.
 * Preserves monotonic timestamps_ms, explicit 27-joint validity masks,
 * positive-sign vs IDLE hand safeguards, and pre-T=32 boundary trimming.
 */
import {
  FilesetResolver,
  HandLandmarker,
  PoseLandmarker,
} from "https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14";
import { preprocessClip } from "./preprocess.js";
import { segmentIsolatedSign } from "./segmentation.js";
import { extractDualTasksFrame } from "./tasks_extractor.js";

const WASM_BASE = "https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14/wasm";
const POSE_URL =
  "https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task";
const HAND_URL =
  "https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task";

const PROVISIONAL_LABELS = [
  "48.Hello", "55.Thankyou", "51.GoodMorning", "52.Goodafternoon", "53.Goodevening",
  "54.Goodnight", "49.Howareyou", "56.Pleased", "40.I", "41.you", "45.we", "42.he",
  "43.she", "47.they", "81.Friend", "61.Father", "60.Mother", "77.Boy", "65.Woman",
  "3.happy", "99.healthy", "98.sick", "94.good", "2.quiet", "1.loud", "19.House",
  "30.Hospital", "25.Office", "27.Park", "11.Car", "IDLE",
];

const videoEl = document.getElementById("webcam");
const canvasEl = document.getElementById("overlay");
const ctx = canvasEl.getContext("2d");
const logEl = document.getElementById("logOut");

const labelSelect = document.getElementById("labelSelect");
const idleTagLabel = document.getElementById("idleTagLabel");
const idleSubtag = document.getElementById("idleSubtag");
const sessionInput = document.getElementById("sessionId");
const signerInput = document.getElementById("signerId");
const mirrorPreviewCheck = document.getElementById("mirrorPreviewCheck");
const mirroredCheck = document.getElementById("mirroredCheck");
const captureSecondsInput = document.getElementById("captureSeconds");

const startCamBtn = document.getElementById("startCamBtn");
const recordBtn = document.getElementById("recordBtn");
const stopBtn = document.getElementById("stopBtn");
const autoSegBtn = document.getElementById("autoSegBtn");
const saveClipBtn = document.getElementById("saveClipBtn");
const exportJsonlBtn = document.getElementById("exportJsonlBtn");

const startSlider = document.getElementById("startSlider");
const endSlider = document.getElementById("endSlider");
const startVal = document.getElementById("startVal");
const endVal = document.getElementById("endVal");

const pillDetector = document.getElementById("pillDetector");
const pillPose = document.getElementById("pillPose");
const pillLH = document.getElementById("pillLH");
const pillRH = document.getElementById("pillRH");
const pillQueue = document.getElementById("pillQueue");

let contract = null;
let poseLandmarker = null;
let handLandmarker = null;
let lastVideoTime = -1;
let lastDetectTs = 0;
let recording = false;
let stopTimer = null;
let currentCapture = null;
let currentClipCandidate = null;
const savedClips = [];
const savedManifest = [];

// Expose state cleanly for automated validation checks without changing behavior.
window.__signtalkCollector = {
  getSavedBundle: () => ({
    manifest_jsonl: savedManifest.map((r) => JSON.stringify(r)).join("\n") + (savedManifest.length ? "\n" : ""),
    clips: savedClips,
  }),
};

sessionInput.value = new Date().toISOString().slice(0, 10) + "_session1";
for (const lbl of PROVISIONAL_LABELS) {
  const opt = document.createElement("option");
  opt.value = lbl;
  opt.textContent = lbl === "IDLE" ? "IDLE / No Sign (negative class)" : `${lbl} [provisional]`;
  labelSelect.appendChild(opt);
}

function applyPreviewMirror() {
  const tx = mirrorPreviewCheck.checked ? "scaleX(-1)" : "none";
  videoEl.style.transform = tx;
  canvasEl.style.transform = tx;
}
applyPreviewMirror();
mirrorPreviewCheck.addEventListener("change", applyPreviewMirror);

labelSelect.addEventListener("change", () => {
  const isIdle = labelSelect.value === "IDLE";
  idleTagLabel.style.display = isIdle ? "block" : "none";
  idleSubtag.style.display = isIdle ? "block" : "none";
});

function log(msg) {
  logEl.textContent = `${msg}\n${logEl.textContent}`.slice(0, 5000);
}

function setPill(el, text, ok = null) {
  el.textContent = text;
  el.classList.remove("ok", "bad");
  if (ok === true) el.classList.add("ok");
  if (ok === false) el.classList.add("bad");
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

function detectionLoop() {
  if (poseLandmarker && handLandmarker && videoEl.readyState >= 2) {
    if (videoEl.currentTime !== lastVideoTime) {
      lastVideoTime = videoEl.currentTime;
      const rawNowMs = Math.round(performance.now());
      const detectTs = rawNowMs > lastDetectTs ? rawNowMs : lastDetectTs + 1;
      lastDetectTs = detectTs;

      const poseRes = poseLandmarker.detectForVideo(videoEl, detectTs);
      const handRes = handLandmarker.detectForVideo(videoEl, detectTs);
      const poseLms = poseRes?.landmarks?.[0] || [];
      const w = videoEl.videoWidth || 640;
      const h = videoEl.videoHeight || 480;
      const frame = extractDualTasksFrame(poseLms, handRes, w, h, contract, {
        inputPixelsMirrored: mirroredCheck.checked,
      });

      drawSkeleton(frame, w, h);
      setPill(pillPose, `Shoulders: ${frame.pose_valid ? "VALID" : "MISSING"}`, frame.pose_valid);
      setPill(pillLH, `L-Hand: ${frame.left_hand_valid ? "TRACKED" : "NONE"}`, frame.left_hand_valid);
      setPill(pillRH, `R-Hand: ${frame.right_hand_valid ? "TRACKED" : "NONE"}`, frame.right_hand_valid);

      if (recording && currentCapture) {
        const lastTs = currentCapture.timestamps_ms[currentCapture.timestamps_ms.length - 1];
        const tsMs = lastTs !== undefined && detectTs <= lastTs ? lastTs + 1 : detectTs;
        currentCapture.frame_width = w;
        currentCapture.frame_height = h;
        currentCapture.timestamps_ms.push(tsMs);
        currentCapture.frames.push(frame);
      }
    }
  }
  requestAnimationFrame(detectionLoop);
}

function updateSegmentPreview(scrubFrameIdx = null) {
  if (!currentClipCandidate) return;
  const sIdx = Number(startSlider.value);
  const eIdx = Math.max(sIdx, Number(endSlider.value));
  endSlider.value = String(eIdx);
  startVal.textContent = String(sIdx);
  endVal.textContent = String(eIdx);

  if (scrubFrameIdx !== null && currentClipCandidate.frames[scrubFrameIdx]) {
    drawSkeleton(
      currentClipCandidate.frames[scrubFrameIdx],
      currentClipCandidate.frame_width,
      currentClipCandidate.frame_height,
    );
  }

  currentClipCandidate.segmentation = {
    start_idx: sIdx,
    end_idx: eIdx,
    start_ms: currentClipCandidate.timestamps_ms[sIdx],
    end_ms: currentClipCandidate.timestamps_ms[eIdx],
    method: "manual_trim",
  };

  const pre = preprocessClip(currentClipCandidate, contract, {
    autoSegment: false,
    respectExistingSegmentation: true,
    enforceMinSegment: true,
  });
  saveClipBtn.disabled = !pre.valid;
  if (pre.valid) {
    const dur = (currentClipCandidate.segmentation.end_ms - currentClipCandidate.segmentation.start_ms).toFixed(0);
    log(
      `Segment [${sIdx}..${eIdx}] (${dur} ms) VALID: tensor=(${pre.shape.join("x")}), ` +
        `shoulders=${pre.valid_shoulder_frames}, hand_frames=${pre.valid_hand_frames}`,
    );
  } else {
    log(`Segment [${sIdx}..${eIdx}] BLOCKED (${pre.reason}): cannot queue as '${currentClipCandidate.label}'.`);
  }
}

startCamBtn.addEventListener("click", async () => {
  try {
    startCamBtn.disabled = true;
    const resp = await fetch("./contract.json");
    contract = await resp.json();

    const stream = await navigator.mediaDevices.getUserMedia({ video: { width: 640, height: 480 } });
    videoEl.srcObject = stream;
    await videoEl.play();

    const vision = await FilesetResolver.forVisionTasks(WASM_BASE);
    poseLandmarker = await PoseLandmarker.createFromOptions(vision, {
      baseOptions: { modelAssetPath: POSE_URL, delegate: "GPU" },
      runningMode: "VIDEO",
      numPoses: 1,
    });
    handLandmarker = await HandLandmarker.createFromOptions(vision, {
      baseOptions: { modelAssetPath: HAND_URL, delegate: "GPU" },
      runningMode: "VIDEO",
      numHands: 2,
    });

    setPill(pillDetector, "Tasks: Loaded (dual Pose+Hand)", true);
    recordBtn.disabled = false;
    log("Loaded MediaPipe PoseLandmarker + HandLandmarker and v2 contract.");
    requestAnimationFrame(detectionLoop);
  } catch (err) {
    log(`Init error: ${err.message}`);
    startCamBtn.disabled = false;
  }
});

function finishCapture() {
  if (!recording) return;
  recording = false;
  if (stopTimer) clearTimeout(stopTimer);
  recordBtn.disabled = false;
  stopBtn.disabled = true;

  if (!currentCapture || currentCapture.frames.length === 0) {
    log("Captured 0 frames; retry.");
    return;
  }

  currentClipCandidate = currentCapture;
  const maxIdx = currentClipCandidate.frames.length - 1;
  startSlider.max = String(maxIdx);
  endSlider.max = String(maxIdx);
  startSlider.disabled = false;
  endSlider.disabled = false;
  autoSegBtn.disabled = false;

  const autoSeg = segmentIsolatedSign(currentClipCandidate, contract);
  currentClipCandidate.segmentation = autoSeg;
  startSlider.value = String(autoSeg.start_idx);
  endSlider.value = String(autoSeg.end_idx);
  updateSegmentPreview(autoSeg.start_idx);
}

recordBtn.addEventListener("click", () => {
  const sec = Math.max(1.0, Number(captureSecondsInput.value) || 2.8);
  const label = labelSelect.value;
  currentCapture = {
    schema_version: contract.contract_version,
    extractor_backend: "mediapipe_tasks_dual_v1",
    label,
    signer_id: signerInput.value.trim() || "signer_01",
    session_id: sessionInput.value.trim() || "session1",
    mirrored: mirroredCheck.checked,
    preview_mirrored: mirrorPreviewCheck.checked,
    frame_width: videoEl.videoWidth || 640,
    frame_height: videoEl.videoHeight || 480,
    timestamps_ms: [],
    frames: [],
  };
  if (label === "IDLE") {
    currentCapture.idle_subtag = idleSubtag.value;
  }
  recording = true;
  recordBtn.disabled = true;
  stopBtn.disabled = false;
  log(`Capturing isolated '${label}' for ${sec.toFixed(1)}s...`);
  stopTimer = setTimeout(finishCapture, sec * 1000);
});

stopBtn.addEventListener("click", finishCapture);
startSlider.addEventListener("input", () => updateSegmentPreview(Number(startSlider.value)));
endSlider.addEventListener("input", () => updateSegmentPreview(Number(endSlider.value)));
autoSegBtn.addEventListener("click", () => {
  if (!currentClipCandidate) return;
  const autoSeg = segmentIsolatedSign(currentClipCandidate, contract);
  startSlider.value = String(autoSeg.start_idx);
  endSlider.value = String(autoSeg.end_idx);
  updateSegmentPreview(autoSeg.start_idx);
});

saveClipBtn.addEventListener("click", () => {
  if (!currentClipCandidate) return;
  const idx = savedClips.length + 1;
  const isIdle = currentClipCandidate.label === "IDLE";
  const clipId = `${isIdle ? "idle_recorded" : "webcam_recorded"}:${currentClipCandidate.signer_id}:${currentClipCandidate.session_id}:${currentClipCandidate.label}:clip_${String(idx).padStart(4, "0")}`;
  const clipFile = `${clipId.replace(/[:]/g, "_")}.json`;

  savedClips.push({ filename: clipFile, payload: currentClipCandidate });
  const rec = {
    clip_id: clipId,
    label: currentClipCandidate.label,
    label_validated: isIdle,
    source: isIdle ? "idle_recorded" : "webcam_recorded",
    signer_id: currentClipCandidate.signer_id,
    session_id: currentClipCandidate.session_id,
    extractor_backend: "mediapipe_tasks_dual_v1",
    split_eligibility: "trainable_signer_split",
    num_frames: currentClipCandidate.frames.length,
    segmentation: currentClipCandidate.segmentation,
    landmark_file: `clips/${clipFile}`,
  };
  if (isIdle) rec.idle_subtag = currentClipCandidate.idle_subtag;
  savedManifest.push(rec);

  setPill(pillQueue, `Queued clips: ${savedClips.length}`, true);
  exportJsonlBtn.disabled = false;
  saveClipBtn.disabled = true;
  log(`Queued ${clipId} (${currentClipCandidate.frames.length} raw frames).`);
});

exportJsonlBtn.addEventListener("click", () => {
  const jsonl = savedManifest.map((r) => JSON.stringify(r)).join("\n") + "\n";
  const bundle = { manifest_jsonl: jsonl, clips: savedClips };
  const blob = new Blob([JSON.stringify(bundle, null, 2)], { type: "application/json" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = `signtalk_v2_${signerInput.value.trim() || "signer"}_${Date.now()}.bundle.json`;
  a.click();
  URL.revokeObjectURL(url);
  log(`Downloaded bundle with ${savedClips.length} clips + JSONL manifest.`);
});
