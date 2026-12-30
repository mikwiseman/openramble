//! The words the app says, in the language the person reads.
//!
//! One table per language in `l10n/`: a flat map from a string's id to its
//! text, with `{name}` where a value goes in. English has every id. Any other
//! table lacks only what is the same in every language (a product's name, a
//! sample of speech, a spoken command), and English stands in for it. English
//! and Russian are written by hand; `scripts/desktop-l10n.py` writes the
//! translators' file from them and builds every other table from what a
//! translator sends back.
//!
//! The pages get their table through the `l10n` command, because the page's
//! content policy lets it fetch nothing. The tray reads the same table here.
//! No other module holds a sentence for a person: a command that has one to
//! say returns a [`Line`], which names it, and the page says it in the
//! language chosen at that moment and again in the next one.

use crate::roadmap::{set_setting, settings};
use serde::Serialize;
use std::borrow::Cow;
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

/// A language the app speaks.
#[derive(Debug)]
pub struct Language {
    /// Its code, which is also the name of its table.
    pub code: &'static str,
    /// Its name as its own speakers write it.
    pub name: &'static str,
    table: &'static str,
}

impl Language {
    /// Which way its text runs: `rtl` for Hebrew, `ltr` for the rest.
    pub fn direction(&self) -> &'static str {
        if self.code == "he" {
            "rtl"
        } else {
            "ltr"
        }
    }
}

macro_rules! language {
    ($code:literal, $name:literal) => {
        Language {
            code: $code,
            name: $name,
            table: include_str!(concat!("../l10n/", $code, ".json")),
        }
    };
}

/// Every language, in the order the list shows them: by their own names,
/// Latin first, then Greek, Cyrillic and Hebrew.
pub static LANGUAGES: [Language; 26] = [
    language!("cs", "Čeština"),
    language!("da", "Dansk"),
    language!("de", "Deutsch"),
    language!("et", "Eesti"),
    language!("en", "English"),
    language!("es", "Español"),
    language!("fr", "Français"),
    language!("hr", "Hrvatski"),
    language!("it", "Italiano"),
    language!("lv", "Latviešu"),
    language!("lt", "Lietuvių"),
    language!("hu", "Magyar"),
    language!("mt", "Malti"),
    language!("nl", "Nederlands"),
    language!("pl", "Polski"),
    language!("pt", "Português"),
    language!("ro", "Română"),
    language!("sk", "Slovenčina"),
    language!("sl", "Slovenščina"),
    language!("fi", "Suomi"),
    language!("sv", "Svenska"),
    language!("el", "Ελληνικά"),
    language!("bg", "Български"),
    language!("ru", "Русский"),
    language!("uk", "Українська"),
    language!("he", "עברית"),
];

/// The language with this code.
pub fn named(code: &str) -> Option<&'static Language> {
    LANGUAGES.iter().find(|language| language.code == code)
}

fn english() -> &'static Language {
    named("en").unwrap_or(&LANGUAGES[0])
}

/// The language a system tag such as `pt-BR` or `ru_RU.UTF-8` names, if the
/// app speaks it.
fn spoken(tag: &str) -> Option<&'static Language> {
    let primary = tag.split(['-', '_', '.', '@']).next()?.to_ascii_lowercase();
    // Hebrew's code before 1989, which some systems still report.
    named(if primary == "iw" { "he" } else { &primary })
}

/// The list a person chooses from: the system's own languages first, then
/// the rest in their fixed order.
pub fn listed(system: &[String]) -> Vec<&'static Language> {
    let mut list: Vec<&'static Language> = Vec::with_capacity(LANGUAGES.len());
    let own = system.iter().filter_map(|tag| spoken(tag));
    for language in own.chain(LANGUAGES.iter()) {
        if !list.iter().any(|listed| listed.code == language.code) {
            list.push(language);
        }
    }
    list
}

