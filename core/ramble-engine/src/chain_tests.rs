//! Unit tests for `VoiceCleaner` (`ore_cleaner`), `Scribe` (`ore_scribe` +
//! `.orearlk` Lock + plain FDDT), and `SpeakerEmbedder` rows (`ore_speaker`)
//! on small synthetic weights.

use crate::ore::cleaner::CleanerTestShape;
use crate::{
    EngineError, Scribe, ScribeLockDtype, ScribeReadOptions, SecondReader, SecondWatch,
    SpeakerConditioning, SpeakerEmbedder, SpeakerFddt, SpeakerFddtMarks, VoiceCleaner,
    CLEANER_MAX_OWNER, CLEANER_MIN_OWNER, CLEANER_MIN_SAMPLES, CLEANER_OWNER_DIM, SPEAKER_DIM,
    SPEAKER_FDDT_DIM, SPEAKER_OWNER_PART, SPEAKER_STEP_SAMPLES,
};
use std::path::Path;
use std::sync::atomic::AtomicBool;

// ---------------------------------------------------------------------------
// Deterministic RNG & synthetic audio helpers
// ---------------------------------------------------------------------------

struct Rng(u32);

impl Rng {
    fn new(seed: u32) -> Self {
        Self(seed)
    }

    fn next_f32(&mut self) -> f32 {
        self.0 = self.0.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        ((self.0 >> 8) as f32 / 8_388_608.0) - 1.0
    }
}

fn speech_like(n_samples: usize, f0_hz: f32, seed: u32) -> Vec<f32> {
    let mut rng = Rng::new(seed);
    let mut out = Vec::with_capacity(n_samples);
    for i in 0..n_samples {
        let t = i as f32 / 16_000.0;
        // Syllable-rate amplitude envelope so speaker VAD sees voiced speech.
        let env = 0.55 + 0.45 * (2.0 * std::f32::consts::PI * 3.5 * t).sin();
        let harm = 0.50 * (2.0 * std::f32::consts::PI * f0_hz * t).sin()
            + 0.30 * (2.0 * std::f32::consts::PI * 2.0 * f0_hz * t).sin()
            + 0.15 * (2.0 * std::f32::consts::PI * 3.0 * f0_hz * t).sin();
        let sample = (0.35 * env * harm + 0.02 * rng.next_f32()).clamp(-0.95, 0.95);
        out.push(sample);
    }
    out
}

// ---------------------------------------------------------------------------
// Synthetic CLEANER1 / CLEANER8 builder (mirrors engine/tests/test_cleaner.c)
// ---------------------------------------------------------------------------

const CL_BINS: usize = 257;
const CL_MEL: usize = 80;
const CL_FRAME: usize = 400;
const CL_PARTS: usize = 8;

fn tiny_cleaner_shape() -> (CleanerTestShape, [i32; 4]) {
    let shape = CleanerTestShape {
        bands: 4,
        width_dim: 8,
        hidden: 8,
        layers: 1,
        mask: 12,
        owner_dim: CLEANER_OWNER_DIM as i32,
        wide: 16,
        squeeze: 8,
    };
    let widths = [64, 64, 64, 65];
    assert_eq!(widths.iter().sum::<i32>() as usize, CL_BINS);
    (shape, widths)
}

struct CleanerWriter {
    buf: Vec<u8>,
    small: bool,
    floats: usize,
    rng: Rng,
    inject_nan_at: Option<usize>,
    tensor_idx: usize,
}

impl CleanerWriter {
    fn write_tensor(&mut self, k: usize, scale_amp: f32) {
        let tidx = self.tensor_idx;
        self.tensor_idx += 1;
        self.floats += k;
        let packed = self.small && k >= 4096;
        let mut vals = Vec::with_capacity(k);
        for _ in 0..k {
            vals.push(self.rng.next_f32() * scale_amp);
        }
        let inject_nan = self.inject_nan_at == Some(tidx);
        if inject_nan {
            vals[0] = f32::NAN;
        }
        if !packed {
            for v in vals {
                self.buf.extend_from_slice(&v.to_le_bytes());
            }
        } else {
            let mut i = 0;
            while i < k {
                let end = (i + 32).min(k);
                let mut mx = 0.0_f32;
                for &v in &vals[i..end] {
                    mx = mx.max(v.abs());
                }
                let mut sc = (mx / 127.0).max(1e-30);
                if inject_nan && i == 0 {
                    sc = f32::NAN;
                }
                self.buf.extend_from_slice(&sc.to_le_bytes());
                for &v in &vals[i..end] {
                    let q = (v / sc).clamp(-127.0, 127.0).round() as i8;
                    self.buf.push(q as u8);
                }
                i += 32;
            }
        }
    }

    fn write_step(&mut self, from: usize, to: usize, norm: bool) {
        self.write_tensor(from * to, 0.05);
        self.write_tensor(to, 0.02);
        if norm {
            self.write_tensor(to, 0.5);
            self.write_tensor(to, 0.02);
        }
    }
}

fn build_synthetic_cleaner(
    shape: &CleanerTestShape,
    widths: &[i32],
    small: bool,
    with_voice: bool,
    seed: u32,
    inject_nan_at: Option<usize>,
) -> Vec<u8> {
    let mut payload = CleanerWriter {
        buf: Vec::new(),
        small,
        floats: 0,
        rng: Rng::new(seed),
        inject_nan_at,
        tensor_idx: 0,
    };

    let w = shape.width_dim as usize;
    let h = shape.hidden as usize;
    let m = shape.mask as usize;
    let o = shape.owner_dim as usize;

    for &width in widths {
        let bw = 2 * width as usize;
        payload.write_tensor(bw, 0.5);
        payload.write_tensor(bw, 0.05);
        payload.write_tensor(bw * w, 0.05);
        payload.write_tensor(w, 0.02);
    }
    payload.write_tensor(o * w, 0.05);
    payload.write_tensor(w, 0.02);

    for _ in 0..shape.layers {
        for _ in 0..2 {
            payload.write_tensor(w, 0.5);
            payload.write_tensor(w, 0.02);
            for _ in 0..2 {
                payload.write_tensor(w * 4 * h, 0.04);
                payload.write_tensor(h * 4 * h, 0.04);
                payload.write_tensor(4 * h, 0.02);
            }
            payload.write_tensor(2 * h * w, 0.04);
            payload.write_tensor(w, 0.02);
        }
    }
    for &width in widths {
        let bw = 4 * width as usize;
        payload.write_tensor(w, 0.5);
        payload.write_tensor(w, 0.02);
        payload.write_tensor(w * m, 0.04);
        payload.write_tensor(m, 0.02);
        payload.write_tensor(m * m, 0.04);
        payload.write_tensor(m, 0.02);
        payload.write_tensor(m * bw, 0.04);
        payload.write_tensor(bw, 0.02);
    }

    if with_voice {
        let wide = shape.wide as usize;
        let narrow = wide / CL_PARTS;
        let sq = shape.squeeze as usize;
        let tall = 3 * wide;

        payload.write_tensor(CL_FRAME, 0.5);
        payload.write_tensor(CL_BINS * CL_MEL, 0.02);
        payload.write_step(5 * CL_MEL, wide, true);
        for _ in 0..3 {
            payload.write_step(wide, wide, true);
            for _ in 0..(CL_PARTS - 1) {
                payload.write_step(3 * narrow, narrow, true);
            }
            payload.write_step(wide, wide, true);
            payload.write_tensor(wide * sq, 0.05);
            payload.write_tensor(sq, 0.02);
            payload.write_tensor(sq * wide, 0.05);
            payload.write_tensor(wide, 0.02);
        }
        payload.write_step(tall, tall, false);
        payload.write_tensor(3 * tall * sq, 0.05);
        payload.write_tensor(sq, 0.02);
        payload.write_tensor(sq * tall, 0.05);
        payload.write_tensor(tall, 0.02);
        payload.write_tensor(2 * tall, 0.5);
        payload.write_tensor(2 * tall, 0.02);
        payload.write_tensor(2 * tall * o, 0.05);
        payload.write_tensor(o, 0.02);
    }

    let mut out = Vec::with_capacity(12 + widths.len() * 4 + payload.buf.len());
    out.extend_from_slice(if small { b"CLEANER8" } else { b"CLEANER1" });
    out.extend_from_slice(&(payload.floats as i32).to_le_bytes());
    for &bw in widths {
        out.extend_from_slice(&bw.to_le_bytes());
    }
    out.extend_from_slice(&payload.buf);
    out
}

