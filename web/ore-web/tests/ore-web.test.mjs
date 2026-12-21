import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');

test('WGSL compute shaders define valid log_mel_filterbank and matvec_q4_0 kernels', () => {
  const wgslPath = path.join(rootDir, 'src', 'shaders.wgsl');
  const source = fs.readFileSync(wgslPath, 'utf8');

  assert.match(source, /@compute\s+@workgroup_size\(\s*64\s*\)\s+fn\s+log_mel_filterbank\b/);
  assert.match(source, /@compute\s+@workgroup_size\(\s*64\s*\)\s+fn\s+matvec_q4_0\b/);
  assert.match(source, /@group\(0\)\s+@binding\(0\)/);
  assert.match(source, /var<storage,\s*read>/);
  assert.match(source, /var<storage,\s*read_write>/);

  // Balanced braces and parentheses check
  let braces = 0;
  let parens = 0;
  for (const ch of source) {
    if (ch === '{') braces++;
    if (ch === '}') braces--;
    if (ch === '(') parens++;
    if (ch === ')') parens--;
    assert.ok(braces >= 0, 'unmatched closing brace in shaders.wgsl');
    assert.ok(parens >= 0, 'unmatched closing paren in shaders.wgsl');
  }
  assert.equal(braces, 0, 'unclosed brace in shaders.wgsl');
  assert.equal(parens, 0, 'unclosed paren in shaders.wgsl');
});

test('PreRollRingBuffer enforces exact 400 ms @ 16 kHz wraparound, downsampling, and RMS', async () => {
  const {
    ENGINE_SAMPLE_RATE,
    PRE_ROLL_MS,
    PRE_ROLL_SAMPLES,
    PreRollRingBuffer,
    downsampleLinear,
    computeRms,
  } = await import(path.join(rootDir, 'src', 'audio-worklet.js'));

  assert.equal(ENGINE_SAMPLE_RATE, 16000);
  assert.equal(PRE_ROLL_MS, 400);
  assert.equal(PRE_ROLL_SAMPLES, 6400);

  const ring = new PreRollRingBuffer(PRE_ROLL_SAMPLES);
  assert.equal(ring.length, 0);

  // Push 8000 monotonically increasing samples; ring must retain the last 6400 in FIFO order.
  const input = new Float32Array(8000);
  for (let i = 0; i < input.length; i++) input[i] = i;
  ring.push(input.subarray(0, 3000));
  ring.push(input.subarray(3000, 8000));

  assert.equal(ring.length, 6400);
  const drained = ring.snapshot();
  assert.equal(drained.length, 6400);
  assert.equal(drained[0], 1600);
  assert.equal(drained[6399], 7999);

  // Downsample 48 kHz -> 16 kHz (3:1 ratio)
  const tone48k = new Float32Array(4800);
  for (let i = 0; i < tone48k.length; i++) {
    tone48k[i] = Math.sin((2 * Math.PI * 440 * i) / 48000) * 0.5;
  }
  const down16k = downsampleLinear(tone48k, 48000, 16000);
  assert.equal(down16k.length, 1600);
  const rms = computeRms(down16k);
  assert.ok(rms > 0.30 && rms < 0.40, `expected sine RMS ~0.353, got ${rms}`);

  ring.clear();
  assert.equal(ring.length, 0);
});