/// The tag dates and numbers are written by: the system's own tag for this
/// language, which carries the country (`en-GB`), or the bare code.
fn locale(language: &Language, system: &[String]) -> String {
    system
        .iter()
        .filter(|tag| spoken(tag).is_some_and(|spoken| spoken.code == language.code))
        .map(|tag| {
            let tag = tag.split(['.', '@']).next().unwrap_or(tag);
            tag.replace('_', "-")
        })
        .find(|tag| {
            tag.chars()
                .all(|character| character.is_ascii_alphanumeric() || character == '-')
        })
        .unwrap_or_else(|| language.code.to_string())
}

fn table(language: &Language) -> &'static HashMap<String, String> {
    static TABLES: OnceLock<HashMap<&'static str, HashMap<String, String>>> = OnceLock::new();
    static NONE: OnceLock<HashMap<String, String>> = OnceLock::new();
    TABLES
        .get_or_init(|| {
            LANGUAGES
                .iter()
                .map(|language| {
                    // A table that does not parse is an empty one, and English
                    // stands in. The tests read every table, so it cannot ship.
                    let table = serde_json::from_str(language.table).unwrap_or_default();
                    (language.code, table)
                })
                .collect()
        })
        .get(language.code)
        .unwrap_or_else(|| NONE.get_or_init(HashMap::new))
}

/// The id of the name of the keys that a Wayland desktop gives. No table has
/// it: the desktop says it, and it is the same in every language.
pub const DESKTOP_KEYS: &str = "key.desktop";

static THEIR_NAME: Mutex<Option<String>> = Mutex::new(None);

fn their_name() -> MutexGuard<'static, Option<String>> {
    THEIR_NAME
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// What the desktop calls those keys, or that it gives none.
pub fn name_desktop_keys(name: Option<&str>) {
    *their_name() = name.map(str::to_owned);
}

pub fn has_desktop_keys() -> bool {
    their_name().is_some()
}

/// The text for `id`, with each `{name}` filled from `with`.
///
/// English stands in where the language has no text of its own. An id no
/// table knows is returned as it is; the tests keep that from shipping.
pub fn say(language: &Language, id: &str, with: &[(&str, &str)]) -> String {
    if id == DESKTOP_KEYS {
        return their_name().clone().unwrap_or_default();
    }
    let own = table(language).get(id).filter(|text| !text.is_empty());
    let template = own
        .or_else(|| table(english()).get(id))
        .map_or(id, String::as_str);
    fill(template, with)
}

/// A whole line for the system to draw: the tray's menu and its tooltip.
///
/// A page knows which way its language runs. The system that draws the tray
/// does not, and lays every line out left to right, which puts the pieces of
/// a Hebrew sentence with a Latin name in it in the wrong order. So a
/// right-to-left line carries its direction with it, in the two marks Unicode
/// has for that.
pub fn line(language: &Language, id: &str, with: &[(&str, &str)]) -> String {
    let text = say(language, id, with);
    if language.direction() == "rtl" {
        format!("\u{202b}{text}\u{202c}")
    } else {
        text
    }
}

/// `template` with each `{name}` replaced by its value. A brace that names
/// nothing in `with` stays as written.
fn fill(template: &str, with: &[(&str, &str)]) -> String {
    let mut filled = String::with_capacity(template.len());
    let mut rest = template;
    while let Some(open) = rest.find('{') {
        filled.push_str(&rest[..open]);
        let after = &rest[open + 1..];
        let value = after.find('}').and_then(|close| {
            let name = &after[..close];
            with.iter()
                .find(|(known, _)| *known == name)
                .map(|(_, value)| (close, *value))
        });
        match value {
            Some((close, value)) => {
                filled.push_str(value);
                rest = &after[close + 1..];
            }
            None => {
                filled.push('{');
                rest = after;
            }
        }
    }
    filled.push_str(rest);
    filled
}

/// A sentence for a page to say, named by its id.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Line {
    pub id: &'static str,
    /// What goes into the sentence's `{name}` places.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub with: BTreeMap<&'static str, String>,
}

impl Line {
    pub fn new(id: &'static str) -> Self {
        Line {
            id,
            with: BTreeMap::new(),
        }
    }

    pub fn with(mut self, name: &'static str, value: impl Into<String>) -> Self {
        self.with.insert(name, value.into());
        self
    }
}