// ---------------------------------------------------------------------------
// Synthetic cohere_v2 GGUF + OREARLK1 builder (mirrors engine/tests/test_scribe.c)
// ---------------------------------------------------------------------------

const ORE_T_F32: u32 = 0;

struct SynthTensor {
    name: String,
    dims: [u64; 4],
    raw: Vec<u8>,
}

struct SynthScribeNet {
    ch: usize,
    width: usize,
    heads: usize,
    head: usize,
    wide: usize,
    taps: usize,
    layers: usize,
    w_width: usize,
    w_heads: usize,
    w_kv: usize,
    w_head: usize,
    w_wide: usize,
    writers: usize,
    words: usize,
    end: u32,
    tensors: Vec<SynthTensor>,
    rng: Rng,
}

impl SynthScribeNet {
    fn new(seed: u32) -> Self {
        let mut net = Self {
            ch: 16,
            width: 256,
            heads: 4,
            head: 64,
            wide: 256,
            taps: 5,
            layers: 1,
            w_width: 256,
            w_heads: 4,
            w_kv: 2,
            w_head: 64,
            w_wide: 256,
            writers: 1,
            words: 128,
            end: 3,
            tensors: Vec::new(),
            rng: Rng::new(seed),
        };
        let ch = net.ch;
        let width = net.width;
        let heads = net.heads;
        let head = net.head;
        let wide = net.wide;
        let taps = net.taps;
        let layers = net.layers;
        let w_width = net.w_width;
        let w_heads = net.w_heads;
        let w_kv = net.w_kv;
        let w_head = net.w_head;
        let w_wide = net.w_wide;
        let writers = net.writers;
        let words = net.words;

        net.add4("enc.pre_encode.conv.0.weight", [3, 3, 1, ch], 0.3, 0.0);
        net.add("enc.pre_encode.conv.0.bias", ch, 1, 0.05, 0.0);
        for i in 0..2 {
            net.add4(
                &format!("enc.pre_encode.conv.{}.weight", 2 + 3 * i),
                [3, 3, 1, ch],
                0.3,
                0.0,
            );
            net.add(
                &format!("enc.pre_encode.conv.{}.bias", 2 + 3 * i),
                ch,
                1,
                0.05,
                0.0,
            );
            net.add4(
                &format!("enc.pre_encode.conv.{}.weight", 3 + 3 * i),
                [1, 1, ch, ch],
                0.3,
                0.0,
            );
            net.add(
                &format!("enc.pre_encode.conv.{}.bias", 3 + 3 * i),
                ch,
                1,
                0.05,
                0.0,
            );
        }
        net.add_lin("enc.pre_encode.out", 16 * ch, width, true);

        for i in 0..layers {
            let b = format!("enc.blocks.{i}.");
            let a = heads * head;
            for f in 1..=2 {
                net.add(&format!("{b}norm_ff{f}.weight"), width, 1, 0.15, 1.0);
                net.add_lin(&format!("{b}ff{f}.gate_proj"), width, wide, true);
                net.add_lin(&format!("{b}ff{f}.up_proj"), width, wide, true);
                net.add_lin(&format!("{b}ff{f}.down_proj"), wide, width, true);
            }
            net.add(&format!("{b}norm_attn.weight"), width, 1, 0.15, 1.0);
            net.add_lin(&format!("{b}attn.linear_q"), width, a, false);
            net.add_lin(&format!("{b}attn.linear_k"), width, a, false);
            net.add_lin(&format!("{b}attn.linear_v"), width, a, false);
            net.add_lin(&format!("{b}attn.linear_out"), a, width, true);
            net.add(&format!("{b}attn.q_norm.weight"), head, 1, 0.15, 1.0);
            net.add(&format!("{b}attn.k_norm.weight"), head, 1, 0.15, 1.0);
            net.add(&format!("{b}norm_conv.weight"), width, 1, 0.15, 1.0);
            net.add_lin(&format!("{b}conv.pointwise1"), width, 2 * width, true);
            net.add4(
                &format!("{b}conv.depthwise.weight"),
                [taps, 1, width, 1],
                0.3,
                0.0,
            );
            net.add(&format!("{b}conv.depthwise.bias"), width, 1, 0.05, 0.0);
            net.add(&format!("{b}conv.bn.weight"), width, 1, 0.15, 1.0);
            net.add(&format!("{b}conv.bn.bias"), width, 1, 0.05, 0.0);
            net.add(&format!("{b}conv.bn.running_mean"), width, 1, 0.05, 0.0);
            net.add(&format!("{b}conv.bn.running_var"), width, 1, 0.02, 0.5);
            net.add_lin(&format!("{b}conv.pointwise2"), width, width, true);
        }
        net.add("enc.final_norm.weight", width, 1, 0.15, 1.0);
        net.add_lin("enc_dec_proj", width, w_width, false);
        net.add("dec.embed.token.weight", w_width, words, 0.08, 0.0);

        for i in 0..writers {
            let b = format!("dec.blocks.{i}.");
            let a = w_heads * w_head;
            let kv = w_kv * w_head;
            net.add(&format!("{b}norm_self.weight"), w_width, 1, 0.15, 1.0);
            net.add_lin(&format!("{b}self_attn.q"), w_width, a, false);
            net.add_lin(&format!("{b}self_attn.k"), w_width, kv, false);
            net.add_lin(&format!("{b}self_attn.v"), w_width, kv, false);
            net.add_lin(&format!("{b}self_attn.out"), a, w_width, false);
            net.add(&format!("{b}self_attn.q_norm.weight"), w_head, 1, 0.15, 1.0);
            net.add(&format!("{b}self_attn.k_norm.weight"), w_head, 1, 0.15, 1.0);
            net.add(&format!("{b}norm_cross.weight"), w_width, 1, 0.15, 1.0);
            net.add_lin(&format!("{b}cross_attn.q"), w_width, a, false);
            net.add_lin(&format!("{b}cross_attn.k"), w_width, a, false);
            net.add_lin(&format!("{b}cross_attn.v"), w_width, a, false);
            net.add_lin(&format!("{b}cross_attn.out"), a, w_width, false);
            net.add(
                &format!("{b}cross_attn.q_norm.weight"),
                w_head,
                1,
                0.15,
                1.0,
            );
            net.add(
                &format!("{b}cross_attn.k_norm.weight"),
                w_head,
                1,
                0.15,
                1.0,
            );
            net.add(&format!("{b}norm_ff.weight"), w_width, 1, 0.15, 1.0);
            net.add_lin(&format!("{b}ffn.gate_proj"), w_width, w_wide, false);
            net.add_lin(&format!("{b}ffn.up_proj"), w_width, w_wide, false);
            net.add_lin(&format!("{b}ffn.down_proj"), w_wide, w_width, false);
        }
        net.add("dec.final_norm.weight", w_width, 1, 0.15, 1.0);
        net
    }

    fn add4(&mut self, name: &str, dims: [usize; 4], spread: f32, level: f32) {
        let [d0, d1, d2, d3] = dims;
        let n = d0 * d1 * d2 * d3;
        let mut raw = Vec::with_capacity(n * 4);
        for _ in 0..n {
            let v = level + spread * self.rng.next_f32();
            raw.extend_from_slice(&v.to_le_bytes());
        }
        self.tensors.push(SynthTensor {
            name: name.to_string(),
            dims: [d0 as u64, d1 as u64, d2 as u64, d3 as u64],
            raw,
        });
    }

    fn add(&mut self, name: &str, d0: usize, d1: usize, spread: f32, level: f32) {
        self.add4(name, [d0, d1, 1, 1], spread, level);
    }

