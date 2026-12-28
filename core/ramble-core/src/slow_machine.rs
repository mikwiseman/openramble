//! One-time first-start machine capability rule for the optional desktop chain.
//!
//! Decides **once** at first start—from a ~1-second kernel throughput
//! measurement (`ore_probe_speed`)—which optional chain parts this computer can
//! run without stalling key-up. The decision is persisted keyed by
//! `(schema_version, kernels, logical_cpus)` and captured immutably per take:
//! it is **never** re-measured or changed in the middle of a take.
//!
//! Always kept on every computer:
//! - **Voice 5.1 + Voice Lock** (primary recognizer and speaker protection).
//!
//! Optional parts left out in order of CPU cost per second of speech (heaviest
//! dropped first), calibrated from real-model post-key-up measurements on x86-64:
//! 1. **Voice Cleaner (`WeSep` 8-bit)** + half-cleaned second reading
//!    (`0.68 s` CPU/s on 1 Zen 2 AVX2 core; `1.5–2.4 s` CPU streaming tail vs
//!    `1,300 ms` hard post-key-up deadline).
//! 2. **English helper (`Scribe` Q3_K_S)**
//!    (`0.35–0.51 s` CPU/s on 1 Zen 2 AVX2 core; `0.7–1.6 s` CPU live tail vs
//!    `350 ms` post-Voice-5.1 patience; falls back to generic scalar `q3k` on SSE).
//! 3. **Russian helper (`LeadingEar` GigaAM Q8_0, <= 30 s, no cleaner)**
//!    (`~0.38 s` CPU/s whole / `0.7–1.2 s` CPU live tail vs `700 + 40*s` ms
//!    budget; keeps SIMD `q80` even on SSE4.1 desktops).

use serde::{Deserialize, Serialize};

/// Persisted schema version for [`CachedChainCapability`]. Bump when the probe
/// geometry or tier thresholds change so existing installs re-measure once.
pub const SLOW_MACHINE_SCHEMA_VERSION: u32 = 1;

/// Target duration of the one-time first-start speed probe (`1,000 ms`).
pub const STARTUP_PROBE_TARGET_MS: u32 = 1_000;

/// Minimum logical CPUs required for live background voice cleaning without
/// starving audio capture and UI while speaking.
pub const MIN_CLEANER_LOGICAL_CPUS: usize = 4;

/// Minimum `q8_gemm` throughput (billions of INT8 ops/s) to enable the WeSep
/// 8-bit Voice Cleaner (`Full` tier).
///
/// Calibrated from Zen 2 AVX2 measurements (`156 GOPS` on 1 core = `679 ms`
/// CPU per second of audio, `1.5–2.4 s` CPU post-key-up streaming tail):
/// `>= 300 GOPS` (4-core AVX2 = `366 GOPS`; AVX-VNNI/AVX-512 = `700+ GOPS`)
/// keeps live cleaning well under real time and the post-key-up tail comfortably
/// below `CLEANER_DEADLINE_MS` (`1,300 ms`), while 2-core AVX2 (`222 GOPS`) and
/// SSE/generic (`1.7–5.8 GOPS`) drop the cleaner cleanly.
pub const MIN_CLEANER_GOPS: f64 = 300.0;

/// Minimum `gemm_q3k` throughput (billions of Q3_K ops/s) to enable the
/// Cohere Scribe English helper (`NoCleaner` or `Full` tier).
///
/// Calibrated from Zen 2 AVX2 measurements (`175 GOPS` on 1 core; `279 GOPS` on
/// 2 cores; `491 GOPS` on 4 cores; `1.5–5.0 GOPS` on SSE/generic where `q3k`
/// uses generic scalar loops): `>= 200 GOPS` keeps live Scribe tails within
/// `ENGLISH_PATIENCE_MS` (`350 ms`) after Voice 5.1.
pub const MIN_ENGLISH_HELPER_GOPS: f64 = 200.0;

