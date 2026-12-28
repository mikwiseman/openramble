//! Optional spoken Hebrew routing. See HebrewSwitchPolicy.swift.
//! One policy per session. The caller retains the recording and any Voice
//! result and still applies the usual owner and insertion checks.

/// Restoration requires the original take to be available for a Voice reread.
#[derive(Default)]
pub struct Availability {
    pub enabled: bool,
    pub voice_ready: bool,
    pub hebrew_ready: bool,
    pub can_restore: bool,
}

#[derive(Debug, Default, PartialEq, Clone, Copy)]
pub enum Step {
    #[default]
    Idle,
    /// Number of 16 kHz samples to classify, from the start of the take.
    Detect(usize),
    ReadVoice,
    /// Maximum 16 kHz samples for the first window. Keep the whole take for output.
    CheckVoice(usize),
    /// Deadline in milliseconds since release. On expiry send None to
    /// heard_hebrew without waiting for the worker. Direct reads have no timer.
    ReadHebrew(Option<f64>),
    UseVoice,
    UseHebrew,
    /// Keep the take and offer recovery. Never insert an empty replacement.
    Retry,
}

// Match the six decimals in the detector cache and the engine's token dump.
fn score(value: f64) -> Option<f64> {
    (0.0..=1.0)
        .contains(&value)
        .then(|| (value * 1_000_000.0).round_ties_even() / 1_000_000.0)
}

struct Scores {
    mean: f64,
    log_mean: f64,
}

/// No words or audio are stored in the policy.
pub struct Reading {
    has_text: bool,
    hebrew: bool,
    scores: Option<Scores>,
}

impl Reading {
    /// Use emitted token confidences, never word averages. Report failures as
    /// None to the policy. Only successful silence has no text and zero tokens.
    pub fn new(text: &str, tokens: &[f64]) -> Self {
        let has_text = !text.trim().is_empty();
        let (mut hebrew, mut other) = (0_usize, 0_usize);
        for c in text.chars() {
            if ('\u{05d0}'..='\u{05ea}').contains(&c) {
                hebrew += 1;
            } else if c.is_alphabetic() && !('\u{0591}'..='\u{05c7}').contains(&c) {
                // Hebrew pointing can have the Alphabetic property.
                other += 1;
            }
        }
        Self {
            has_text,
            hebrew: hebrew > 0 && hebrew >= other,
            scores: Self::confidence(tokens, text.is_empty()),
        }
    }

    fn confidence(tokens: &[f64], empty: bool) -> Option<Scores> {
        if tokens.is_empty() {
            return empty.then_some(Scores {
                mean: 0.0,
                log_mean: 0.001_f64.ln(),
            });
        }
        let (mut sum, mut log_sum) = (0.0, 0.0);
        for &token in tokens {
            let value = score(token)?;
            sum += value;
            log_sum += value.max(0.001).ln();
        }
        let n = tokens.len() as f64;
        Some(Scores {
            mean: sum / n,
            log_mean: log_sum / n,
        })
    }
}

#[derive(Default)]
pub struct HebrewSwitchPolicy {
    step: Step,
    take: Option<u64>,
    paused: bool,
    fallback: Step,
    checked: Option<(f64, f64)>,
}

impl HebrewSwitchPolicy {
    pub fn step(&self) -> Step {
        self.step
    }

    /// Start at three seconds or release, whichever comes first. Use a fresh
    /// ID each time so late results cannot be applied to a different take.
    pub fn begin(&mut self, take: u64, samples: usize, ready: Availability) {
        self.take = Some(take);
        self.fallback = Step::ReadVoice;
        self.checked = None;
        self.step = if ready.enabled
            && !self.paused
            && ready.voice_ready
            && ready.hebrew_ready
            && ready.can_restore
            && samples >= 16000
        {
            Step::Detect(samples.min(48000))
        } else {
            Step::ReadVoice
        };
    }

    /// Hebrew probability over all 107 labels and over Hebrew plus Voice's 25.
    pub fn detected(&mut self, take: u64, probabilities: Option<(f64, f64)>) {
        let Step::Detect(samples) = self.step else {
            return;
        };
        if self.take != Some(take) {
            return;
        }
        self.step = Step::ReadVoice;
        let Some((all, supported)) = probabilities.and_then(|(a, v)| Some((score(a)?, score(v)?)))
        else {
            return;
        };
        if all > supported || all < 0.01 || supported < 0.20 {
            return;
        }
        self.step = match (samples < 32000, all >= 0.85) {
            (true, false) => Step::ReadVoice,
            (false, true) => Step::ReadHebrew(None),
            _ => Step::CheckVoice(28 * 16_000),
        };
    }

    /// Both times are in milliseconds. Duration is Voice alone. Elapsed time
    /// starts at release and includes any detector work left after release.
    pub fn heard_voice(
        &mut self,
        take: u64,
        reading: Option<Reading>,
        duration: f64,
        elapsed: f64,
    ) {
        if self.take != Some(take) || !matches!(self.step, Step::CheckVoice(_) | Step::ReadVoice) {
            return;
        }
        self.fallback = if reading.as_ref().is_some_and(|r| r.has_text) {
            Step::UseVoice
        } else {
            Step::Retry
        };
        let deadline = 1.49 * duration;
        if let Some(scores) = reading.and_then(|r| r.scores) {
            if matches!(self.step, Step::CheckVoice(_))
                && scores.mean < 0.95
                && scores.log_mean <= -0.07
                && duration > 0.0
                && deadline.is_finite()
                && elapsed >= duration
                && elapsed < deadline
            {
                self.checked = Some((scores.log_mean, elapsed));
                self.step = Step::ReadHebrew(Some(deadline));
                return;
            }
        }
        self.step = self.fallback;
    }

    pub fn heard_hebrew(
        &mut self,
        take: u64,
        reading: Option<Reading>,
        elapsed: f64,
        can_restore: bool,
    ) {
        let Step::ReadHebrew(deadline) = self.step else {
            return;
        };
        if self.take != Some(take) {
            return;
        }
        self.step = self.fallback;
        let Some(scores) = reading.filter(|r| r.hebrew).and_then(|r| r.scores) else {
            return;
        };
        if !can_restore || !elapsed.is_finite() || elapsed < 0.0 {
            return;
        }
        if let Some(deadline) = deadline {
            let Some((log_mean, earliest)) = self.checked else {
                return;
            };
            if elapsed < earliest
                || elapsed > deadline
                || scores.mean < 0.90
                || scores.log_mean < -0.20
                || scores.log_mean - log_mean < 0.05
            {
                return;
            }
        }
        self.step = Step::UseHebrew;
    }

    /// Restore Voice for this take only. The caller must first check the
    /// insertion still belongs to the take before changing any text.
    pub fn undo(&mut self, take: u64) {
        if self.take == Some(take) && self.step == Step::UseHebrew {
            self.paused = true;
            self.step = if self.fallback == Step::UseVoice {
                Step::UseVoice
            } else {
                Step::ReadVoice
            };
        }
    }

    pub fn discard(&mut self, take: u64) {
        if self.take == Some(take) {
            self.take = None;
            self.checked = None;
            self.step = Step::Idle;
        }
    }
}