    fn add_lin(&mut self, base: &str, n_in: usize, n_out: usize, bias: bool) {
        let spread = 1.0 / (n_in as f32).sqrt();
        self.add(&format!("{base}.weight"), n_in, n_out, spread, 0.0);
        if bias {
            self.add(&format!("{base}.bias"), n_out, 1, 0.05, 0.0);
        }
    }

    /// Serializes the GGUF and returns `(bytes, tensor_table_sha256)`.
    fn serialize(&self, styles: &[u32]) -> (Vec<u8>, [u8; 32]) {
        let mut b = Vec::new();
        b.extend_from_slice(b"GGUF");
        put_u32(&mut b, 3);
        put_u64(&mut b, self.tensors.len() as u64);
        put_u64(&mut b, 0); // placeholder for KV count

        let mut keys = 0u64;
        let put_key = |b: &mut Vec<u8>, keys: &mut u64, name: &str, ty: u32| {
            put_str(b, name);
            put_u32(b, ty);
            *keys += 1;
        };
        let put_u32_kv = |b: &mut Vec<u8>, keys: &mut u64, name: &str, v: u32| {
            put_key(b, keys, name, 4);
            put_u32(b, v);
        };
        let put_f32_kv = |b: &mut Vec<u8>, keys: &mut u64, name: &str, v: f32| {
            put_key(b, keys, name, 6);
            b.extend_from_slice(&v.to_le_bytes());
        };
        let put_str_kv = |b: &mut Vec<u8>, keys: &mut u64, name: &str, v: &str| {
            put_key(b, keys, name, 8);
            put_str(b, v);
        };
        let put_u32_arr = |b: &mut Vec<u8>, keys: &mut u64, name: &str, vals: &[u32]| {
            put_key(b, keys, name, 9);
            put_u32(b, 5);
            put_u64(b, vals.len() as u64);
            for &v in vals {
                put_u32(b, v);
            }
        };

        put_str_kv(&mut b, &mut keys, "general.architecture", "cohere_v2");
        put_u32_kv(&mut b, &mut keys, "general.alignment", 32);
        put_u32_kv(&mut b, &mut keys, "stt.frontend.num_mels", 128);
        put_u32_kv(&mut b, &mut keys, "stt.frontend.sample_rate", 16_000);
        put_u32_kv(&mut b, &mut keys, "stt.frontend.n_fft", 512);
        put_u32_kv(&mut b, &mut keys, "stt.frontend.win_length", 400);
        put_u32_kv(&mut b, &mut keys, "stt.frontend.hop_length", 160);
        put_f32_kv(&mut b, &mut keys, "stt.frontend.pre_emphasis", 0.97);
        put_f32_kv(&mut b, &mut keys, "stt.frontend.f_min", 0.0);
        put_f32_kv(&mut b, &mut keys, "stt.frontend.f_max", 8000.0);

        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.n_layers",
            self.layers as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.d_model",
            self.width as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.n_heads",
            self.heads as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.head_dim",
            self.head as u32,
        );
        put_str_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.ffn_act",
            "swiglu_silu",
        );
        put_f32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.ffn_residual_scale",
            0.5,
        );
        put_str_kv(&mut b, &mut keys, "stt.cohere_v2.encoder.norm", "rms_norm");
        put_f32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.rms_norm_eps",
            1e-6,
        );
        put_f32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.rope_theta",
            10_000.0,
        );
        put_str_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.rope_style",
            "neox",
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.conv_kernel",
            self.taps as u32,
        );
        put_str_kv(&mut b, &mut keys, "stt.cohere_v2.encoder.conv_act", "silu");
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.subsampling_factor",
            8,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.subsampling_channels",
            self.ch as u32,
        );
        put_str_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.encoder.subsampling_act",
            "silu",
        );

        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.n_layers",
            self.writers as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.d_model",
            self.w_width as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.n_heads",
            self.w_heads as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.n_kv_heads",
            self.w_kv as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.cross_n_heads",
            self.w_heads as u32,
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.head_dim",
            self.w_head as u32,
        );
        put_str_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.ffn_act",
            "swiglu_silu",
        );
        put_f32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.rms_norm_eps",
            1e-6,
        );
        put_f32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.rope_theta",
            10_000.0,
        );
        put_str_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.decoder.rope_style",
            "neox",
        );
        put_u32_kv(&mut b, &mut keys, "stt.cohere_v2.generation.max_length", 32);

        put_u32_arr(
            &mut b,
            &mut keys,
            "stt.cohere_v2.prompt.prefix_token_ids",
            &[9, 7, 4, 5],
        );
        put_u32_arr(
            &mut b,
            &mut keys,
            "stt.cohere_v2.prompt.transcript_style_token_ids",
            styles,
        );
        put_u32_arr(
            &mut b,
            &mut keys,
            "stt.cohere_v2.prompt.language_token_ids",
            &[10, 11],
        );
        put_u32_kv(
            &mut b,
            &mut keys,
            "stt.cohere_v2.prompt.auto_language_token_id",
            2,
        );
        put_key(&mut b, &mut keys, "stt.cohere_v2.prompt.languages", 9);
        put_u32(&mut b, 8);
        put_u64(&mut b, 2);
        put_str(&mut b, "en");
        put_str(&mut b, "fr");
        put_u32_kv(&mut b, &mut keys, "tokenizer.ggml.eos_token_id", self.end);

        put_key(&mut b, &mut keys, "tokenizer.ggml.tokens", 9);
        put_u32(&mut b, 8);
        put_u64(&mut b, self.words as u64);
        for i in 0..self.words {
            let piece = match i {
                0 => "<unk>".to_string(),
                1..=11 => "<|x|>".to_string(),
                12 => "\u{2581}".to_string(), // lone word-boundary mark for must_speak test
                _ => {
                    let prefix = if i % 2 == 0 { "\u{2581}" } else { "" };
                    let c1 = (b'a' + (i % 26) as u8) as char;
                    let c2 = (b'a' + (i / 26) as u8) as char;
                    format!("{prefix}{c1}{c2}")
                }
            };
            put_str(&mut b, &piece);
        }
        put_key(&mut b, &mut keys, "tokenizer.ggml.token_type", 9);
        put_u32(&mut b, 5);
        put_u64(&mut b, self.words as u64);
        for i in 0..self.words {
            let kind = match i {
                0 => 2,
                1..=11 => 3,
                _ => 1,
            };
            put_u32(&mut b, kind);
        }

        b[16..24].copy_from_slice(&keys.to_le_bytes());

        let table_start = b.len();
        let mut at = 0u64;
        for t in &self.tensors {
            let n_dims = if t.dims[3] > 1 {
                4
            } else if t.dims[2] > 1 {
                3
            } else if t.dims[1] > 1 {
                2
            } else {
                1
            };
            put_str(&mut b, &t.name);
            put_u32(&mut b, n_dims);
            for k in 0..n_dims as usize {
                put_u64(&mut b, t.dims[k]);
            }
            put_u32(&mut b, ORE_T_F32);
            put_u64(&mut b, at);
            at += (t.raw.len() as u64).div_ceil(32) * 32;
        }
        let table_end = b.len();
        let sha = crate::ore::sha256(&b[table_start..table_end]);

        let pad = (32 - (b.len() % 32)) % 32;
        b.resize(b.len() + pad, 0);
        for t in &self.tensors {
            b.extend_from_slice(&t.raw);
            let tpad = (32 - (t.raw.len() % 32)) % 32;
            b.resize(b.len() + tpad, 0);
        }
        (b, sha)
    }
}

fn put_u32(b: &mut Vec<u8>, v: u32) {
    b.extend_from_slice(&v.to_le_bytes());
}

fn put_u64(b: &mut Vec<u8>, v: u64) {
    b.extend_from_slice(&v.to_le_bytes());
}

fn put_str(b: &mut Vec<u8>, s: &str) {
    put_u64(b, s.len() as u64);
    b.extend_from_slice(s.as_bytes());
}

fn put_pad64(b: &mut Vec<u8>) {
    let rem = b.len() & 63;
    if rem != 0 {
        b.resize(b.len() + (64 - rem), 0);
    }
}

