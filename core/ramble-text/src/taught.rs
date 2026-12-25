//! What the recognizer has to leave as it heard it.
//!
//! The engine writes English words in a Russian text the way people type them:
//! "digital" for "диджитал". Somebody who taught Ramble that its "клод" is their
//! "Claude" would get "cloud" that way, and their entry, which looks for "клод",
//! would find nothing. So the engine is told what a person's entries and snippets
//! look for, and leaves such places alone.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/TaughtForm.swift`.

use crate::dictionary::DictionaryReplacement;
use crate::snippets::VoiceSnippet;

/// Every form to look for, and whether its Russian case endings count.
///
/// Of an entry that is what comes out and what the person writes, also when the
/// entry is kept from the acoustic prompt: this is not a hint to the decoder.
/// The app's own entries don't belong here. `spelling.bin` knows those that need
/// it, and without words of their own nobody's text may change.
pub fn taught_forms(
    replacements: &[DictionaryReplacement],
    snippets: &[VoiceSnippet],
) -> Vec<(String, bool)> {
    taught_forms_with_names(replacements, snippets, &[])
}

/// Also protect names found in earlier takes, without adding acoustic hints.
pub fn taught_forms_with_names(
    replacements: &[DictionaryReplacement],
    snippets: &[VoiceSnippet],
    own_names: &[String],
) -> Vec<(String, bool)> {
    let mut forms = Vec::with_capacity(2 * replacements.len() + snippets.len());
    for entry in replacements {
        forms.push((entry.spoken.clone(), entry.inflects));
        if entry.written != entry.spoken {
            forms.push((entry.written.clone(), entry.inflects));
        }
    }
    forms.extend(
        snippets
            .iter()
            .filter(|snippet| !snippet.expansion.is_empty())
            .map(|snippet| (snippet.trigger.clone(), false)),
    );
    forms.retain(|(form, _)| !form.trim().is_empty());
    for reading in crate::heard_names::readings_for_spelling(replacements, own_names) {
        forms.push((reading.to_string(), true));
    }
    forms
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_name_that_can_be_heard_gets_a_russian_form() {
        let mut literal = DictionaryReplacement::new("a", "Claude", "Claude");
        literal.allows_phonetic_matching = false;
        assert_eq!(
            taught_forms_with_names(&[literal], &[], &["Claude".into()]),
            [("Claude".into(), true)]
        );
        let explicit = DictionaryReplacement::new("b", "другая форма", "Claude");
        assert_eq!(
            taught_forms_with_names(&[explicit], &[], &["Claude".into()]),
            [("другая форма".into(), true), ("Claude".into(), true)]
        );
        let mut rigid = DictionaryReplacement::new("c", "свифт", "Swift");
        rigid.inflects = false;
        assert_eq!(
            taught_forms_with_names(&[rigid], &[], &["Swift".into()]),
            [("свифт".into(), false), ("Swift".into(), false)]
        );
    }

    #[test]
    fn every_protected_reading_matches_the_name_it_keeps() {
        for line in crate::heard_names::NAME_SPELLINGS.lines() {
            let (name, heard) = line.split_once('\t').unwrap();
            let entry = DictionaryReplacement::new("c", name, name);
            assert!(
                taught_forms(&[entry], &[]).contains(&(heard.into(), true)),
                "{name}"
            );
            assert_eq!(
                taught_forms_with_names(&[], &[], &[name.into()]),
                [(heard.into(), true)]
            );
        }
    }

    #[test]
    fn everything_a_person_taught_is_there_and_nothing_empty() {
        let mut plain = DictionaryReplacement::new("a", "клод", "Claude");
        plain.no_acoustic_boost = true;
        let mut rigid = DictionaryReplacement::new("b", "комет", "commit");
        rigid.inflects = false;
        let same = DictionaryReplacement::new("c", "Qwen", "Qwen");
        let gone = DictionaryReplacement::new("d", "эм", "");
        let snippet = |trigger: &str| VoiceSnippet {
            id: "s".into(),
            trigger: trigger.into(),
            expansion: "https://cal.com/me".into(),
        };
        let forms = taught_forms(
            &[plain, rigid, same, gone],
            &[snippet("митинг"), snippet(" ")],
        );
        let expected = [
            ("клод", true),
            ("Claude", true),
            ("комет", false),
            ("commit", false),
            ("Qwen", true),
            ("эм", true),
            ("митинг", false),
        ];
        assert_eq!(
            forms,
            expected.map(|(form, endings)| (form.to_string(), endings))
        );
        assert!(taught_forms(&[], &[]).is_empty());
    }
}