/// One language in the list a person chooses from.
#[derive(Debug, Clone, Serialize)]
pub struct Listed {
    pub code: &'static str,
    pub name: &'static str,
}

/// Everything a page needs to speak the language in use.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Page {
    pub language: &'static str,
    pub locale: String,
    pub direction: &'static str,
    /// Every string by its id, English where the language has none.
    pub strings: BTreeMap<&'static str, Cow<'static, str>>,
    pub languages: Vec<Listed>,
}

/// The languages this computer is set to, such as "ru-RU", preferred first.
pub fn system_languages() -> Vec<String> {
    sys_locale::get_locales().collect()
}

/// The language in use, and where the person's choice of it is kept.
///
/// Until a person chooses, the app follows the system. The choice is one
/// word in `settings.json`, beside the dictionary. A clone speaks the same
/// language, whichever of them is told to change it.
#[derive(Clone)]
pub struct Words {
    system: Vec<String>,
    file: PathBuf,
    chosen: Arc<Mutex<Option<&'static Language>>>,
}

impl Words {
    /// Read the system's languages, and the choice kept in `directory`.
    pub fn open(directory: &Path) -> Self {
        Words::with_system(directory, system_languages())
    }

    /// The same, with the system's languages handed in, preferred first.
    pub fn with_system(directory: &Path, system: Vec<String>) -> Self {
        let file = directory.join("settings.json");
        let chosen = settings(&file)
            .get("language")
            .and_then(serde_json::Value::as_str)
            .and_then(named);
        Words {
            system,
            file,
            chosen: Arc::new(Mutex::new(chosen)),
        }
    }

