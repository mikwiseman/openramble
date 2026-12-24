//! Writes a spoken e-mail address or link the way it is written.
//!
//! Ported from `WrittenForms.swift`, which is the specification. The recognizer
//! already turns a spoken "dot" into a full stop inside a name: it writes
//! "john.smith", "billing.ts", "example.com". What stays spoken is the "at" of
//! an e-mail address and the "slash", "colon" and "underscore" of a link or an
//! address, so that is all this stage rewrites:
//!
//! - "anna at gmail.com" becomes "anna@gmail.com", and "anna underscore lee at
//!   gmail dot com" becomes "anna_lee@gmail.com". An address needs a domain
//!   this stage can read, one that ends in a common top-level domain, and a
//!   name before "at" that is one: a dot, an underscore or a digit in it, or a
//!   plain word after "to", "is", "email", "cc" or the like in a sentence about
//!   mail. "I bought it at amazon.com" and "Sign up at example.com" stay words.
//! - "github.com slash openramble slash releases" becomes
//!   "github.com/openramble/releases", "localhost colon 3000 slash api" becomes
//!   "localhost:3000/api", "http colon slash slash 192.168.1.20 colon 8000"
//!   becomes "http://192.168.1.20:8000", and "https colon slash slash
//!   example.com" becomes "https://example.com".
//!
//! A rule rewrites only the words of the form it matches, and never touches
//! text in backticks, a path or a command-line flag. File names need no rule:
//! the recognizer writes "billing.ts" itself.
//!
//! A Russian number said in words is written in digits by `ru_numbers`, which
//! runs last here.

use crate::letters::lowercase;
use crate::span::{self, SpanKind};
use crate::{en_numbers, ru_address, ru_numbers, spoken_marks};

/// Top-level domains common enough to be dictated. Ones that are also file
/// extensions ("md", "py", "sh", "rs", "zip", "mov") are left out.
pub(crate) const TOP_LEVEL_DOMAINS: &[&str] = &[
    "com", "org", "net", "edu", "gov", "mil", "int", "io", "co", "ai", "app", "dev", "me", "info",
    "biz", "xyz", "tech", "online", "site", "store", "cloud", "email", "school", "team", "studio",
    "design", "us", "uk", "ca", "de", "fr", "es", "it", "nl", "be", "ch", "at", "se", "no", "fi",
    "dk", "pl", "cz", "ru", "ua", "by", "kz", "il", "is", "ie", "eu", "jp", "cn", "kr", "in", "br",
    "au", "nz", "mx", "ar",
];

/// Words that make a sentence one about mail: "Email maria at outlook.com".
const MAIL_WORDS: &[&str] = &[
    "email", "e-mail", "emails", "emailed", "mail", "address", "cc", "bcc", "contact", "reach",
    "write", "send", "sent", "forward", "reply", "message", "ping",
];

/// What can stand right before a plain name in an address: "to anna at", "is
/// anna at", "cc anna at", "and anna at", "me at anna at".
const ADDRESS_INTRODUCERS: &[&str] = &[
    "to", "is", "email", "e-mail", "mail", "cc", "bcc", "contact", "reach", "write", "ping",
    "message", "forward", "and", "or", "at",
];

/// Plain words that are never the name in an address: "Send it to me at
/// example.com" means where, not who.
const NOT_NAMES: &[&str] = &[
    "me", "us", "you", "him", "her", "them", "it", "this", "that", "the", "a", "an", "all",
    "everyone", "someone", "anyone", "here", "there", "home", "work", "up", "in", "out", "on",
    "off", "back", "now", "later", "once", "again", "least", "most",
];

/// Domains that are only for mail: whoever stands before "at" is the name in
/// an address, also where the sentence has no word about mail.
const MAIL_DOMAINS: &[&str] = &[
    "gmail.com",
    "googlemail.com",
    "outlook.com",
    "hotmail.com",
    "yahoo.com",
    "icloud.com",
    "proton.me",
    "protonmail.com",
    "mail.ru",
    "yandex.ru",
];

