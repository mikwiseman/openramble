// TypeScript definitions for OpenRamble libore Node.js SDK (MIT License).

export const ORE_VOCAB_TIER_CONTEXT: 0;
export const ORE_VOCAB_TIER_USER: 1;
export const ORE_VOCAB_TIER_PRIORITY: 2;

export type OreVocabTier = 0 | 1 | 2;

export interface LibraryOptions {
  libraryPath?: string;
}

export interface VocabEntry {
  term: string;
  tier?: OreVocabTier;
  weight?: number;
}

export interface BackendCaps {
  available_mask: number;
  compiled_mask: number;
  active_backend: string;
  supported_decoders: number;
  cpu_kernels: string;
  has_neon: boolean;
  has_avx2: boolean;
  has_avx512: boolean;
  has_metal: boolean;
  has_ane_hook: boolean;
  has_vulkan: boolean;
  has_cuda: boolean;
  cpu_cores: number;
}

export interface TrieStep {
  next_state: number;
  delta: number;
  depth: number;
  is_end: boolean;
  tier: OreVocabTier;
}

export interface Word {
  text: string;
  t0_ms: number;
  t1_ms: number;
}

export interface AcousticBurst {
  kind: number;
  tag: string;
  confidence: number;
  t0_ms: number;
  t1_ms: number;
}

export interface PassResult {
  text: string;
  words: Word[];
  vad_probs: number[];
  vad_threshold: number;
  has_voice_lock: boolean;
  voice_lock_score: number;
  speaker_embedding: number[] | null;
  eot_prob: number;
  pause_kind: "none" | "breath" | "hesitation" | "turn_complete";
  trailing_silence_ms: number;
  affect_valence: number;
  affect_arousal: number;
  bursts: AcousticBurst[];
  model_heads: number;
  active_heads: number;
}

export interface StreamSnapshot {
  committed: string;
  tentative: string;
  full_text: string;
  n_committed_words: number;
  n_tentative_words: number;
  is_final: boolean;
  used_fast_pass: boolean;
  audio_ms: number;
  last_latency_ms: number;
}

export interface StreamOptions {
  fastSession?: OreSession | null;
  sampleRate?: number;
  stepMs?: number;
  fastStepMs?: number;
  flushPadMs?: number;
  agreementPasses?: number;
  enablePreroll?: boolean;
}

export function resolveLibraryPath(explicitPath?: string): string;
export function shutdownBridge(): void;
export function oreVersion(options?: LibraryOptions): Promise<string>;
export function backendCaps(options?: LibraryOptions): Promise<BackendCaps>;
export function whisperLift(
  samples: Iterable<number>,
  options?: LibraryOptions & { sampleRate?: number }
): Promise<{ samples: number[]; gain: number }>;
export function cleanFrame(
  samples: Iterable<number>,
  options?: LibraryOptions & { sampleRate?: number; cutoffHz?: number }
): Promise<{ samples: number[]; clicksSuppressed: number }>;

export class OrePreRoll {
  static open(options?: LibraryOptions & { durationMs?: number; sampleRate?: number }): Promise<OrePreRoll>;
  push(samples: Iterable<number>): Promise<void>;
  stats(): Promise<{ capacity: number; available: number }>;
  snapshot(maxSamples?: number): Promise<number[]>;
  drain(maxSamples?: number): Promise<number[]>;
  reset(): Promise<void>;
  close(): Promise<void>;
}

export class OreTrie {
  static create(options?: LibraryOptions & { initialCapacity?: number }): Promise<OreTrie>;
  insert(
    tokens: Iterable<number>,
    options?: { firstScale?: number; stepScale?: number; tier?: OreVocabTier }
  ): Promise<void>;
  finalize(): Promise<void>;
  next(state: number, token: number): Promise<TrieStep>;
  apply(state: number, logits: Iterable<number>, blankId: number): Promise<number[]>;
  stats(): Promise<{ nodeCount: number; termCount: number }>;
  close(): Promise<void>;
}

export class OreModel {
  readonly decoderArch: string;
  readonly hasVad: boolean;
  readonly headsMask: number;
  static open(modelPath: string, options?: LibraryOptions): Promise<OreModel>;
  close(): Promise<void>;
}

export class OreSession {
  readonly kernels: string;
  static open(model: OreModel, options?: { threads?: number }): Promise<OreSession>;
  setVocabulary(terms: string[] | null): Promise<void>;
  setVocabularyWeighted(entries: VocabEntry[] | null): Promise<void>;
  run(samples: Iterable<number>): Promise<string>;
  runPass(samples: Iterable<number>): Promise<PassResult>;
  close(): Promise<void>;
}

export class OreStream {
  static open(primary: OreSession, options?: StreamOptions): Promise<OreStream>;
  setFastSession(fastSession: OreSession | null): Promise<void>;
  feed(samples: Iterable<number>): Promise<void>;
  peek(): Promise<StreamSnapshot>;
  flush(): Promise<StreamSnapshot>;
  reset(): Promise<void>;
  close(): Promise<void>;
}