fn f32_to_f16(v: f32) -> u16 {
    let bits = v.to_bits();
    let sign = ((bits >> 16) & 0x8000) as u16;
    let exp = ((bits >> 23) & 0xff) as i32;
    let mant = bits & 0x007f_ffff;
    if exp == 0xff {
        return sign | 0x7c00 | if mant != 0 { 0x0200 } else { 0 };
    }
    let new_exp = exp - 127 + 15;
    if new_exp >= 31 {
        return sign | 0x7c00;
    }
    if new_exp <= 0 {
        if new_exp < -10 {
            return sign;
        }
        let m = (mant | 0x0080_0000) >> (14 - new_exp);
        return sign | ((m + 1) >> 1) as u16;
    }
    sign | ((new_exp as u16) << 10) | ((mant + 0x1000) >> 13) as u16
}

fn f16_to_f32(h: u16) -> f32 {
    let sign = u32::from(h & 0x8000) << 16;
    let exp = u32::from((h >> 10) & 0x1f);
    let mant = u32::from(h & 0x03ff);
    let bits = if exp == 0 {
        if mant == 0 {
            sign
        } else {
            let mut m = mant;
            let mut e = 127u32 - 14;
            while (m & 0x0400) == 0 {
                m <<= 1;
                e -= 1;
            }
            sign | (e << 23) | ((m & 0x03ff) << 13)
        }
    } else if exp == 31 {
        sign | (0xff << 23) | (mant << 13)
    } else {
        sign | ((exp + 127 - 15) << 23) | (mant << 13)
    };
    f32::from_bits(bits)
}

fn crc32_update(mut crc: u32, data: &[u8]) -> u32 {
    const TBL: [u32; 16] = [
        0x0000_0000,
        0x1db7_1064,
        0x3b6e_20c8,
        0x26d9_30ac,
        0x76dc_4190,
        0x6b6b_51f4,
        0x4db2_6158,
        0x5005_713c,
        0xedb8_8320,
        0xf00f_9344,
        0xd6d6_a3e8,
        0xcb61_b38c,
        0x9b64_c2b0,
        0x86d3_d2d4,
        0xa00a_e278,
        0xbdbd_f21c,
    ];
    for &byte in data {
        crc ^= u32::from(byte);
        crc = (crc >> 4) ^ TBL[(crc & 0x0f) as usize];
        crc = (crc >> 4) ^ TBL[(crc & 0x0f) as usize];
    }
    crc
}

fn put_vec32(b: &mut Vec<u8>, vals: &[f32]) {
    for &v in vals {
        b.extend_from_slice(&v.to_le_bytes());
    }
    put_pad64(b);
}

fn put_fddt_mat(b: &mut Vec<u8>, vals: &[f32], is_f16: bool) {
    if is_f16 {
        for &v in vals {
            b.extend_from_slice(&f32_to_f16(v).to_le_bytes());
        }
    } else {
        for &v in vals {
            b.extend_from_slice(&v.to_le_bytes());
        }
    }
    put_pad64(b);
}

fn put_lock_mat(b: &mut Vec<u8>, vals: &[f32], rows: usize, cols: usize, fmt: u32) {
    match fmt {
        0 => put_vec32(b, vals),
        1 => put_fddt_mat(b, vals, true),
        2 => {
            let nb = cols / 32;
            for r in 0..rows {
                for blk in 0..nb {
                    let p = &vals[r * cols + blk * 32..r * cols + (blk + 1) * 32];
                    let amax = p.iter().fold(0.0_f32, |m, &v| m.max(v.abs()));
                    let dh = f32_to_f16(amax / 127.0);
                    let d = f16_to_f32(dh);
                    b.extend_from_slice(&dh.to_le_bytes());
                    for &v in p {
                        let q = if d > 0.0 {
                            (v / d).round().clamp(-127.0, 127.0) as i8
                        } else {
                            0
                        };
                        b.push(q as u8);
                    }
                }
            }
            put_pad64(b);
        }
        _ => {
            let nb = cols / 32;
            for r in 0..rows {
                for blk in 0..nb {
                    let p = &vals[r * cols + blk * 32..r * cols + (blk + 1) * 32];
                    let amax = p.iter().fold(0.0_f32, |m, &v| m.max(v.abs()));
                    let dh = f32_to_f16(amax / 7.0);
                    let d = f16_to_f32(dh);
                    b.extend_from_slice(&dh.to_le_bytes());
                    for i in 0..16 {
                        let q0 = if d > 0.0 {
                            (p[i] / d).round().clamp(-7.0, 7.0) as i32
                        } else {
                            0
                        };
                        let q1 = if d > 0.0 {
                            (p[i + 16] / d).round().clamp(-7.0, 7.0) as i32
                        } else {
                            0
                        };
                        let packed = (((q0 + 8) & 15) | (((q1 + 8) & 15) << 4)) as u8;
                        b.push(packed);
                    }
                }
            }
            put_pad64(b);
        }
    }
}

fn rand_vec(rng: &mut Rng, n: usize, spread: f32, level: f32) -> Vec<f32> {
    (0..n).map(|_| level + spread * rng.next_f32()).collect()
}

