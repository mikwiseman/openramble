// OpenRamble ORE-Web — WebGPU Compute Shaders (WGSL)
// Zero-network local acoustic front-end and quantized Q4_0 projection kernels.

struct MelParams {
    n_frames: u32,
    n_bins: u32,
    n_mels: u32,
    eps_bits: u32,
};

@group(0) @binding(0) var<uniform> mel_params: MelParams;
@group(0) @binding(1) var<storage, read> power_spec: array<f32>;
@group(0) @binding(2) var<storage, read> mel_filterbank: array<f32>;
@group(0) @binding(3) var<storage, read_write> log_mel_out: array<f32>;

@compute @workgroup_size(64)
fn log_mel_filterbank(@builtin(global_invocation_id) gid: vec3<u32>) {
    let idx = gid.x;
    let total = mel_params.n_frames * mel_params.n_mels;
    if (idx >= total) {
        return;
    }

    let frame = idx / mel_params.n_mels;
    let mel = idx % mel_params.n_mels;
    let spec_base = frame * mel_params.n_bins;
    let fb_base = mel * mel_params.n_bins;

    var acc: f32 = 0.0;
    for (var bin: u32 = 0u; bin < mel_params.n_bins; bin = bin + 1u) {
        acc = acc + power_spec[spec_base + bin] * mel_filterbank[fb_base + bin];
    }

    let eps = max(bitcast<f32>(mel_params.eps_bits), 1e-10);
    log_mel_out[idx] = log(max(acc, eps));
}

// Quantized Q4_0 Matrix-Vector Multiply
// Layout: each row has `n_blocks = cols / 32` blocks.
// Each block packs 32 x 4-bit unsigned nibbles (centered by -8) into 4 u32 words
// (8 nibbles per u32, low nibble first per byte) plus one f32 scale factor.

struct MatVecParams {
    rows: u32,
    cols: u32,
    blocks_per_row: u32,
    _pad: u32,
};

@group(0) @binding(0) var<uniform> mv_params: MatVecParams;
@group(0) @binding(1) var<storage, read> q4_words: array<u32>;
@group(0) @binding(2) var<storage, read> q4_scales: array<f32>;
@group(0) @binding(3) var<storage, read> x_vec: array<f32>;
@group(0) @binding(4) var<storage, read_write> y_out: array<f32>;

@compute @workgroup_size(64)
fn matvec_q4_0(@builtin(global_invocation_id) gid: vec3<u32>) {
    let row = gid.x;
    if (row >= mv_params.rows) {
        return;
    }

    var sum: f32 = 0.0;
    let row_block_base = row * mv_params.blocks_per_row;

    for (var b: u32 = 0u; b < mv_params.blocks_per_row; b = b + 1u) {
        let block_idx = row_block_base + b;
        let scale = q4_scales[block_idx];
        let word_base = block_idx * 4u;
        let col_base = b * 32u;

        var block_dot: f32 = 0.0;
        for (var w: u32 = 0u; w < 4u; w = w + 1u) {
            let packed = q4_words[word_base + w];
            for (var n: u32 = 0u; n < 8u; n = n + 1u) {
                let shift = n * 4u;
                let nibble = (packed >> shift) & 0xFu;
                let weight = f32(i32(nibble) - 8);
                let col = col_base + w * 8u + n;
                if (col < mv_params.cols) {
                    block_dot = block_dot + weight * x_vec[col];
                }
            }
        }
        sum = sum + block_dot * scale;
    }

    y_out[row] = sum;
}
