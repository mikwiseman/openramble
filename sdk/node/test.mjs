// sdk/node/test.mjs - Integration tests for Node.js libore wrapper against libore.
import assert from "node:assert/strict";
import {
  ORE_VOCAB_TIER_CONTEXT,
  ORE_VOCAB_TIER_USER,
  OrePreRoll,
  OreTrie,
  backendCaps,
  cleanFrame,
  oreVersion,
  shutdownBridge,
  whisperLift,
} from "./index.mjs";

async function run() {
  try {
    // 1. Version & backend capability probe
    const ver = await oreVersion();
    assert.match(ver, /^\d+\.\d+\.\d+/, `unexpected version: ${ver}`);

    const caps = await backendCaps();
    assert.ok(caps.cpu_cores >= 1, `expected cpu_cores >= 1, got ${caps.cpu_cores}`);
    assert.ok(caps.cpu_kernels.length > 0, "cpu_kernels should be non-empty");
    assert.ok(caps.active_backend.length > 0, "active_backend should be non-empty");

    // 2. Lock-free pre-roll ring buffer
    const rb = await OrePreRoll.open({ durationMs: 400, sampleRate: 16000 });
    const stats0 = await rb.stats();
    assert.equal(stats0.capacity, 6400);
    assert.equal(stats0.available, 0);

    const seq = Array.from({ length: 7000 }, (_, i) => i + 1);
    await rb.push(seq);
    const snap = await rb.snapshot();
    assert.equal(snap.length, 6400);
    assert.equal(snap[0], 601);
    assert.equal(snap[snap.length - 1], 7000);
    await rb.close();

    // 3. DSP whisper lift + high-pass rumble cleaner
    const whisper = Array.from({ length: 3200 }, (_, i) => 0.01 * Math.sin((2 * Math.PI * 300 * i) / 16000));
    const lifted = await whisperLift(whisper);
    assert.ok(lifted.gain > 2.5, `expected whisper gain > 2.5, got ${lifted.gain}`);
    assert.ok(Math.max(...lifted.samples.map((v) => Math.abs(v))) < 1.0, "soft tanh limiter should stay < 1.0");

    const rumble = Array.from({ length: 4800 }, (_, i) => 0.4 * Math.sin((2 * Math.PI * 25 * i) / 16000));
    const cleaned = await cleanFrame(rumble);
    assert.equal(cleaned.clicksSuppressed, 0);
    const rms = (arr) => Math.sqrt(arr.reduce((s, v) => s + v * v, 0) / arr.length);
    assert.ok(rms(cleaned.samples.slice(1600)) < rms(rumble.slice(1600)) * 0.25, "25 Hz rumble not attenuated");

    // 4. O(1) prefix-trie biasing with priority tiers
    const trie = await OreTrie.create({ initialCapacity: 64 });
    await trie.insert([10, 20, 30], { tier: ORE_VOCAB_TIER_CONTEXT, firstScale: 0.7, stepScale: 0.7 });
    await trie.insert([10, 20, 31], { tier: ORE_VOCAB_TIER_USER, firstScale: 1.0, stepScale: 1.0 });
    await trie.finalize();
    const tStats = await trie.stats();
    assert.equal(tStats.termCount, 2);

    const s1 = await trie.next(0, 10);
    const s2 = await trie.next(s1.next_state, 20);
    const sUser = await trie.next(s2.next_state, 31);
    const sCtx = await trie.next(s2.next_state, 30);
    assert.equal(sUser.is_end, true);
    assert.equal(sCtx.is_end, true);
    assert.ok(sUser.delta > sCtx.delta, "USER tier should outrank CONTEXT tier");
    await trie.close();

    console.log(`sdk/node/test.mjs: ALL TESTS PASSED (libore ${ver}, backend ${caps.active_backend})`);
  } finally {
    shutdownBridge();
  }
}

run().catch((err) => {
  console.error(err);
  process.exit(1);
});
