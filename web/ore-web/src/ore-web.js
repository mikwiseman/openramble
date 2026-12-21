// OpenRamble ORE-Web — Bauspiel Offline Browser UI Controller (Zero Network)

import { ENGINE_SAMPLE_RATE, PRE_ROLL_SAMPLES, PreRollRingBuffer, computeRms } from './audio-worklet.js';
import { OreWebSession } from './wasm-bridge.js';

const session = new OreWebSession();
let audioCtx = null;
let mediaStream = null;
let workletNode = null;
let recording = false;
let chunks = [];

const $ = (id) => document.getElementById(id);

function setStatus(badgeText, modeClass) {
  const badge = $('backend-badge');
  if (!badge) return;
  badge.textContent = badgeText;
  badge.dataset.mode = modeClass;
}

function updateMeter(rms, preRollCount) {
  const bars = document.querySelectorAll('.meter-block');
  const level = Math.min(1, rms * 6.5);
  bars.forEach((bar, index) => {
    const threshold = (index + 1) / bars.length;
    const active = level >= threshold * 0.65;
    bar.dataset.active = active ? 'true' : 'false';
    const scale = active ? Math.min(1, 0.35 + level * 0.9) : 0.18;
    bar.style.transform = `scaleY(${scale.toFixed(2)})`;
  });
  const pre = $('preroll-readout');
  if (pre) {
    const ms = Math.round((preRollCount / ENGINE_SAMPLE_RATE) * 1000);
    pre.textContent = `${ms} / 400 ms pre-roll`;
  }
}

function renderResult(result) {
  const output = $('transcript-output');
  if (output) output.value = result.transcript;
  const metrics = $('pipeline-metrics');
  if (metrics) {
    metrics.textContent = `${result.backend} · ${result.durationSec.toFixed(2)}s · ${result.melFrames} mel frames · ${result.elapsedMs.toFixed(1)} ms`;
  }
}

function concatChunks(list) {
  const total = list.reduce((acc, arr) => acc + arr.length, 0);
  const out = new Float32Array(total);
  let offset = 0;
  for (const arr of list) {
    out.set(arr, offset);
    offset += arr.length;
  }
  return out;
}

async function handleModelFile(file) {
  const label = $('model-status');
  if (!file) return;
  try {
    const buf = await file.arrayBuffer();
    const info = session.loadGguf(file.name, buf);
    const mb = (info.byteLength / (1024 * 1024)).toFixed(1);
    if (label) {
      label.textContent = `${file.name} · GGUF v${info.version} · ${info.tensorCount} tensors · ${mb} MB (local RAM)`;
    }
  } catch (err) {
    if (label) label.textContent = `Could not load ${file.name}: ${err.message}`;
  }
}

async function toggleMicrophone() {
  const btn = $('record-btn');
  if (recording) {
    recording = false;
    if (btn) btn.textContent = 'Start Capture';
    if (workletNode) workletNode.port.postMessage({ type: 'stop' });
    const pcm = concatChunks(chunks);
    chunks = [];
    if (pcm.length > 0) {
      const result = await session.transcribe(pcm);
      renderResult(result);
    }
    return;
  }

  try {
    if (!audioCtx) {
      mediaStream = await navigator.mediaDevices.getUserMedia({ audio: true });
      audioCtx = new AudioContext();
      await audioCtx.audioWorklet.addModule('./src/audio-worklet.js');
      const source = audioCtx.createMediaStreamSource(mediaStream);
      workletNode = new AudioWorkletNode(audioCtx, 'ore-capture-processor');
      workletNode.port.onmessage = (event) => {
        const msg = event.data;
        if (msg.type === 'preroll' || msg.type === 'audio') {
          chunks.push(msg.samples);
          updateMeter(msg.rms ?? computeRms(msg.samples), msg.preRollSamples ?? PRE_ROLL_SAMPLES);
        } else if (msg.type === 'level') {
          updateMeter(msg.rms, msg.preRollSamples);
        }
      };
      source.connect(workletNode);
    }
    if (audioCtx.state === 'suspended') await audioCtx.resume();
    chunks = [];
    recording = true;
    workletNode.port.postMessage({ type: 'start' });
    if (btn) btn.textContent = 'Stop & Transcribe';
  } catch (err) {
    const metrics = $('pipeline-metrics');
    if (metrics) {
      metrics.textContent = `Microphone unavailable (${err.message}). Use "Run Synthetic Self-Test" to verify the offline pipeline.`;
    }
  }
}

async function runSyntheticSelfTest() {
  // Generate 1.2s of modulated synthetic audio, push through PreRollRingBuffer, and run pipeline.
  const totalSamples = Math.floor(ENGINE_SAMPLE_RATE * 1.2);
  const synth = new Float32Array(totalSamples);
  for (let i = 0; i < totalSamples; i++) {
    const t = i / ENGINE_SAMPLE_RATE;
    synth[i] = 0.28 * Math.sin(2 * Math.PI * 330 * t) * (0.6 + 0.4 * Math.sin(2 * Math.PI * 2.5 * t));
  }
  const ring = new PreRollRingBuffer(PRE_ROLL_SAMPLES);
  ring.push(synth.subarray(0, PRE_ROLL_SAMPLES));
  updateMeter(computeRms(synth), ring.length);
  const result = await session.transcribe(synth);
  renderResult(result);
}

async function boot() {
  const init = await session.init();
  setStatus(
    init.backend === 'webgpu' ? 'WebGPU Active (WGSL)' : 'CPU / WASM Fallback',
    init.backend
  );

  const dropzone = $('model-dropzone');
  const fileInput = $('model-file-input');
  if (dropzone && fileInput) {
    dropzone.addEventListener('click', () => fileInput.click());
    fileInput.addEventListener('change', (e) => handleModelFile(e.target.files?.[0]));
    dropzone.addEventListener('dragover', (e) => {
      e.preventDefault();
      dropzone.dataset.drag = 'true';
    });
    dropzone.addEventListener('dragleave', () => {
      dropzone.dataset.drag = 'false';
    });
    dropzone.addEventListener('drop', (e) => {
      e.preventDefault();
      dropzone.dataset.drag = 'false';
      handleModelFile(e.dataTransfer?.files?.[0]);
    });
  }

  $('record-btn')?.addEventListener('click', toggleMicrophone);
  $('selftest-btn')?.addEventListener('click', runSyntheticSelfTest);
  $('copy-btn')?.addEventListener('click', async () => {
    const text = $('transcript-output')?.value || '';
    if (text && navigator.clipboard) {
      await navigator.clipboard.writeText(text);
    }
  });
}

if (typeof document !== 'undefined') {
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
}