    /// The language in use: the person's choice, or the first of the system's
    /// languages the app speaks, or English.
    pub fn language(&self) -> &'static Language {
        let chosen = *self
            .chosen
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        chosen
            .or_else(|| self.system.iter().find_map(|tag| spoken(tag)))
            .unwrap_or_else(english)
    }

    /// The languages this computer is set to, preferred first.
    pub fn system_languages(&self) -> &[String] {
        &self.system
    }

    /// Change the language and remember it.
    ///
    /// Written before it takes effect: a choice that could not be kept would
    /// silently come undone at the next start.
    pub fn choose(&self, code: &str) -> std::io::Result<()> {
        let language = named(code).ok_or_else(|| {
            std::io::Error::new(std::io::ErrorKind::InvalidInput, "unknown language")
        })?;
        set_setting(&self.file, "language", language.code)?;
        *self
            .chosen
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(language);
        Ok(())
    }

    /// The text for `id` in the language in use.
    pub fn say(&self, id: &str, with: &[(&str, &str)]) -> String {
        say(self.language(), id, with)
    }

    /// The same, as a whole line for the system to draw: see [`line`].
    pub fn line(&self, id: &str, with: &[(&str, &str)]) -> String {
        line(self.language(), id, with)
    }

    /// What a page is sent, when it loads and whenever the language changes.
    pub fn page(&self) -> Page {
        let language = self.language();
        let texts = |language| {
            table(language)
                .iter()
                .filter(|(_, text)| !text.is_empty())
                .map(|(id, text)| (id.as_str(), Cow::from(text.as_str())))
        };
        let mut strings: BTreeMap<_, _> = texts(english()).collect();
        strings.extend(texts(language));
        strings.extend(their_name().clone().map(|name| (DESKTOP_KEYS, name.into())));
        Page {
            language: language.code,
            locale: locale(language, &self.system),
            direction: language.direction(),
            strings,
            languages: listed(&self.system)
                .into_iter()
                .map(|language| Listed {
                    code: language.code,
                    name: language.name,
                })
                .collect(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    fn folder(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!(
            "openramble-l10n-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        root
    }

    fn system(tags: &[&str]) -> Vec<String> {
        tags.iter().map(|tag| tag.to_string()).collect()
    }

    fn codes(list: &[&'static Language]) -> Vec<&'static str> {
        list.iter().map(|language| language.code).collect()
    }

    const FIXED: [&str; 26] = [
        "cs", "da", "de", "et", "en", "es", "fr", "hr", "it", "lv", "lt", "hu", "mt", "nl", "pl",
        "pt", "ro", "sk", "sl", "fi", "sv", "el", "bg", "ru", "uk", "he",
    ];

    /// `{name}` places in a text.
    fn places(text: &str) -> BTreeSet<&str> {
        let mut places = BTreeSet::new();
        let mut rest = text;
        while let Some(open) = rest.find('{') {
            rest = &rest[open + 1..];
            if let Some(close) = rest.find('}') {
                places.insert(&rest[..close]);
            }
        }
        places
    }

    #[test]
    fn the_list_is_twenty_six_languages_in_their_fixed_order() {
        assert_eq!(codes(&listed(&[])), FIXED);
        let names: Vec<_> = LANGUAGES.iter().map(|language| language.name).collect();
        assert_eq!(names[0], "Čeština");
        assert_eq!(names[4], "English");
        assert_eq!(names[21], "Ελληνικά");
        assert_eq!(names[25], "עברית");
    }

    #[test]
    fn the_systems_own_languages_come_first_in_its_order() {
        let list = codes(&listed(&system(&["ru-RU", "ja-JP", "en-US", "ru"])));
        assert_eq!(&list[..4], ["ru", "en", "cs", "da"]);
        assert_eq!(list.len(), 26, "each language once");
        let rest: Vec<_> = FIXED
            .into_iter()
            .filter(|code| !["ru", "en"].contains(code))
            .collect();
        assert_eq!(&list[2..], rest);
    }

    #[test]
    fn until_a_person_chooses_the_app_follows_the_system() {
        let root = folder("follows");
        let follows = |tags: &[&str]| Words::with_system(&root, system(tags)).language().code;
        assert_eq!(follows(&["de-AT", "en-US"]), "de");
        assert_eq!(follows(&["ja-JP", "uk-UA"]), "uk");
        assert_eq!(follows(&["pt_BR.UTF-8"]), "pt");
        assert_eq!(follows(&["iw-IL"]), "he");
        // A system that speaks none of them, or says nothing, gets English.
        assert_eq!(follows(&["ja-JP"]), "en");
        assert_eq!(follows(&["C"]), "en");
        assert_eq!(follows(&[]), "en");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_choice_takes_effect_at_once_and_is_remembered() {
        let root = folder("remembered");
        let words = Words::with_system(&root, system(&["en-US"]));
        assert_eq!(words.language().code, "en");
        words.choose("ru").unwrap();
        assert_eq!(words.language().code, "ru");
        assert_eq!(words.say("settings", &[]), "Настройки");

        // The next start, on a system in another language.
        let next = Words::with_system(&root, system(&["de-DE"]));
        assert_eq!(next.language().code, "ru");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn an_unknown_language_is_refused_and_changes_nothing() {
        let root = folder("refused");
        let words = Words::with_system(&root, system(&["fr-FR"]));
        assert!(words.choose("xx").is_err());
        assert_eq!(words.language().code, "fr");
        assert!(!root.join("settings.json").exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_choice_leaves_other_settings_in_the_file() {
        let root = folder("others");
        std::fs::write(root.join("settings.json"), r#"{"language":"zz","other":7}"#).unwrap();
        let words = Words::with_system(&root, system(&["sv-SE"]));
        assert_eq!(
            words.language().code,
            "sv",
            "a code no table has is no choice"
        );
        words.choose("he").unwrap();
        let file: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.join("settings.json")).unwrap()).unwrap();
        assert_eq!(file, serde_json::json!({ "language": "he", "other": 7 }));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_page_is_sent_its_language_direction_and_every_string() {
        let root = folder("page");
        let words = Words::with_system(&root, system(&["en-GB", "ru-RU"]));
        let page = words.page();
        assert_eq!(
            (page.language, page.direction, page.locale.as_str()),
            ("en", "ltr", "en-GB")
        );
        assert_eq!(page.languages[0].name, "English");
        assert_eq!(page.languages[1].name, "Русский");
        assert_eq!(page.strings.len(), table(english()).len());

        words.choose("ru").unwrap();
        let page = words.page();
        assert_eq!((page.language, page.locale.as_str()), ("ru", "ru-RU"));
        assert_eq!(page.strings["tray.quit"], "Выйти из Ramble");

        // Hebrew runs right to left. What its table leaves to English, a
        // product's name for one, is still on the page.
        words.choose("he").unwrap();
        let page = words.page();
        assert_eq!(
            (page.language, page.direction, page.locale.as_str()),
            ("he", "rtl", "he")
        );
        assert_eq!(page.strings.len(), table(english()).len());
        assert_eq!(page.strings["tray.quit"], "יציאה מ-Ramble");
        assert_eq!(page.strings["voiceLock.toggle"], "רק אני");
        assert_eq!(page.strings["commands.scratch.en"], "“scratch that”");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn the_keys_of_a_desktop_are_called_as_it_calls_them() {
        let words = Words::open(&folder("keys"));
        assert!(!words.page().strings.contains_key(DESKTOP_KEYS));
        name_desktop_keys(Some("Ctrl+Super+Space"));
        assert_eq!(words.page().strings[DESKTOP_KEYS], "Ctrl+Super+Space");
        assert_eq!(words.say(DESKTOP_KEYS, &[]), "Ctrl+Super+Space");
        name_desktop_keys(None);
    }

    #[test]
    fn values_go_into_their_named_places() {
        assert_eq!(
            fill(
                "{received} of {total}",
                &[("total", "639 MB"), ("received", "211")]
            ),
            "211 of 639 MB"
        );
        assert_eq!(fill("{a}{a}", &[("a", "{b}"), ("b", "no")]), "{b}{b}");
        assert_eq!(
            fill("a {missing} b { c", &[("x", "y")]),
            "a {missing} b { c"
        );
        assert_eq!(
            say(
                named("ru").unwrap(),
                "tray.ready",
                &[("key", "правый Ctrl")]
            ),
            "Ramble: удерживайте правый Ctrl, чтобы диктовать"
        );
        // A string its table leaves out is said in English.
        assert!(!table(named("mt").unwrap()).contains_key("commands.scratch.en"));
        assert_eq!(
            say(named("mt").unwrap(), "commands.scratch.en", &[]),
            "“scratch that”"
        );
    }

    /// The system draws the tray's lines left to right unless told otherwise,
    /// so a Hebrew line says which way it runs and the others say nothing.
    #[test]
    fn a_line_for_the_system_carries_its_direction() {
        let hebrew = named("he").unwrap();
        assert_eq!(
            line(hebrew, "tray.quit", &[]),
            "\u{202b}יציאה מ-Ramble\u{202c}"
        );
        let key = say(hebrew, "key.rightControl", &[]);
        let ready = line(hebrew, "tray.ready", &[("key", &key)]);
        assert!(ready.starts_with("\u{202b}Ramble:") && ready.ends_with('\u{202c}'));
        assert!(ready.contains("Ctrl ימני"));
        assert_eq!(line(english(), "tray.quit", &[]), "Quit Ramble");
        assert_eq!(
            line(named("el").unwrap(), "tray.quit", &[]),
            say(named("el").unwrap(), "tray.quit", &[])
        );
    }

    /// Every table parses, names only strings English has, and keeps each
    /// string's `{name}` places. A plural form is its string's id, `#`, and
    /// the form (`#one`, `#few`, `#many`, `#other`); a language may have forms
    /// English lacks. And every table is whole: it has each string that is
    /// not the same in every language, so no window is half in English.
    #[test]
    fn every_table_fits_the_english_one() {
        let english: HashMap<String, String> = serde_json::from_str(english().table).unwrap();
        let notes: HashMap<String, String> =
            serde_json::from_str(include_str!("../l10n/notes.json")).unwrap();
        let whole = |id: &str| id.split('#').next().unwrap_or(id).to_string();
        let known: BTreeSet<String> = english.keys().map(|id| whole(id)).collect();
        for (id, text) in &english {
            assert!(!text.trim().is_empty(), "en: {id} is empty");
        }
        for language in &LANGUAGES {
            let table: HashMap<String, String> = serde_json::from_str(language.table)
                .unwrap_or_else(|error| panic!("{}.json does not parse: {error}", language.code));
            for (id, text) in &table {
                assert!(
                    known.contains(&whole(id)),
                    "{}: {id} is not in en.json",
                    language.code
                );
                let source = english
                    .get(id)
                    .or_else(|| english.get(&format!("{}#other", whole(id))));
                if let Some(source) = source {
                    assert_eq!(places(text), places(source), "{}: {id}", language.code);
                }
            }
            for id in english.keys().filter(|id| notes[*id] != "KEEP") {
                let own = table
                    .get(id)
                    .or_else(|| table.get(&format!("{}#other", whole(id))));
                assert!(
                    own.is_some_and(|text| !text.trim().is_empty()),
                    "{}: {id} is not translated",
                    language.code
                );
            }
        }
    }

    /// The strings that are written in a language just as in English, and the
    /// languages where they are. Everything else that reads as the English one
    /// was left behind.
    const SPELLED_ALIKE: &[(&str, &str)] = &[
        ("appearance.system", "da de sv"),
        ("devices.different", "es it"),
        ("guide", "da fr sv"),
        (
            "key.paste",
            "bg cs da el es et fi fr he hr hu it lt lv mt nl pl pt ro ru sk sl sv uk",
        ),
        ("length.hours", "cs es et hr it lv mt pt ro sk sl sv"),
        (
            "length.hoursAndMinutes",
            "cs es et hr it lv mt pt ro sk sl sv",
        ),
        (
            "length.minutes",
            "cs da es et fi hr it lt lv mt nl pl pt ro sk sl sv",
        ),
        (
            "length.seconds",
            "cs da de es et fi hr it lt lv mt nl pl pt ro sk sl sv",
        ),
        ("meetings.stop", "da"),
        ("page.pause", "da de fr"),
        ("quote", "it mt nl pt"),
        ("said.asSaid", "da de es fr pt ro sv"),
        (
            "said.when",
            "bg cs da de el es et fr he hr it lt lv mt nl pl pt ro ru sk sl uk",
        ),
        ("settings.general", "es ro"),
        ("settings.privacy", "it nl"),
        ("settings.version", "da de fr sv"),
        ("shape.email", "el it mt"),
        ("shape.original", "da de es fr pt ro sv"),
        ("shape.post", "fr it mt pl pt"),
        ("shape.spec", "fr"),
        ("teach.start", "da nl"),
        // Hebrew speech is not recognized here, so a Hebrew page asks for English.
        ("terms.heardExample", "he"),
        (
            "tone.auto",
            "cs da de es et fi fr hr hu it nl pl pt ro sk sv",
        ),
        ("tone.casual", "cs da de es it mt nl pt ro"),
        ("tone.code", "de fr nl"),
        ("tone.prose", "da de fr sv"),
        ("try.sentencePhrase", "he"),
        ("window.home", "it nl"),
        ("window.pause", "da de fr"),
        ("windowSize.normal", "da de es pt sv"),
    ];

    /// A string added in English and copied into the other tables passes for
    /// a translation. Only a person who reads that language would notice.
    #[test]
    fn nothing_is_left_in_english() {
        let notes: HashMap<String, String> =
            serde_json::from_str(include_str!("../l10n/notes.json")).unwrap();
        let alike: BTreeSet<(&str, &str)> = SPELLED_ALIKE
            .iter()
            .flat_map(|(id, codes)| codes.split(' ').map(move |code| (*id, code)))
            .collect();
        let mut found = BTreeSet::new();
        for language in LANGUAGES.iter().filter(|language| language.code != "en") {
            for (id, text) in table(language) {
                let kept = notes.get(id).is_some_and(|note| note == "KEEP");
                if !kept && table(english()).get(id) == Some(text) {
                    found.insert((id.as_str(), language.code));
                }
            }
        }
        let left: Vec<_> = found.difference(&alike).collect();
        assert!(left.is_empty(), "still in English: {left:?}");
        // An entry nothing needs any more would hide the next mistake.
        let spent: Vec<_> = alike.difference(&found).collect();
        assert!(spent.is_empty(), "no longer spelled alike: {spent:?}");
    }

    /// Product names, speech samples and spoken commands are the same in
    /// every language: `notes.json` marks them KEEP.
    #[test]
    fn what_must_not_be_translated_is_the_same_everywhere() {
        let notes: HashMap<String, String> =
            serde_json::from_str(include_str!("../l10n/notes.json")).unwrap();
        let english = table(english());
        let mut kept = 0;
        for (id, note) in &notes {
            assert!(
                english.contains_key(id),
                "notes.json: {id} is not in en.json"
            );
            if note != "KEEP" {
                continue;
            }
            kept += 1;
            for language in &LANGUAGES {
                if let Some(text) = table(language).get(id) {
                    assert_eq!(text, &english[id], "{}: {id}", language.code);
                }
            }
        }
        assert!(kept > 0);
    }

    /// The guide shows what was said and what gets typed, and names the
    /// spoken commands. Each is what the app's own text pipeline does.
    #[test]
    fn the_examples_are_what_the_app_really_writes() {
        // As `Dictation::open` builds it.
        let pipeline = ramble_text::pipeline::TextPipeline::with_replacements(
            ramble_text::starter::developer(),
        );
        let typed = |said: &str| pipeline.process(said).text;
        let english = table(english());

        let mut pairs = 0;
        for (id, said) in english {
            let Some(sample) = id.strip_prefix("said.") else {
                continue;
            };
            if let Some(shown) = english.get(&format!("typed.{sample}")) {
                assert_eq!(&typed(said), shown, "{id}");
                pairs += 1;
            }
        }
        assert_eq!(pairs, 5);

        // A plain sentence arrives as it was said, in every language. French
        // sets a space before its question mark, and the app writes none.
        for language in &LANGUAGES {
            let sentence = say(language, "try.sentencePhrase", &[]);
            assert_eq!(
                typed(&sentence),
                sentence.replace("\u{a0}?", "?"),
                "{}",
                language.code
            );
        }

        // Every command the guide names does what the guide says.
        let commands = |id: &str| -> Vec<String> {
            english[id]
                .split(", ")
                .map(|quoted| {
                    quoted
                        .trim_matches(|mark| "“”«»".contains(mark))
                        .to_string()
                })
                .collect()
        };
        let mut named_commands = 0;
        for id in ["commands.scratch.en", "commands.scratch.ru"] {
            for command in commands(id) {
                let said = format!("Встретимся во вторник. {command}. Встретимся в среду.");
                assert_eq!(typed(&said), "Встретимся в среду.", "{command}");
                named_commands += 1;
            }
        }
        for id in ["commands.newLine.en", "commands.newLine.ru"] {
            for command in commands(id) {
                assert_eq!(
                    typed(&format!("Buy milk. {command}.")),
                    "Buy milk.\n",
                    "{command}"
                );
                named_commands += 1;
            }
        }
        assert_eq!(named_commands, 8);

        // What the guide once offered and the app here never did. If one of
        // these starts to work, this fails, and the guide may say so again.
        for never in ["Отмена", "Зачеркни"] {
            let said = format!("Встретимся во вторник. {never}. Встретимся в среду.");
            assert_ne!(typed(&said), "Встретимся в среду.", "{never}");
        }
        for stays_words in [
            "Shopping list. Bullet point coffee beans. Next bullet oat milk.",
            "Список покупок. Новый пункт кофе. Буллет молоко.",
            "First point. New paragraph. Second point.",
            "Первый пункт. Новый абзац. Второй пункт.",
        ] {
            assert!(!typed(stays_words).contains('\n'), "{stays_words}");
        }
        for sends_nothing in ["Run the tests. Send it.", "Запусти тесты. Отправь."]
        {
            assert!(
                pipeline.process(sends_nothing).command.is_none(),
                "{sends_nothing}"
            );
        }
    }
}