/// What a person has at a mail domain, besides a name.
const MAIL_THINGS: &[&str] = &[
    "account",
    "accounts",
    "email",
    "e-mail",
    "emails",
    "mail",
    "address",
    "addresses",
    "inbox",
    "mailbox",
    "login",
    "registered",
    "username",
    "working",
    "works",
    "looking",
    "look",
    "available",
    "people",
];

/// Words that go on with the sentence after a dash that is meant.
#[rustfmt::skip]
const AFTER_A_DASH: &[&str] = &[
    "a", "an", "and", "are", "but", "for", "he", "i", "if", "in", "is", "it", "it's", "not", "on", "or", "she", "so",
    "that", "the", "then", "there", "they", "this", "to", "we", "what", "which", "with", "you",
];

const TRAILING_PUNCTUATION: &[char] = &[',', '.', ';', ':', '!', '?', '…'];
const SENTENCE_ENDING: &[char] = &['.', '!', '?', '…'];

/// Spoken joiners inside an address: "anna underscore lee", "gmail dot com".
fn joiner(word: &str) -> Option<&'static str> {
    match word {
        "underscore" => Some("_"),
        "dot" => Some("."),
        "dash" | "hyphen" => Some("-"),
        "plus" => Some("+"),
        _ => None,
    }
}

/// Write every e-mail address, link and handle said in Russian
/// (`ru_address`), every spoken e-mail address and link in `text` as it is
/// written, then every Russian number said in words in digits (`ru_numbers`).
pub fn write(said: &str) -> String {
    let text = &ru_address::write(&spoken_marks::join(said));
    let mut pieces = Pieces::new(text);
    let addressed = pieces.write_addresses();
    let linked = pieces.write_links();
    let numbered = if addressed || linked {
        ru_numbers::write(&pieces.rendered())
    } else {
        ru_numbers::write(text)
    };
    let written = en_numbers::write(&numbered);
    // "Localhost colon three thousand" has its port only now.
    if written.contains(" colon ") && written != numbered {
        let mut pieces = Pieces::new(&written);
        if pieces.write_links() {
            return pieces.rendered();
        }
    }
    written
}

/// What stands before the name of a site.
const SITE_BEFORE: &[&str] = &["at", "visit", "open", "to", "on", "from", "www"];

/// Where "my dash garden dash shop.com" begins, whose last part is at `end`,
/// if one of `before` leads to it: a dash also goes on with a sentence.
pub(crate) fn start_of_dashed(items: &[Piece], end: usize, before: &[&str]) -> Option<usize> {
    let is_bare = |index: usize| !items[index].locked && items[index].tail().is_empty();
    let mut start = end;
    while start >= 2
        && matches!(items[start - 1].word().as_str(), "dash" | "hyphen")
        && is_bare(start - 1)
        && is_bare(start - 2)
        && is_segment(items[start - 2].core())
        && !AFTER_A_DASH.contains(&items[start - 2].word().as_str())
    {
        start -= 2;
    }
    let is_led_to = start >= 1 && is_bare(start - 1);
    (start < end && is_led_to && before.contains(&items[start - 1].word().as_str()))
        .then_some(start)
}

/// A domain: labels of letters, digits and hyphens joined by full stops, the
/// last one a common top-level domain.
pub(crate) fn is_domain(text: &str) -> bool {
    let labels: Vec<&str> = text.split('.').collect();
    labels.len() >= 2
        && TOP_LEVEL_DOMAINS.contains(&labels[labels.len() - 1].to_lowercase().as_str())
        && labels.iter().all(|label| {
            !label.is_empty()
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
        })
}

/// An IPv4 address: "192.168.1.20".
pub(crate) fn is_address(text: &str) -> bool {
    let parts: Vec<&str> = text.split('.').collect();
    parts.len() == 4
        && parts.iter().all(|part| {
            (1..=3).contains(&part.len())
                && part.chars().all(|c| c.is_ascii_digit())
                && part.parse::<u16>().is_ok_and(|value| value <= 255)
        })
}

