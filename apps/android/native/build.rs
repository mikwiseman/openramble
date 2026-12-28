use std::path::Path;

const SOURCES: [&str; 22] = [
    "ore.c",
    "ore_addon.c",
    "ore_backend.c",
    "ore_cpu.c",
    "ore_decoder.c",
    "ore_dsp.c",
    "ore_encoder.c",
    "ore_gguf.c",
    "ore_heads.c",
    "ore_hints.c",
    "ore_kernels_avx2.c",
    "ore_kernels_generic.c",
    "ore_kernels_neon.c",
    "ore_kernels_sse.c",
    "ore_lm.c",
    "ore_longform.c",
    "ore_mel.c",
    "ore_model.c",
    "ore_speaker.c",
    "ore_stream.c",
    "ore_threads.c",
    "ore_trie.c",
];

fn main() {
    let engine = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../engine");
    println!("cargo:rerun-if-changed={}", engine.join("src").display());
    println!(
        "cargo:rerun-if-changed={}",
        engine.join("include").display()
    );

    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let target_arch = std::env::var("CARGO_CFG_TARGET_ARCH").unwrap_or_default();

    let mut build = cc::Build::new();
    build
        .include(engine.join("include"))
        .opt_level(3)
        .warnings(false)
        .std("c11")
        .flag("-ffp-contract=off")
        .define("ORE_NO_METAL", None);

    if target_arch == "x86_64" && target_os != "macos" {
        build.flag("-march=x86-64");
    }
    if target_os != "macos" && target_os != "windows" {
        build
            .define("_POSIX_C_SOURCE", "200809L")
            .define("_DEFAULT_SOURCE", None);
    }

    for source in SOURCES {
        build.file(engine.join("src").join(source));
    }

    build.compile("ore");

    if target_os == "android" || target_os == "linux" {
        println!("cargo:rustc-link-lib=m");
    }
}
