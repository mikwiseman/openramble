//! Metadata marks for kept takes: spoken vs whispered delivery and exact
//! language-change offsets. Pure values; writes nothing to disk and sends
//! nothing over the network.

/// Which round of the voice game produced a take.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RoundKind {
    /// Original Reed aloud against five noisy guests.
    Noise,
    /// The sleeping goose: each page said aloud once, then whispered.
    Whisper,
    /// Two languages in one breath: each page switches mid-sentence.
    TwoLanguages,
}

impl RoundKind {
    pub fn name(self) -> &'static str {
        match self {
            RoundKind::Noise => "noise",
            RoundKind::Whisper => "whisper",
            RoundKind::TwoLanguages => "two-languages",
        }
    }
}

/// How a page was read: spoken aloud or whispered.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Delivery {
    Spoken,
    Whispered,
}

impl Delivery {
    pub fn name(self) -> &'static str {
        match self {
            Delivery::Spoken => "spoken",
            Delivery::Whispered => "whispered",
        }
    }
}

/// One place inside a page where the language changes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LanguageSwitch {
    /// 0-based whitespace-delimited word index where `to` begins.
    pub word_index: usize,
    /// UTF-8 byte offset in the page text where `to` begins.
    pub byte_offset: usize,
    /// Unicode scalar (char) offset in the page text where `to` begins.
    pub char_offset: usize,
    /// Language code before the switch (e.g. "en").
    pub from: String,
    /// Language code after the switch (e.g. "ru").
    pub to: String,
}

/// Pure metadata attached to a kept take in memory (and formatted for optional
/// local tagging if a user ever chooses to share later).
#[derive(Debug, Clone, PartialEq)]
pub struct TakeMark {
    pub round: RoundKind,
    /// Stable page identifier (e.g. "whisper-en-01", "two-en-ru-03").
    pub page_id: String,
    /// Shared identifier tying a spoken take and its whispered twin together.
    pub pair_id: Option<String>,
    pub delivery: Delivery,
    /// Languages present on this page in order (e.g. ["en"] or ["en", "ru"]).
    pub languages: Vec<String>,
    /// Places where the language changes (empty for single-language pages).
    pub switches: Vec<LanguageSwitch>,
    /// Measured voiced-frame share on the take (0...1), when classified.
    pub voicing_ratio: Option<f64>,
}

impl TakeMark {
    /// Stable ASCII filename stem tagging delivery and language switches, e.g.
    /// `whisper-en-01.whispered` or `two-en-ru-03.spoken.en-ru.w6`.
    pub fn file_stem(&self) -> String {
        let mut stem = String::new();
        for ch in self.page_id.chars() {
            if ch.is_ascii_alphanumeric() || ch == '-' || ch == '_' {
                stem.push(ch);
            }
        }
        if stem.is_empty() {
            stem.push_str(self.round.name());
        }
        stem.push('.');
        stem.push_str(self.delivery.name());
        if !self.switches.is_empty() {
            if !self.languages.is_empty() {
                stem.push('.');
                stem.push_str(&self.languages.join("-"));
            }
            for sw in &self.switches {
                stem.push_str(&format!(".w{}", sw.word_index));
            }
        }
        stem
    }

    /// Deterministic compact JSON representation without external crates.
    pub fn to_json(&self) -> String {
        let mut out = String::with_capacity(192);
        out.push('{');
        push_kv_str(&mut out, "round", self.round.name(), true);
        push_kv_str(&mut out, "page_id", &self.page_id, false);
        out.push_str(",\"pair_id\":");
        match &self.pair_id {
            Some(id) => push_json_str(&mut out, id),
            None => out.push_str("null"),
        }
        push_kv_str(&mut out, "delivery", self.delivery.name(), false);
        out.push_str(",\"languages\":[");
        for (i, lang) in self.languages.iter().enumerate() {
            if i > 0 {
                out.push(',');
            }
            push_json_str(&mut out, lang);
        }
        out.push_str("],\"switches\":[");
        for (i, sw) in self.switches.iter().enumerate() {
            if i > 0 {
                out.push(',');
            }
            out.push_str(&format!(
                "{{\"word_index\":{},\"byte_offset\":{},\"char_offset\":{},\"from\":",
                sw.word_index, sw.byte_offset, sw.char_offset
            ));
            push_json_str(&mut out, &sw.from);
            out.push_str(",\"to\":");
            push_json_str(&mut out, &sw.to);
            out.push('}');
        }
        out.push_str("],\"voicing_ratio\":");
        match self.voicing_ratio {
            Some(r) if r.is_finite() => out.push_str(&format!("{:.4}", r.clamp(0.0, 1.0))),
            _ => out.push_str("null"),
        }
        out.push('}');
        out
    }
}