fn build_synthetic_lock(
    net: &SynthScribeNet,
    model_sha256: [u8; 32],
    dtype: ScribeLockDtype,
    seed: u32,
) -> Vec<u8> {
    let dtype_u32 = match dtype {
        ScribeLockDtype::F32 => 0u32,
        ScribeLockDtype::F16 => 1u32,
        ScribeLockDtype::Q8_0 => 2u32,
        ScribeLockDtype::Q4Q8 => 3u32,
    };
    let own_fmt = dtype_u32;
    let frm_fmt = if dtype_u32 == 3 { 2 } else { dtype_u32 };
    let f16_f = dtype_u32 != 0;

    let mut rng = Rng::new(seed);
    let d = net.width;
    let w = net.w_width;
    let rf = 32usize;
    let ra = 32usize;
    let op = 32usize;
    let lh = 64usize;

    let mut ob = Vec::new();
    let mut fb = Vec::new();
    let mut o_off = Vec::new();
    let mut f_off = Vec::new();

    // Generate strong enough Lock weights so conditioned output demonstrably differs.
    for _ in 0..net.layers {
        o_off.push(ob.len() as u64);
        let fw1 = rand_vec(&mut rng, rf * 256, 0.25, 0.0);
        let fb1 = rand_vec(&mut rng, rf, 0.1, 0.0);
        let fw2 = rand_vec(&mut rng, 2 * d * rf, 0.25, 0.0);
        let fb2 = rand_vec(&mut rng, 2 * d, 0.1, 0.0);
        let afw = rand_vec(&mut rng, 2 * ra * 256, 0.25, 0.0);
        let afb = rand_vec(&mut rng, 2 * ra, 0.1, 0.0);
        put_lock_mat(&mut ob, &fw1, rf, 256, own_fmt);
        put_vec32(&mut ob, &fb1);
        put_lock_mat(&mut ob, &fw2, 2 * d, rf, own_fmt);
        put_vec32(&mut ob, &fb2);
        put_lock_mat(&mut ob, &afw, 2 * ra, 256, own_fmt);
        put_vec32(&mut ob, &afb);
    }
    let late_o_off = ob.len() as u64;
    let lf_fw1 = rand_vec(&mut rng, rf * 256, 0.25, 0.0);
    let lf_fb1 = rand_vec(&mut rng, rf, 0.1, 0.0);
    let lf_fw2 = rand_vec(&mut rng, 2 * w * rf, 0.25, 0.0);
    let lf_fb2 = rand_vec(&mut rng, 2 * w, 0.1, 0.0);
    let lf_opw = rand_vec(&mut rng, op * 256, 0.25, 0.0);
    let lf_opb = rand_vec(&mut rng, op, 0.1, 0.0);
    let lf_wo = rand_vec(&mut rng, lh * op, 0.25, 0.0);
    put_lock_mat(&mut ob, &lf_fw1, rf, 256, own_fmt);
    put_vec32(&mut ob, &lf_fb1);
    put_lock_mat(&mut ob, &lf_fw2, 2 * w, rf, own_fmt);
    put_vec32(&mut ob, &lf_fb2);
    put_lock_mat(&mut ob, &lf_opw, op, 256, own_fmt);
    put_vec32(&mut ob, &lf_opb);
    put_lock_mat(&mut ob, &lf_wo, lh, op, own_fmt);
    let owner_bytes = ob.len() as u64;

    for _ in 0..net.layers {
        f_off.push(owner_bytes + fb.len() as u64);
        let nw = rand_vec(&mut rng, d, 0.15, 1.0);
        let nb = rand_vec(&mut rng, d, 0.05, 0.0);
        let dw = rand_vec(&mut rng, ra * d, 0.20, 0.0);
        let db = rand_vec(&mut rng, ra, 0.05, 0.0);
        let adw = rand_vec(&mut rng, 2 * ra * 4, 0.30, 0.0);
        let adb = rand_vec(&mut rng, 2 * ra, 0.05, 0.0);
        let uw = rand_vec(&mut rng, d * ra, 0.20, 0.0);
        let ub = rand_vec(&mut rng, d, 0.05, 0.0);
        let sw = rand_vec(&mut rng, 2 * d * 4, 0.30, 0.0);
        let sb = rand_vec(&mut rng, 2 * d, 0.05, 0.0);
        put_vec32(&mut fb, &nw);
        put_vec32(&mut fb, &nb);
        put_lock_mat(&mut fb, &dw, ra, d, frm_fmt);
        put_vec32(&mut fb, &db);
        put_fddt_mat(&mut fb, &adw, f16_f);
        put_vec32(&mut fb, &adb);
        put_lock_mat(&mut fb, &uw, d, ra, frm_fmt);
        put_vec32(&mut fb, &ub);
        put_fddt_mat(&mut fb, &sw, f16_f);
        put_vec32(&mut fb, &sb);
    }
    let late_f_off = owner_bytes + fb.len() as u64;
    let lf_nw = rand_vec(&mut rng, w, 0.15, 1.0);
    let lf_nb = rand_vec(&mut rng, w, 0.05, 0.0);
    let lf_wy = rand_vec(&mut rng, lh * w, 0.20, 0.0);
    let lf_wf = rand_vec(&mut rng, lh * 4, 0.30, 0.0);
    let lf_mb = rand_vec(&mut rng, lh, 0.05, 0.0);
    let lf_ow = rand_vec(&mut rng, w * lh, 0.20, 0.0);
    let lf_ob = rand_vec(&mut rng, w, 0.05, 0.0);
    let lf_sw = rand_vec(&mut rng, 2 * w * 4, 0.30, 0.0);
    let lf_sb = rand_vec(&mut rng, 2 * w, 0.05, 0.0);
    put_vec32(&mut fb, &lf_nw);
    put_vec32(&mut fb, &lf_nb);
    put_lock_mat(&mut fb, &lf_wy, lh, w, frm_fmt);
    put_fddt_mat(&mut fb, &lf_wf, f16_f);
    put_vec32(&mut fb, &lf_mb);
    put_lock_mat(&mut fb, &lf_ow, w, lh, frm_fmt);
    put_vec32(&mut fb, &lf_ob);
    put_fddt_mat(&mut fb, &lf_sw, f16_f);
    put_vec32(&mut fb, &lf_sb);
    let frame_bytes = fb.len() as u64;

    let mut data = Vec::with_capacity(ob.len() + fb.len());
    data.extend_from_slice(&ob);
    data.extend_from_slice(&fb);
    let dcrc = crc32_update(0xffff_ffff, &data) ^ 0xffff_ffff;

    let mut out = Vec::new();
    out.extend_from_slice(b"OREARLK1");
    put_u32(&mut out, 1); // version
    put_u32(&mut out, 1); // ORE_LOCK_FLAG_CRC32
    put_u32(&mut out, dtype_u32);
    put_u32(&mut out, net.layers as u32);
    put_u32(&mut out, w as u32);
    put_u32(&mut out, 256);
    put_u32(&mut out, 4);
    put_u32(&mut out, rf as u32);
    put_u32(&mut out, ra as u32);
    put_u32(&mut out, op as u32);
    put_u32(&mut out, lh as u32);
    put_u32(&mut out, 1); // late_fddt_stride = 1 for Scribe
    put_u32(&mut out, dcrc);
    put_u32(&mut out, 0); // header crc placeholder
    out.extend_from_slice(&model_sha256);
    put_u64(&mut out, late_o_off);
    put_u64(&mut out, late_f_off);
    put_u64(&mut out, owner_bytes);
    put_u64(&mut out, frame_bytes);
    for k in 0..net.layers {
        put_u32(&mut out, k as u32);
        put_u32(&mut out, d as u32);
        put_u32(&mut out, 1);
        put_u32(&mut out, 0);
        put_u64(&mut out, o_off[k]);
        put_u64(&mut out, f_off[k]);
    }
    put_pad64(&mut out);
    let hcrc = crc32_update(crc32_update(0xffff_ffff, &out[..60]), &out[64..]) ^ 0xffff_ffff;
    out[60..64].copy_from_slice(&hcrc.to_le_bytes());
    out.extend_from_slice(&data);
    out
}

fn write_bytes(path: &Path, bytes: &[u8]) {
    std::fs::write(path, bytes).expect("write test fixture");
}

// ---------------------------------------------------------------------------
// VoiceCleaner tests
// ---------------------------------------------------------------------------

#[test]
fn cleaner_rejects_missing_corrupt_truncated_and_nan_files() {
    let dir = tempfile::tempdir().unwrap();
    let (shape, widths) = tiny_cleaner_shape();

    // Missing file
    assert!(matches!(
        VoiceCleaner::open(&dir.path().join("missing.bin")),
        Err(EngineError::Load(_))
    ));
    // Wrong magic
    let bad_magic = dir.path().join("bad_magic.bin");
    write_bytes(&bad_magic, b"NOTCLEAN1234567890123456");
    assert!(matches!(
        VoiceCleaner::open_with_shape(&bad_magic, &shape),
        Err(EngineError::Load(_))
    ));
    // Truncated CLEANER8
    let mut valid = build_synthetic_cleaner(&shape, &widths, true, true, 0x1111, None);
    let trunc = dir.path().join("trunc.bin");
    write_bytes(&trunc, &valid[..valid.len() - 7]);
    assert!(matches!(
        VoiceCleaner::open_with_shape(&trunc, &shape),
        Err(EngineError::Load(_))
    ));
    // Bad band width sum
    let bad_bins = dir.path().join("bad_bins.bin");
    valid[12..16].copy_from_slice(&10i32.to_le_bytes());
    write_bytes(&bad_bins, &valid);
    assert!(matches!(
        VoiceCleaner::open_with_shape(&bad_bins, &shape),
        Err(EngineError::Load(_))
    ));
    // NaN weight inside CLEANER1 and CLEANER8
    for small in [false, true] {
        let nan_bytes = build_synthetic_cleaner(&shape, &widths, small, true, 0x2222, Some(0));
        let nan_path = dir.path().join(format!("nan_{small}.bin"));
        write_bytes(&nan_path, &nan_bytes);
        assert!(matches!(
            VoiceCleaner::open_with_shape(&nan_path, &shape),
            Err(EngineError::Load(_))
        ));
    }
}