/// Minimum `gemm_q80` throughput (billions of Q8_0 ops/s) to enable the GigaAM
/// Russian helper (`<= 30 s`, recorded sound, no cleaner).
///
/// Calibrated from Zen 2 AVX2 (`101 GOPS` on 1 core, `291 GOPS` on 4 cores),
/// SSE4.1 (`102–170 GOPS` on 2–4 cores via SIMD `gemm_q80_sse`), and baseline
/// x86-64 generic (`3.6–10.7 GOPS`): `>= 80 GOPS` keeps GigaAM comfortably
/// inside `second_ear_limit_ms` (`900–1,900 ms`).
pub const MIN_RUSSIAN_HELPER_GOPS: f64 = 80.0;

/// Monotonic capability tier chosen once at first start.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ChainTier {
    /// Voice 5.1 + Voice Lock only. Leaves out Voice Cleaner, English helper,
    /// and Russian helper.
    VoiceOnly,
    /// Voice 5.1 + Voice Lock + Russian helper (`<= 30 s`, no cleaner).
    /// Leaves out Voice Cleaner and English helper (`Scribe`).
    RussianHelperOnly,
    /// Voice 5.1 + Voice Lock + Russian helper + English helper (`Scribe`).
    /// Leaves out Voice Cleaner (`WeSep`) and half-cleaned second reading.
    NoCleaner,
    /// All chain parts permitted (each still obeys its own user opt-in switch).
    Full,
}

impl ChainTier {
    /// Whether this computer is fast enough for the WeSep Voice Cleaner and
    /// half-cleaned second reading.
    pub const fn allows_voice_cleaner(self) -> bool {
        matches!(self, Self::Full)
    }

    /// Whether this computer is fast enough for the English helper (`Scribe`).
    pub const fn allows_english_helper(self) -> bool {
        matches!(self, Self::NoCleaner | Self::Full)
    }

    /// Whether this computer is fast enough for the Russian helper (`LeadingEar`,
    /// `<= 30 s`, recorded sound).
    pub const fn allows_russian_helper(self) -> bool {
        !matches!(self, Self::VoiceOnly)
    }

    /// Plain-language list of optional chain parts left out at this tier.
    pub const fn omitted_parts(self) -> &'static [&'static str] {
        match self {
            Self::Full => &[],
            Self::NoCleaner => &["voice_cleaner"],
            Self::RussianHelperOnly => &["voice_cleaner", "english_helper"],
            Self::VoiceOnly => &["voice_cleaner", "english_helper", "russian_helper"],
        }
    }
}

/// Output of the one-time ~1-second startup throughput probe (`ore_probe_speed`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MachineSpeed {
    pub kernels: String,
    pub logical_cpus: usize,
    pub threads: usize,
    pub cleaner_gops: f64,
    pub english_gops: f64,
    pub russian_gops: f64,
    pub elapsed_ms: u64,
}

/// Pure tier decision from a one-time [`MachineSpeed`] measurement.
///
/// Non-finite or non-positive numbers conservatively resolve to [`ChainTier::VoiceOnly`].
pub fn decide_chain_tier(speed: &MachineSpeed) -> ChainTier {
    if !speed.cleaner_gops.is_finite()
        || !speed.english_gops.is_finite()
        || !speed.russian_gops.is_finite()
    {
        return ChainTier::VoiceOnly;
    }
    let allow_russian = speed.russian_gops >= MIN_RUSSIAN_HELPER_GOPS;
    let allow_english = allow_russian && speed.english_gops >= MIN_ENGLISH_HELPER_GOPS;
    let allow_cleaner = allow_english
        && speed.logical_cpus >= MIN_CLEANER_LOGICAL_CPUS
        && speed.cleaner_gops >= MIN_CLEANER_GOPS;

    if allow_cleaner {
        ChainTier::Full
    } else if allow_english {
        ChainTier::NoCleaner
    } else if allow_russian {
        ChainTier::RussianHelperOnly
    } else {
        ChainTier::VoiceOnly
    }
}