fn push_kv_str(out: &mut String, key: &str, value: &str, first: bool) {
    if !first {
        out.push(',');
    }
    push_json_str(out, key);
    out.push(':');
    push_json_str(out, value);
}

fn push_json_str(out: &mut String, text: &str) {
    out.push('"');
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

/// Computes the exact `LanguageSwitch` at `word_index` in `text`.
pub fn switch_at_word(
    text: &str,
    word_index: usize,
    from: &str,
    to: &str,
) -> Option<LanguageSwitch> {
    let mut current_word = 0usize;
    let mut in_word = false;

    for (char_offset, (byte_offset, ch)) in text.char_indices().enumerate() {
        if ch.is_whitespace() {
            in_word = false;
        } else {
            if !in_word {
                if current_word == word_index {
                    return Some(LanguageSwitch {
                        word_index,
                        byte_offset,
                        char_offset,
                        from: from.to_owned(),
                        to: to.to_owned(),
                    });
                }
                current_word += 1;
                in_word = true;
            }
        }
    }
    None
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Script {
    Latin,
    Cyrillic,
    Other,
}

fn word_script(word: &str) -> Script {
    let mut has_latin = false;
    let mut has_cyrillic = false;
    for ch in word.chars() {
        if ch.is_ascii_alphabetic() {
            has_latin = true;
        } else if ('\u{0400}'..='\u{04FF}').contains(&ch) {
            has_cyrillic = true;
        }
    }
    match (has_latin, has_cyrillic) {
        (true, false) => Script::Latin,
        (false, true) => Script::Cyrillic,
        _ => Script::Other,
    }
}

fn lang_script(lang: &str) -> Script {
    match lang {
        "ru" | "uk" | "bg" | "sr" => Script::Cyrillic,
        _ => Script::Latin,
    }
}

/// Detects script transitions between `from` and `to` across words of `text`.
/// Used to cross-check bilingual decks for pairs written in distinct scripts
/// (such as English and Russian).
pub fn detect_script_switches(text: &str, from: &str, to: &str) -> Vec<LanguageSwitch> {
    let from_script = lang_script(from);
    let to_script = lang_script(to);
    if from_script == to_script {
        return Vec::new();
    }

    let mut switches = Vec::new();
    let mut active_lang = from;
    let mut active_script = from_script;

    let mut word_index = 0usize;
    let mut byte_pos = 0usize;
    let mut char_pos = 0usize;
    let bytes = text.as_bytes();

    while byte_pos < bytes.len() {
        // Skip whitespace
        while let Some(ch) = text[byte_pos..].chars().next() {
            if !ch.is_whitespace() {
                break;
            }
            byte_pos += ch.len_utf8();
            char_pos += 1;
        }
        if byte_pos >= bytes.len() {
            break;
        }
        let start_byte = byte_pos;
        let start_char = char_pos;
        while let Some(ch) = text[byte_pos..].chars().next() {
            if ch.is_whitespace() {
                break;
            }
            byte_pos += ch.len_utf8();
            char_pos += 1;
        }
        let word = &text[start_byte..byte_pos];
        let s = word_script(word);
        if s != Script::Other && s != active_script {
            let next_lang = if s == to_script { to } else { from };
            switches.push(LanguageSwitch {
                word_index,
                byte_offset: start_byte,
                char_offset: start_char,
                from: active_lang.to_owned(),
                to: next_lang.to_owned(),
            });
            active_lang = next_lang;
            active_script = s;
        }
        word_index += 1;
    }

    switches
}
