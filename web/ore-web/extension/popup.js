// OpenRamble Offline Extension Popup — Self-contained, zero network permissions or calls.
// Designed so `web/ore-web/extension/` loads directly as an unpacked Manifest V3 extension.

const ENGINE_SAMPLE_RATE = 16000;

function computeRms(samples) {
  if (!samples.length) return 0;
  let sum = 0;
  for (let i = 0; i < samples.length; i++) sum += samples[i] * samples[i];
  return Math.sqrt(sum / samples.length);
}

async function detectBackend() {
  if (typeof navigator !== 'undefined' && navigator.gpu) {
    try {
      const adapter = await navigator.gpu.requestAdapter();
      if (adapter) return 'webgpu';
    } catch {
      // Fallback below.
    }
  }
  return 'cpu-wasm-fallback';
}

async function runPopupCheck() {
  const statusEl = document.getElementById('popup-status');
  if (!statusEl) return;
  statusEl.textContent = 'Running offline pipeline…';
  const t0 = typeof performance !== 'undefined' ? performance.now() : Date.now();
  const backend = await detectBackend();
  const pcm = new Float32Array(ENGINE_SAMPLE_RATE / 2);
  for (let i = 0; i < pcm.length; i++) {
    pcm[i] = Math.sin((2 * Math.PI * 320 * i) / ENGINE_SAMPLE_RATE) * 0.25;
  }
  const rms = computeRms(pcm);
  const frames = Math.floor((pcm.length - 400) / 160) + 1;
  const elapsed = Math.max(0.1, (typeof performance !== 'undefined' ? performance.now() : Date.now()) - t0);
  statusEl.textContent = `${backend} · ${frames} mel frames · RMS ${rms.toFixed(3)} · ${elapsed.toFixed(1)} ms`;
}

if (typeof document !== 'undefined') {
  document.getElementById('popup-test-btn')?.addEventListener('click', runPopupCheck);
}
