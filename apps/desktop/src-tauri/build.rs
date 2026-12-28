fn main() {
    // The Mac bundle is the publication switch. A private model has no
    // manifest in Resources, so neither app can offer or download it.
    let resources = std::path::Path::new("../../../Packages/LocalASR/Sources/LocalASR/Resources");
    let out = std::path::PathBuf::from(std::env::var_os("OUT_DIR").unwrap());
    println!("cargo:rerun-if-changed={}", resources.display());
    for language in ["russian", "english"] {
        let name = format!("second-ear-{language}-manifest.json");
        let contents = match std::fs::read(resources.join(&name)) {
            Ok(data) => data,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Vec::new(),
            Err(error) => panic!("cannot read {name}: {error}"),
        };
        std::fs::write(out.join(name), contents).unwrap();
    }
    tauri_build::build()
}