/// The name of an address as written: "anna", "john.smith", "tom123".
fn is_mailbox(text: &str) -> bool {
    let (Some(first), Some(last)) = (text.chars().next(), text.chars().last()) else {
        return false;
    };
    first.is_ascii_alphanumeric()
        && last != '.'
        && text.chars().any(|c| c.is_ascii_alphabetic())
        && text
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._%+-".contains(c))
}

/// One segment of a link's path: "openramble", "v1", "health-check".
fn is_segment(text: &str) -> bool {
    !text.is_empty()
        && text
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._~-".contains(c))
}

/// One word with the whitespace in front of it. `locked` marks a word inside
/// backticks, a path or a flag, which no rule touches.
pub(crate) struct Piece {
    pub(crate) separator: String,
    pub(crate) text: String,
    pub(crate) locked: bool,
}

impl Piece {
    /// The word without its closing punctuation.
    pub(crate) fn core(&self) -> &str {
        self.text
            .trim_end_matches(|c: char| TRAILING_PUNCTUATION.contains(&c))
    }

    /// The closing punctuation alone.
    pub(crate) fn tail(&self) -> &str {
        &self.text[self.core().len()..]
    }

    pub(crate) fn word(&self) -> String {
        lowercase(self.core())
    }
}

pub(crate) struct Pieces {
    pub(crate) items: Vec<Piece>,
    trailing: String,
}

impl Pieces {
    pub(crate) fn new(text: &str) -> Self {
        let characters: Vec<char> = text.chars().collect();
        let locked: Vec<(usize, usize)> = span::detect(text)
            .into_iter()
            .filter(|span| span.kind != SpanKind::Identifier)
            .map(|span| (span.start, span.end))
            .collect();
        let mut items = Vec::new();
        let mut separator = String::new();
        let mut index = 0;
        while index < characters.len() {
            if characters[index].is_whitespace() {
                separator.push(characters[index]);
                index += 1;
                continue;
            }
            let start = index;
            while index < characters.len() && !characters[index].is_whitespace() {
                index += 1;
            }
            items.push(Piece {
                separator: std::mem::take(&mut separator),
                text: characters[start..index].iter().collect(),
                locked: locked
                    .iter()
                    .any(|&(lower, upper)| lower < index && start < upper),
            });
        }
        Self {
            items,
            trailing: separator,
        }
    }

    pub(crate) fn rendered(&self) -> String {
        let mut result: String = self
            .items
            .iter()
            .map(|piece| format!("{}{}", piece.separator, piece.text))
            .collect();
        result.push_str(&self.trailing);
        result
    }

    /// A free word with nothing closing it: one a rule may join.
    fn is_bare(&self, index: usize) -> bool {
        self.items
            .get(index)
            .is_some_and(|piece| !piece.locked && piece.tail().is_empty())
    }

    fn word_at(&self, index: usize) -> String {
        self.items.get(index).map(Piece::word).unwrap_or_default()
    }

    /// Replace the words from `start` to `end` with `text`.
    fn replace(&mut self, start: usize, end: usize, text: String) {
        self.items[start].text = text;
        self.items.drain(start + 1..=end);
    }

    // E-mail addresses

    fn write_addresses(&mut self) -> bool {
        let mut changed = false;
        let mut index = 1;
        while index + 1 < self.items.len() {
            let Some((start, end, address)) = self.address(index) else {
                index += 1;
                continue;
            };
            let text = address + self.items[end].tail();
            self.replace(start, end, text);
            changed = true;
            index = start + 1;
        }
        changed
    }