test('Q4_0 dequantization, matvec, log-mel math, GGUF parser, and fallback session work offline', async () => {
  const {
    Q4_BLOCK_SIZE,
    dequantizeQ4Block,
    matvecQ4Cpu,
    computeLogMelCpu,
    parseGgufHeader,
    OreWebSession,
  } = await import(path.join(rootDir, 'src', 'wasm-bridge.js'));

  assert.equal(Q4_BLOCK_SIZE, 32);

  // 16 packed bytes = 32 nibbles: low=10 (+2), high=6 (-2) with scale 0.5 => +1.0, -1.0 alternating
  const packed = new Uint8Array(16).fill((6 << 4) | 10);
  const deq = dequantizeQ4Block(packed, 0.5);
  assert.equal(deq.length, 32);
  for (let i = 0; i < 16; i++) {
    assert.ok(Math.abs(deq[i * 2] - 1.0) < 1e-6);
    assert.ok(Math.abs(deq[i * 2 + 1] - -1.0) < 1e-6);
  }

  // Matvec: 2 rows x 32 cols
  // Row 0: all +1.0 (packed 0xAA -> low=10 (+2), high=10 (+2), scale=0.5)
  // Row 1: alternating +1.0, -1.0 (packed 0x6A, scale=0.5)
  const packedMatrix = new Uint8Array(32);
  packedMatrix.fill(0xaa, 0, 16);
  packedMatrix.fill(0x6a, 16, 32);
  const scales = new Float32Array([0.5, 0.5]);
  const x = new Float32Array(32).fill(1.0);
  const y = matvecQ4Cpu(packedMatrix, scales, x, 2, 32);
  assert.equal(y.length, 2);
  assert.ok(Math.abs(y[0] - 32.0) < 1e-5, `expected 32, got ${y[0]}`);
  assert.ok(Math.abs(y[1] - 0.0) < 1e-5, `expected 0, got ${y[1]}`);

  // Log-mel filterbank check: 1 frame, 4 bins, 2 mel bands
  const power = new Float32Array([2.0, 4.0, 0.0, 1.0]);
  const fb = new Float32Array([
    0.5, 0.5, 0.0, 0.0, // mel 0 = 3.0
    0.0, 0.0, 0.5, 1.0, // mel 1 = 1.0
  ]);
  const mel = computeLogMelCpu(power, fb, 1, 4, 2);
  assert.equal(mel.length, 2);
  assert.ok(Math.abs(mel[0] - Math.log(3.0)) < 1e-5);
  assert.ok(Math.abs(mel[1] - Math.log(1.0)) < 1e-5);

  // GGUF header parser: valid magic "GGUF", v3, 42 tensors, 12 kv pairs
  const ggufBuf = new ArrayBuffer(24);
  const view = new DataView(ggufBuf);
  view.setUint32(0, 0x46554747, true); // "GGUF"
  view.setUint32(4, 3, true);
  view.setBigUint64(8, 42n, true);
  view.setBigUint64(16, 12n, true);
  const info = parseGgufHeader(ggufBuf);
  assert.equal(info.valid, true);
  assert.equal(info.version, 3);
  assert.equal(info.tensorCount, 42);
  assert.equal(info.metadataKvCount, 12);

  // Invalid magic rejected cleanly
  const badBuf = new ArrayBuffer(24);
  assert.equal(parseGgufHeader(badBuf).valid, false);

  // Session graceful CPU fallback when no WebGPU / GGUF loaded
  const session = new OreWebSession();
  const init = await session.init();
  assert.equal(init.backend, 'cpu-wasm-fallback');
  const synth = new Float32Array(16000);
  for (let i = 0; i < synth.length; i++) {
    synth[i] = Math.sin((2 * Math.PI * 300 * i) / 16000) * 0.25;
  }
  const result = await session.transcribe(synth);
  assert.ok(result.melFrames > 0);
  assert.equal(result.sampleRate, 16000);
  assert.ok(result.transcript.length > 0);
});

test('Manifest V3 extension and ore-web assets guarantee zero network permissions and zero network calls', () => {
  const manifestPath = path.join(rootDir, 'extension', 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));

  assert.equal(manifest.manifest_version, 3);
  assert.equal(manifest.host_permissions, undefined, 'extension must declare zero host_permissions');
  assert.equal(
    manifest.optional_host_permissions,
    undefined,
    'extension must declare zero optional_host_permissions'
  );
  const perms = manifest.permissions ?? [];
  for (const forbidden of ['webRequest', 'cookies', 'proxy', 'downloads', 'tabs', '<all_urls>']) {
    assert.ok(!perms.includes(forbidden), `forbidden permission found: ${forbidden}`);
  }
  const csp = manifest.content_security_policy?.extension_pages ?? '';
  assert.match(csp, /connect-src\s+'none'/);

  // Extension popup must be self-contained inside extension/ (no ../ imports).
  const popupJs = fs.readFileSync(path.join(rootDir, 'extension', 'popup.js'), 'utf8');
  assert.equal(/\.\.\//.test(popupJs), false, 'extension/popup.js must not import outside extension/');

  // Audit all web/ore-web source files for forbidden network primitives or external URLs.
  const filesToAudit = [
    path.join(rootDir, 'index.html'),
    path.join(rootDir, 'src', 'ore-web.js'),
    path.join(rootDir, 'src', 'audio-worklet.js'),
    path.join(rootDir, 'src', 'wasm-bridge.js'),
    path.join(rootDir, 'extension', 'manifest.json'),
    path.join(rootDir, 'extension', 'popup.html'),
    path.join(rootDir, 'extension', 'popup.js'),
  ];
  const forbidden = /\b(fetch\s*\(|XMLHttpRequest|WebSocket|EventSource|RTCPeerConnection|sendBeacon|https?:\/\/)/;
  for (const file of filesToAudit) {
    const text = fs.readFileSync(file, 'utf8');
    const stripped = text.replace(/xmlns="http:\/\/www\.w3\.org\/2000\/svg"/g, '');
    assert.equal(
      forbidden.test(stripped),
      false,
      `network API or external URL found in ${path.relative(rootDir, file)}`
    );
  }
});