#[test]
fn cleaner_f32_and_8bit_owner_oneshot_streaming_abort_and_concurrency() {
    let dir = tempfile::tempdir().unwrap();
    let (shape, widths) = tiny_cleaner_shape();
    let owner_clip = speech_like(CLEANER_MAX_OWNER + 4000, 140.0, 0xabc1);
    let clip = speech_like(24_000, 140.0, 0xabc2);

    for small in [false, true] {
        let bytes = build_synthetic_cleaner(&shape, &widths, small, true, 0x3333, None);
        let path = dir.path().join(format!("cleaner_{small}.bin"));
        write_bytes(&path, &bytes);
        let cleaner = VoiceCleaner::open_with_shape(&path, &shape).expect("open synthetic cleaner");

        // Owner extraction boundaries
        assert!(matches!(
            cleaner.owner(&owner_clip[..CLEANER_MIN_OWNER - 1]),
            Err(EngineError::Run(_))
        ));
        let mut with_nan = owner_clip[..CLEANER_MIN_OWNER].to_vec();
        with_nan[10] = f32::NAN;
        assert!(matches!(cleaner.owner(&with_nan), Err(EngineError::Run(_))));

        let owner_10s = cleaner.owner(&owner_clip[..CLEANER_MAX_OWNER]).unwrap();
        let owner_over = cleaner.owner(&owner_clip).unwrap();
        assert_eq!(owner_10s.len(), CLEANER_OWNER_DIM);
        assert!(owner_10s.iter().all(|v| v.is_finite()));
        assert_eq!(owner_10s, owner_over, "samples past 10 s must be ignored");

        // One-shot boundaries
        assert!(matches!(
            cleaner.run(&clip[..CLEANER_MIN_SAMPLES - 1], &owner_10s, 1),
            Err(EngineError::Run(_))
        ));
        assert!(matches!(
            cleaner.run(&clip[..CLEANER_MIN_SAMPLES], &[0.0; 10], 1),
            Err(EngineError::Run(_))
        ));

        let min_out = cleaner
            .run(&clip[..CLEANER_MIN_SAMPLES], &owner_10s, 1)
            .unwrap();
        assert_eq!(min_out.len(), CLEANER_MIN_SAMPLES);

        let oneshot = cleaner.run(&clip, &owner_10s, 2).unwrap();
        assert_eq!(oneshot.len(), clip.len());
        assert!(oneshot.iter().all(|v| v.is_finite()));

        // Deferred streaming (piece_seconds = 0) equals one-shot bit-for-bit.
        let mut deferred = cleaner.begin_take(&owner_10s, 0.0, 0.0, 2).unwrap();
        for chunk in clip.chunks(4_000) {
            deferred.hear(chunk, None).unwrap();
        }
        assert_eq!(deferred.heard(), clip.len());
        let deferred_out = deferred.finish(None).unwrap();
        assert_eq!(deferred_out, oneshot);

        // Live streaming produces partial cleaned samples that match finish bit-for-bit.
        let mut live = cleaner.begin_take(&owner_10s, 0.5, 0.25, 2).unwrap();
        for chunk in clip.chunks(4_000) {
            live.hear(chunk, None).unwrap();
        }
        let early_count = live.cleaned_count(0);
        assert!(
            early_count > 0,
            "live take should clean ready pieces before finish"
        );
        let early_slice = live.cleaned_so_far(0, early_count);
        assert_eq!(early_slice.len(), early_count);
        let live_full = live.finish(None).unwrap();
        assert_eq!(live_full.len(), clip.len());
        assert_eq!(
            &live_full[..early_count],
            early_slice.as_slice(),
            "cleaned_so_far samples must stay bit-identical in finish"
        );

        // Short streaming take is refused cleanly on finish.
        let mut short = cleaner.begin_take(&owner_10s, 2.0, 1.0, 1).unwrap();
        short.hear(&clip[..CLEANER_MIN_SAMPLES - 1], None).unwrap();
        assert!(matches!(short.finish(None), Err(EngineError::Run(_))));

        // Cancellation stops hear and finish cleanly.
        let stop = AtomicBool::new(true);
        let mut aborted = cleaner.begin_take(&owner_10s, 0.5, 0.25, 1).unwrap();
        assert!(matches!(
            aborted.hear(&clip[..4_000], Some(&stop)),
            Err(EngineError::Cancelled)
        ));
        assert!(matches!(
            aborted.finish(Some(&stop)),
            Err(EngineError::Cancelled)
        ));

        // Concurrent takes sharing one cloned VoiceCleaner stay deterministic.
        let c1 = cleaner.clone();
        let c2 = cleaner.clone();
        let o1 = owner_10s.clone();
        let o2 = owner_10s.clone();
        let a1 = clip.clone();
        let a2 = clip.clone();
        let h1 = std::thread::spawn(move || c1.run(&a1, &o1, 1).unwrap());
        let h2 = std::thread::spawn(move || c2.run(&a2, &o2, 1).unwrap());
        assert_eq!(h1.join().unwrap(), oneshot);
        assert_eq!(h2.join().unwrap(), oneshot);
    }
}

// ---------------------------------------------------------------------------
// Scribe + .orearlk Lock + plain FDDT tests
// ---------------------------------------------------------------------------