    /// The address whose "at" is the word at `index`: where it starts, where
    /// it ends, and how it is written.
    fn address(&self, index: usize) -> Option<(usize, usize, String)> {
        if self.items[index].word() != "at" || !self.is_bare(index) || !self.is_bare(index - 1) {
            return None;
        }
        let (end, domain) = self.domain(index + 1)?;
        // The name, with any "underscore" or "dot" said inside it.
        let last = self.items[index - 1].core();
        if !is_mailbox(last) || joiner(&last.to_lowercase()).is_some() {
            return None;
        }
        let mut start = index - 1;
        let mut name = last.to_string();
        while start >= 2 && self.is_bare(start - 1) && self.is_bare(start - 2) {
            let Some(join) = joiner(&self.items[start - 1].word()) else {
                break;
            };
            let before = self.items[start - 2].core();
            if !is_mailbox(before) || joiner(&before.to_lowercase()).is_some() {
                break;
            }
            // "John plus Anna at gmail.com" are two people.
            if join == "+" && !before.contains(['.', '_', '-']) {
                break;
            }
            name = format!("{before}{join}{name}");
            start -= 2;
        }
        // "My email is john. Smith at example.com": a pause inside the name.
        if start == index - 1
            && start >= 2
            && !self.items[start - 1].locked
            && self.items[start - 1].tail() == "."
            && self.items[start].text.starts_with(char::is_uppercase)
            && is_mailbox(self.items[start - 1].core())
            && !NOT_NAMES.contains(&self.word_at(start - 1).as_str())
            && self.is_named_in_mail(start - 1)
        {
            name = format!("{}.{name}", self.items[start - 1].core());
            start -= 1;
        }
        // "My address is j smith at example.com": a letter for the first name.
        let initial = (start == index - 1 && start >= 2 && self.is_bare(start - 1))
            .then(|| self.word_at(start - 1))
            .filter(|letter| letter.len() == 1 && !matches!(letter.as_str(), "a" | "i"))
            .filter(|letter| letter.chars().all(|c| c.is_ascii_alphabetic()));
        if let Some(letter) = initial.filter(|_| self.is_named_in_mail(start - 1)) {
            name = format!("{letter}{name}");
            start -= 1;
        }
        let written = name
            .chars()
            .any(|c| matches!(c, '.' | '_' | '+') || c.is_ascii_digit())
            || (name.contains('-') && !AFTER_A_DASH.contains(&self.word_at(start).as_str()));
        let is_mail = MAIL_DOMAINS.contains(&domain.to_lowercase().as_str())
            && !NOT_NAMES.contains(&name.to_lowercase().as_str())
            && !MAIL_THINGS.contains(&name.to_lowercase().as_str());
        // "Write to info at acme.com and put press at acme.com in copy".
        let is_known = self.items[..start].iter().any(|item| {
            item.word()
                .strip_suffix(&domain.to_lowercase())
                .is_some_and(|rest| rest.ends_with('@'))
        }) && !NOT_NAMES.contains(&name.to_lowercase().as_str());
        if !written && !is_mail && !is_known && !self.is_named_in_mail(start) {
            return None;
        }
        Some((start, end, format!("{name}@{domain}").to_lowercase()))
    }

    /// A plain word as an address's name: after "to", "is", "cc" or a comma,
    /// in a sentence about mail, and no word like "me" or "it".
    fn is_named_in_mail(&self, start: usize) -> bool {
        if start == 0 || NOT_NAMES.contains(&self.items[start].word().as_str()) {
            return false;
        }
        let before = &self.items[start - 1];
        if !ADDRESS_INTRODUCERS.contains(&before.word().as_str()) && before.tail() != "," {
            return false;
        }
        (0..start).rev().find_map(|at| {
            if at < start - 1 && self.items[at].tail().contains(SENTENCE_ENDING) {
                return Some(false);
            }
            MAIL_WORDS
                .contains(&self.items[at].word().as_str())
                .then_some(true)
        }) == Some(true)
    }

    /// The domain starting at `start`, as one word ("gmail.com") or said with
    /// "dot" ("gmail dot com"): where it ends and how it is written.
    fn domain(&self, start: usize) -> Option<(usize, String)> {
        let first = self.items.get(start)?;
        if first.locked {
            return None;
        }
        let mut end = start;
        let mut domain = first.core().to_string();
        let mut found = is_domain(&domain).then(|| (start, domain.clone()));
        while self.is_bare(end)
            && end + 2 < self.items.len()
            && self.word_at(end + 1) == "dot"
            && self.is_bare(end + 1)
            && !self.items[end + 2].locked
        {
            domain = format!("{domain}.{}", self.items[end + 2].core());
            end += 2;
            if is_domain(&domain) {
                found = Some((end, domain.clone()));
            }
        }
        found
    }

