//! Writes an e-mail address, a link or a handle said in Russian the way it is
//! written.
//!
//! Ported from `RussianAddresses.swift`, which is the specification and
//! explains each rule. In short: "анна собака джимейл точка ком" is
//! "anna@gmail.com", "иван точка петров собака яндекс точка ру" is
//! "ivan.petrov@yandex.ru", "озон точка ру" and "озон.ру" are "ozon.ru",
//! "локалхост двоеточие 3000 слэш апи" is "localhost:3000/api", "https
//! двоеточие слэш слэш гугл точка ком" is "https://google.com", "президент
//! точка рф" keeps its letters, and "мой ник в телеграме собака мик" is "мой
//! ник в телеграме @mik". Known names are written as their owners write them,
//! other Russian names letter by letter. "Собака" with no domain after it,
//! "точка нет" outside an e-mail address, a function word as the first label,
//! and Ukrainian or Bulgarian text (`cyrillic`) stay words.

use crate::cyrillic::{is_not_russian, is_russian_letter};
use crate::letters::lowercase;
use crate::written::{is_address, Piece, Pieces, TOP_LEVEL_DOMAINS};

/// Write every e-mail address, link and handle said in Russian in `text`.
pub fn write(text: &str) -> String {
    if !text.chars().any(is_russian_letter) || is_not_russian(text) {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    let mut changed = false;
    let mut index = 0;
    while index < pieces.items.len() {
        let Some(found) = (Reader {
            items: &pieces.items,
        })
        .found(index as isize) else {
            index += 1;
            continue;
        };
        let (start, end) = (found.start as usize, found.end as usize);
        let tail = pieces.items[end].tail().to_string();
        pieces.items[start].text = found.text + &tail;
        if end > start {
            pieces.items.drain(start + 1..=end);
        }
        changed = true;
        index = start + 1;
    }
    if changed {
        pieces.rendered()
    } else {
        text.to_string()
    }
}

// Words

/// Top-level domains said in Russian, as they are written.
#[rustfmt::skip]
const TOP_LEVEL: &[(&str, &str)] = &[
    ("ру", "ru"), ("ком", "com"), ("орг", "org"), ("рф", "рф"), ("су", "su"), ("ио", "io"), ("инфо", "info"),
    ("дев", "dev"), ("кз", "kz"), ("юа", "ua"), ("бай", "by"),
];

/// Top-level domains that are also common words, read only after "собака".
#[rustfmt::skip]
const MAIL_TOP_LEVEL: &[(&str, &str)] = &[("нет", "net"), ("ай", "ai"), ("ап", "app"), ("про", "pro")];

/// Names written the way their owners write them, not letter by letter.
#[rustfmt::skip]
const KNOWN_NAMES: &[(&str, &str)] = &[
    ("джимейл", "gmail"), ("джимэйл", "gmail"), ("гмейл", "gmail"), ("гмэйл", "gmail"), ("джмейл", "gmail"),
    ("яндекс", "yandex"), ("мейл", "mail"), ("мэйл", "mail"), ("гугл", "google"), ("эпл", "apple"), ("эппл", "apple"),
    ("гитхаб", "github"), ("гетхаб", "github"), ("гитлаб", "gitlab"), ("аутлук", "outlook"), ("хотмейл", "hotmail"),
    ("айклауд", "icloud"), ("яху", "yahoo"), ("рамблер", "rambler"), ("ютуб", "youtube"), ("фейсбук", "facebook"),
    ("твиттер", "twitter"), ("линкедин", "linkedin"), ("майкрософт", "microsoft"), ("телеграм", "telegram"),
    ("рамбл", "ramble"), ("опенрамбл", "openramble"), ("саппорт", "support"), ("инфо", "info"), ("админ", "admin"),
    ("хелп", "help"), ("сейлс", "sales"), ("эйчар", "hr"), ("контакт", "contact"), ("офис", "office"), ("хай", "hi"),
    ("хелло", "hello"), ("хеллоу", "hello"), ("тим", "team"), ("докс", "docs"), ("питон", "python"),
    ("пайтон", "python"), ("нореплай", "noreply"), ("ноуреплай", "noreply"), ("вебмастер", "webmaster"),
    ("пресс", "press"), ("джобс", "jobs"), ("биллинг", "billing"), ("билинг", "billing"), ("апи", "api"),
    ("вики", "wiki"), ("локалхост", "localhost"), ("локахост", "localhost"), ("майл", "mail"), ("хабр", "habr"),
    ("вайлдберриз", "wildberries"), ("вайлдберрис", "wildberries"), ("валдберриз", "wildberries"), ("сбер", "sber"),
];

/// Words that are never the first name of an address.
#[rustfmt::skip]
const NOT_NAMES: &[&str] = &[
    "в", "во", "на", "с", "со", "к", "ко", "у", "о", "об", "от", "до", "по", "за", "из", "без", "для", "про",
    "через", "и", "а", "но", "или", "не", "это", "эта", "этот", "эти", "то", "та", "тот", "вот", "там", "тут",
    "здесь", "мой", "моя", "моё", "мое", "мои", "наш", "наша", "ваш", "ваша", "его", "её", "ее", "их", "мне",
    "меня", "нам", "вам", "ему", "ей", "сайт", "сайте", "сайта", "адрес", "адресу", "почта", "почту",
    "почте", "ссылка", "ссылку", "домен", "ник", "логин", "страница", "страницу", "собака", "точка",
    "слэш", "слеш", "slash", "двоеточие", "подчёркивание", "подчеркивание", "дефис",
];

/// Words that make "собака" and a name a handle.
#[rustfmt::skip]
const HANDLE_WORDS: &[&str] = &[
    "ник", "ника", "нику", "ником", "никнейм", "никнейма", "логин", "логина", "логином", "юзернейм",
    "юзернейма", "username", "телеграм", "телеграме", "телеграма", "телеграмм", "телеграмме",
    "телеграмма", "телеге", "телега", "telegram", "твиттер", "твиттере", "инстаграм", "инстаграме",
    "инсте", "канал", "канала", "аккаунт", "аккаунта", "аккаунте", "гитхаб", "гитхабе",
];

const SLASHES: &[&str] = &["слэш", "слеш", "slash"];
const LOCALHOST: &[&str] = &["localhost", "локалхост", "локахост"];
const SENTENCE_ENDING: &[char] = &['.', '!', '?', '…'];

/// Russian letters in Latin, the way people spell their addresses.
#[rustfmt::skip]
fn latin(c: char) -> &'static str {
    match c {
        'а' => "a", 'б' => "b", 'в' => "v", 'г' => "g", 'д' => "d", 'е' => "e", 'ё' => "yo", 'ж' => "zh",
        'з' => "z", 'и' => "i", 'й' => "y", 'к' => "k", 'л' => "l", 'м' => "m", 'н' => "n", 'о' => "o",
        'п' => "p", 'р' => "r", 'с' => "s", 'т' => "t", 'у' => "u", 'ф' => "f", 'х' => "kh", 'ц' => "ts",
        'ч' => "ch", 'ш' => "sh", 'щ' => "shch", 'ы' => "y", 'э' => "e", 'ю' => "yu", 'я' => "ya",
        _ => "",
    }
}

