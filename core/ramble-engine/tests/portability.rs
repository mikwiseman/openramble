//! Inspect the very objects linked by this Cargo run. This catches accidental
//! target-specific code without needing a packaged Tauri application.
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
#[test]
fn desktop_objects_pass_the_release_portability_check() {
    let script = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../scripts/check-desktop-portability.sh");
    let result = std::process::Command::new("bash")
        .arg(script)
        .args(["--objects", env!("OUT_DIR")])
        .output()
        .expect("run the desktop portability check");
    assert!(
        result.status.success(),
        "{}{}",
        String::from_utf8_lossy(&result.stdout),
        String::from_utf8_lossy(&result.stderr)
    );
}
