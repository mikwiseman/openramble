//! Room for the ordinary recognizer, a second reader and the person's apps.

#[cfg(target_os = "linux")]
fn installed_gib() -> Option<u64> {
    // Linux excludes reserved pages from MemTotal. Round up to the
    // installed GiB, so a 16 GiB laptop isn't classified as a smaller one.
    let info = std::fs::read_to_string("/proc/meminfo").ok()?;
    let total = info
        .lines()
        .find_map(|line| line.strip_prefix("MemTotal:"))?;
    let kib = total.split_whitespace().next()?.parse::<u64>().ok()?;
    Some(kib.div_ceil(1 << 20))
}

#[cfg(windows)]
#[allow(unsafe_code)]
fn installed_gib() -> Option<u64> {
    let mut kib = 0;
    // SAFETY: this synchronous Windows API writes one ULONGLONG to the
    // supplied pointer. The value is only used on success.
    let ok = unsafe { winapi::um::sysinfoapi::GetPhysicallyInstalledSystemMemory(&mut kib) };
    (ok != 0).then_some(kib >> 20)
}

#[cfg(not(any(windows, target_os = "linux")))]
fn installed_gib() -> Option<u64> {
    None
}

pub(crate) fn fits_second_reader() -> bool {
    static GIB: std::sync::OnceLock<Option<u64>> = std::sync::OnceLock::new();
    GIB.get_or_init(installed_gib).is_some_and(|gib| gib >= 16)
}
