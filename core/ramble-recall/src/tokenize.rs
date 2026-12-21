//! Multilingual Unicode tokenizer for Latin, Cyrillic, German, Hebrew, and Greek.
//!
//! Normalizes script-specific variations deterministically with zero external
//! dictionaries or network dependencies:
//! - Case-folds all Unicode letters via `char::to_lowercase()`
//! - Strips Unicode combining marks and Hebrew niqqud (`\u{0591}..=\u{05C7}`)
//! - Normalizes Cyrillic `ё` -> `е`
//! - Normalizes German umlauts/eszett (`ä->a`, `ö->o`, `ü->u`, `ß->ss`)
//! - Normalizes Greek tonos/dialytika accents and final sigma (`ς->σ`)

fn is_combining_mark(ch: char) -> bool {
    matches!(
        ch as u32,
        0x0300..=0x036F   // Combining Diacritical Marks
            | 0x0591..=0x05BD // Hebrew cantillation & niqqud
            | 0x05BF
            | 0x05C1..=0x05C2
            | 0x05C4..=0x05C5
            | 0x05C7
    )
}

fn push_normalized_char(out: &mut String, ch: char) {
    if is_combining_mark(ch) {
        return;
    }
    for lower in ch.to_lowercase() {
        match lower {
            // Cyrillic ё -> е
            'ё' => out.push('е'),
            // German & common Latin accents
            'ß' => out.push_str("ss"),
            'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' => out.push('a'),
            'ç' => out.push('c'),
            'è' | 'é' | 'ê' | 'ë' => out.push('e'),
            'ì' | 'í' | 'î' | 'ï' => out.push('i'),
            'ñ' => out.push('n'),
            'ò' | 'ó' | 'ô' | 'õ' | 'ö' => out.push('o'),
            'ù' | 'ú' | 'û' | 'ü' => out.push('u'),
            'ý' | 'ÿ' => out.push('y'),
            // Greek tonos, dialytika & final sigma
            'ά' => out.push('α'),
            'έ' => out.push('ε'),
            'ή' => out.push('η'),
            'ί' | 'ϊ' | 'ΐ' => out.push('ι'),
            'ό' => out.push('ο'),
            'ύ' | 'ϋ' | 'ΰ' => out.push('υ'),
            'ώ' => out.push('ω'),
            'ς' => out.push('σ'),
            other => out.push(other),
        }
    }
}

/// Normalize and tokenize text into lowercase searchable terms.
pub fn tokenize(text: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    for ch in text.chars() {
        if ch.is_alphanumeric() || is_combining_mark(ch) {
            push_normalized_char(&mut current, ch);
        } else if !current.is_empty() {
            tokens.push(std::mem::take(&mut current));
        }
    }
    if !current.is_empty() {
        tokens.push(current);
    }
    tokens
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_english_russian_german_hebrew_and_greek() {
        assert_eq!(tokenize("WebGPU-v2, fast!"), vec!["webgpu", "v2", "fast"]);
        assert_eq!(tokenize("Ещё приём"), vec!["еще", "прием"]);
        assert_eq!(
            tokenize("Datenschutzprüfung Straße"),
            vec!["datenschutzprufung", "strasse"]
        );
        // Hebrew with niqqud points stripped
        assert_eq!(tokenize("שָׁלוֹם עוֹלָם"), vec!["שלום", "עולם"]);
        // Greek with tonos & final sigma normalized
        assert_eq!(tokenize("Αναγνώριση φωνής"), vec!["αναγνωριση", "φωνησ"]);
    }
}