    // Links

    fn write_links(&mut self) -> bool {
        let mut changed = false;
        let mut index = 0;
        while index < self.items.len() {
            let Some((start, end, link)) = self.link(index) else {
                index += 1;
                continue;
            };
            let text = link + self.items[end].tail();
            self.replace(start, end, text);
            changed = true;
            index = start + 1;
        }
        changed
    }

    /// The link whose host is the word at `index`, with a scheme said before
    /// it ("https colon slash slash"), a port ("colon 3000") or a path ("slash
    /// api slash health") said after it.
    fn link(&self, index: usize) -> Option<(usize, usize, String)> {
        if self.items[index].locked {
            return None;
        }
        // The host as one word, or said with "dot" ("example dot com"), which
        // counts only with a path, a port or a scheme around it: "the dot com
        // bubble" stays words.
        let mut host_end = index;
        let mut host = self.items[index].core().to_string();
        if !(is_domain(&host) || is_address(&host) || host.to_lowercase() == "localhost") {
            let (end, text) = self.domain(index).filter(|&(end, _)| end > index)?;
            host_end = end;
            host = text;
        }
        // The dictionary writes "GitHub"; the host of a link is small.
        host.make_ascii_lowercase();
        let mut start = index;
        let mut link = host.clone();
        // "https colon slash slash example.com"
        if index >= 4
            && (index - 4..index).all(|at| self.is_bare(at))
            && ["http", "https"].contains(&self.word_at(index - 4).as_str())
            && self.word_at(index - 3) == "colon"
            && self.word_at(index - 2) == "slash"
            && self.word_at(index - 1) == "slash"
        {
            start = index - 4;
            link = format!("{}://{host}", self.word_at(index - 4));
        }
        let mut end = host_end;
        if self.is_bare(end)
            && self.is_bare(end + 1)
            && self.word_at(end + 1) == "colon"
            && end + 2 < self.items.len()
            && !self.items[end + 2].locked
        {
            let port = self.items[end + 2].core();
            if !port.is_empty() && port.chars().all(|c| c.is_ascii_digit()) {
                link = format!("{link}:{port}");
                end += 2;
            }
        }
        while self.is_bare(end)
            && self.is_bare(end + 1)
            && self.word_at(end + 1) == "slash"
            && end + 2 < self.items.len()
            && !self.items[end + 2].locked
        {
            // "medium.com slash at waiwai": a handle.
            if self.word_at(end + 2) == "at"
                && self.is_bare(end + 2)
                && end + 3 < self.items.len()
                && !self.items[end + 3].locked
                && is_segment(self.items[end + 3].core())
            {
                link = format!("{link}/@{}", self.items[end + 3].core());
                end += 3;
            } else if is_segment(self.items[end + 2].core()) {
                // "docs.python.org slash three", "slash four five one two"
                let (last, segment) = spoken_marks::number_in_a_name(&self.items, end + 2);
                if segment.is_empty() {
                    break;
                }
                link = format!("{link}/{segment}");
                end = last;
                // "payment underscore intents", "maria dash lopez"
                while self.is_bare(end)
                    && self.is_bare(end + 1)
                    && end + 2 < self.items.len()
                    && !self.items[end + 2].locked
                    && is_segment(self.items[end + 2].core())
                {
                    let mark = match self.word_at(end + 1).as_str() {
                        "underscore" => "_",
                        "dash" | "hyphen"
                            if !AFTER_A_DASH.contains(&self.word_at(end + 2).as_str()) =>
                        {
                            "-"
                        }
                        _ => break,
                    };
                    link = format!("{link}{mark}{}", self.items[end + 2].core());
                    end += 2;
                }
            } else {
                break;
            }
        }
        // "at my dash school.edu slash register"
        if start == index {
            if let Some(first) = start_of_dashed(&self.items, index, SITE_BEFORE) {
                start = first;
                let parts: Vec<String> = (first..index)
                    .step_by(2)
                    .map(|at| self.word_at(at))
                    .collect();
                link = format!("{}-{link}", parts.join("-"));
            }
        }
        (end > host_end || start < index).then_some((start, end, link))
    }
}