fn look_up(table: &[(&str, &'static str)], key: &str) -> Option<&'static str> {
    table
        .iter()
        .find(|(said, _)| *said == key)
        .map(|(_, written)| *written)
}

fn is_latin_or_digit(c: char) -> bool {
    c.is_ascii_alphanumeric()
}

/// One label of a name, lower case: Russian or Latin letters and digits, with
/// a hyphen inside.
fn is_label(label: &str) -> bool {
    !label.is_empty()
        && !label.starts_with('-')
        && !label.ends_with('-')
        && label
            .chars()
            .all(|c| is_russian_letter(c) || is_latin_or_digit(c) || c == '-')
}

/// A label in Latin: a known name as its owner writes it, otherwise letter by
/// letter. None if nothing Latin is left.
fn latin_label(label: &str) -> Option<String> {
    if let Some(known) = look_up(KNOWN_NAMES, label) {
        return Some(known.to_string());
    }
    let written: String = label
        .chars()
        .map(|c| {
            if is_russian_letter(c) {
                latin(c).to_string()
            } else {
                c.to_string()
            }
        })
        .collect();
    (!written.is_empty() && !written.starts_with('-') && !written.ends_with('-')).then_some(written)
}

/// The labels of a domain written as one word: "озон.ру", "docs.python".
fn labels_of(core: &str) -> Option<Vec<String>> {
    let labels: Vec<String> = core.to_lowercase().split('.').map(String::from).collect();
    labels.iter().all(|label| is_label(label)).then_some(labels)
}

fn is_top_level(label: &str, in_mail: bool) -> bool {
    look_up(TOP_LEVEL, label).is_some()
        || (in_mail && look_up(MAIL_TOP_LEVEL, label).is_some())
        || TOP_LEVEL_DOMAINS.contains(&label)
}

fn is_port(core: &str) -> bool {
    (1..=5).contains(&core.chars().count()) && core.chars().all(|c| c.is_ascii_digit())
}

struct Found {
    start: isize,
    end: isize,
    text: String,
}

struct Reader<'a> {
    items: &'a [Piece],
}

impl Reader<'_> {
    fn piece(&self, index: isize) -> Option<&Piece> {
        usize::try_from(index)
            .ok()
            .and_then(|index| self.items.get(index))
    }

    fn free(&self, index: isize) -> bool {
        self.piece(index).is_some_and(|piece| !piece.locked)
    }

    fn bare(&self, index: isize) -> bool {
        self.piece(index)
            .is_some_and(|piece| !piece.locked && piece.tail().is_empty())
    }

    fn word(&self, index: isize) -> Option<String> {
        self.piece(index).map(Piece::word)
    }

    fn core(&self, index: isize) -> &str {
        self.piece(index).map_or("", Piece::core)
    }

    fn tail(&self, index: isize) -> &str {
        self.piece(index).map_or("", Piece::tail)
    }

    fn found(&self, index: isize) -> Option<Found> {
        self.mail(index)
            .or_else(|| self.handle(index))
            .or_else(|| self.link(index))
    }

    // E-mail addresses

    /// The address whose "собака" is the word at `index`.
    fn mail(&self, index: isize) -> Option<Found> {
        let said = self.word(index).unwrap_or_default();
        let mut host_start = index + 1;
        let mut first: Option<String> = None;
        if said == "собака" {
            if !self.bare(index) {
                return None;
            }
        } else if said.starts_with("собака") && said.chars().count() > 6 && self.free(index) {
            // "собакаяндекс.ру": the recognizer joined the word to the domain.
            first = Some(self.core(index).chars().skip(6).collect());
            host_start = index;
        } else {
            return None;
        }
        let (start, name) = self.mailbox(index - 1)?;
        let (end, host, _) = self.host(host_start, first.as_deref(), true)?;
        Some(Found {
            start,
            end,
            text: format!("{name}@{host}"),
        })
    }

    /// The name before "собака", said in parts or written as one word.
    fn mailbox(&self, end: isize) -> Option<(isize, String)> {
        if !self.bare(end) {
            return None;
        }
        let mut text = mail_label(self.core(end))?;
        let mut start = end;
        while let Some((joiner_start, mark)) = self.joiner(start - 1) {
            if !self.bare(joiner_start - 1) {
                break;
            }
            let Some(label) = mail_label(self.core(joiner_start - 1)) else {
                break;
            };
            text = format!("{label}{mark}{text}");
            start = joiner_start - 1;
        }
        Some((start, text))
    }

    /// "точка", "подчёркивание", "нижнее подчёркивание" or "дефис" said inside
    /// a name.
    fn joiner(&self, index: isize) -> Option<(isize, &'static str)> {
        if !self.bare(index) {
            return None;
        }
        match self.word(index)?.as_str() {
            "точка" => Some((index, ".")),
            "дефис" => Some((index, "-")),
            "подчёркивание" | "подчеркивание" => {
                if self.word(index - 1).as_deref() == Some("нижнее") && self.bare(index - 1) {
                    Some((index - 1, "_"))
                } else {
                    Some((index, "_"))
                }
            }
            _ => None,
        }
    }

    // Domains

    /// The domain starting at `start` (or at `first`, the rest of a word):
    /// where it ends, how it is written, and whether anything in it was said
    /// in Russian.
    fn host(
        &self,
        start: isize,
        first: Option<&str>,
        in_mail: bool,
    ) -> Option<(isize, String, bool)> {
        if !self.free(start) {
            return None;
        }
        let mut labels = labels_of(first.unwrap_or_else(|| self.core(start)))?;
        if NOT_NAMES.contains(&labels[0].as_str()) {
            return None;
        }
        let mut end = start;
        let mut spoken = false;
        let mut found: Option<(isize, Vec<String>, bool)> = None;
        if labels.len() >= 2 && is_top_level(&labels[labels.len() - 1], in_mail) {
            found = Some((end, labels.clone(), false));
        }
        while self.bare(end) {
            let next_core = self.core(end + 1);
            if self.word(end + 1).as_deref() == Some("точка")
                && self.bare(end + 1)
                && self.free(end + 2)
            {
                let Some(next) = labels_of(self.core(end + 2)) else {
                    break;
                };
                labels.extend(next);
                end += 2;
                spoken = true;
            } else if self.free(end + 1)
                && next_core.starts_with('.')
                && next_core.chars().count() > 1
            {
                // "компания .ру"
                let Some(next) = labels_of(&next_core[1..]) else {
                    break;
                };
                labels.extend(next);
                end += 1;
            } else {
                break;
            }
            if is_top_level(&labels[labels.len() - 1], in_mail) {
                found = Some((end, labels.clone(), spoken));
            }
        }
        let (end, labels, spoken) = found?;
        let text = written(&labels)?;
        let russian = labels
            .iter()
            .any(|label| label.chars().any(is_russian_letter));
        Some((end, text, spoken || russian))
    }

    // Handles

    /// "собака" and a name at the end of a sentence about a nickname.
    fn handle(&self, index: isize) -> Option<Found> {
        if self.word(index).as_deref() != Some("собака")
            || !self.bare(index)
            || !self.free(index + 1)
        {
            return None;
        }
        let mut end = index + 1;
        let mut name = handle_label(self.core(end))?;
        // "мик подчёркивание вайзман"
        while self.bare(end) {
            let mut next = end + 1;
            if self.word(next).as_deref() == Some("нижнее") && self.bare(next) {
                next += 1;
            }
            let joined = matches!(
                self.word(next).as_deref(),
                Some("подчёркивание" | "подчеркивание")
            );
            if !joined || !self.bare(next) || !self.free(next + 1) {
                break;
            }
            let Some(label) = handle_label(self.core(next + 1)) else {
                break;
            };
            name = format!("{name}_{label}");
            end = next + 1;
        }
        let closes =
            end == self.items.len() as isize - 1 || self.tail(end).contains(SENTENCE_ENDING);
        if !closes || !self.is_about_handles(index) {
            return None;
        }
        Some(Found {
            start: index,
            end,
            text: format!("@{name}"),
        })
    }

    /// A word like "ник" or "телеграм" earlier in the same sentence.
    fn is_about_handles(&self, index: isize) -> bool {
        let mut at = index - 1;
        while at >= 0 {
            if self.tail(at).contains(SENTENCE_ENDING) {
                return false;
            }
            if self
                .word(at)
                .is_some_and(|word| HANDLE_WORDS.contains(&word.as_str()))
            {
                return true;
            }
            at -= 1;
        }
        false
    }

    // Links

    /// The link whose host starts at `index`, with a scheme before it and a
    /// port or a path after it.
    fn link(&self, index: isize) -> Option<Found> {
        if !self.free(index) {
            return None;
        }
        let said = self.word(index)?;
        let mut host_end = index;
        let host: String;
        let mut spoken: bool;
        if LOCALHOST.contains(&said.as_str()) {
            host = "localhost".to_string();
            spoken = said != "localhost";
        } else if said == "local"
            && self.bare(index)
            && self.free(index + 1)
            && self.word(index + 1).as_deref() == Some("host")
        {
            // "локалхост" as the recognizer spells it in English.
            (host_end, host, spoken) = (index + 1, "localhost".to_string(), true);
        } else if is_address(self.core(index)) {
            host = self.core(index).to_string();
            spoken = false;
        } else {
            let found = self.host(index, None, false)?;
            (host_end, host, spoken) = found;
        }
        let mut start = index;
        let mut link = host.clone();
        // "https двоеточие слэш слэш", or "https:" and two slashes.
        let is_slash = |at: isize| {
            self.word(at)
                .is_some_and(|word| SLASHES.contains(&word.as_str()))
                && self.bare(at)
        };
        let scheme = |at: isize| {
            self.word(at)
                .filter(|word| word == "http" || word == "https")
        };
        if index >= 3 && is_slash(index - 1) && is_slash(index - 2) {
            if index >= 4
                && self.word(index - 3).as_deref() == Some("двоеточие")
                && self.bare(index - 3)
                && self.bare(index - 4)
                && scheme(index - 4).is_some()
            {
                start = index - 4;
                link = format!("{}://{host}", scheme(index - 4)?);
                spoken = true;
            } else if self.free(index - 3)
                && self.tail(index - 3) == ":"
                && scheme(index - 3).is_some()
            {
                start = index - 3;
                link = format!("{}://{host}", scheme(index - 3)?);
                spoken = true;
            }
        }
        let mut end = host_end;
        // "двоеточие 8080", or "localhost:" and the port.
        if self.bare(end)
            && self.word(end + 1).as_deref() == Some("двоеточие")
            && self.bare(end + 1)
            && self.free(end + 2)
            && is_port(self.core(end + 2))
        {
            link = format!("{link}:{}", self.core(end + 2));
            end += 2;
            spoken = true;
        } else if self.free(end)
            && self.tail(end) == ":"
            && (spoken || host == "localhost" || is_address(&host))
            && self.free(end + 1)
            && is_port(self.core(end + 1))
        {
            link = format!("{link}:{}", self.core(end + 1));
            end += 1;
            spoken = true;
        }
        // "слэш api слэш users"
        while self.bare(end) && is_slash(end + 1) && self.free(end + 2) {
            let Some(segment) = segment(self.core(end + 2)) else {
                break;
            };
            link = format!("{link}/{segment}");
            end += 2;
            spoken = true;
        }
        if !spoken || (host == "localhost" && end == host_end) {
            return None;
        }
        Some(Found {
            start,
            end,
            text: link,
        })
    }
}

/// A name as written: labels joined by ".", "_" or "-", in Latin.
fn mail_label(core: &str) -> Option<String> {
    let lower = lowercase(core);
    if lower.is_empty() || NOT_NAMES.contains(&lower.as_str()) {
        return None;
    }
    let mut result = String::new();
    let mut label = String::new();
    for c in lower.chars().chain(std::iter::once('.')) {
        if ".-_".contains(c) {
            if !is_label(&label) {
                return None;
            }
            result.push_str(&latin_label(&label)?);
            result.push(c);
            label.clear();
        } else {
            label.push(c);
        }
    }
    result.pop();
    Some(result)
}

/// A domain's labels as written: Latin, except a domain in .рф.
fn written(labels: &[String]) -> Option<String> {
    if labels.last().is_some_and(|last| last == "рф") {
        return Some(labels.join("."));
    }
    let mut written = Vec::with_capacity(labels.len());
    for (offset, label) in labels.iter().enumerate() {
        let top = look_up(TOP_LEVEL, label).or_else(|| look_up(MAIL_TOP_LEVEL, label));
        match top {
            Some(top) if offset == labels.len() - 1 => written.push(top.to_string()),
            _ => written.push(latin_label(label)?),
        }
    }
    Some(written.join("."))
}

fn handle_label(core: &str) -> Option<String> {
    let lower = lowercase(core);
    if lower.is_empty()
        || NOT_NAMES.contains(&lower.as_str())
        || !lower
            .chars()
            .all(|c| is_russian_letter(c) || is_latin_or_digit(c) || c == '_')
    {
        return None;
    }
    latin_label(&lower)
}

/// One segment of a path: Latin as it was written, Russian in Latin.
fn segment(core: &str) -> Option<String> {
    let lower = lowercase(core);
    if lower.is_empty()
        || SLASHES.contains(&lower.as_str())
        || !lower
            .chars()
            .all(|c| is_russian_letter(c) || is_latin_or_digit(c) || "-_.~".contains(c))
    {
        return None;
    }
    if lower.chars().any(is_russian_letter) {
        latin_label(&lower)
    } else {
        Some(core.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::write;

    #[test]
    fn writes_an_email_address_said_in_russian() {
        for (said, written) in [
            (
                "Напиши на почту анна собака джимейл точка ком.",
                "Напиши на почту anna@gmail.com.",
            ),
            (
                "Мой адрес иван точка петров собака яндекс точка ру",
                "Мой адрес ivan.petrov@yandex.ru",
            ),
            (
                "Мой адрес иван.петров собака яндекс.ру",
                "Мой адрес ivan.petrov@yandex.ru",
            ),
            (
                "Резюме на эйчар собака компания .ру",
                "Резюме на hr@kompaniya.ru",
            ),
            (
                "Почта мик нижнее подчёркивание вайзман собака гмейл точка ком",
                "Почта mik_vayzman@gmail.com",
            ),
            ("Пиши на саппорт собакаэпл.ком", "Пиши на support@apple.com"),
            (
                "Пиши на инфо собака мейл точка нет",
                "Пиши на info@mail.net",
            ),
        ] {
            assert_eq!(write(said), written, "{said}");
        }
    }

    #[test]
    fn writes_a_link_said_in_russian() {
        for (said, written) in [
            ("Сайт называется Озон точка ру", "Сайт называется ozon.ru"),
            ("Сайт называется озон.ру.", "Сайт называется ozon.ru."),
            (
                "Документация на докс точка питон точка орг",
                "Документация на docs.python.org",
            ),
            (
                "Открой гитхаб точка ком слэш опенрамбл",
                "Открой github.com/openramble",
            ),
            (
                "Открой https двоеточие слэш слэш гугл точка ком",
                "Открой https://google.com",
            ),
            (
                "Сервер на локалхост двоеточие 3000 слэш апи",
                "Сервер на localhost:3000/api",
            ),
            ("Сервер на локахост: 3000.", "Сервер на localhost:3000."),
            (
                "Адрес 192.168.1.20 двоеточие 8080",
                "Адрес 192.168.1.20:8080",
            ),
            ("Зайди на президент точка рф", "Зайди на президент.рф"),
        ] {
            assert_eq!(write(said), written, "{said}");
        }
    }

    #[test]
    fn writes_a_handle() {
        assert_eq!(
            write("Мой ник в телеграме собака мик."),
            "Мой ник в телеграме @mik."
        );
        assert_eq!(
            write("Ник собака мик подчёркивание вайзман"),
            "Ник @mik_vayzman"
        );
    }

    #[test]
    fn leaves_ordinary_words() {
        for text in [
            "Это точка ру.",
            "Моя собака лает.",
            "Начальная точка из списка.",
            "Я сказал точка нет.",
            "Сайт точка ру",
            "Собака мик пришла домой.",
            "Пришли сюда собака",
            "Сервер на локалхост",
            "Напиши `озон точка ру` в коде",
            "Купив на озон точка ру, і все.",
            "Send it to anna at gmail.com",
        ] {
            assert_eq!(write(text), text);
        }
    }
}