#[test]
fn scribe_lock_sidecar_auto_probe_all_dtypes_and_plain_fddt_conditioning() {
    let dir = tempfile::tempdir().unwrap();
    let net = SynthScribeNet::new(0x5c21_be01);
    let (gguf_bytes, model_sha) = net.serialize(&[6, 8]);
    let model_path = dir.path().join("scribe-test.gguf");
    write_bytes(&model_path, &gguf_bytes);

    // Without a sidecar: untaught, knows en/fr, writes_clean == true.
    let mut scribe = Scribe::open(&model_path, 2).expect("open synthetic scribe");
    assert!(!scribe.has_lock());
    assert_eq!(scribe.lock_dtype(), None);
    assert!(scribe.knows("en"));
    assert!(scribe.knows("fr"));
    assert!(!scribe.knows("ru"));
    assert!(scribe.writes_clean());

    let audio = speech_like(16_000, 160.0, 0x7777);
    let watch = SecondWatch::default();

    // Baseline untaught reading (verbatim and clean).
    let base_verbatim = scribe
        .read_with_options(
            &audio,
            Some("en"),
            "",
            ScribeReadOptions {
                clean: false,
                must_speak: false,
                speaker_cond: None,
            },
            &watch,
        )
        .unwrap();
    let base_clean = scribe
        .read_with_options(
            &audio,
            Some("en"),
            "",
            ScribeReadOptions {
                clean: true,
                must_speak: true,
                speaker_cond: None,
            },
            &watch,
        )
        .unwrap();
    assert!(base_verbatim.timings.encoder_ms >= 0.0);
    assert!(base_clean.timings.encoder_ms >= 0.0);

    // Split encode + decode matches read_with_options identically.
    scribe.encode(&audio, None, &watch).unwrap();
    let split = scribe
        .decode(Some("en"), &base_clean.text, true, true, &watch)
        .unwrap();
    assert_eq!(split.text, base_clean.text);
    assert_eq!(split.runaway, base_clean.runaway);

    // Attach all 4 OREARLK1 dtypes via load_lock_bytes, verify dtype, conditioning,
    // voiced=2.0 clamp parity with voiced=1.0, and RAII cleanup after call.
    let mut owner_rng = Rng::new(0x9001);
    let owner_emb: Vec<f32> = (0..SPEAKER_DIM).map(|_| owner_rng.next_f32()).collect();
    let steps = 16usize;
    let mut plain_fddt_v1 = Vec::with_capacity(steps * SPEAKER_FDDT_DIM);
    let mut plain_fddt_v2 = Vec::with_capacity(steps * SPEAKER_FDDT_DIM);
    for t in 0..steps {
        let sim_s = 0.75 - 0.02 * t as f32;
        let sim_l = 0.70 - 0.01 * t as f32;
        let rel_e = 0.25;
        plain_fddt_v1.extend_from_slice(&[sim_s, sim_l, rel_e, 1.0]);
        plain_fddt_v2.extend_from_slice(&[sim_s, sim_l, rel_e, SPEAKER_OWNER_PART]);
    }

    for dtype in [
        ScribeLockDtype::F32,
        ScribeLockDtype::F16,
        ScribeLockDtype::Q8_0,
        ScribeLockDtype::Q4Q8,
    ] {
        let lock_bytes = build_synthetic_lock(&net, model_sha, dtype, 0x4242);
        scribe.load_lock_bytes(Some(&lock_bytes)).unwrap();
        assert!(scribe.has_lock());
        assert_eq!(scribe.lock_dtype(), Some(dtype));

        let cond_v1 = SpeakerConditioning {
            owner_embedding: &owner_emb,
            fddt: Some(&plain_fddt_v1),
            fddt_steps: steps,
        };
        let cond_v2 = SpeakerConditioning {
            owner_embedding: &owner_emb,
            fddt: Some(&plain_fddt_v2),
            fddt_steps: steps,
        };
        let r1 = scribe
            .read_with_options(
                &audio,
                Some("en"),
                "",
                ScribeReadOptions {
                    clean: true,
                    must_speak: true,
                    speaker_cond: Some(cond_v1),
                },
                &watch,
            )
            .unwrap();
        let r2 = scribe
            .read_with_options(
                &audio,
                Some("en"),
                "",
                ScribeReadOptions {
                    clean: true,
                    must_speak: true,
                    speaker_cond: Some(cond_v2),
                },
                &watch,
            )
            .unwrap();
        assert_eq!(
            r1.text, r2.text,
            "ORE_SPEAKER_OWNER_PART (2.0) must clamp identically to 1.0 for {dtype:?}"
        );

        // Immediately following unconditioned call must match untaught baseline
        // because ScribeCallGuard cleared conditioning on exit.
        let uncond = scribe
            .read_with_options(
                &audio,
                Some("en"),
                "",
                ScribeReadOptions {
                    clean: true,
                    must_speak: true,
                    speaker_cond: None,
                },
                &watch,
            )
            .unwrap();
        assert_eq!(
            uncond.text, base_clean.text,
            "speaker conditioning must never leak to subsequent unconditioned takes"
        );
    }

    // Invalid conditioning when Lock is loaded is rejected cleanly.
    let bad_cond = SpeakerConditioning {
        owner_embedding: &[0.1; 10],
        fddt: Some(&plain_fddt_v1),
        fddt_steps: steps,
    };
    assert!(matches!(
        scribe.read_with_options(
            &audio,
            Some("en"),
            "",
            ScribeReadOptions {
                clean: true,
                must_speak: false,
                speaker_cond: Some(bad_cond),
            },
            &watch,
        ),
        Err(EngineError::Run(_))
    ));

    // Wrong-model SHA and corrupt checksum are rejected.
    let mut wrong_sha = model_sha;
    wrong_sha[0] ^= 0xff;
    let wrong_lock = build_synthetic_lock(&net, wrong_sha, ScribeLockDtype::Q4Q8, 0x4242);
    assert!(matches!(
        scribe.load_lock_bytes(Some(&wrong_lock)),
        Err(EngineError::Load(_))
    ));
    let mut bad_crc = build_synthetic_lock(&net, model_sha, ScribeLockDtype::Q4Q8, 0x4242);
    let last = bad_crc.len() - 1;
    bad_crc[last] ^= 0x55;
    assert!(matches!(
        scribe.load_lock_bytes(Some(&bad_crc)),
        Err(EngineError::Load(_))
    ));

    // Detach lock and trim scratch buffers.
    scribe.load_lock_bytes(None).unwrap();
    assert!(!scribe.has_lock());
    assert_eq!(scribe.lock_dtype(), None);
    scribe.trim();

    // Cancelled watch refuses immediately.
    let cancelled = SecondWatch::default();
    cancelled.cancel();
    assert!(matches!(
        scribe.read_with_options(
            &audio,
            Some("en"),
            "",
            ScribeReadOptions::default(),
            &cancelled
        ),
        Err(EngineError::Cancelled)
    ));
    assert!(matches!(
        scribe.encode(&audio, None, &cancelled),
        Err(EngineError::Cancelled)
    ));

    // Auto-probe beside model via SecondReader::scribe: valid sidecar auto-loads.
    let sidecar_path = dir.path().join("scribe-test.orearlk");
    let valid_lock = build_synthetic_lock(&net, model_sha, ScribeLockDtype::Q4Q8, 0x4242);
    write_bytes(&sidecar_path, &valid_lock);
    let mut reader = SecondReader::scribe(&model_path, 2).expect("auto-probe valid sidecar");
    assert!(reader.has_lock());
    assert!(reader.writes_clean());
    assert_eq!(
        reader.as_scribe().unwrap().lock_dtype(),
        Some(ScribeLockDtype::Q4Q8)
    );
    let _ = reader
        .read_scribe(
            &audio,
            "",
            ScribeReadOptions {
                clean: true,
                must_speak: false,
                speaker_cond: Some(SpeakerConditioning {
                    owner_embedding: &owner_emb,
                    fddt: Some(&plain_fddt_v1),
                    fddt_steps: steps,
                }),
            },
            &watch,
        )
        .unwrap();
    reader.load_lock(None).unwrap();
    assert!(!reader.has_lock());
    reader.load_lock(Some(&sidecar_path)).unwrap();
    assert!(reader.has_lock());

    // Tree-140 engine rule: a damaged sidecar lying beside a Scribe model is left
    // alone on auto-probe so Scribe still opens and reads without Lock, while an
    // explicit `load_lock` call still fails loudly. Windows writes over no file
    // that somebody still has open, so the first reader goes away before that.
    drop(reader);
    write_bytes(&sidecar_path, &bad_crc);
    let mut fallback =
        SecondReader::scribe(&model_path, 2).expect("damaged sidecar is skipped on auto-probe");
    assert!(!fallback.has_lock());
    assert!(matches!(
        fallback.load_lock(Some(&sidecar_path)),
        Err(EngineError::Load(_))
    ));
}

#[test]
fn scribe_without_clean_style_reports_writes_clean_false() {
    let dir = tempfile::tempdir().unwrap();
    let net = SynthScribeNet::new(0x5c21_be02);
    let (gguf_bytes, _) = net.serialize(&[6]); // single verbatim style token
    let path = dir.path().join("verbatim-only.gguf");
    write_bytes(&path, &gguf_bytes);

    let scribe = Scribe::open(&path, 1).expect("open verbatim-only scribe");
    assert!(!scribe.writes_clean());
}

// ---------------------------------------------------------------------------
// SpeakerEmbedder rows, voices, work_ahead, forget, and slicing tests
// ---------------------------------------------------------------------------

