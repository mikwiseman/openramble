//! Compiles the recognition engine in `engine/` into this crate.
//!
//! The engine is plain C with no dependencies, so there is nothing to
//! configure and nothing of the build machine to keep out: every file is
//! compiled for the baseline processor, and the kernels for newer instruction
//! sets say so function by function and are chosen when a model is opened.
//! The flags are the ones `engine/CMakeLists.txt` uses.

use std::path::Path;

/// `ore_mics.c` is not among them: only the Mac app joins three microphones,
/// and Microsoft's compiler doesn't know its atomics.
const SOURCES: &[&str] = &[
    "ore.c",
    "ore_addon.c",
    "ore_backend.c",
    "ore_cleaner.c",
    "ore_cpu.c",
    "ore_decoder.c",
    "ore_dsp.c",
    "ore_ear.c",
    "ore_ear_lock.c",
    "ore_ear_vocab.c",
    "ore_encoder.c",
    "ore_eyes.c",
    "ore_eyes_cache.c",
    "ore_eyes_generic.c",
    "ore_eyes_i8mm.c",
    "ore_eyes_neon.c",
    "ore_eyes_sme2.c",
    "ore_eyes_x86.c",
    "ore_kernels_eyes_x86.c",
    "ore_gguf.c",
    "ore_guard.c",
    "ore_heads.c",
    "ore_hints.c",
    "ore_kernels_generic.c",
    "ore_kernels_neon.c",
    "ore_kernels_sse.c",
    "ore_lid.c",
    "ore_lm.c",
    "ore_longform.c",
    "ore_mel.c",
    "ore_mine.c",
    "ore_model.c",
    "ore_mouth_cut.c",
    "ore_mouth_track_anchor_klt.c",
    "ore_mouth_track_iclk.c",
    "ore_mouth_track_klt.c",
    "ore_mouth_track_zncc.c",
    "ore_mouth_tracker.c",
    "ore_scribe.c",
    "ore_scribe_mouth.c",
    "ore_second_stream.c",
    "ore_speaker.c",
    "ore_stream.c",
    "ore_threads.c",
    "ore_trie.c",
];
/// The one file MSVC must be told the instruction set of: every other
/// compiler takes it from a function attribute.
const AVX2_SOURCE: &str = "ore_kernels_avx2.c";

fn main() {
    let engine = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../engine");
    println!("cargo:rerun-if-changed={}", engine.join("src").display());
    println!(
        "cargo:rerun-if-changed={}",
        engine.join("include").display()
    );

    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let target_arch = std::env::var("CARGO_CFG_TARGET_ARCH").unwrap_or_default();

    let separate = target_arch == "x86_64" && matches!(target_os.as_str(), "windows" | "linux");
    let common = || {
        let mut build = cc::Build::new();
        build
            .include(engine.join("include"))
            // Always optimized: a debug build of the app must not wait ten
            // times as long for its words, and the tests time recognition.
            .opt_level(3)
            .warnings(false)
            .define("ORE_NO_METAL", None);
        if separate {
            build.define("ORE_SEPARATE_HELPERS", None);
        }
        if build.get_compiler().is_like_msvc() {
            // The sources are UTF-8, whatever the machine's own code page.
            build.flag("/fp:precise").flag("/utf-8");
        } else {
            // No contraction: the code names its fused multiply-adds itself,
            // which is what keeps every kernel set giving the same numbers.
            build.std("c11").flag("-ffp-contract=off");
            // The baseline is named. Left to the compiler it is whatever the
            // distribution chose, and Ubuntu 26.04's compiler assumes AVX.
            // A Mac keeps Apple's own baseline, which every Intel Mac meets.
            if target_arch == "x86_64" && target_os != "macos" {
                build.flag("-march=x86-64");
            }
            if target_os != "macos" && target_os != "windows" {
                build
                    .define("_POSIX_C_SOURCE", "200809L")
                    .define("_DEFAULT_SOURCE", None);
            }
        }
        build
    };

    let mut build = common();
    for source in SOURCES {
        build.file(engine.join("src").join(source));
    }
    let msvc = build.get_compiler().is_like_msvc();
    let mut kernels = vec![engine.join("src").join(AVX2_SOURCE)];
    if separate {
        build.file(engine.join("src/ore_helper_speaker.c"));
        kernels.push(engine.join("src/ore_kernels_voice_avx2.c"));
    }
    if msvc && target_arch == "x86_64" {
        let mut avx2 = common();
        avx2.flag("/arch:AVX2").files(kernels).compile("ore_avx2");
    } else {
        build.files(kernels);
    }
    build.compile("ore");
    if target_os == "macos" {
        println!("cargo:rustc-link-lib=framework=Accelerate");
    }
}
