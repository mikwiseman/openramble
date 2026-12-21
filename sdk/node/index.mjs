// sdk/node/index.mjs - Zero-dependency Node.js ESM wrapper for libore (MIT License).
//
// Drives the compiled `libore` shared library (`libore.dylib` / `libore.so` / `ore.dll`)
// directly via a lightweight local bridge process (or an explicit `ORE_LIBRARY_PATH`),
// exposing OreModel, OreSession, OrePreRoll, OreStream, OreTrie, oreVersion,
// backendCaps, whisperLift, and cleanFrame with full TypeScript definitions in index.d.ts.

import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PY_SDK_DIR = path.resolve(__dirname, "../python");
const REPO_ROOT = path.resolve(__dirname, "../..");

export const ORE_VOCAB_TIER_CONTEXT = 0;
export const ORE_VOCAB_TIER_USER = 1;
export const ORE_VOCAB_TIER_PRIORITY = 2;

export function resolveLibraryPath(explicitPath) {
  if (explicitPath) return explicitPath;
  if (process.env.ORE_LIBRARY_PATH) return process.env.ORE_LIBRARY_PATH;
  const names =
    process.platform === "darwin"
      ? ["libore.dylib"]
      : process.platform === "win32"
        ? ["ore.dll", "libore.dll"]
        : ["libore.so"];
  for (const name of names) {
    for (const dir of [path.join(REPO_ROOT, "build-ore"), path.join(REPO_ROOT, "engine", "build")]) {
      const candidate = path.join(dir, name);
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  return names[0];
}

// Persistent local stdio bridge running sdk/python/openramble_ore.py against libore.
const BRIDGE_SCRIPT = `
import dataclasses, json, sys
sys.path.insert(0, sys.argv[1])
import openramble_ore as ore

lib = ore.load_library(sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None)
objs = {}
next_id = 1

def alloc(obj):
    global next_id
    oid = next_id
    next_id += 1
    objs[oid] = obj
    return oid

for raw in sys.stdin:
    raw = raw.strip()
    if not raw:
        continue
    req = json.loads(raw)
    rid = req["id"]
    op = req["op"]
    a = req.get("args", {})
    try:
        res = None
        if op == "version":
            res = ore.ore_version(lib)
        elif op == "backend_caps":
            res = dataclasses.asdict(ore.backend_caps(lib))
        elif op == "whisper_lift":
            out, g = ore.whisper_lift(a["samples"], a.get("sampleRate", 16000), lib=lib)
            res = {"samples": out, "gain": g}
        elif op == "clean_frame":
            out, clicks = ore.clean_frame(a["samples"], a.get("sampleRate", 16000), a.get("cutoffHz", 80.0), lib=lib)
            res = {"samples": out, "clicksSuppressed": clicks}
        elif op == "preroll_open":
            res = alloc(ore.OrePreRoll(a.get("durationMs", 400), a.get("sampleRate", 16000), lib=lib))
        elif op == "preroll_push":
            objs[a["handle"]].push(a["samples"])
        elif op == "preroll_meta":
            rb = objs[a["handle"]]
            res = {"capacity": rb.capacity, "available": rb.available}
        elif op == "preroll_snapshot":
            res = objs[a["handle"]].snapshot(a.get("maxSamples"))
        elif op == "preroll_drain":
            res = objs[a["handle"]].drain(a.get("maxSamples"))
        elif op == "preroll_reset":
            objs[a["handle"]].reset()
        elif op == "trie_create":
            res = alloc(ore.OreTrie(a.get("initialCapacity", 64), lib=lib))
        elif op == "trie_insert":
            objs[a["handle"]].insert(
                a["tokens"],
                first_scale=a.get("firstScale", 1.0),
                step_scale=a.get("stepScale", 1.0),
                tier=a.get("tier", ore.ORE_VOCAB_TIER_USER),
            )
        elif op == "trie_finalize":
            objs[a["handle"]].finalize()
        elif op == "trie_next":
            res = dataclasses.asdict(objs[a["handle"]].next(a["state"], a["token"]))
        elif op == "trie_apply":
            res = objs[a["handle"]].apply(a["state"], a["logits"], a["blankId"])
        elif op == "trie_meta":
            tr = objs[a["handle"]]
            res = {"nodeCount": tr.node_count, "termCount": tr.term_count}
        elif op == "model_open":
            m = ore.OreModel(a["path"], lib=lib)
            res = {"handle": alloc(m), "decoderArch": m.decoder_arch, "hasVad": m.has_vad, "headsMask": m.heads_mask}
        elif op == "session_open":
            s = ore.OreSession(objs[a["modelHandle"]], a.get("threads", 0))
            res = {"handle": alloc(s), "kernels": s.kernels}
        elif op == "session_set_vocab":
            objs[a["handle"]].set_vocabulary(a.get("terms"))
        elif op == "session_set_vocab_weighted":
            entries = [(e["term"], e.get("tier", ore.ORE_VOCAB_TIER_USER), e.get("weight", 0.0)) for e in (a.get("entries") or [])]
            objs[a["handle"]].set_vocabulary_weighted(entries)
        elif op == "session_run":
            res = objs[a["handle"]].run(a["samples"])
        elif op == "session_run_pass":
            res = dataclasses.asdict(objs[a["handle"]].run_pass(a["samples"]))
        elif op == "stream_open":
            primary = objs[a["primaryHandle"]]
            fast = objs[a["fastHandle"]] if a.get("fastHandle") else None
            st = ore.OreStream(
                primary,
                fast_session=fast,
                sample_rate=a.get("sampleRate", 16000),
                step_ms=a.get("stepMs", 480),
                fast_step_ms=a.get("fastStepMs", 160),
                flush_pad_ms=a.get("flushPadMs", 320),
                agreement_passes=a.get("agreementPasses", 2),
                enable_preroll=bool(a.get("enablePreroll", False)),
            )
            res = alloc(st)
        elif op == "stream_set_fast":
            fast = objs[a["fastHandle"]] if a.get("fastHandle") else None
            objs[a["handle"]].set_fast_session(fast)
        elif op == "stream_feed":
            objs[a["handle"]].feed(a["samples"])
        elif op == "stream_peek":
            res = dataclasses.asdict(objs[a["handle"]].peek())
        elif op == "stream_flush":
            res = dataclasses.asdict(objs[a["handle"]].flush())
        elif op == "stream_reset":
            objs[a["handle"]].reset()
        elif op == "close":
            obj = objs.pop(a["handle"], None)
            if obj is not None:
                obj.close()
        else:
            raise ValueError(f"unknown op: {op}")
        sys.stdout.write(json.dumps({"id": rid, "ok": True, "result": res}) + "\\n")
        sys.stdout.flush()
    except Exception as exc:
        sys.stdout.write(json.dumps({"id": rid, "ok": False, "error": str(exc)}) + "\\n")
        sys.stdout.flush()
`;

class LibOreBridge {
  constructor(libraryPath) {
    this.libraryPath = resolveLibraryPath(libraryPath);
    this._nextId = 1;
    this._pending = new Map();
    const py = process.platform === "win32" ? "python" : "python3";
    this._proc = spawn(py, ["-c", BRIDGE_SCRIPT, PY_SDK_DIR, this.libraryPath], {
      stdio: ["pipe", "pipe", "pipe"],
    });
    this._stderr = "";
    this._proc.stderr.on("data", (chunk) => {
      this._stderr += chunk.toString("utf8");
    });
    this._rl = readline.createInterface({ input: this._proc.stdout });
    this._rl.on("line", (line) => {
      const msg = JSON.parse(line);
      const entry = this._pending.get(msg.id);
      if (!entry) return;
      this._pending.delete(msg.id);
      if (msg.ok) entry.resolve(msg.result);
      else entry.reject(new Error(msg.error || "libore bridge error"));
    });
    this._proc.on("exit", (code) => {
      for (const entry of this._pending.values()) {
        entry.reject(new Error(`libore bridge exited (${code}): ${this._stderr.trim()}`));
      }
      this._pending.clear();
    });
  }

  call(op, args = {}) {
    return new Promise((resolve, reject) => {
      const id = this._nextId++;
      this._pending.set(id, { resolve, reject });
      this._proc.stdin.write(JSON.stringify({ id, op, args }) + "\n");
    });
  }

  close() {
    if (this._proc && !this._proc.killed) {
      this._rl.close();
      this._proc.stdin.end();
      this._proc.kill();
    }
  }
}

let _defaultBridge = null;

function getBridge(libraryPath) {
  if (libraryPath) return new LibOreBridge(libraryPath);
  if (!_defaultBridge) {
    _defaultBridge = new LibOreBridge();
  }
  return _defaultBridge;
}

export function shutdownBridge() {
  if (_defaultBridge) {
    _defaultBridge.close();
    _defaultBridge = null;
  }
}

export async function oreVersion(options = {}) {
  return getBridge(options.libraryPath).call("version");
}

export async function backendCaps(options = {}) {
  return getBridge(options.libraryPath).call("backend_caps");
}

export async function whisperLift(samples, options = {}) {
  return getBridge(options.libraryPath).call("whisper_lift", {
    samples: Array.from(samples),
    sampleRate: options.sampleRate ?? 16000,
  });
}

export async function cleanFrame(samples, options = {}) {
  return getBridge(options.libraryPath).call("clean_frame", {
    samples: Array.from(samples),
    sampleRate: options.sampleRate ?? 16000,
    cutoffHz: options.cutoffHz ?? 80.0,
  });
}

export class OrePreRoll {
  constructor(bridge, handle) {
    this._bridge = bridge;
    this._handle = handle;
  }

  static async open(options = {}) {
    const bridge = getBridge(options.libraryPath);
    const handle = await bridge.call("preroll_open", {
      durationMs: options.durationMs ?? 400,
      sampleRate: options.sampleRate ?? 16000,
    });
    return new OrePreRoll(bridge, handle);
  }

  async push(samples) {
    await this._bridge.call("preroll_push", { handle: this._handle, samples: Array.from(samples) });
  }

  async stats() {
    return this._bridge.call("preroll_meta", { handle: this._handle });
  }

  async snapshot(maxSamples) {
    return this._bridge.call("preroll_snapshot", { handle: this._handle, maxSamples });
  }

  async drain(maxSamples) {
    return this._bridge.call("preroll_drain", { handle: this._handle, maxSamples });
  }

  async reset() {
    await this._bridge.call("preroll_reset", { handle: this._handle });
  }

  async close() {
    if (this._handle != null) {
      await this._bridge.call("close", { handle: this._handle });
      this._handle = null;
    }
  }
}

export class OreTrie {
  constructor(bridge, handle) {
    this._bridge = bridge;
    this._handle = handle;
  }

  static async create(options = {}) {
    const bridge = getBridge(options.libraryPath);
    const handle = await bridge.call("trie_create", {
      initialCapacity: options.initialCapacity ?? 64,
    });
    return new OreTrie(bridge, handle);
  }

  async insert(tokens, options = {}) {
    await this._bridge.call("trie_insert", {
      handle: this._handle,
      tokens: Array.from(tokens),
      firstScale: options.firstScale ?? 1.0,
      stepScale: options.stepScale ?? 1.0,
      tier: options.tier ?? ORE_VOCAB_TIER_USER,
    });
  }

  async finalize() {
    await this._bridge.call("trie_finalize", { handle: this._handle });
  }

  async next(state, token) {
    return this._bridge.call("trie_next", { handle: this._handle, state, token });
  }

  async apply(state, logits, blankId) {
    return this._bridge.call("trie_apply", {
      handle: this._handle,
      state,
      logits: Array.from(logits),
      blankId,
    });
  }

  async stats() {
    return this._bridge.call("trie_meta", { handle: this._handle });
  }

  async close() {
    if (this._handle != null) {
      await this._bridge.call("close", { handle: this._handle });
      this._handle = null;
    }
  }
}

export class OreModel {
  constructor(bridge, info) {
    this._bridge = bridge;
    this._handle = info.handle;
    this.decoderArch = info.decoderArch;
    this.hasVad = info.hasVad;
    this.headsMask = info.headsMask;
  }

  static async open(modelPath, options = {}) {
    const bridge = getBridge(options.libraryPath);
    const info = await bridge.call("model_open", { path: modelPath });
    return new OreModel(bridge, info);
  }

  async close() {
    if (this._handle != null) {
      await this._bridge.call("close", { handle: this._handle });
      this._handle = null;
    }
  }
}

export class OreSession {
  constructor(bridge, info) {
    this._bridge = bridge;
    this._handle = info.handle;
    this.kernels = info.kernels;
  }

  static async open(model, options = {}) {
    const info = await model._bridge.call("session_open", {
      modelHandle: model._handle,
      threads: options.threads ?? 0,
    });
    return new OreSession(model._bridge, info);
  }

  async setVocabulary(terms) {
    await this._bridge.call("session_set_vocab", { handle: this._handle, terms });
  }

  async setVocabularyWeighted(entries) {
    await this._bridge.call("session_set_vocab_weighted", { handle: this._handle, entries });
  }

  async run(samples) {
    return this._bridge.call("session_run", { handle: this._handle, samples: Array.from(samples) });
  }

  async runPass(samples) {
    return this._bridge.call("session_run_pass", { handle: this._handle, samples: Array.from(samples) });
  }

  async close() {
    if (this._handle != null) {
      await this._bridge.call("close", { handle: this._handle });
      this._handle = null;
    }
  }
}

export class OreStream {
  constructor(bridge, handle) {
    this._bridge = bridge;
    this._handle = handle;
  }

  static async open(primary, options = {}) {
    const handle = await primary._bridge.call("stream_open", {
      primaryHandle: primary._handle,
      fastHandle: options.fastSession ? options.fastSession._handle : null,
      sampleRate: options.sampleRate ?? 16000,
      stepMs: options.stepMs ?? 480,
      fastStepMs: options.fastStepMs ?? 160,
      flushPadMs: options.flushPadMs ?? 320,
      agreementPasses: options.agreementPasses ?? 2,
      enablePreroll: options.enablePreroll ?? false,
    });
    return new OreStream(primary._bridge, handle);
  }

  async setFastSession(fastSession) {
    await this._bridge.call("stream_set_fast", {
      handle: this._handle,
      fastHandle: fastSession ? fastSession._handle : null,
    });
  }

  async feed(samples) {
    await this._bridge.call("stream_feed", { handle: this._handle, samples: Array.from(samples) });
  }

  async peek() {
    return this._bridge.call("stream_peek", { handle: this._handle });
  }

  async flush() {
    return this._bridge.call("stream_flush", { handle: this._handle });
  }

  async reset() {
    await this._bridge.call("stream_reset", { handle: this._handle });
  }

  async close() {
    if (this._handle != null) {
      await this._bridge.call("close", { handle: this._handle });
      this._handle = null;
    }
  }
}