/// Persisted one-time first-start decision stored in local app preferences.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CachedChainCapability {
    pub schema_version: u32,
    pub kernels: String,
    pub logical_cpus: usize,
    pub tier: ChainTier,
    pub cleaner_gops: f64,
    pub english_gops: f64,
    pub russian_gops: f64,
}

impl CachedChainCapability {
    /// Records a new persisted capability entry from a startup probe.
    pub fn from_probe(speed: &MachineSpeed) -> Self {
        Self {
            schema_version: SLOW_MACHINE_SCHEMA_VERSION,
            kernels: speed.kernels.clone(),
            logical_cpus: speed.logical_cpus,
            tier: decide_chain_tier(speed),
            cleaner_gops: speed.cleaner_gops,
            english_gops: speed.english_gops,
            russian_gops: speed.russian_gops,
        }
    }

    /// Whether this cached entry belongs to the current rule version and CPU.
    pub fn matches_machine(&self, kernels: &str, logical_cpus: usize) -> bool {
        self.schema_version == SLOW_MACHINE_SCHEMA_VERSION
            && self.kernels == kernels
            && self.logical_cpus == logical_cpus
    }
}

/// What app startup should do before the first take.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StartupProbePlan {
    /// Valid persisted decision found for this CPU; skip probing.
    UseCached(ChainTier),
    /// First start (or CPU / schema changed); run the ~1-second probe once and
    /// persist the result.
    MeasureOnce,
}

/// Decides at app startup whether to reuse the persisted tier or measure once.
pub fn startup_probe_plan(
    cached: Option<&CachedChainCapability>,
    kernels: &str,
    logical_cpus: usize,
) -> StartupProbePlan {
    match cached {
        Some(entry) if entry.matches_machine(kernels, logical_cpus) => {
            StartupProbePlan::UseCached(entry.tier)
        }
        _ => StartupProbePlan::MeasureOnce,
    }
}

/// Immutable per-take chain policy snapshot captured when a take begins.
///
/// By construction this struct has no mutators: slow takes fall back through
/// normal per-take deadlines (`1,300 ms` cleaner, `350 ms` English patience,
/// `700 + 40*s` ms second ear) and NEVER alter the machine's tier mid-take.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TakeChainPolicy {
    tier: ChainTier,
    chain_opt_in_enabled: bool,
}

impl TakeChainPolicy {
    /// Captures the immutable policy for one take from the startup [`ChainTier`]
    /// and the user's opt-in chain switch (OFF by default).
    pub const fn for_take(tier: ChainTier, chain_opt_in_enabled: bool) -> Self {
        Self {
            tier,
            chain_opt_in_enabled,
        }
    }

    pub const fn enabled(self) -> bool {
        self.chain_opt_in_enabled
    }

    /// Existing "Check words twice" was independent of the optional chain.
    /// Do not turn it off on unmeasured computers when the switch is off.
    pub const fn second_reader_tier(self) -> ChainTier {
        if self.enabled() {
            self.tier
        } else {
            ChainTier::Full
        }
    }

    pub const fn tier(self) -> ChainTier {
        self.tier
    }

    /// Voice cleaner runs only when opted in AND the machine cleared the `Full` bar.
    pub const fn may_use_voice_cleaner(self) -> bool {
        self.chain_opt_in_enabled && self.tier.allows_voice_cleaner()
    }

    /// English helper (`Scribe`) runs only when opted in AND the machine cleared
    /// the English bar (`NoCleaner` or `Full`).
    pub const fn may_use_english_helper(self) -> bool {
        self.chain_opt_in_enabled && self.tier.allows_english_helper()
    }