#[cfg(test)]
mod tests {
    use super::write;

    #[test]
    fn writes_a_spoken_address_and_link() {
        for (input, expected) in [
            (
                "Send the contract to john.smith at example.com by Friday.",
                "Send the contract to john.smith@example.com by Friday.",
            ),
            (
                "My email is anna at gmail.com",
                "My email is anna@gmail.com",
            ),
            (
                "My email is anna underscore lee at gmail dot com.",
                "My email is anna_lee@gmail.com.",
            ),
            (
                "Email maria at outlook.com and ask about the venue.",
                "Email maria@outlook.com and ask about the venue.",
            ),
            (
                "Send a copy to me and Maria at outlook. Dot com.",
                "Send a copy to me and maria@outlook.com.",
            ),
            (
                "Write to John.Smith at example dot com.",
                "Write to john.smith@example.com.",
            ),
            (
                "My email is john. Smith at example.com.",
                "My email is john.smith@example.com.",
            ),
            (
                "Go to github.com slash openramble slash releases.",
                "Go to github.com/openramble/releases.",
            ),
            (
                "Open localhost colon three thousand now.",
                "Open localhost:3000 now.",
            ),
            (
                "Her page is linkedin.com slash in slash maria dash lopez.",
                "Her page is linkedin.com/in/maria-lopez.",
            ),
            (
                "Sign up at my dash school.edu slash register.",
                "Sign up at my-school.edu/register.",
            ),
            (
                "I like our page dash example.com slash help has it.",
                "I like our page dash example.com/help has it.",
            ),
            (
                "Order it from my dash garden dash shop.com, please.",
                "Order it from my-garden-shop.com, please.",
            ),
            (
                "Copy them, that's design dash team at fernhill.org.",
                "Copy them, that's design-team@fernhill.org.",
            ),
            (
                "My work address is j smith at northwind.co.uk.",
                "My work address is jsmith@northwind.co.uk.",
            ),
            (
                "Write to peter dash brown at company.co. Uk",
                "Write to peter-brown@company.co.uk",
            ),
            (
                "Use Robert.green plus news at gmail.com.",
                "Use robert.green+news@gmail.com.",
            ),
            (
                "Write to info at acme.com and put press at acme.com in copy.",
                "Write to info@acme.com and put press@acme.com in copy.",
            ),
            (
                "Read docs.python.org slash three.",
                "Read docs.python.org/3.",
            ),
            (
                "It is at airbnb.com slash rooms slash four five one two.",
                "It is at airbnb.com/rooms/4512.",
            ),
            (
                "Open localhost colon 8080 slash admin.",
                "Open localhost:8080/admin.",
            ),
            (
                "The link is https colon slash slash openramble.app slash download.",
                "The link is https://openramble.app/download.",
            ),
            (
                "Paste https. Colon slash, slash ramble. Dot. Is.",
                "Paste https://ramble.is.",
            ),
            (
                "Open local host, colon 3000 slash api.",
                "Open localhost:3000/api.",
            ),
            (
                "Our blog moved to medium.com slash at waiwai.",
                "Our blog moved to medium.com/@waiwai.",
            ),
        ] {
            assert_eq!(write(input), expected, "input: {input:?}");
            assert_eq!(write(expected), expected, "idempotent: {input:?}");
        }
    }

    #[test]
    fn keeps_what_is_not_an_address_or_link() {
        for text in [
            "The best tool dash example.com",
            "We made a dash home at example.com.",
            "I bought it at amazon.com last week.",
            "Sign up at example.com and send me the link.",
            "Send it to me at example.com.",
            "Meet me at the station at five.",
            "There is a red dot on the map.",
            "Open billing.ts and fix the rounding bug.",
            "We slashed the budget by half.",
            "Look at `user at example.com` and src/app at github.com.",
            "Email the team at noon.",
            "The docs are at docs.python.org.",
        ] {
            assert_eq!(write(text), text);
        }
    }
}