#[test]
fn speaker_rows_voices_work_ahead_forget_and_slicing() {
    let spk = SpeakerEmbedder::open_synthetic(2).expect("open synthetic speaker");
    let owner_clip = speech_like(48_000, 130.0, 0x1010);
    let take_clip = speech_like(64_000, 130.0, 0x2020);

    let owner_emb = spk.embed(&owner_clip).unwrap();
    assert_eq!(owner_emb.len(), SPEAKER_DIM);

    // build_fddt_with_voices captures rows + whole voice matching embed().
    let (fddt, voices) = spk
        .build_fddt_with_voices(&take_clip, Some(&owner_emb), None)
        .unwrap();
    assert!(fddt.steps >= 45);
    assert_eq!(fddt.features.len(), fddt.steps * SPEAKER_FDDT_DIM);
    assert!(voices.voiced > 0);
    let direct_emb = spk.embed(&take_clip).unwrap();
    let whole = voices.whole_voice().expect("whole voice populated");
    for (&a, &b) in direct_emb.iter().zip(whole.iter()) {
        assert!((a - b).abs() < 1e-5, "whole voice should match embed()");
    }
    assert_eq!(spk.last_voices(), voices);

    // Single zero-handicap mark is bit-identical to build_fddt_with_voices.
    let (fddt_marks, voices_marks) = spk
        .build_fddt_marks_with_voices(&take_clip, &[owner_emb.as_slice()], &[0.0], None)
        .unwrap();
    assert_eq!(fddt_marks.features, fddt.features);
    assert_eq!(fddt_marks.steps, fddt.steps);
    assert_eq!(fddt_marks.best_prototype, 0);
    assert_eq!(voices_marks, voices);

    // A cleaner pass can use different reductions. A subsequent ordinary
    // speaker pass must still give the exact original rows and whole voice.
    let (optional, optional_voices) = spk.try_helper_voices(&take_clip, &owner_emb, None).unwrap();
    assert_eq!(optional.steps, fddt.steps);
    assert!(optional.features.iter().all(|v| v.is_finite()));
    assert!(optional_voices.whole_voice().is_some());
    let (again, after) = spk
        .build_fddt_with_voices(&take_clip, Some(&owner_emb), None)
        .unwrap();
    assert_eq!(again, fddt);
    assert_eq!(after, voices);

    // count_voices runs standalone without an owner sample.
    let counted = spk.count_voices(&take_clip).unwrap();
    assert!(counted.voiced > 0);
    assert!(counted.whole_voice().is_some());

    // work_ahead on growing prefixes leaves final FDDT and voices bit-identical.
    spk.work_ahead(&take_clip[..24_000], None).unwrap();
    spk.work_ahead(&take_clip[..48_000], None).unwrap();
    let (fddt_ahead, voices_ahead) = spk
        .build_fddt_with_voices(&take_clip, Some(&owner_emb), None)
        .unwrap();
    assert_eq!(fddt_ahead, fddt);
    assert_eq!(voices_ahead, voices);
    spk.forget();

    // Cancelled work_ahead returns Cancelled.
    let stop = AtomicBool::new(true);
    assert!(matches!(
        spk.work_ahead(&take_clip, Some(&stop)),
        Err(EngineError::Cancelled)
    ));

    // FDDT slicing matches SpeakerConditioning.sliced(startSample:endSample:).
    let empty_sliced = fddt.slice(5_000, 5_000);
    assert_eq!(empty_sliced.steps, 0);
    assert!(empty_sliced.features.is_empty());

    let reversed = fddt.slice(5_000, 1_000);
    assert_eq!(reversed.steps, 0);

    let first_row = fddt.slice(0, SPEAKER_STEP_SAMPLES);
    assert_eq!(first_row.steps, 1);
    assert_eq!(first_row.features, fddt.features[0..SPEAKER_FDDT_DIM]);

    let mid = fddt.slice(SPEAKER_STEP_SAMPLES, 2 * SPEAKER_STEP_SAMPLES + 1);
    assert_eq!(mid.steps, 2);
    assert_eq!(
        mid.features,
        fddt.features[SPEAKER_FDDT_DIM..3 * SPEAKER_FDDT_DIM]
    );

    let clamped = fddt.slice(0, take_clip.len() * 4);
    assert_eq!(clamped, fddt);

    let marks_sliced = SpeakerFddtMarks {
        features: fddt.features.clone(),
        steps: fddt.steps,
        best_prototype: 2,
    }
    .slice(SPEAKER_STEP_SAMPLES, 3 * SPEAKER_STEP_SAMPLES);
    assert_eq!(marks_sliced.steps, 2);
    assert_eq!(marks_sliced.best_prototype, 2);

    let zero = SpeakerFddt {
        features: Vec::new(),
        steps: 0,
    };
    assert_eq!(zero.slice(0, 16_000).steps, 0);
}

#[test]
fn scribe_stream_yields_cleanly_at_keyup_without_losing_prefix_and_finishes_tail() {
    let dir = tempfile::tempdir().unwrap();
    let net = SynthScribeNet::new(0x5c21_be77);
    let (gguf_bytes, _) = net.serialize(&[6, 7]);
    let model_path = dir.path().join("scribe-stream.gguf");
    write_bytes(&model_path, &gguf_bytes);

    let mut scribe = Scribe::open(&model_path, 2).expect("open scribe");
    // 2.0 s speech + 0.4 s silence pause (triggers live clause commit) + 1.5 s tail.
    let mut audio = speech_like(32_000, 180.0, 0x7711);
    audio.extend(std::iter::repeat_n(0.0_f32, 6_400));
    audio.extend(speech_like(24_000, 210.0, 0x8822));
    let stop = AtomicBool::new(false);
    let key_up = AtomicBool::new(false);

    let mut stream = scribe.stream(1, 2, true).expect("open clean scribe stream");
    let fed = stream
        .push_until(&audio[..40_000], &stop, &key_up)
        .expect("push prefix with live pause commit");
    assert_eq!(fed, 40_000);
    let committed_before_keyup = stream.text();
    let before = stream.text_end();
    assert!(before < fed);
    assert_eq!(before == 0, committed_before_keyup.is_empty());

    // Yielding on key_up returns 0 without invalidating committed prefix.
    key_up.store(true, std::sync::atomic::Ordering::Relaxed);
    let yielded = stream
        .push_until(&audio[40_000..], &stop, &key_up)
        .expect("yield cleanly on key_up");
    assert_eq!(yielded, 0);
    assert_eq!(stream.text(), committed_before_keyup);

    // Finishing with the remaining tail succeeds cleanly and keeps prefix.
    let watch = SecondWatch::default();
    let (final_text, through) = stream
        .finish_with_endpoint(&audio[40_000..], "hello world", &watch)
        .expect("finish tail after yield");
    assert!(
        final_text.starts_with(&committed_before_keyup),
        "committed live prefix must be preserved across key-up yield"
    );

    assert!((before..=audio.len()).contains(&through));
    if final_text == committed_before_keyup {
        assert_eq!(through, before);
    }

    // Cancelled stream refuses cleanly.
    let mut stream2 = scribe.stream(1, 2, true).expect("open second stream");
    stop.store(true, std::sync::atomic::Ordering::Relaxed);
    assert!(matches!(
        stream2.push_until(&audio[..3200], &stop, &AtomicBool::new(false)),
        Err(EngineError::Cancelled)
    ));
}

#[test]
fn startup_speed_probe_measures_all_three_kernels_within_budget() {
    let probe = crate::probe_machine_speed(2, 150).expect("probe succeeds without models");
    assert_eq!(probe.kernels, crate::processor_kernels());
    assert!(probe.logical_cpus >= 1);
    assert_eq!(probe.threads, 2);
    assert!(probe.cleaner_gops.is_finite() && probe.cleaner_gops > 0.0);
    assert!(probe.english_gops.is_finite() && probe.english_gops > 0.0);
    assert!(probe.russian_gops.is_finite() && probe.russian_gops > 0.0);
    assert!(probe.elapsed_ms > 0 && probe.elapsed_ms < 2_000);
}

#[test]
fn startup_speed_probe_uses_allowed_processors() {
    let allowed = std::thread::available_parallelism().map_or(1, usize::from);
    let probe = crate::probe_machine_speed(0, 120).expect("probe succeeds without models");
    assert_eq!(probe.logical_cpus, allowed);
    assert_eq!(probe.threads, allowed.min(8));

    #[cfg(target_os = "linux")]
    if allowed > 1 && std::env::var_os("OPENRAMBLE_PROBE_AFFINITY_CHILD").is_none() {
        let exe = std::env::current_exe().expect("test binary path");
        let output = std::process::Command::new("taskset")
            .args(["-c", "0"])
            .arg(exe)
            .args([
                "--exact",
                "chain_tests::startup_speed_probe_uses_allowed_processors",
                "--nocapture",
            ])
            .env("OPENRAMBLE_PROBE_AFFINITY_CHILD", "1")
            .output();
        if let Ok(out) = output {
            let stdout = String::from_utf8_lossy(&out.stdout);
            let stderr = String::from_utf8_lossy(&out.stderr);
            assert!(
                out.status.success() && stdout.contains("1 passed"),
                "taskset-limited probe failed:\nstdout:\n{stdout}\nstderr:\n{stderr}"
            );
        }
    }
}

#[test]
fn speaker_try_work_ahead_and_try_forget_leave_ordinary_pass_exact() {
    let spk = SpeakerEmbedder::open_synthetic(2).expect("open synthetic speaker");
    let owner_clip = speech_like(48_000, 130.0, 0x3030);
    let take_clip = speech_like(48_000, 130.0, 0x4040);
    let owner_emb = spk.embed(&owner_clip).unwrap();
    let (expected, _) = spk
        .build_fddt_with_voices(&take_clip, Some(&owner_emb), None)
        .unwrap();

    let stop = AtomicBool::new(true);
    assert!(matches!(
        spk.try_work_ahead(&take_clip, Some(&stop)),
        Err(EngineError::Cancelled)
    ));
    spk.try_work_ahead(&take_clip[..24_000], None).unwrap();
    spk.try_forget();
    let (after, _) = spk
        .build_fddt_with_voices(&take_clip, Some(&owner_emb), None)
        .unwrap();
    assert_eq!(after, expected);
}