    /// Russian helper (`LeadingEar`, `<= 30 s`) runs only when opted in AND the
    /// machine cleared the Russian bar (`RussianHelperOnly`, `NoCleaner`, or `Full`).
    pub const fn may_use_russian_helper(self) -> bool {
        self.chain_opt_in_enabled && self.tier.allows_russian_helper()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn probe(kernels: &str, cpus: usize, cl: f64, en: f64, ru: f64) -> MachineSpeed {
        MachineSpeed {
            kernels: kernels.to_string(),
            logical_cpus: cpus,
            threads: cpus.min(8),
            cleaner_gops: cl,
            english_gops: en,
            russian_gops: ru,
            elapsed_ms: 1_000,
        }
    }

    #[test]
    fn calibrated_x86_hardware_profiles_land_in_expected_tiers() {
        // Real measured Zen 2 4-core AVX2 profile -> Full.
        assert_eq!(
            decide_chain_tier(&probe("avx2", 4, 366.54, 491.11, 290.76)),
            ChainTier::Full
        );
        // Modern AVX-VNNI / AVX-512 8-core laptop -> Full.
        assert_eq!(
            decide_chain_tier(&probe("avxvnni", 8, 950.0, 1100.0, 680.0)),
            ChainTier::Full
        );
        // Real measured 2-core AVX2 laptop -> NoCleaner (keeps Scribe + GigaAM).
        assert_eq!(
            decide_chain_tier(&probe("avx2", 2, 221.58, 278.97, 183.01)),
            ChainTier::NoCleaner
        );
        // Fast 2-core machine still leaves out live cleaner because < 4 logical CPUs.
        assert_eq!(
            decide_chain_tier(&probe("avxvnni", 2, 420.0, 500.0, 310.0)),
            ChainTier::NoCleaner
        );
        // Real measured 4-core SSE4.1 desktop (SIMD q80, generic q8 & q3k) -> RussianHelperOnly.
        assert_eq!(
            decide_chain_tier(&probe("sse", 4, 5.30, 4.85, 170.11)),
            ChainTier::RussianHelperOnly
        );
        // Real measured 1-core AVX2 -> RussianHelperOnly (175 < 200 for Scribe, 101 >= 80 for GigaAM).
        assert_eq!(
            decide_chain_tier(&probe("avx2", 1, 155.86, 175.16, 100.87)),
            ChainTier::RussianHelperOnly
        );
        // Real measured 1-core SSE4.1 -> VoiceOnly.
        assert_eq!(
            decide_chain_tier(&probe("sse", 1, 1.71, 1.45, 53.82)),
            ChainTier::VoiceOnly
        );
        // Real measured baseline x86-64 generic (1..8 cores) -> VoiceOnly.
        assert_eq!(
            decide_chain_tier(&probe("generic", 4, 3.00, 3.46, 9.56)),
            ChainTier::VoiceOnly
        );
        assert_eq!(
            decide_chain_tier(&probe("generic", 8, 4.66, 3.98, 10.72)),
            ChainTier::VoiceOnly
        );
    }

    #[test]
    fn exact_threshold_boundaries_and_non_finite_safety() {
        assert_eq!(
            decide_chain_tier(&probe(
                "avx2",
                MIN_CLEANER_LOGICAL_CPUS,
                MIN_CLEANER_GOPS,
                MIN_ENGLISH_HELPER_GOPS,
                MIN_RUSSIAN_HELPER_GOPS
            )),
            ChainTier::Full
        );
        assert_eq!(
            decide_chain_tier(&probe(
                "avx2",
                MIN_CLEANER_LOGICAL_CPUS,
                MIN_CLEANER_GOPS - 0.01,
                MIN_ENGLISH_HELPER_GOPS,
                MIN_RUSSIAN_HELPER_GOPS
            )),
            ChainTier::NoCleaner
        );
        assert_eq!(
            decide_chain_tier(&probe(
                "avx2",
                MIN_CLEANER_LOGICAL_CPUS,
                MIN_CLEANER_GOPS,
                MIN_ENGLISH_HELPER_GOPS - 0.01,
                MIN_RUSSIAN_HELPER_GOPS
            )),
            ChainTier::RussianHelperOnly
        );
        assert_eq!(
            decide_chain_tier(&probe(
                "avx2",
                MIN_CLEANER_LOGICAL_CPUS,
                MIN_CLEANER_GOPS,
                MIN_ENGLISH_HELPER_GOPS,
                MIN_RUSSIAN_HELPER_GOPS - 0.01
            )),
            ChainTier::VoiceOnly
        );
        assert_eq!(
            decide_chain_tier(&probe("avx2", 8, f64::NAN, 500.0, 300.0)),
            ChainTier::VoiceOnly
        );
        assert_eq!(
            decide_chain_tier(&probe("avx2", 8, 500.0, f64::INFINITY, 300.0)),
            ChainTier::VoiceOnly
        );
    }

    #[test]
    fn startup_plan_measures_once_and_reuses_persisted_decision() {
        assert_eq!(
            startup_probe_plan(None, "avx2", 8),
            StartupProbePlan::MeasureOnce
        );

        let speed = probe("avx2", 8, 366.54, 491.11, 290.76);
        let cached = CachedChainCapability::from_probe(&speed);
        // Round-trips cleanly through JSON for desktop preferences storage.
        let json = serde_json::to_string(&cached).expect("serialize");
        let restored: CachedChainCapability = serde_json::from_str(&json).expect("deserialize");
        assert_eq!(restored, cached);

        // Same machine on next launch -> reuses cached decision without re-probing.
        assert_eq!(
            startup_probe_plan(Some(&restored), "avx2", 8),
            StartupProbePlan::UseCached(ChainTier::Full)
        );
        // Different CPU or kernel table -> re-measures once.
        assert_eq!(
            startup_probe_plan(Some(&restored), "avxvnni", 8),
            StartupProbePlan::MeasureOnce
        );
        assert_eq!(
            startup_probe_plan(Some(&restored), "avx2", 4),
            StartupProbePlan::MeasureOnce
        );
        // Schema upgrade -> re-measures once.
        let mut stale = restored;
        stale.schema_version = 0;
        assert_eq!(
            startup_probe_plan(Some(&stale), "avx2", 8),
            StartupProbePlan::MeasureOnce
        );
    }

    #[test]
    fn take_policy_stays_off_by_default_and_maps_omitted_parts() {
        // Default switch OFF leaves every optional part off even on a Full machine.
        let off = TakeChainPolicy::for_take(ChainTier::Full, false);
        assert!(!off.may_use_voice_cleaner());
        assert!(!off.may_use_english_helper());
        assert!(!off.may_use_russian_helper());

        let full = TakeChainPolicy::for_take(ChainTier::Full, true);
        assert!(full.may_use_voice_cleaner());
        assert!(full.may_use_english_helper());
        assert!(full.may_use_russian_helper());
        assert!(ChainTier::Full.omitted_parts().is_empty());

        let no_cl = TakeChainPolicy::for_take(ChainTier::NoCleaner, true);
        assert!(!no_cl.may_use_voice_cleaner());
        assert!(no_cl.may_use_english_helper());
        assert!(no_cl.may_use_russian_helper());
        assert_eq!(ChainTier::NoCleaner.omitted_parts(), &["voice_cleaner"]);

        let ru_only = TakeChainPolicy::for_take(ChainTier::RussianHelperOnly, true);
        assert!(!ru_only.may_use_voice_cleaner());
        assert!(!ru_only.may_use_english_helper());
        assert!(ru_only.may_use_russian_helper());
        assert_eq!(
            ChainTier::RussianHelperOnly.omitted_parts(),
            &["voice_cleaner", "english_helper"]
        );

        let voice_only = TakeChainPolicy::for_take(ChainTier::VoiceOnly, true);
        assert!(!voice_only.may_use_voice_cleaner());
        assert!(!voice_only.may_use_english_helper());
        assert!(!voice_only.may_use_russian_helper());
        assert_eq!(
            ChainTier::VoiceOnly.omitted_parts(),
            &["voice_cleaner", "english_helper", "russian_helper"]
        );
    }
}
