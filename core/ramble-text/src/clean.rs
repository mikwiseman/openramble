//! Cleanup that only ever deletes.
//!
//! Ported from `CleanVerbatim.swift`, which is the specification. Speech
//! carries traces typing never does: hesitations, a word said twice while the
//! next one loads, a sentence taken back out loud. This removes exactly those
//! and nothing else. It never rewords, reorders or adds a word — the difference
//! from cleanup done by a language model, which can turn "don't" into "do".
//!
//! **When in doubt, keep.** Three adversarial review rounds tried to make the
//! stage delete something real, and each attempt is a test.
//!
//! Three passes, in this order:
//!
//! 1. **Spoken corrections.** "Scratch that" takes back the sentence before it
//!    (as its own sentence or opening one) or what came before it in its
//!    sentence (at the end, or between commas). English only. Every full stop
//!    ends a sentence except a title's ("Dr. Smith", written so, before a
//!    name), so a wrong guess takes back too little, never a sentence the
//!    person meant to keep.
//! 2. **Fillers.** Hesitation words. "um", "э" and "mmm" are words too, so
//!    each goes only where it cannot be the word. "um" never goes from a take
//!    with German or Portuguese in it. In a take that reads as English it
//!    goes wherever it stands, except in "um hmm" and right after a name;
//!    after a name, and in any other take, it goes only when punctuation sets
//!    it apart on both sides. "э" and "эм", bare or before a comma, go
//!    wherever they stand unless a letter is meant: in a list of letters
//!    written with commas ("а, о, э, ы"), after a single letter and a comma,
//!    next to a letter's name ("эс", "бэ"), after "буква", or set against
//!    another letter ("пишется э, а не е"). "mmm" goes only when punctuation sets it apart
//!    on both sides, and never in a date format. Acronyms and
//!    "uh huh", "uh oh", "mm hmm" and "um hmm" are words, and "uh uh" is "no"
//!    where it stands for itself or names a sound, while inside a phrase, or "uh" three times,
//!    is a hesitation in an English take. "mm" is
//!    millimetres; in an English take it goes only where a clause opens and no
//!    unit can stand ("Mm, I agree", "Mm so for example", "But, mm, we could").
//!    The comma after a hesitation goes with it; the one before stays unless
//!    it can only be the pause: after a word that cannot end a phrase
//!    ("should, um,"), in "Thanks, um, for", or after the sentence's opening
//!    subject ("The build, uh,"). A restart around a hesitation keeps one copy
//!    ("It's a, uh, a leak"), but a word said again after a conjunction or
//!    preposition is two words ("shipped it and, um, it works"). Repeated until
//!    nothing changes.
//!
//!    **Hedges** go the same way, each only where it cannot be the word:
//!    "like", "you know" and "I mean" set apart by commas or opening a
//!    sentence with a comma; "like" between a form of "to be" and an
//!    intensifier, after "have", "or", "for" and "mean", before "if", and
//!    between a conjunction and its clause ("but like you can't"), never before
//!    a number and never where it compares ("so like I said"); "I mean" never
//!    before a correction;
//!    "kind of" and "sort of" only set apart by commas, since bare they soften
//!    what is said; a sentence-opening "Well,", "Oh," (not "Oh, no"), "So"
//!    before the speaker or the listener (bare only opening the take), and
//!    "Okay," before a clause (not "Okay, thanks"); "типа", "как бы", "в
//!    общем", "короче", "вот", "там", "знаете", "собственно" and "так сказать"
//!    only where commas set them apart ("Там, за рекой" is a place); a "да"
//!    between commas that answers nobody ("Такое правило, да, для новых"); a
//!    bare "вот" that points a second time ("вот эти вот ноты"); and "ну"
//!    between commas and bare ("Ну вот я нашёл"), but not in "Ну что,
//!    поехали?", "ну очень вкусно".
//! 3. **Stutters.** A short function word said twice in a row, from a list of
//!    words whose doubles are never grammatical ("the the", "я я", "I, I",
//!    "it's it's"), in English also "and and then" and "what what I mean" but
//!    not "use and and or", and "you you" where a clause opens but not "tell
//!    you you can"; and a restart of up to four words, with a comma between the copies or
//!    none ("we need to we need to finish"). Without a comma the first copy
//!    stops where a phrase cannot end, is three words long, or opens the
//!    sentence with a subject or a question; "again and again and again" and
//!    "you and I, and I mean this" stay.
//!
//!    **A word broken off** before it is said whole goes in an English take
//!    only where no letter's name can stand: opening a clause ("Well th that
//!    was") or right after its subject ("I th think", "you t t type"). There
//!    "th", "wh" and "qu" go before a word they begin, any other beginning
//!    when it is said twice, and "w", "s" or "y" before "we", "so" or "you"
//!    ("But w we want"). A subject said again around the broken word goes too
//!    ("you c you can", "The d the design"), and so does a pronoun before its
//!    own short form ("But it it's"). "in in in" keeps one copy, but not "on
//!    on on off". A take that speaks of letters, units or a song, or names two
//!    letters, keeps them all: "spelled with th then an e". In Russian only a
//!    beginning said twice goes ("п п потом").
//! 4. **"New paragraph"** ("Новый абзац"), set apart by punctuation, becomes a
//!    paragraph break — in prose apps only. In a terminal a newline can run a
//!    command, so verbatim apps keep the words. Last, so a hesitation after the
//!    command is already gone and cannot take the break with it.
//!
//! Protected spans and every name the person's own dictionary wrote are never
//! touched. A removal capitalizes what follows only when the removed piece
//! opened a sentence itself. Text with nothing to remove comes back exactly as it went in, and a
//! line break survives the removal of whatever followed it. A meeting
//! transcript turns spoken corrections off and keeps a turn that is nothing but
//! an interjection. The text is assumed to be NFC, as the recognizer writes it.

use std::collections::HashSet;

use crate::letters::{is_capital, is_letter, lowercase};
use crate::{cyrillic, pronoun, span};

/// Where the text is going. Prose apps get paragraph breaks; verbatim apps
/// (terminals, editors, anything unknown) never receive a newline they did not
/// ask for. Ported from `PromptMode` in `PromptMode.swift`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum PromptMode {
    #[default]
    Verbatim,
    Prose,
}

/// Hesitation in every language Parakeet speaks: none of these is a word.
const FILLERS: &[&str] = &[
    "uh", "uhh", "uhm", "umm", "erm", "hmm", "hm", "ээ", "эээ", "эмм", "äh", "ähm", "euh",
];

/// Hesitations that are also words: each goes only where it cannot be the
/// word, as the module doc spells out.
const GUARDED_FILLERS: &[&str] = &["um", "er", "э", "эм", "mmm", "ммм"];

/// Hesitations that are words in German or Portuguese ("um", the German
/// "er"): in an English take they go wherever they stand.
const ENGLISH_HESITATIONS: &[&str] = &["um", "er"];

/// Words that leave a phrase unfinished besides the pause words: "order
/// more, um, more coffee", "Это такая, ээ, такая".
const UNFINISHED_WORDS: &[&str] = &[
    "more",
    "most",
    "some",
    "any",
    "many",
    "much",
    "every",
    "few",
    "less",
    "such",
    "этот",
    "эта",
    "эти",
    "такой",
    "такая",
    "такое",
    "такие",
    "самый",
    "самая",
    "um",
    "uma",
    "un",
    "una",
    "ein",
    "eine",
    "einen",
    "der",
    "die",
    "das",
    "le",
    "la",
    "les",
    "el",
    "los",
    "las",
];

/// Russian hesitations that are also letter names ("э", "эм"): they go bare
/// too, except next to a letter or after "буква".
const LETTER_HESITATIONS: &[&str] = &["э", "эм"];
const LETTER_WORDS: &[&str] = &["буква", "букву", "буквы", "букве", "буквой"];

/// Russian words of one letter, never a letter's name: "в", "и", "я".
const ONE_LETTER_WORDS: &[&str] = &["в", "к", "с", "у", "о", "и", "а", "я"];

/// Halves of two-word interjections: "uh huh", "uh oh", "mm hmm".
const INTERJECTION_HEADS: &[&str] = &["uh", "um", "uhm", "mm", "mmm", "hm", "hmm"];
const INTERJECTION_TAILS: &[&str] = &["huh", "oh", "hmm", "hm"];

/// "Uh uh" and "nuh uh" mean no.
const NO_HEADS: &[&str] = &["uh", "nuh"];

/// Words that mark a take as German or Portuguese, where "um" is a word.
const UM_IS_A_WORD_MARKERS: &[&str] = &[
    "der", "das", "und", "ist", "nicht", "ich", "wir", "sich", "auch", "ein", "eine", "mit", "es",
    "geht", "dann", "dich", "oder", "aber", "nein", "bitte", "danke", "não", "você", "uma", "eu",
    "quero", "também", "são", "dois", "três", "quatro", "por", "favor", "obrigado", "obrigada",
    "muito", "isso", "está", "para",
];

/// Letters that only German or Portuguese write, among the languages here.
const UM_IS_A_WORD_LETTERS: &[char] = &['ä', 'ö', 'ü', 'ß', 'ã', 'õ'];

/// Words no other language the model speaks writes. One of them makes a take
/// English, where "um" is never a word. ("need" and "said" are Estonian, "want"
/// Dutch, "from" Swedish, "have" and "and" Danish, "gonna" Italian, "much"
/// Polish, and WHO meets in German, so they are not here.)
pub(crate) const ENGLISH_MARKERS: &[&str] = &[
    "the",
    "you",
    "your",
    "that",
    "this",
    "with",
    "what",
    "would",
    "should",
    "could",
    "they",
    "about",
    "think",
    "know",
    "there",
    "their",
    "it's",
    "don't",
    "i'm",
    "let's",
    "we're",
    "we've",
    "we'll",
    "i've",
    "i'll",
    "i'd",
    "you're",
    "you've",
    "they're",
    "that's",
    "there's",
    "he's",
    "she's",
    "what's",
    "can't",
    "won't",
    "didn't",
    "doesn't",
    "isn't",
    "wasn't",
    "because",
    "which",
    "when",
    "where",
    "why",
    "how",
    "our",
    "them",
    "those",
    "then",
    "than",
    "were",
    "does",
    "really",
    "very",
    "another",
    "every",
    "always",
    "already",
    "again",
    "before",
    "any",
    "anything",
    "something",
    "everything",
    "other",
    "going",
    "got",
    "she",
    "maybe",
    "probably",
    "actually",
    "yeah",
    "people",
    "different",
    "right",
    "three",
];

/// Words that cannot end a phrase, so a comma after one before a hesitation
/// can only be the pause: "should, um,", "что, э,".
const PAUSE_COMMA_WORDS: &[&str] = &[
    "a",
    "an",
    "the",
    "to",
    "of",
    "in",
    "on",
    "at",
    "for",
    "with",
    "from",
    "by",
    "into",
    "about",
    "and",
    "or",
    "but",
    "so",
    "because",
    "if",
    "when",
    "that",
    "than",
    "i",
    "we",
    "he",
    "she",
    "they",
    "my",
    "your",
    "our",
    "their",
    "its",
    "am",
    "is",
    "are",
    "was",
    "were",
    "be",
    "been",
    "do",
    "does",
    "did",
    "have",
    "has",
    "had",
    "will",
    "would",
    "shall",
    "should",
    "can",
    "could",
    "may",
    "might",
    "must",
    "not",
    "don't",
    "doesn't",
    "didn't",
    "can't",
    "won't",
    "wouldn't",
    "shouldn't",
    "couldn't",
    "isn't",
    "aren't",
    "wasn't",
    "weren't",
    "i'm",
    "i'll",
    "we're",
    "you're",
    "they're",
    "let's",
    "please",
    "just",
    "it's",
    "that's",
    "there's",
    "here's",
    "he's",
    "she's",
    "what's",
    "я",
    "мы",
    "ты",
    "вы",
    "он",
    "она",
    "оно",
    "они",
    "не",
    "ни",
    "бы",
    "в",
    "во",
    "на",
    "с",
    "со",
    "к",
    "ко",
    "у",
    "по",
    "за",
    "из",
    "от",
    "до",
    "о",
    "об",
    "при",
    "для",
    "и",
    "а",
    "но",
    "или",
    "что",
    "чтобы",
    "если",
    "когда",
    "потому",
    "как",
    "который",
    "которая",
    "которое",
    "которые",
    "можешь",
    "можете",
    "может",
    "могу",
    "буду",
    "будешь",
    "будет",
    "будем",
    "будете",
    "будут",
    "нужно",
    "нужны",
    "нужен",
    "нужна",
    "надо",
    "только",
    "должен",
    "хочу",
    "which",
    "who",
    "whom",
    "whose",
    "кроме",
    "через",
    "между",
    "без",
    "перед",
    "около",
    "вместо",
    "then",
];

/// Conjunctions and prepositions, which open a phrase of their own: the word
/// before one can close the phrase before it, so "shipped it and, um, it
/// works" says "it" twice and means both.
const JOINING_WORDS: &[&str] = &[
    "and",
    "or",
    "but",
    "so",
    "because",
    "if",
    "when",
    "that",
    "than",
    "then",
    "which",
    "who",
    "whom",
    "whose",
    "to",
    "of",
    "in",
    "on",
    "at",
    "for",
    "with",
    "from",
    "by",
    "into",
    "about",
    "и",
    "или",
    "а",
    "но",
    "что",
    "чтобы",
    "если",
    "когда",
    "потому",
    "как",
    "который",
    "которая",
    "которое",
    "которые",
    "в",
    "во",
    "на",
    "с",
    "со",
    "к",
    "ко",
    "у",
    "по",
    "за",
    "из",
    "от",
    "до",
    "о",
    "об",
    "при",
    "для",
    "кроме",
    "через",
    "между",
    "без",
    "перед",
    "около",
    "вместо",
];

/// Opening words that take an object: "Thanks for", "Спасибо за".
const THANKING_WORDS: &[&str] = &["thanks", "sorry", "спасибо", "извини"];
const THANKING_OBJECTS: &[&str] = &["for", "about", "за"];

/// Words that open a phrase the comma after it belongs to: an introductory
/// word anywhere ("Honestly, um,", "а во-вторых, э,").
const INTRO_WORDS: &[&str] = &[
    "actually",
    "honestly",
    "however",
    "unfortunately",
    "basically",
    "anyway",
    "also",
    "besides",
    "frankly",
    "кстати",
    "конечно",
    "наверное",
    "короче",
    "во-первых",
    "во-вторых",
    "в-третьих",
    "впрочем",
    "кажется",
    "честно",
    "например",
    "huh",
    "sorry",
];

/// Introductory phrases of two or three words: "в общем", "of course".
const INTRO_PHRASES: &[&str] = &[
    "в общем",
    "в итоге",
    "в целом",
    "в принципе",
    "по сути",
    "честно говоря",
    "на самом деле",
    "может быть",
    "к сожалению",
    "к счастью",
    "скорее всего",
    "кстати говоря",
    "of course",
    "for example",
    "by the way",
    "in fact",
    "to be honest",
];

/// First-person verbs that introduce a thought, so the comma after one
/// opening a sentence is grammar: "Думаю, э, это сработает".
const THINKING_VERBS: &[&str] = &[
    "думаю",
    "полагаю",
    "считаю",
    "понимаю",
    "повторяю",
    "признаю",
    "знаю",
    "слушаю",
];

/// First words of a sentence-opening phrase whose comma is grammar: a
/// greeting ("Hi team,") or a leading clause or phrase ("If the linter
/// complains,", "In the meantime,").
const GREETINGS: &[&str] = &[
    "hi",
    "hey",
    "hello",
    "dear",
    "good",
    "привет",
    "здравствуйте",
    "доброе",
    "добрый",
];
const LEADING_PHRASE_WORDS: &[&str] = &[
    "if",
    "when",
    "once",
    "after",
    "before",
    "while",
    "since",
    "until",
    "unless",
    "although",
    "because",
    "by",
    "in",
    "for",
    "on",
    "at",
    "during",
    "если",
    "когда",
    "после",
    "пока",
    "хотя",
];

/// Words after a hesitation that open a new clause, so the comma before
/// stays: "works, um, but", "функцию, э, которая".
const CLAUSE_WORDS: &[&str] = &[
    "but",
    "so",
    "yet",
    "not",
    "which",
    "who",
    "а",
    "но",
    "чтобы",
    "потому",
    "который",
    "которая",
    "которое",
    "которые",
    "чем",
    "что",
    "не",
    "если",
    "когда",
    "хотя",
    "sonst",
    "aber",
    "weil",
    "dass",
    "denn",
    "i'll",
    "i'm",
    "i've",
    "i'd",
    "it's",
    "that's",
    "there's",
    "we'll",
    "we're",
    "let's",
    "you'll",
    "they're",
    "he's",
    "she's",
    "we'd",
    "you'd",
    "they'd",
    "we've",
    "you've",
    "they've",
];

/// "and"/"и" followed by a new subject opens a clause: "email, um, and I".
const AND_WORDS: &[&str] = &["and", "or", "и", "или"];
const SUBJECT_WORDS: &[&str] = &[
    "i", "we", "you", "he", "she", "they", "it", "the", "this", "that", "there", "my", "our",
    "your", "their", "я", "мы", "ты", "вы", "он", "она", "оно", "они", "это", "этот", "эта", "там",
    "тут",
];

/// Subject words that also open a noun phrase: a clause only with its verb
/// ("and the docs are live", not "and the tire pressure").
const NOUN_PHRASE_OPENERS: &[&str] = &["the", "this", "that", "my", "our", "your", "their"];
const CLAUSE_VERBS: &[&str] = &[
    "is", "are", "was", "were", "has", "have", "had", "will", "would", "can", "could", "should",
    "isn't", "aren't", "wasn't", "weren't", "won't", "can't", "don't", "doesn't", "didn't",
];

/// Words said twice for weight, even across a hesitation: "very, um, very".
const WEIGHT_WORDS: &[&str] = &[
    "very",
    "really",
    "yes",
    "yeah",
    "no",
    "okay",
    "ok",
    "bye",
    "да",
    "нет",
    "очень",
    "ага",
    "ладно",
];

/// Object pronouns never start a list: "у нас, э, демо".
const OBJECT_PRONOUNS: &[&str] = &[
    "me", "us", "him", "them", "нас", "вас", "нам", "вам", "мне", "тебе", "ему", "ей", "им",
];

/// Verbs that follow a sentence's subject: "Sentry, uh, is down" is no
/// vocative.
const SUBJECT_VERBS: &[&str] = &[
    "is", "was", "has", "isn't", "wasn't", "hasn't", "keeps", "seems", "looks",
];
const SUBJECT_DETERMINERS: &[&str] = &[
    "the", "a", "an", "my", "your", "his", "her", "our", "their", "its", "this", "that", "these",
    "those", "мой", "моя", "моё", "мои", "наш", "наша", "наше", "наши", "твой", "твоя", "ваш",
    "ваша", "этот", "эта", "эти",
];

/// Date-format tokens: "dd, mmm, yyyy" is not a hesitation.
const DATE_TOKENS: &[&str] = &["d", "dd", "m", "mm", "y", "yy", "yyyy", "hh", "ss"];

/// Words after which "scratch that" or Russian corrections are quoted, not said: "If I say, scratch that".
pub(crate) const SPEECH_VERBS: &[&str] = &[
    "say",
    "says",
    "said",
    "saying",
    "type",
    "types",
    "typed",
    "typing",
    "скажу",
    "сказал",
    "сказала",
    "говорю",
    "говоришь",
    "напишу",
];

/// Hesitations that also end a sentence or a take: "…for you, um."
const ENDING_HESITATIONS: &[&str] = &["um", "er", "э", "эм", "ммм"];

/// Short function words whose doubles are never grammatical. "i" counts only
/// as the capital pronoun.
const STUTTER_WORDS: &[&str] = &[
    "i", "the", "we", "he", "she", "they", "our", "your", "but", "of", "with", "я", "мы", "ты",
    "вы", "он", "она", "оно", "они", "и", "но", "в", "на", "с", "к", "у", "по", "за", "из", "от",
    "до",
];

/// A subject with its shortened verb: said twice it is always a stutter, with
/// a comma or without ("it's it's fine", "I'm, I'm not sure").
const SHORTENED_SUBJECTS: &[&str] = &[
    "i'm", "it's", "that's", "they're", "we're", "you're", "he's", "she's", "there's", "i've",
    "we've", "you've", "they've", "i'll", "we'll", "you'll", "they'll", "he'll", "she'll", "it'll",
    "i'd", "we'd", "you'd", "they'd", "he'd", "she'd",
];

/// Doubles that are stutters only when the second copy runs on into the
/// sentence ("это это известный", not "Это это?"), and the first seven only in
/// English ("Il y a a priori", Polish "to to" are grammar).
const RUN_ON_STUTTER_WORDS: &[&str] = &[
    "to", "a", "an", "if", "just", "because", "like", "this", "этот", "эта", "эти", "это",
];
const ENGLISH_STUTTER_WORDS: &[&str] = &["to", "a", "an", "if", "just", "because", "like"];

/// English words whose double, running on into the sentence, was a slip every
/// time in twenty hand-marked meetings ("and and then", "what what I mean").
/// Not here, because their doubles are also grammar or meant: "that that",
/// "is is", "log in in the morning", "very very", "for for", "not not".
const ENGLISH_RUN_ON_STUTTER_WORDS: &[&str] = &[
    "and", "or", "what", "how", "then", "about", "which", "some", "my", "than", "why", "would",
    "from", "as", "through", "any", "let's",
];

/// The ones that are also words of code: "use and and or".
const CODE_WORDS: &[&str] = &["and", "or", "then", "from", "as", "any"];

/// "you you" and "it it" are grammar after a verb ("I'll tell you you can",
/// "when I saw it it was late"), so they go only where a clause opens.
const CLAUSE_OPENING_STUTTER_WORDS: &[&str] = &["you", "it"];

/// Russian letter names: "эс эм эс" is spelled, not hesitated.
const LETTER_NAMES: &[&str] = &[
    "эс", "эн", "эр", "эль", "эл", "эф", "ка", "тэ", "пэ", "бэ", "вэ", "гэ", "дэ", "зэ", "цэ",
    "ха", "ша",
];

/// Doubles with a comma between them that are still stutters: "the, the".
const COMMA_STUTTER_WORDS: &[&str] = &[
    "the", "our", "your", "every", "в", "на", "с", "к", "у", "по", "за", "из", "от", "до",
];

/// Pronouns that stutter with a comma when they open a sentence: "I, I think".
const OPENING_COMMA_STUTTER_WORDS: &[&str] = &["i", "we", "я", "мы"];

/// Hedges: words said while the next thought loads, as consecutive words,
/// longest first. Each is also a word someone means ("I like it", "a kind of
/// bird", "so far"), so each goes only where the module doc says it cannot be
/// meant.
const HEDGES: &[&[&str]] = &[
    &["you", "know"],
    &["i", "mean"],
    &["kind", "of"],
    &["sort", "of"],
    &["okay", "so"],
    &["ok", "so"],
    &["как", "бы"],
    &["в", "общем"],
    &["так", "сказать"],
    &["скажем", "так"],
    &["like"],
    &["kinda"],
    &["sorta"],
    &["so"],
    &["okay"],
    &["ok"],
    &["well"],
    &["oh"],
    &["ну"],
    &["типа"],
    &["короче"],
    &["вот"],
    &["да"],
    &["там"],
    &["знаете"],
    &["собственно"],
];

/// Hedges that go when they open a sentence and a comma closes them: "So, I
/// need you to", "Короче, сервер упал".
const OPENING_HEDGES: &[&str] = &[
    "like",
    "you know",
    "i mean",
    "so",
    "well",
    "oh",
    "okay so",
    "ok so",
    "ну",
    "типа",
    "короче",
    "как бы",
    "в общем",
    "вот",
    "собственно",
];

/// A bare "ну" means something before these ("Ну что, поехали?", "ну очень
/// вкусно", "ну же, иди"), before these after "и" ("ну и что") and after these
/// ("а ну иди сюда", "да ну его").
const NU_MEANT_BEFORE: &[&str] = &[
    "что",
    "чо",
    "чё",
    "че",
    "чего",
    "как",
    "кто",
    "где",
    "когда",
    "почему",
    "зачем",
    "да",
    "нет",
    "не",
    "очень",
    "просто",
    "прям",
    "прямо",
    "же",
    "ка",
    "его",
    "ее",
    "их",
    "тебя",
    "вас",
    "нафиг",
    "пожалуйста",
];
const NU_I_MEANT_BEFORE: &[&str] = &[
    "ну",
    "что",
    "как",
    "ладно",
    "пусть",
    "дела",
    "точка",
    "все",
    "всё",
];
const NU_MEANT_AFTER: &[&str] = &["а", "да", "ой", "ай"];

/// A bare "вот" after one of these points a second time and goes: "вот эти вот
/// ноты", "здесь вот есть калькулятор". Not before what it introduces itself:
/// "это вот так", "это вот этот дом".
const VOT_ONLY_FILLS_AFTER: &[&str] = &[
    "здесь",
    "тут",
    "там",
    "это",
    "этот",
    "эта",
    "эту",
    "эти",
    "этих",
    "этой",
    "этого",
    "этим",
    "этом",
    "такой",
    "такая",
    "такие",
    "таких",
    "такую",
    "такого",
    "такое",
    "я",
    "мы",
];
const VOT_MEANT_BEFORE: &[&str] = &[
    "так",
    "такой",
    "такая",
    "такие",
    "таких",
    "такую",
    "такого",
    "такое",
    "это",
    "этот",
    "эта",
    "эту",
    "эти",
    "этих",
    "этой",
    "этого",
    "этим",
    "этом",
    "тот",
    "та",
    "то",
    "те",
    "что",
    "как",
    "и",
    "уже",
    "только",
];

/// Before these a "там" between commas is a place: "Там, за рекой".
const THERE_BEFORE: &[&str] = &[
    "в",
    "во",
    "на",
    "за",
    "у",
    "под",
    "над",
    "где",
    "куда",
    "около",
    "возле",
    "внизу",
    "наверху",
];

/// Beside these a "да" between commas is an answer: "Да, да, иду", "я бы, но,
/// да, конечно".
const DA_ANSWERS_BESIDE: &[&str] = &[
    "да",
    "нет",
    "ага",
    "ну",
    "что",
    "и",
    "но",
    "а",
    "конечно",
    "не",
    "согласен",
    "согласна",
];

/// Hedges that go when commas set them apart inside a sentence: "it was, like,
/// slow", "Это, типа, медленно". "kind of" goes only so: bare, as in "I'm kind
/// of nervous", it softens what is said and is meant.
const COMMA_HEDGES: &[&str] = &[
    "like",
    "you know",
    "i mean",
    "kind of",
    "sort of",
    "kinda",
    "sorta",
    "ну",
    "типа",
    "короче",
    "как бы",
    "в общем",
    "вот",
    "знаете",
    "собственно",
    "так сказать",
    "скажем так",
];

/// Forms of "to be": a bare "like" between one and an intensifier is a hedge
/// ("it was like really slow"); after anything else, or before anything else,
/// "like" can be the word.
const BE_VERBS: &[&str] = &[
    "is", "was", "are", "were", "am", "be", "been", "it's", "that's", "he's", "she's", "they're",
    "we're", "i'm", "you're", "there's",
];
const INTENSIFIERS: &[&str] = &[
    "really",
    "super",
    "totally",
    "literally",
    "very",
    "so",
    "actually",
    "basically",
    "completely",
    "extremely",
    "pretty",
    "just",
    "kinda",
];

/// Numbers: "like" before one is "about" ("like, 10 minutes"), so it stays.
/// "It takes 10 minutes" would be a fact where the speaker gave a guess.
const NUMBER_WORDS: &[&str] = &[
    "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
    "twelve", "fifteen", "twenty", "thirty", "forty", "fifty", "hundred", "thousand", "million",
    "dozen", "couple", "few", "half",
];

/// More words that tell how much or how long, asked only after "like": "for
/// like a week", "or like sixteen people".
const LIKE_AMOUNTS: &[&str] = &[
    "thirteen",
    "fourteen",
    "sixteen",
    "seventeen",
    "eighteen",
    "nineteen",
    "sixty",
    "seventy",
    "eighty",
    "ninety",
    "billion",
    "second",
    "seconds",
    "minute",
    "minutes",
    "hour",
    "hours",
    "day",
    "days",
    "week",
    "weeks",
    "month",
    "months",
    "year",
    "years",
    "decade",
    "decades",
    "mile",
    "miles",
    "meter",
    "meters",
    "metre",
    "metres",
    "kilometer",
    "kilometers",
    "kilometre",
    "kilometres",
    "quarter",
    "third",
];

/// Words that need something after them, so "like" there is a filler: "we have
/// like a button", "or like a shop".
const LIKE_AFTER: &[&str] = &["have", "has", "had", "having", "got", "or", "for", "mean"];

/// Words before "like if" that make it a comparison or a wish: "it's like if
/// you", "I'd like if". After anything else "like" only leads into the case.
const LIKE_IF_MEANT_AFTER: &[&str] = &[
    "look",
    "looks",
    "looked",
    "looking",
    "sound",
    "sounds",
    "sounded",
    "feel",
    "feels",
    "felt",
    "feeling",
    "seem",
    "seems",
    "seemed",
    "something",
    "nothing",
    "anything",
    "is",
    "was",
    "are",
    "were",
    "be",
    "been",
    "it's",
    "that's",
    "i",
    "we",
    "you",
    "they",
    "he",
    "she",
    "who",
    "people",
    "would",
    "wouldn't",
    "i'd",
    "we'd",
    "you'd",
    "they'd",
    "he'd",
    "she'd",
    "to",
    "don't",
    "didn't",
    "doesn't",
    "do",
    "did",
    "does",
    "just",
    "not",
    "more",
    "much",
    "bit",
    "exactly",
    "act",
    "acts",
    "really",
    "might",
    "may",
    "will",
    "things",
    "thing",
    "stuff",
    "cases",
    "case",
];

/// The ones no other language writes, so a short take needs no other sign that
/// it is English. Norwegian says "for like" and "og like".
const LIKE_ENGLISH_BEFORE: &[&str] = &["have", "has", "had", "having", "got", "because", "where"];

/// Conjunctions after which "like" is a filler when a clause starts: "but like
/// it crashes". Not before a thing: "and like magic", "but like the last one".
const LIKE_AFTER_CONJUNCTION: &[&str] = &[
    "and", "but", "so", "because", "cause", "'cause", "if", "when", "where",
];
const LIKE_CLAUSES: &[&str] = &[
    "i", "we", "you", "they", "he", "she", "i'm", "we're", "you're", "they're", "he's", "she's",
    "it's", "that's", "there's", "i'll", "we'll", "you'll", "i've", "we've", "you've", "i'd",
    "we'd", "you'd", "if", "maybe", "what", "how",
];

/// Words after a "like" that is meant: "or like this", "have like minds", "or
/// like new", "but like most people".
const LIKE_MEANT_BEFORE: &[&str] = &[
    "this",
    "that",
    "these",
    "those",
    "it",
    "him",
    "her",
    "them",
    "me",
    "us",
    "you",
    "to",
    "said",
    "minded",
    "minds",
    "new",
    "terms",
    "most",
    "many",
    "all",
    "any",
    "every",
    "everyone",
    "everybody",
    "other",
    "others",
    "before",
    "always",
    "crazy",
    "hell",
    "uh",
    "um",
    "and",
    "or",
    "but",
];

/// Words that show "like" points back to what was said or done: "so like I
/// said", "but like we discussed".
const LIKE_SAYING: &[&str] = &[
    "said",
    "say",
    "says",
    "mentioned",
    "told",
    "explained",
    "discussed",
    "described",
    "wrote",
    "agreed",
    "talked",
    "planned",
    "promised",
    "expected",
    "did",
    "do",
    "does",
    "always",
    "used",
];

/// A subject or a determiner that opens a clause: what a hedge before it only
/// leads into ("Okay, the migration ran", "I mean we could").
const CLAUSE_OPENERS: &[&str] = &[
    "i",
    "we",
    "you",
    "they",
    "he",
    "she",
    "it",
    "the",
    "this",
    "there",
    "my",
    "our",
    "your",
    "their",
    "let's",
    "i'm",
    "we're",
    "you're",
    "they're",
    "it's",
    "there's",
    "i'll",
    "we'll",
    "i've",
    "we've",
    "i'd",
    "we'd",
    "basically",
    "if",
    "when",
];

/// What "So" runs into when it only opens the sentence: the speaker or the
/// listener, or a question to them ("So I need you to", "So, can you"). "So
/// it is likely that" draws a conclusion, and "So far", "So that", "So do I"
/// are words.
const SO_FOLLOWERS: &[&str] = &[
    "i",
    "we",
    "you",
    "i'm",
    "we're",
    "you're",
    "i'll",
    "we'll",
    "you'll",
    "i've",
    "we've",
    "you've",
    "i'd",
    "we'd",
    "you'd",
    "let's",
    "basically",
    "what",
    "how",
    "can",
    "could",
    "would",
];

/// What "Okay," runs into when it only opens the sentence: a clause opener or
/// a question ("Okay, the migration ran", "Okay, can you"). Before anything
/// else it can be the answer: "Okay, thanks", "Okay, sounds good".
const OKAY_QUESTIONS: &[&str] = &[
    "what", "how", "why", "can", "could", "would", "now", "do", "does", "did", "is", "are",
];

fn okay_follows(word: &str) -> bool {
    CLAUSE_OPENERS.contains(&word) || OKAY_QUESTIONS.contains(&word)
}

/// Words after "Oh," or "Ну," that make it part of what is said: "Oh, no",
/// "Ну, конечно".
const INTERJECTION_PHRASES: &[&str] = &[
    "no",
    "my",
    "dear",
    "well",
    "man",
    "boy",
    "god",
    "gosh",
    "конечно",
    "да",
    "нет",
    "ладно",
    "вот",
    "что",
    "и",
    "хорошо",
    "давай",
    "естественно",
    "разумеется",
    "ничего",
];

/// A subject that opens a clause after "I mean,": "I like it, I mean, we'd need
/// legal". A correction names a thing instead: "the red one, I mean, the blue
/// one".
const CLAUSE_SUBJECTS: &[&str] = &[
    "i", "we", "you", "they", "he", "she", "it", "i'm", "we're", "you're", "they're", "he's",
    "she's", "it's", "that's", "there's", "i'll", "we'll", "i'd", "we'd", "i've", "we've",
];

/// Words a sentence-opening restart without a pause starts with: "Can you can
/// you", "Мы решили мы решили".
const RESTART_OPENERS: &[&str] = &[
    "i",
    "we",
    "you",
    "they",
    "he",
    "she",
    "it",
    "can",
    "could",
    "would",
    "will",
    "is",
    "are",
    "do",
    "does",
    "did",
    "should",
    "what",
    "where",
    "how",
    "why",
    "when",
    "who",
    "я",
    "мы",
    "ты",
    "вы",
    "он",
    "она",
    "они",
    "надо",
    "нужно",
    "можно",
];

/// Subject pronouns said twice across a comma mid-sentence: "I think we, we
/// should". Not after "and" ("you and I, I think" is two words).
const RESTART_PRONOUNS: &[&str] = &["i", "we", "they", "he", "she"];

/// Hesitations that can stand between the "uh"s of one long pause.
const HESITATION_SOUNDS: &[&str] = &["uh", "uhh", "uhm", "um", "umm", "er", "erm"];

/// Words that open a clause, so the word after one is its subject and never a
/// letter, a unit or an object: "but w we want", "so, mm, I think".
const CLAUSE_LEADS: &[&str] = &["so", "but", "because", "well", "yeah", "okay", "ok", "oh"];

/// What "Mm" runs into without a comma when it is a hum, not a unit.
const HUM_FOLLOWERS: &[&str] = &["so", "i", "we", "yeah", "well", "okay"];

/// Units and joining words that make "mm" millimetres: "Mm, cm and inches".
const UNIT_NEIGHBORS: &[&str] = &[
    "cm",
    "km",
    "m",
    "nm",
    "inch",
    "inches",
    "meters",
    "metres",
    "centimeters",
    "centimetres",
    "points",
    "pixels",
    "px",
    "month",
    "months",
    "and",
    "or",
    "not",
    "but",
];

/// Words anywhere in a take that make "mm" a unit or a date in all of it:
/// "What unit is that? Mm, I guess."
const UNIT_TALK: &[&str] = &[
    "cm",
    "km",
    "nm",
    "inch",
    "inches",
    "millimeter",
    "millimeters",
    "millimetre",
    "millimetres",
    "unit",
    "units",
    "dd",
    "hh",
    "yyyy",
    "lowercase",
    "uppercase",
];

/// Words anywhere in a take that make a short piece in it meant: letters
/// and their sounds, keys, units, code and songs.
const LETTER_TALK: &[&str] = &[
    "letter",
    "letters",
    "spell",
    "spells",
    "spelled",
    "spelling",
    "spelt",
    "initials",
    "alphabet",
    "vowel",
    "vowels",
    "consonant",
    "consonants",
    "digraph",
    "digraphs",
    "phoneme",
    "phonemes",
    "syllable",
    "syllables",
    "sound",
    "pronounce",
    "pronounced",
    "pronunciation",
    "abbreviation",
    "abbreviated",
    "prefix",
    "suffix",
    "word",
    "words",
    "keyword",
    "keywords",
    "stand",
    "stands",
    "double",
    "triple",
    "uppercase",
    "lowercase",
    "press",
    "key",
    "keys",
    "tag",
    "tags",
    "td",
    "tr",
    "html",
    "flag",
    "flags",
    "plate",
    "size",
    "sizes",
    "unit",
    "units",
    "kwh",
    "watt",
    "watts",
    "joules",
    "axis",
    "formula",
    "song",
    "songs",
    "sing",
    "sings",
    "sang",
    "lyrics",
];

/// Words that a numeral follows, so "i i" can be two: "part i i".
const NUMBERED: &[&str] = &[
    "war", "part", "chapter", "section", "phase", "stage", "type", "class", "volume", "act",
    "scene", "level", "step", "title", "article", "book", "option", "group", "category", "grade",
];

/// Words that name what is heard, right before a hesitation: "the word uh uh".
const SOUND_TALK: &[&str] = &[
    "word",
    "sound",
    "sounds",
    "letter",
    "letters",
    "syllable",
    "syllables",
    "spelled",
    "spelt",
    "pronounced",
    "sing",
    "sings",
    "sang",
    "grunt",
    "grunts",
];

/// Beginnings that are no word, no letter's name and no common
/// abbreviation: one is enough. The rest ("pr", "st", "tr") can each be one.
const BROKEN_BEGINNINGS: &[&str] = &["th", "wh", "qu"];

/// Letters whose doubles stand for nothing in common use. "cc", "BB",
/// "dd", "GG", "JJ", "NN", "pp", "RR", "xx" do, so "I c c customers" stays.
const DOUBLED_LETTERS: &[&str] = &["s", "w", "t", "f", "h", "l", "m"];

/// Whether `word` said twice is a word that broke off: one of those letters, or
/// how an English word starts ("pr", "st", "wr"). "ls", "cp" and "js" are
/// commands and files, and "sh sh" asks for quiet.
fn is_said_twice(word: &str) -> bool {
    if word.len() == 1 {
        return DOUBLED_LETTERS.contains(&word);
    }
    is_beginning(word, ENGLISH_CONSONANTS)
        && word != "sh"
        && (word.starts_with('s') || word.ends_with(['h', 'l', 'n', 'r', 'w']))
}

/// One letter before a word it begins, where a clause opens. No letter
/// stands before these words there: "But w we want", "S so what".
const LETTER_BEGINNINGS: &[(&str, &[&str])] = &[
    ("w", &["we", "what", "well", "why"]),
    ("s", &["so"]),
    ("y", &["you", "yeah"]),
];

/// Words a clause starts with, so what broke off before one was no
/// abbreviation: "Well th that was", but "The t t team" and "S s section".
/// Not "then", "when" and "which", which go on from a letter or a unit:
/// "So th then an e", "So wh which is energy".
const CLAUSE_STARTERS: &[&str] = &[
    "that", "the", "there", "they", "this", "these", "those", "think", "thanks", "what", "where",
    "who", "why", "we", "well", "so", "she", "some", "should", "let", "maybe", "my", "he", "how",
    "here", "for", "from", "first", "probably", "please",
];

/// Verbs a clause can follow and a letter hardly: "I know wh what you want".
const KNOWING_VERBS: &[&str] = &["know", "knew", "think", "thought"];

/// Words before "you" or "it" that make it the subject and not an object:
/// "Then you t t type", but not "call it th that".
const SUBJECT_LEADS: &[&str] = &[
    "and", "then", "if", "when", "while", "that", "what", "how", "where", "why", "know", "think",
];

/// Words said again after the next one broke off: "you c you can", "The
/// d the design".
const RESTART_WORDS: &[&str] = &[
    "i", "we", "you", "they", "he", "she", "it", "the", "my", "your", "our", "their", "if", "how",
    "what", "when", "where", "why",
];

/// Letters that name a thing more often than they begin a word: axes,
/// "the k the key".
const NAMED_LETTERS: &[&str] = &["k", "q", "v", "x", "y", "z"];

/// Subject pronouns, which restart as their short form: "I I'm", "it it's".
const SUBJECT_PRONOUNS: &[&str] = &["i", "we", "you", "they", "he", "she", "it"];

/// Small words that can be doubled for a reason ("log in in Safari", "search
/// for for loops") but never said three times.
const THRICE_WORDS: &[&str] = &["in", "on", "at", "for", "as", "if", "and", "or"];

/// What follows a small word that is named or counted, not begun again:
/// "on on on off", "and and and or", "for for for in that file".
const COUNTED_FOLLOWERS: &[&str] = &[
    "off", "out", "in", "on", "at", "by", "and", "or", "not", "else", "then", "is", "are",
];

/// Russian letters that are no word and no unit, so two of them before a word
/// they begin are its beginning: "п п потом".
const RUSSIAN_BEGINNINGS: &[&str] = &["д", "л", "н", "п", "р", "т", "ф", "х", "ц", "ч", "ш", "щ"];

/// Words a clause goes on from in Russian, so two letters after one are no
/// name: "Это п п потом", but "две н н нужны" and "нажми ф ф".
const RUSSIAN_LEADS: &[&str] = &[
    "я",
    "мы",
    "ты",
    "вы",
    "он",
    "она",
    "оно",
    "они",
    "это",
    "и",
    "а",
    "но",
    "ну",
    "да",
    "что",
    "как",
    "если",
    "когда",
    "вот",
];

const ENGLISH_CONSONANTS: &str = "bcdfghjklmnpqrstvwxz";
const RUSSIAN_CONSONANTS: &str = "бвгджзйклмнпрстфхцчшщъь";

/// Spoken corrections, as consecutive words, in English and Russian.
const CORRECTIONS: &[&[&str]] = &[
    &["scratch", "that"],
    &["отмени", "последнее"],
    &["удали", "последнее"],
    &["сотри", "последнее"],
    &["забудь", "это"],
];

/// Words people lead a correction with: "Sorry, scratch that" or "Ой, отмени последнее".
/// "no" / "нет" counts too, except right after a question, where it is the answer being corrected.
const CORRECTION_LEAD_INS: &[&str] = &[
    "ah",
    "oh",
    "okay",
    "ok",
    "so",
    "well",
    "sorry",
    "no",
    "actually",
    "wait",
    "oops",
    "ой",
    "нет",
    "сорри",
    "прости",
    "извини",
    "подожди",
    "стоп",
    "ладно",
];

/// Spoken paragraph breaks, as consecutive words.
const PARAGRAPH_COMMANDS: &[&[&str]] = &[&["new", "paragraph"], &["новый", "абзац"]];

/// Titles whose full stop does not end a sentence, written exactly so: "MR."
/// is a merge request and "ms." milliseconds.
const TITLES: &[&str] = &["Dr", "Mr", "Mrs", "Ms", "Prof"];

/// Words before a title that make it a noun ending its sentence: "the Mrs."
const DETERMINERS: &[&str] = &["the", "a", "an", "my", "your", "his", "her", "our", "their"];

/// Capitalized words after a title that are no name: "Dr. The house".
const NOT_NAMES: &[&str] = &[
    "the", "a", "an", "this", "that", "these", "those", "it", "he", "she", "we", "they", "i",
    "you", "his", "her", "its", "our", "their", "my", "your", "there", "here", "then",
];

pub(crate) const TRAILING_PUNCTUATION: &[char] = &[',', '.', ';', ':', '!', '?', '…'];
pub(crate) const SENTENCE_ENDING: &[char] = &['.', '!', '?', '…'];
pub(crate) const CLOSERS: &[char] = &['"', '\'', '”', '’', '»', ')', ']'];

/// A Russian past-tense verb: "сделал", "упала", "ушли".
fn is_russian_past_tense(word: &str) -> bool {
    word.chars().count() >= 3
        && word.chars().all(|c| ('а'..='я').contains(&c) || c == 'ё')
        && ["л", "ла", "ло", "ли"]
            .iter()
            .any(|ending| word.ends_with(ending))
}

/// A Russian infinitive: "купить", "найти" — a verb, no vocative.
fn is_russian_infinitive(word: &str) -> bool {
    word.chars().count() >= 4
        && word.chars().all(|c| ('а'..='я').contains(&c) || c == 'ё')
        && ["ть", "ти", "чь"]
            .iter()
            .any(|ending| word.ends_with(ending))
}

/// A word up to its apostrophe: "we" of "we'll".
fn stem(word: &str) -> &str {
    word.split(['\'', '’']).next().unwrap_or(word)
}

/// One to three consonants: what is left of a word that broke off at its start.
fn is_beginning(word: &str, consonants: &str) -> bool {
    (1..=3).contains(&word.chars().count()) && word.chars().all(|c| consonants.contains(c))
}

/// The words of `tokens`, joined by single spaces.
fn joined(tokens: &[Token]) -> String {
    tokens.iter().map(Token::word).collect::<Vec<_>>().join(" ")
}

/// Line breaks as Swift's `Character.isNewline` sees them.
fn has_line_break(text: &str) -> bool {
    text.contains([
        '\n', '\r', '\u{0B}', '\u{0C}', '\u{85}', '\u{2028}', '\u{2029}',
    ])
}

/// Remove hesitations, stutters and — when `spoken_corrections` — spoken
/// corrections. Words in `protected_words` (lowercased) are never touched.
pub fn clean(
    text: &str,
    spoken_corrections: bool,
    protected_words: &HashSet<String>,
    mode: PromptMode,
) -> String {
    let mut tokens = Tokens::new(text, protected_words);
    if tokens.items.is_empty() {
        return text.to_string();
    }

    let corrected = spoken_corrections && tokens.remove_corrections();
    let mut unfilled = false;
    let mut unstuttered = false;
    // Fillers and stutters until neither changes: removing one can expose the
    // other ("The The um,"). Each pass removes at least one token, so the token
    // count bounds it.
    for _ in 0..=tokens.items.len() {
        let filled = tokens.remove_fillers() | tokens.remove_hedges();
        let stuttered = tokens.remove_broken_off()
            | tokens.collapse_comma_restarts()
            | tokens.collapse_stutters();
        unfilled |= filled;
        unstuttered |= stuttered;
        if !(filled || stuttered) {
            break;
        }
    }
    // A take of nothing but hesitation is nothing: "Uh, um."
    let um_is_a_word = tokens.um_is_a_word();
    let reads_as_english = tokens.reads_as_english();
    if spoken_corrections
        && !tokens.items.is_empty()
        && (0..tokens.items.len())
            .all(|index| tokens.is_filler(index, um_is_a_word, reads_as_english))
    {
        tokens.items.clear();
        unfilled = true;
    }
    let broken = mode == PromptMode::Prose && tokens.apply_paragraph_commands();
    if !(corrected || unfilled || unstuttered || broken) {
        return text.to_string();
    }
    if !spoken_corrections && tokens.items.is_empty() {
        return text.to_string();
    }
    tokens.rendered()
}

/// Every word a dictionary entry writes with a capital, lowercased: a name
/// ("The The", "Hmm Labs") is never a filler or a stutter. Lowercase
/// connecting words ("commit в") are not names.
/// A function word counts only when the name doubles it ("The The"), so "The
/// Verge" does not stop "the the" from collapsing everywhere else.
pub fn protected_words<'a>(written: impl IntoIterator<Item = &'a str>) -> HashSet<String> {
    written
        .into_iter()
        .flat_map(|phrase| {
            let words: Vec<&str> = phrase.split_whitespace().collect();
            let lower: Vec<String> = words.iter().map(|word| lowercase(word)).collect();
            (0..words.len())
                .filter(|&offset| words[offset].chars().any(char::is_uppercase))
                .filter(|&offset| {
                    let doubled = (offset > 0 && lower[offset - 1] == lower[offset])
                        || (offset + 1 < words.len() && lower[offset + 1] == lower[offset]);
                    let joins = offset > 0
                        && offset + 1 < words.len()
                        && JOINING_WORDS.contains(&lower[offset].as_str());
                    !(STUTTER_WORDS.contains(&lower[offset].as_str()) || joins) || doubled
                })
                .map(|offset| lower[offset].clone())
                .collect::<Vec<_>>()
        })
        .collect()
}

/// Whether an "i" after `word` is a numeral or a letter, not the speaker.
fn names_a_letter(word: &str) -> bool {
    NUMBERED.contains(&word) || pronoun::NAMING_WORDS.contains(&word)
}

/// Whether every word of `text` is a hesitation, counting the ones that are
/// also words ("Um.", "Э."), which cleanup keeps when they stand alone.
pub fn is_only_hesitation(text: &str) -> bool {
    let protected = HashSet::new();
    let tokens = Tokens::new(text, &protected);
    !tokens.items.is_empty()
        && (0..tokens.items.len()).all(|index| tokens.is_any_filler_word(index))
}

/// One word, or one protected span, with the whitespace in front of it.
#[derive(Debug, Clone)]
struct Token {
    separator: String,
    text: String,
    protected: bool,
}

impl Token {
    /// The word without its closing punctuation, lowercased.
    fn word(&self) -> String {
        lowercase(
            self.text
                .trim_end_matches(|c: char| TRAILING_PUNCTUATION.contains(&c)),
        )
    }

    /// The closing punctuation alone.
    fn punctuation(&self) -> &str {
        let stem = self
            .text
            .trim_end_matches(|c: char| TRAILING_PUNCTUATION.contains(&c));
        &self.text[stem.len()..]
    }

    fn ends_with_comma(&self) -> bool {
        self.text.ends_with(',')
    }

    /// An acronym: two or more letters, all capitals.
    fn is_shouting(&self) -> bool {
        let mut letters = 0;
        for letter in self.text.chars().filter(|&c| is_letter(c)) {
            if !is_capital(letter) {
                return false;
            }
            letters += 1;
        }
        letters >= 2
    }

    /// The text without closing quotes and brackets.
    fn unquoted(&self) -> &str {
        self.text.trim_end_matches(|c: char| CLOSERS.contains(&c))
    }

    /// A full stop, question mark, exclamation or ellipsis closes this token,
    /// possibly inside a closing quote or bracket.
    fn ends_with_sentence_punctuation(&self) -> bool {
        self.unquoted()
            .chars()
            .last()
            .is_some_and(|c| SENTENCE_ENDING.contains(&c))
    }

    /// A title with the comma a hesitation left after it: "Mr.,".
    fn is_title_before_comma(&self) -> bool {
        self.text
            .strip_suffix(',')
            .and_then(|text| text.strip_suffix('.'))
            .is_some_and(|stem| TITLES.contains(&stem))
    }

    /// A title as written, full stop and all: "Dr.", "Mrs."
    fn is_title(&self) -> bool {
        self.unquoted()
            .strip_suffix('.')
            .is_some_and(|stem| TITLES.contains(&stem))
    }

    fn starts_uppercase(&self) -> bool {
        self.text.chars().next().is_some_and(is_capital)
    }

    /// Starts with a lowercase letter: what a removal before it did not open
    /// as a sentence ("e.g. uh, empty").
    fn starts_lowercase(&self) -> bool {
        self.text.chars().next().is_some_and(char::is_lowercase)
    }

    /// Asks a question, possibly inside a closing quote: "ready?", "ready?!"
    fn ends_with_question(&self) -> bool {
        let unquoted = self.unquoted();
        let stem = unquoted.trim_end_matches(|c: char| TRAILING_PUNCTUATION.contains(&c));
        unquoted[stem.len()..].contains('?')
    }

    /// One letter, perhaps with accents: "а", "у́", "э".
    fn is_single_letter(&self) -> bool {
        let word = self.word();
        word.chars().filter(|&c| is_letter(c)).count() == 1
            && word
                .chars()
                .all(|c| is_letter(c) || ('\u{300}'..='\u{36F}').contains(&c))
    }

    /// One English letter that is no word: "b", not "a" or "I".
    fn is_consonant(&self) -> bool {
        let word = self.word();
        word == "y" || (word.len() == 1 && ENGLISH_CONSONANTS.contains(&word))
    }

    /// "I" and its contractions: "I'm", "I'll".
    fn is_first_person(&self) -> bool {
        let word = self.word();
        word == "i" || word.starts_with("i'") || word.starts_with("i’")
    }

    /// Closes with a question mark or an exclamation, possibly quoted.
    fn ends_asking(&self) -> bool {
        self.unquoted()
            .chars()
            .last()
            .is_some_and(|c| c == '?' || c == '!')
    }

    /// Only punctuation, detached from the word it closes: "Uh , the".
    fn is_detached_punctuation(&self) -> bool {
        !self.protected
            && !self.text.is_empty()
            && self.text.chars().all(|c| TRAILING_PUNCTUATION.contains(&c))
    }
}

struct Tokens<'a> {
    items: Vec<Token>,
    trailing: String,
    protected_words: &'a HashSet<String>,
}

impl<'a> Tokens<'a> {
    fn new(text: &str, protected_words: &'a HashSet<String>) -> Self {
        let characters: Vec<char> = text.chars().collect();
        let spans = span::detect(text);
        let mut items: Vec<Token> = Vec::new();
        let mut span_index = 0;
        let mut separator = String::new();
        let mut index = 0;

        while index < characters.len() {
            while span_index < spans.len() && spans[span_index].end <= index {
                span_index += 1;
            }
            if span_index < spans.len() && spans[span_index].start == index {
                let end = spans[span_index].end;
                items.push(Token {
                    separator: std::mem::take(&mut separator),
                    text: characters[index..end].iter().collect(),
                    protected: true,
                });
                index = end;
                continue;
            }
            if characters[index].is_whitespace() {
                separator.push(characters[index]);
                index += 1;
                continue;
            }
            let mut word = String::new();
            while index < characters.len() && !characters[index].is_whitespace() {
                if span_index < spans.len() && spans[span_index].start == index {
                    break;
                }
                word.push(characters[index]);
                index += 1;
            }
            let token = Token {
                separator: std::mem::take(&mut separator),
                text: word,
                protected: false,
            };
            // Punctuation the recognizer detached belongs to the word before it.
            let attach = token.is_detached_punctuation()
                && !token.separator.is_empty()
                && !has_line_break(&token.separator)
                && items.last().is_some_and(|last| !last.protected);
            if attach {
                if let Some(last) = items.last_mut() {
                    last.text.push_str(&token.text);
                }
            } else {
                items.push(token);
            }
        }

        Self {
            items,
            trailing: separator,
            protected_words,
        }
    }

    fn rendered(&self) -> String {
        let mut result: String = self
            .items
            .iter()
            .map(|token| format!("{}{}", token.separator, token.text))
            .collect();
        result.push_str(&self.trailing);
        result
    }

    /// Remove `start..=end`. The text's leading whitespace stays where it was,
    /// and a line break in front of the removed piece survives it.
    fn remove(&mut self, start: usize, end: usize) {
        let leading = self.items[start].separator.clone();
        self.items.drain(start..=end);
        if start >= self.items.len() {
            return;
        }
        let next_has_break = has_line_break(&self.items[start].separator);
        if start == 0 || (has_line_break(&leading) && !next_has_break) {
            self.items[start].separator = leading;
        }
    }

    fn is_kept(&self, token: &Token) -> bool {
        token.protected || token.is_shouting() || self.protected_words.contains(&token.word())
    }

    /// Whether the token at `index` closes a sentence. A title's full stop is
    /// the one exception: written exactly so, before a capitalized name, and
    /// not after "the" ("I asked the Mrs. She said…" ends one). A word like
    /// "The" or "She" after it is no name ("5 Main Dr. The house").
    fn ends_sentence(&self, index: usize) -> bool {
        let token = &self.items[index];
        if !token.ends_with_sentence_punctuation() {
            return false;
        }
        if !token.is_title() || index + 1 >= self.items.len() {
            return true;
        }
        let next = &self.items[index + 1];
        if !next.starts_uppercase()
            || NOT_NAMES.contains(&next.word().as_str())
            || self.is_any_filler_word(index + 1)
            || next.word() == "scratch"
        {
            return true;
        }
        // "the Mrs.", "the new Prof." are nouns; look back inside the sentence
        // only. "her to Dr." is no noun phrase.
        if index > 0 && DETERMINERS.contains(&self.items[index - 1].word().as_str()) {
            return true;
        }
        index > 1
            && self.items[index - 1].punctuation().is_empty()
            && !PAUSE_COMMA_WORDS.contains(&self.items[index - 1].word().as_str())
            && DETERMINERS.contains(&self.items[index - 2].word().as_str())
    }

    fn opens_sentence(&self, index: usize) -> bool {
        index == 0 || self.ends_sentence(index - 1)
    }

    /// A capitalized word just before, in the middle of a sentence: a German
    /// noun with its separable verb ("Stell die Config um"), or a name.
    fn follows_a_name(&self, index: usize) -> bool {
        index > 0
            && !self.opens_sentence(index)
            && self.items[index - 1].starts_uppercase()
            && !self.items[index - 1].is_first_person()
            && !self.opens_sentence(index - 1)
    }

    /// Whether "um" is a word in this take: German or Portuguese in it.
    fn um_is_a_word(&self) -> bool {
        self.items.iter().any(|token| {
            !token.protected
                && !token.is_shouting()
                && (UM_IS_A_WORD_MARKERS.contains(&token.word().as_str())
                    || lowercase(&token.text)
                        .chars()
                        .any(|c| UM_IS_A_WORD_LETTERS.contains(&c)))
        })
    }

    /// Whether this take reads as English, where "um" is only a hesitation.
    fn reads_as_english(&self) -> bool {
        self.items
            .iter()
            .any(|token| !token.protected && ENGLISH_MARKERS.contains(&token.word().as_str()))
    }

    fn word_at(&self, index: Option<usize>) -> Option<String> {
        index
            .and_then(|i| self.items.get(i))
            .map(|token| token.word())
    }

    fn is_filler(&self, index: usize, um_is_a_word: bool, reads_as_english: bool) -> bool {
        let token = &self.items[index];
        if self.is_kept(token) {
            return false;
        }
        let word = token.word();
        // "uh huh", "uh oh", "mm hmm" are words.
        if INTERJECTION_HEADS.contains(&word.as_str()) && token.punctuation().is_empty() {
            if let Some(next) = self.word_at(Some(index + 1)) {
                if INTERJECTION_TAILS.contains(&next.as_str()) {
                    return false;
                }
            }
        }
        if INTERJECTION_TAILS.contains(&word.as_str())
            && index > 0
            && self.items[index - 1].punctuation().is_empty()
        {
            if let Some(previous) = self.word_at(index.checked_sub(1)) {
                if INTERJECTION_HEADS.contains(&previous.as_str()) {
                    return false;
                }
            }
        }
        // "Uh uh", "nuh uh": no.
        if word == "uh"
            && index > 0
            && self.items[index - 1].punctuation().is_empty()
            && NO_HEADS.contains(&self.items[index - 1].word().as_str())
        {
            return false;
        }
        if NO_HEADS.contains(&word.as_str())
            && token.punctuation().is_empty()
            && self.word_at(Some(index + 1)).as_deref() == Some("uh")
        {
            return false;
        }
        if FILLERS.contains(&word.as_str()) {
            return true;
        }
        if word == "mm" {
            return reads_as_english && !um_is_a_word && self.is_hum(index);
        }
        if !GUARDED_FILLERS.contains(&word.as_str()) {
            return false;
        }
        if ENGLISH_HESITATIONS.contains(&word.as_str()) && um_is_a_word {
            return false;
        }
        // In an English take "um" and "er" are only hesitation.
        if ENGLISH_HESITATIONS.contains(&word.as_str())
            && reads_as_english
            && !self.follows_a_name(index)
        {
            return true;
        }
        // "э", "эм" are letters only next to a letter or after "буква".
        let listed_letter = |token: &Token| token.is_single_letter() && token.punctuation() == ",";
        let letter_name = |token: &Token| LETTER_NAMES.contains(&token.word().as_str());
        let letter_context = index > 0
            && (listed_letter(&self.items[index - 1])
                || letter_name(&self.items[index - 1])
                || LETTER_WORDS.contains(&self.items[index - 1].word().as_str()))
            || self.items.get(index + 1).is_some_and(letter_name)
            || (token.punctuation() == ","
                && self
                    .items
                    .get(index + 1)
                    .is_some_and(|next| next.is_single_letter() && !next.punctuation().is_empty()))
            // Set against another letter: "пишется э, а не е", "через э, а не через е".
            || (token.punctuation() == ","
                && self.word_at(Some(index + 1)).as_deref() == Some("а")
                && self.word_at(Some(index + 2)).as_deref() == Some("не")
                && self.items.iter().skip(index + 3).take(2).any(|other| {
                    other.is_single_letter() && !ONE_LETTER_WORDS.contains(&other.word().as_str())
                }));
        if LETTER_HESITATIONS.contains(&word.as_str())
            && (token.punctuation().is_empty() || token.punctuation() == ",")
            && !letter_context
        {
            return true;
        }
        // A letter among different letters: "а, о, у, э, ы". The same word on
        // both sides is a restart: "Я, э, я думаю".
        if LETTER_HESITATIONS.contains(&word.as_str())
            && index > 0
            && self.items.get(index + 1).is_some_and(|next| {
                next.is_single_letter() && next.word() != self.items[index - 1].word()
            })
            && self.items[index - 1].is_single_letter()
        {
            return false;
        }
        // A date format: "dd, mmm, yyyy".
        if word == "mmm"
            && [index.checked_sub(1), Some(index + 1)]
                .into_iter()
                .any(|neighbour| {
                    self.word_at(neighbour)
                        .is_some_and(|word| DATE_TOKENS.contains(&word.as_str()))
                })
        {
            return false;
        }
        // Hesitations in a row are one pause: "um uh, now", "um um, we".
        let carries_comma = token.ends_with_comma()
            || {
                let mut next = index + 1;
                while next < self.items.len()
                    && self.items[next].punctuation().is_empty()
                    && self.is_any_filler_word(next)
                {
                    next += 1;
                }
                next > index + 1
                    && next < self.items.len()
                    && self.is_any_filler_word(next)
                    && self.items[next].ends_with_comma()
            }
            || (token.punctuation().is_empty()
                && self.items.get(index + 1).is_some_and(|next| {
                    self.is_any_filler_word(index + 1) && next.ends_with_comma()
                }));
        let apart_before = self.opens_sentence(index)
            || self.items[index - 1].ends_with_comma()
            || (word == "um" && reads_as_english && !self.follows_a_name(index));
        if carries_comma && apart_before {
            return true;
        }
        // A sentence of its own in English: "That's the plan. Um. Let's see."
        if word == "um"
            && reads_as_english
            && self.opens_sentence(index)
            && self.ends_sentence(index)
        {
            return true;
        }
        if !ENDING_HESITATIONS.contains(&word.as_str())
            || (LETTER_HESITATIONS.contains(&word.as_str()) && letter_context)
        {
            return false;
        }
        // One a sentence end sets apart after a comma: "…for you, um."
        let punctuation = token.punctuation();
        if !punctuation.is_empty()
            && !punctuation.contains(',')
            && index > 0
            && self.items[index - 1].ends_with_comma()
        {
            return true;
        }
        // One the end of the text sets apart, where a trailing command took its
        // comma: "…the end um" from "…the end um, new line."
        punctuation.is_empty() && index == self.items.len() - 1 && apart_before
    }

    /// A hesitation, as far as a correction is concerned.
    fn is_any_filler_word(&self, index: usize) -> bool {
        let token = &self.items[index];
        if self.is_kept(token) {
            return false;
        }
        let word = token.word();
        FILLERS.contains(&word.as_str()) || GUARDED_FILLERS.contains(&word.as_str())
    }

    /// Whether the comma before the hesitation at `index` is grammar, so it
    /// stays. A hesitation's commas are its pause and go with it, unless the
    /// one before closes something a careful writer would close with a comma:
    /// an opening word or clause, an introductory word, a clause that follows,
    /// a name, a list.
    fn comma_before_is_grammar(&self, index: usize) -> bool {
        let previous = &self.items[index - 1];
        let previous_word = previous.word();
        // Russian sets every introductory word off, the comma before it
        // included: "Мы, эм, честно говоря, не ожидали".
        if self
            .russian_intro_at(index + 1)
            .is_some_and(|end| self.items[end].ends_with_comma())
        {
            return true;
        }
        if PAUSE_COMMA_WORDS.contains(&previous_word.as_str()) {
            return false;
        }
        let Some(next) = self.items.get(index + 1) else {
            return false;
        };
        let next_word = next.word();
        // "Thanks, um, for" is one phrase; a title keeps its name ("Mr. Henderson").
        if (THANKING_WORDS.contains(&previous_word.as_str())
            && THANKING_OBJECTS.contains(&next_word.as_str()))
            || previous.is_title_before_comma()
        {
            return false;
        }
        // English writes a comma after "e.g." and "i.e."; after any other
        // abbreviation's full stop the comma is the pause: "т. е., э, не".
        if ["e.g", "i.e"].contains(&previous_word.as_str()) {
            return true;
        }
        if previous.text.ends_with(".,") {
            return false;
        }
        // Russian "и"/"или" joining a last item takes no comma: "фронтендер и тестировщик".
        if ["и", "или"].contains(&next_word.as_str())
            && !self
                .word_at(Some(index + 2))
                .is_some_and(|word| SUBJECT_WORDS.contains(&word.as_str()))
        {
            return false;
        }
        // The same word on both sides keeps its comma rather than glue "it
        // it". An appositive restates the noun: "the old flag, er, the one".
        if next_word == previous_word
            || INTRO_WORDS.contains(&previous_word.as_str())
            || self.intro_phrase_ending(index - 1)
            || CLAUSE_WORDS.contains(&next_word.as_str())
            || (next_word == "the"
                && self
                    .word_at(Some(index + 2))
                    .is_some_and(|word| word == "one" || word == "ones"))
        {
            return true;
        }
        // "не знаю, ээ, может быть завтра".
        if self.russian_intro_at(index + 1).is_some() || self.closes_a_relative_clause(index) {
            return true;
        }
        // "and I", "и они", "and Sam is": a new clause. The last item of a
        // list of three keeps its comma too: "the flights, uh, and the car".
        if AND_WORDS.contains(&next_word.as_str())
            && (self.and_opens_a_clause(index + 1) || self.after_a_list_comma(index))
        {
            return true;
        }
        // A name that closes the phrase: "Thanks again, um, Jordan,", or
        // opens a clause: "the vendor call, uh, Hannah is out". German
        // capitalizes every noun, so not there ("Es geht um, äh, Geld.").
        if next.starts_uppercase()
            && !next.is_first_person()
            && (!next.punctuation().is_empty() || self.verb_follows(index + 2))
            && !self.um_is_a_word()
        {
            return true;
        }
        // A list: "eggs, milk, uh, butter", "10, um, 30", "chips, um, soda,".
        // An opening word before is no list item ("Okay, this, uh,"), unless
        // a greeting names someone ("Привет, ребята, э,").
        if index >= 2
            && self.items[index - 2].ends_with_comma()
            && (!self.opens_sentence(index - 2)
                || GREETINGS.contains(&self.items[index - 2].word().as_str()))
        {
            return true;
        }
        // A name set off by commas: "Thanks, John, um, see you". Not a
        // subject before its verb: "Ну, Sentry, э, упал".
        if index >= 2
            && previous.starts_uppercase()
            && !previous.is_first_person()
            && !self.opens_sentence(index - 1)
            && self.items[index - 2].ends_with_comma()
            && !self.verb_follows(index + 1)
            && !self.um_is_a_word()
        {
            return true;
        }
        // Items that repeat their first word: "от Лены, от Тимура, э, от Вадима".
        if index >= 4
            && self.items[index - 2].punctuation().is_empty()
            && self.items[index - 2].word() == next_word
            && self.items[index - 3].ends_with_comma()
            && self.items[index - 4].word() == next_word
        {
            return true;
        }
        if previous.text.chars().any(|c| c.is_ascii_digit())
            && next.text.chars().any(|c| c.is_ascii_digit())
        {
            return true;
        }
        // A subject before its verb is no list item: "Марина, ээ, сказала".
        // A greeting keeps its comma: "Привет, ээ, хотел".
        if self.opens_sentence(index - 1)
            && !GREETINGS.contains(&previous_word.as_str())
            && self.verb_follows(index + 1)
        {
            return false;
        }
        if self.continues_a_list(index) {
            return true;
        }
        self.opening_comma(index)
    }

    /// A clause starts right after the hesitation: "but", "I'll", "and I".
    fn opens_a_clause(&self, index: usize) -> bool {
        let next = self.word_at(Some(index + 1)).unwrap_or_default();
        CLAUSE_WORDS.contains(&next.as_str())
            || (AND_WORDS.contains(&next.as_str()) && self.and_opens_a_clause(index + 1))
    }

    /// The "and" at `index` opens a clause: a new subject ("and I", "и
    /// они", "and Sam is"), or a noun phrase with its verb ("and the docs
    /// are live", not "and the tire pressure").
    fn and_opens_a_clause(&self, index: usize) -> bool {
        let Some(subject) = self.items.get(index + 1) else {
            return false;
        };
        let word = subject.word();
        if !SUBJECT_WORDS.contains(&word.as_str()) {
            return subject.starts_uppercase()
                && !subject.is_first_person()
                && self.verb_follows(index + 2);
        }
        if !NOUN_PHRASE_OPENERS.contains(&word.as_str()) {
            return true;
        }
        let mut at = index + 1;
        while at < self.items.len() && at <= index + 4 && self.items[at].punctuation().is_empty() {
            at += 1;
            if self
                .word_at(Some(at))
                .is_some_and(|word| CLAUSE_VERBS.contains(&word.as_str()))
            {
                return true;
            }
        }
        false
    }

    /// The comma before the hesitation at `index` closes a short list item
    /// another comma opened: "the hotel, the flights, uh, and the car".
    fn after_a_list_comma(&self, index: usize) -> bool {
        let mut at = index - 1;
        while at > 0 && !self.ends_sentence(at - 1) {
            at -= 1;
            if self.items[at].ends_with_comma() {
                return !self.opens_sentence(at) && index - 1 - at <= 3;
            }
        }
        false
    }

    /// An introductory phrase of two or three words ends at `end`: "в
    /// общем", "of course".
    fn intro_phrase_ending(&self, end: usize) -> bool {
        (2..=3).any(|length| {
            end + 1 >= length && {
                let words = &self.items[end + 1 - length..=end];
                words[..length - 1]
                    .iter()
                    .all(|token| token.punctuation().is_empty())
                    && INTRO_PHRASES.contains(&joined(words).as_str())
            }
        })
    }

    /// Where a Russian introductory word or phrase starting at `start`
    /// ends: "кстати", "честно говоря".
    fn russian_intro_at(&self, start: usize) -> Option<usize> {
        let first = self.word_at(Some(start))?;
        if !first.chars().any(|c| ('а'..='я').contains(&c)) {
            return None;
        }
        (2..=3)
            .rev()
            .find(|&length| {
                start + length <= self.items.len() && {
                    let words = &self.items[start..start + length];
                    words[..length - 1]
                        .iter()
                        .all(|token| token.punctuation().is_empty())
                        && INTRO_PHRASES.contains(&joined(words).as_str())
                }
            })
            .map(|length| start + length - 1)
            .or_else(|| INTRO_WORDS.contains(&first.as_str()).then_some(start))
    }

    /// The comma before the hesitation at `index` closes a relative clause
    /// the sentence opened with a comma: "Переводчик, которого нам
    /// посоветовали в Ташкенте, ээ, берёт".
    fn closes_a_relative_clause(&self, index: usize) -> bool {
        let mut at = index - 1;
        while at > 0 && !self.ends_sentence(at - 1) {
            at -= 1;
            if self.items[at].ends_with_comma() {
                let opener = self.items[at + 1].word();
                return index - 1 - at >= 3
                    && (opener.starts_with("котор")
                        || ["which", "who"].contains(&opener.as_str()));
            }
        }
        false
    }

    /// The word at `index` is a verb that follows its subject: "is",
    /// "сделал".
    fn verb_follows(&self, index: usize) -> bool {
        self.word_at(Some(index)).is_some_and(|word| {
            SUBJECT_VERBS.contains(&word.as_str()) || is_russian_past_tense(&word)
        })
    }

    /// One or two words after the hesitation, three after "a" or "the",
    /// then a comma or "and": the next item of a list, written the same way
    /// as the one before it (both bare, or both after "the").
    fn continues_a_list(&self, index: usize) -> bool {
        let determined = |token: &Token| SUBJECT_DETERMINERS.contains(&token.word().as_str());
        let item_end = (1..=3).find(|&length| {
            let last = index + length;
            last < self.items.len()
                && (length < 3 || determined(&self.items[index + 1]))
                && self.items[index + 1..last]
                    .iter()
                    .all(|token| token.punctuation().is_empty())
                && (self.items[last].ends_with_comma()
                    || self
                        .word_at(Some(last + 1))
                        .is_some_and(|word| AND_WORDS.contains(&word.as_str())))
        });
        if item_end.is_none()
            || OBJECT_PRONOUNS.contains(&self.items[index - 1].word().as_str())
            || is_russian_infinitive(&self.items[index - 1].word())
        {
            return false;
        }
        let previous_determined = index >= 2
            && self.items[index - 2].punctuation().is_empty()
            && determined(&self.items[index - 2]);
        previous_determined == determined(&self.items[index + 1])
    }

    /// The comma closes the opening of the sentence: a single word ("Okay,",
    /// "Sarah,", "Кстати,"), a greeting ("Hi team,"), or a leading clause or
    /// phrase ("If the linter complains,", "In the meantime,").
    fn opening_comma(&self, index: usize) -> bool {
        let end = index - 1;
        let mut start = end;
        while start > 0 && !self.ends_sentence(start - 1) {
            start -= 1;
        }
        let bare = |from: usize| {
            !self.items[from..end]
                .iter()
                .any(|token| !token.punctuation().is_empty())
        };
        // A leading phrase after an opening word: "Claude, before you change
        // anything, uh,".
        if start < end && self.items[start].ends_with_comma() && bare(start + 1) {
            return start + 1 < end
                && LEADING_PHRASE_WORDS.contains(&self.items[start + 1].word().as_str());
        }
        if !bare(start) {
            return false;
        }
        let first = self.items[start].word();
        if start == end {
            // A subject before its verb is no vocative: "Sentry, uh, is down",
            // "Дима, э, сделал". A greeting always is: "Привет, хотел". A
            // first-person verb takes its object: "Высылаю, э, акт", unless
            // it introduces a thought: "Думаю, э, это".
            let acts = first.ends_with('ю')
                && first.chars().count() >= 4
                && first.chars().all(|c| ('а'..='я').contains(&c) || c == 'ё')
                && !THINKING_VERBS.contains(&first.as_str());
            // A subject is no vocative either: "Это, типа, медленно".
            return GREETINGS.contains(&first.as_str())
                || !is_russian_infinitive(&first)
                    && !acts
                    && !self.verb_follows(index + 1)
                    && !SUBJECT_WORDS.contains(&first.as_str());
        }
        (GREETINGS.contains(&first.as_str()) && end - start < 4)
            || LEADING_PHRASE_WORDS.contains(&first.as_str())
    }

    /// How many words before the hesitation at `index` are said again right
    /// after it — a restart: "It's a, uh, a leak", "Can you, um, can you".
    fn restart_length(&self, index: usize) -> Option<usize> {
        if index == 0 || self.ends_sentence(index) {
            return None;
        }
        self.repeated_length(index - 1, index + 1, true)
            .or_else(|| self.revised_length(index))
    }

    /// How many words before the hesitation at `index` start a phrase that
    /// stops on a word that cannot end it and is begun again with another
    /// ending: "with the, um, with Kowalski's", "It's a, uh, it's an". One that
    /// stops on a conjunction or preposition is begun again only from a
    /// sentence's start or a comma ("I think that, um, I think we"), not
    /// "shipped it and, um, it works".
    fn revised_length(&self, index: usize) -> Option<usize> {
        (2..=3).rev().find(|&length| {
            if index < length || index + length >= self.items.len() {
                return false;
            }
            let before = &self.items[index - length..index];
            let again = &self.items[index + 1..index + length];
            let last = &before[length - 1];
            let last_word = last.word();
            (PAUSE_COMMA_WORDS.contains(&last_word.as_str())
                || UNFINISHED_WORDS.contains(&last_word.as_str()))
                && (!JOINING_WORDS.contains(&last_word.as_str())
                    || self.opens_sentence(index - length)
                    || self.items[index - length - 1].ends_with_comma())
                && !last.starts_uppercase()
                && (last.punctuation().is_empty() || last.punctuation() == ",")
                && before[..length - 1]
                    .iter()
                    .all(|token| token.punctuation().is_empty())
                && !before.iter().any(|token| self.is_kept(token))
                && !again.iter().any(|token| self.is_kept(token))
                && again.iter().zip(before.iter()).all(|(second, first)| {
                    second.punctuation().is_empty() && second.word() == first.word()
                })
        })
    }

    /// How many words ending at `before_end` are said again starting at
    /// `after_start`: a restart when the first copy opens the sentence or
    /// stops on a word that cannot end a phrase ("It's a, a leak", "Can you,
    /// can you"), never a clause boundary ("Try it, it works"). Across a
    /// hesitation any other phrase is a restart too when the second copy runs
    /// on, unless it is said for weight or could open the next clause ("the
    /// ERP, uh, the ERP migration", "отправил, ммм, отправил договор").
    fn repeated_length(
        &self,
        before_end: usize,
        after_start: usize,
        across_hesitation: bool,
    ) -> Option<usize> {
        (1..=4).rev().find(|&length| {
            if before_end + 1 < length || after_start + length > self.items.len() {
                return false;
            }
            let before_start = before_end + 1 - length;
            let before = &self.items[before_start..=before_end];
            let after = &self.items[after_start..after_start + length];
            let last = &before[length - 1];
            let last_word = last.word();
            // Capitalized inside a sentence it is a name: "Ask Uma, uh, Uma knows".
            let named = last.starts_uppercase()
                && !last.is_first_person()
                && !self.opens_sentence(before_end);
            let unfinished = !named
                && (PAUSE_COMMA_WORDS.contains(&last_word.as_str())
                    || UNFINISHED_WORDS.contains(&last_word.as_str()));
            let first_word = before[0].word();
            // A verb right after the second copy makes it a new subject:
            // "milk, uh, milk is", "бюджет, э, бюджет утвердили".
            let verb_at = |at: usize| {
                self.word_at(Some(at)).is_some_and(|word| {
                    CLAUSE_VERBS.contains(&word.as_str())
                        || SUBJECT_VERBS.contains(&word.as_str())
                        || is_russian_past_tense(&word)
                })
            };
            let next = after_start + length;
            let subject = verb_at(next)
                || (self.items[next..]
                    .first()
                    .is_some_and(|token| token.punctuation().is_empty())
                    && verb_at(next + 1));
            let restarts = across_hesitation
                && after[length - 1].punctuation().is_empty()
                && next < self.items.len()
                && !subject
                && !before[0].starts_uppercase()
                && !SUBJECT_WORDS.contains(&first_word.as_str())
                && !OBJECT_PRONOUNS.contains(&first_word.as_str())
                && !WEIGHT_WORDS.contains(&last_word.as_str())
                && (length > 1
                    || !before
                        .iter()
                        .any(|token| token.text.chars().any(|c| c.is_ascii_digit())));
            if !(self.opens_sentence(before_start) || unfinished || restarts) {
                return false;
            }
            let last_before = before[length - 1].punctuation();
            !before.iter().any(|token| self.is_kept(token))
                && !after.iter().any(|token| self.is_kept(token))
                && before[..length - 1]
                    .iter()
                    .all(|token| token.punctuation().is_empty())
                && (last_before.is_empty() || last_before == ",")
                && after[..length - 1]
                    .iter()
                    .all(|token| token.punctuation().is_empty())
                && before.iter().zip(after.iter()).all(|(first, second)| {
                    let (first, second) = (first.word(), second.word());
                    // "a, um, an": the article said again for the next sound.
                    first == second
                        || (["a", "an"].contains(&first.as_str())
                            && ["a", "an"].contains(&second.as_str()))
                })
        })
    }

    // Pass 1: corrections

    fn sentences(&self) -> Vec<(usize, usize)> {
        let mut result = Vec::new();
        let mut start = 0;
        for index in 0..self.items.len() {
            if self.ends_sentence(index) || index == self.items.len() - 1 {
                result.push((start, index));
                start = index + 1;
            }
        }
        result
    }

    fn remove_corrections(&mut self) -> bool {
        let mut changed = false;
        for _ in 0..self.items.len() {
            let Some((start, end)) = self.next_correction() else {
                break;
            };
            let opener = !self.items[start].starts_lowercase();
            self.remove(start, end);
            changed = true;
            // What is left opens the sentence when the removed piece did
            // ("vs. coffee, scratch that, water" did not).
            if opener && start < self.items.len() && !self.items[start].protected {
                self.capitalize_first_letter(start);
            }
        }
        changed
    }

    fn next_correction(&self) -> Option<(usize, usize)> {
        let sentences = self.sentences();
        for (position, &(start, end)) in sentences.iter().enumerate() {
            let words: Vec<usize> = (start..=end)
                .filter(|&index| !self.is_any_filler_word(index))
                .collect();
            let spoken: Vec<String> = words
                .iter()
                .map(|&index| {
                    let token = &self.items[index];
                    if token.protected {
                        token.text.clone()
                    } else {
                        token.word()
                    }
                })
                .collect();

            for command in CORRECTIONS {
                if spoken.len() < command.len() {
                    continue;
                }
                for offset in 0..=spoken.len() - command.len() {
                    let matches = spoken[offset..offset + command.len()]
                        .iter()
                        .zip(command.iter())
                        .all(|(a, b)| a == b);
                    if !matches {
                        continue;
                    }
                    let first = words[offset];
                    let last = words[offset + command.len() - 1];
                    // A question is not a command: "Scratch that? Or fix it?"
                    if self.items[last].ends_with_question() {
                        continue;
                    }
                    // Quoted after a speech verb: "If I say, scratch that, …"
                    let said = (start..first)
                        .rev()
                        .find(|&index| !self.is_any_filler_word(index));
                    if said.is_some_and(|index| {
                        SPEECH_VERBS.contains(&self.items[index].word().as_str())
                    }) {
                        continue;
                    }
                    let after_question =
                        self.previous_sentence(position, &sentences)
                            .is_some_and(|previous| {
                                self.items[sentences[previous].1].ends_with_question()
                            });
                    let opens = spoken[..offset].iter().all(|word| {
                        CORRECTION_LEAD_INS.contains(&word.as_str())
                            && !((word == "no" || word == "нет") && after_question)
                    });
                    let closes = offset + command.len() == spoken.len();
                    let pause_before = first > start && self.comma_before(first, start);
                    let pause_after = self.comma_after(last, end);

                    if opens && (closes || pause_after) {
                        let from = self.previous_start(position, &sentences);
                        return Some((from, if closes { end } else { last }));
                    }
                    if closes && pause_before {
                        return Some((start, end));
                    }
                    if !opens && !closes && pause_before && pause_after {
                        return Some((start, last));
                    }
                }
            }
        }
        None
    }

    /// Where the sentence a correction takes back begins. Sentences of nothing
    /// but hesitation are passed over and go with it.
    fn previous_start(&self, position: usize, sentences: &[(usize, usize)]) -> usize {
        sentences[self.previous_sentence(position, sentences).unwrap_or(0)].0
    }

    /// The sentence before `position` that is more than hesitation.
    fn previous_sentence(&self, position: usize, sentences: &[(usize, usize)]) -> Option<usize> {
        (0..position).rev().find(|&candidate| {
            let (start, end) = sentences[candidate];
            !(start..=end).all(|index| self.is_any_filler_word(index))
        })
    }

    /// A comma closes the word before `index`, perhaps behind bare
    /// hesitations: "Friday, uh scratch that".
    fn comma_before(&self, index: usize, start: usize) -> bool {
        let mut before = index - 1;
        while before > start
            && !self.items[before].ends_with_comma()
            && self.is_any_filler_word(before)
        {
            before -= 1;
        }
        self.items[before].ends_with_comma()
    }

    /// A comma closes the word at `index`, or a bare hesitation right after
    /// it: "scratch that uh, on Monday".
    fn comma_after(&self, index: usize, end: usize) -> bool {
        let mut after = index;
        while !self.items[after].ends_with_comma()
            && after < end
            && self.is_any_filler_word(after + 1)
        {
            after += 1;
        }
        self.items[after].ends_with_comma()
    }

    // Pass 2: fillers

    /// Whether "mm" at `index` is a hum and not millimetres: it opens a clause,
    /// not after a number, the take speaks of no units, and what follows is no
    /// unit and no date format.
    fn is_hum(&self, index: usize) -> bool {
        let Some(next) = self.word_at(Some(index + 1)) else {
            return false;
        };
        let next = next.as_str();
        let measures = index > 0 && {
            let previous = &self.items[index - 1];
            previous.text.chars().any(|c| c.is_ascii_digit())
                || NUMBER_WORDS.contains(&previous.word().as_str())
        };
        if measures || !self.clause_opens(index) || self.speaks_of_units() {
            return false;
        }
        match self.items[index].punctuation() {
            "," => {
                !UNIT_NEIGHBORS.contains(&next)
                    && !DATE_TOKENS.contains(&next)
                    && !INTERJECTION_TAILS.contains(&next)
            }
            "" => self.opens_sentence(index) && HUM_FOLLOWERS.contains(&stem(next)),
            _ => false,
        }
    }

    /// The take names a unit or a date format, or "mm" where no clause opens.
    fn speaks_of_units(&self) -> bool {
        self.items.iter().enumerate().any(|(at, token)| {
            let word = token.word();
            UNIT_TALK.contains(&word.as_str()) || (word == "mm" && !self.clause_opens(at))
        })
    }

    /// The take speaks of letters, or names two of them ("not plan b but plan
    /// c"), so a short piece in it can be meant.
    fn speaks_of_letters(&self) -> bool {
        let mut letters = HashSet::new();
        for token in self.items.iter().filter(|token| !token.protected) {
            let word = token.word();
            if LETTER_TALK.contains(&word.as_str()) {
                return true;
            }
            if token.is_consonant() {
                letters.insert(word);
            }
        }
        letters.len() > 1
    }

    /// A sentence starts at `index`, or a word before it opens a clause: not
    /// the "but" of "not td but th".
    fn clause_opens(&self, index: usize) -> bool {
        self.opens_sentence(index) || {
            let lead = self.items[index - 1].word();
            ["", ","].contains(&self.items[index - 1].punctuation())
                && CLAUSE_LEADS.contains(&lead.as_str())
                && !(lead == "but" && index >= 3 && self.items[index - 3].word() == "not")
        }
    }

    /// Whether "you" or "it" at `index` does something and has nothing done to
    /// it: a clause opens, or a comma or a joining word stands before it.
    fn is_a_subject(&self, index: usize) -> bool {
        self.clause_opens(index) || {
            let before = &self.items[index - 1];
            before.punctuation() == ","
                || (before.punctuation().is_empty()
                    && SUBJECT_LEADS.contains(&before.word().as_str()))
        }
    }

    /// Where a run of bare hesitations starting at `index` ends, when it has
    /// "uh" three times, or twice inside a phrase: "uh uh" that stands for
    /// itself can be "no".
    fn long_hesitation_end(&self, index: usize) -> Option<usize> {
        if index > 0 {
            let previous = self.items[index - 1].word();
            if ["nuh", "goes"].contains(&previous.as_str())
                || SPEECH_VERBS.contains(&previous.as_str())
            {
                return None;
            }
        }
        let mut end = None;
        let mut said = 0;
        let mut meets_uh_huh = false;
        for at in index..self.items.len() {
            let token = &self.items[at];
            let word = token.word();
            let bare = token.punctuation().is_empty();
            if self.is_kept(token) || !HESITATION_SOUNDS.contains(&word.as_str()) {
                break;
            }
            // The last one can be half of "uh huh".
            if bare
                && self
                    .word_at(Some(at + 1))
                    .is_some_and(|next| INTERJECTION_TAILS.contains(&next.as_str()))
            {
                meets_uh_huh = true;
                break;
            }
            end = Some(at);
            said += usize::from(word == "uh");
            if !bare {
                break;
            }
        }
        let end = end.filter(|&end| said >= 2 && !self.names_a_sound(index, end));
        // "Uh uh, don't merge that."
        let stands_apart = meets_uh_huh
            || self.opens_sentence(index)
            || self.items[index - 1].ends_with_comma()
            || HESITATION_SOUNDS.contains(&self.items[index - 1].word().as_str())
            || end.is_some_and(|end| self.ends_sentence(end));
        end.filter(|_| said >= 3 || said == 2 && !stands_apart)
    }

    /// The hesitations from `start` to `end` are spoken of, not made: "the
    /// word uh uh", "it sounds like uh uh uh", "uh uh means no".
    fn names_a_sound(&self, start: usize, end: usize) -> bool {
        let bare = |at: usize| self.items[at].punctuation().is_empty();
        if bare(end)
            && self
                .word_at(Some(end + 1))
                .is_some_and(|next| ["means", "meant"].contains(&next.as_str()))
        {
            return true;
        }
        if start == 0 || !bare(start - 1) {
            return false;
        }
        let before = self.items[start - 1].word();
        SOUND_TALK.contains(&before.as_str())
            || start > 1
                && bare(start - 2)
                && ["is", "was", "like", "of", "as"].contains(&before.as_str())
                && SOUND_TALK.contains(&self.items[start - 2].word().as_str())
    }

    fn remove_fillers(&mut self) -> bool {
        let um_is_a_word = self.um_is_a_word();
        let reads_as_english = self.reads_as_english();
        let pauses_are_meant = !reads_as_english || um_is_a_word;
        let mut changed = false;
        let mut index = 0;
        while index < self.items.len() {
            if !pauses_are_meant {
                if let Some(end) = self.long_hesitation_end(index) {
                    let starts_sentence =
                        self.opens_sentence(index) && !self.items[index].starts_lowercase();
                    self.remove(index, end - 1);
                    index = self.remove_hesitation(index, starts_sentence);
                    changed = true;
                    continue;
                }
            }
            if !self.is_filler(index, um_is_a_word, reads_as_english) {
                index += 1;
                continue;
            }
            let starts_sentence =
                self.opens_sentence(index) && !self.items[index].starts_lowercase();
            index = self.remove_hesitation(index, starts_sentence);
            changed = true;
        }
        changed
    }

    /// Remove the hesitation at `index` and the pause it leaves: a restart
    /// around it keeps one copy, the commas that were its pause go with it,
    /// and a sentence end it carried moves to the word before. What follows
    /// opens the sentence when `starts_sentence`. Returns where to look next.
    fn remove_hesitation(&mut self, index: usize, starts_sentence: bool) -> usize {
        if let Some(length) = self.restart_length(index) {
            // Keep the second copy; it opens the sentence if the first did.
            let opener = self.opens_sentence(index - length)
                && !self.items[index - length].starts_lowercase();
            self.remove(index - length, index);
            let next = index - length;
            if opener && next < self.items.len() && !self.items[next].protected {
                self.capitalize_first_letter(next);
            }
            return next;
        }
        let filler = self.items[index].clone();
        let terminal: String = filler
            .punctuation()
            .chars()
            .filter(|c| SENTENCE_ENDING.contains(c))
            .collect();
        let opens = self.opens_sentence(index);
        let is_last = index == self.items.len() - 1;

        let mut removal = (index, index);
        if index > 0 && !self.items[index - 1].protected {
            let previous = index - 1;
            if !terminal.is_empty() {
                self.strip_closing_pauses(previous);
                // "9 a.m., um?" keeps its question mark.
                let asks = terminal.contains(['?', '!']);
                if !self.items[previous].ends_with_sentence_punctuation()
                    || (asks && !opens && !self.items[previous].ends_asking())
                {
                    self.items[previous].text.push_str(&terminal);
                }
            } else if self.items[previous].ends_with_comma()
                && (is_last || (filler.ends_with_comma() && !self.comma_before_is_grammar(index)))
            {
                // The commas around a hesitation are its pause.
                self.items[previous].text.pop();
                if self.items[previous].text.is_empty() {
                    removal = (previous, index);
                }
            } else if self.items[previous].punctuation().is_empty()
                && filler.ends_with_comma()
                && !is_last
                && self.opens_a_clause(index)
                && self.comma_before_is_grammar(index)
            {
                // "Thank you um, I'll": the comma belongs to the clause.
                self.items[previous].text.push(',');
            }
        } else if index > 0 && !terminal.is_empty() && !self.ends_sentence(index - 1) {
            self.items.insert(
                index,
                Token {
                    separator: String::new(),
                    text: terminal,
                    protected: false,
                },
            );
            removal = (index + 1, index + 1);
        }

        self.remove(removal.0, removal.1);
        let next = removal.0;
        if starts_sentence && next < self.items.len() && !self.items[next].protected {
            self.capitalize_first_letter(next);
        }
        next
    }

    // Pass 2b: hedges

    /// Remove every hedge the speaker did not mean. A hedge of two words goes
    /// as one hesitation: its first word first, then the last with the pause
    /// around it.
    fn remove_hedges(&mut self) -> bool {
        let mut changed = false;
        let mut index = 0;
        while index < self.items.len() {
            let Some(length) = self.hedge_length(index) else {
                index += 1;
                continue;
            };
            let starts_sentence =
                self.opens_sentence(index) && !self.items[index].starts_lowercase();
            if length > 1 {
                self.remove(index, index + length - 2);
            }
            index = self.remove_hesitation(index, starts_sentence);
            changed = true;
        }
        changed
    }

    /// How many tokens the hedge starting at `index` spans, when it is one
    /// here. "OK" is no acronym in "OK, so".
    fn hedge_length(&self, index: usize) -> Option<usize> {
        let free = |token: &Token| {
            !token.protected
                && !self.protected_words.contains(&token.word())
                && (!token.is_shouting() || token.word() == "ok")
        };
        let word = self.items[index].word();
        let likely = HEDGES.iter().filter(|hedge| hedge[0] == word);
        likely.into_iter().find_map(|hedge| {
            let last = index + hedge.len() - 1;
            if last >= self.items.len() {
                return None;
            }
            let tokens = &self.items[index..=last];
            // A comma may close "Okay," inside "Okay, so"; nothing else inside a hedge.
            let matches = tokens.iter().all(free)
                && tokens
                    .iter()
                    .zip(hedge.iter())
                    .all(|(token, word)| token.word() == *word)
                && tokens[..tokens.len() - 1].iter().all(|token| {
                    token.punctuation().is_empty()
                        || (hedge[0].starts_with("ok") && token.punctuation() == ",")
                });
            (matches && self.is_hedge(&hedge.join(" "), index, last)).then_some(hedge.len())
        })
    }

    /// Whether the words from `start` to `end` are said as a hedge here.
    fn is_hedge(&self, hedge: &str, start: usize, end: usize) -> bool {
        let closing = self.items[end].punctuation();
        let has_after = end + 1 < self.items.len();
        let after = self.word_at(Some(end + 1)).unwrap_or_default();
        let after = after.as_str();
        let runs_on = has_after && closing.is_empty();
        let comma_after = closing == "," && has_after;
        let opens = self.opens_sentence(start);
        let after_comma = start > 0
            && self.items[start - 1].ends_with_comma()
            && !self.items[start - 1].protected;
        let previous = if start > 0 {
            self.items[start - 1].word()
        } else {
            String::new()
        };
        let previous = previous.as_str();
        let bare_previous = start > 0 && self.items[start - 1].punctuation().is_empty();
        // Words left in the sentence after the hedge.
        let mut rest = 0;
        if has_after && !self.ends_sentence(end) {
            let mut at = end + 1;
            while at < self.items.len() {
                rest += 1;
                if self.ends_sentence(at) {
                    break;
                }
                at += 1;
            }
        }
        match hedge {
            // "So, I need you to"; bare only opening the take: "So I need you to".
            "so" => {
                opens
                    && SO_FOLLOWERS.contains(&after)
                    && rest >= 3
                    && (comma_after || (start == 0 && runs_on))
            }
            "okay so" | "ok so" => {
                opens && okay_follows(after) && rest >= 3 && (comma_after || runs_on)
            }
            // "Oh, and", "Мы, ну, поедем"; never "Oh, no", "Ну, конечно".
            "oh" | "ну" => {
                // Bare, as it mostly comes: "Ну вот я нашёл", "там ну соседи шумят".
                if hedge == "ну" && runs_on && rest >= 2 {
                    let second = self.word_at(Some(end + 2)).unwrap_or_default();
                    return !(NU_MEANT_AFTER.contains(&previous)
                        || NU_MEANT_BEFORE.contains(&after)
                        || (after == "и" && NU_I_MEANT_BEFORE.contains(&second.as_str())));
                }
                if !comma_after || INTERJECTION_PHRASES.contains(&after) {
                    return false;
                }
                (opens && rest >= 1) || (hedge == "ну" && after_comma)
            }
            "вот" if runs_on && bare_previous => {
                rest >= 1
                    && VOT_ONLY_FILLS_AFTER.contains(&previous)
                    && !VOT_MEANT_BEFORE.contains(&after)
            }
            "там" => after_comma && comma_after && !THERE_BEFORE.contains(&after),
            // "Такое убеждение, да, у них" asks nobody. "Да, приходи" and "Я
            // бы, но, да, конечно" answer, "Идём, да, Маша?" asks.
            "да" => {
                after_comma
                    && comma_after
                    && !DA_ANSWERS_BESIDE.contains(&previous)
                    && !DA_ANSWERS_BESIDE.contains(&after)
                    && rest >= 2
                    && start >= 3
                    && !(start - 2..=start).any(|index| self.opens_sentence(index))
            }
            "okay" | "ok" => opens && comma_after && rest >= 3 && okay_follows(after),
            // Before a correction it is meant: "Tuesday, I mean Wednesday",
            // "…on Tuesday. I mean, Wednesday." Before a clause it is not: "I
            // like it, I mean, we'd need legal", "I mean we could".
            "i mean" => {
                if !comma_after {
                    return start == 0 && runs_on && rest >= 4 && CLAUSE_OPENERS.contains(&after);
                }
                (opens && rest >= 4)
                    || (after_comma
                        && (CLAUSE_SUBJECTS.contains(&after)
                            || PAUSE_COMMA_WORDS.contains(&previous)
                            || INTRO_WORDS.contains(&previous)))
            }
            "like" => {
                // "about" before a number: "like, 10 minutes".
                let next = self.items.get(end + 1);
                let amount = |word: &str| {
                    let word = word.split('-').next().unwrap_or(word);
                    NUMBER_WORDS.contains(&word) || LIKE_AMOUNTS.contains(&word)
                };
                let number = next.is_some_and(|token| {
                    token.text.chars().any(|c| c.is_ascii_digit()) || amount(&token.word())
                }) || (["a", "an"].contains(&after)
                    && self
                        .word_at(Some(end + 2))
                        .is_some_and(|word| amount(&word)));
                if comma_after && ((opens && rest >= 1) || after_comma) {
                    return !number;
                }
                if !number
                    && bare_previous
                    && (runs_on || comma_after)
                    && (self.reads_as_english() || LIKE_ENGLISH_BEFORE.contains(&previous))
                    && self.like_only_fills(previous, end)
                {
                    return true;
                }
                // Between a verb "to be" and an intensifier: "was like really slow".
                bare_previous
                    && runs_on
                    && BE_VERBS.contains(&previous)
                    && INTENSIFIERS.contains(&after)
                    && next.is_some_and(|token| token.punctuation().is_empty())
                    && end + 2 < self.items.len()
            }
            _ => {
                comma_after
                    && ((OPENING_HEDGES.contains(&hedge) && opens && rest >= 1)
                        || (COMMA_HEDGES.contains(&hedge) && after_comma))
            }
        }
    }

    /// Whether a "like" with no comma before it is only a filler, told by its
    /// neighbours. Chosen on 574 real ones from meetings, held on 720 of other
    /// people: a filler stands between a word that needs something after it
    /// ("have", "or", "for") and that something. What is compared or liked
    /// stays: "looks like rain", "or like this one", "so like I said".
    fn like_only_fills(&self, previous: &str, end: usize) -> bool {
        let next = &self.items[end + 1];
        // "so like I said", "but like we've discussed": the next words tell.
        let points_back = (2..=3).any(|step| {
            self.word_at(Some(end + step))
                .is_some_and(|word| LIKE_SAYING.contains(&word.as_str()))
        });
        if next.protected || points_back {
            return false;
        }
        let after = next.word();
        let after = after.as_str();
        (LIKE_AFTER.contains(&previous) && !LIKE_MEANT_BEFORE.contains(&after))
            || (after == "if" && !LIKE_IF_MEANT_AFTER.contains(&previous))
            || (LIKE_AFTER_CONJUNCTION.contains(&previous)
                && LIKE_CLAUSES.contains(&after)
                && next.punctuation().is_empty())
    }

    fn strip_closing_pauses(&mut self, index: usize) {
        while matches!(self.items[index].text.chars().last(), Some(',' | ';' | ':')) {
            self.items[index].text.pop();
        }
    }

    fn capitalize_first_letter(&mut self, index: usize) {
        let text = &self.items[index].text;
        let mut characters = text.chars();
        let Some(first) = characters.next() else {
            return;
        };
        if !first.is_lowercase() {
            return;
        }
        let capitalized: String = first.to_uppercase().chain(characters).collect();
        self.items[index].text = capitalized;
    }

    // Pass 4: paragraph commands

    fn apply_paragraph_commands(&mut self) -> bool {
        let mut changed = false;
        let mut index = 0;
        while index < self.items.len() {
            let Some(length) = self.paragraph_command_length(index) else {
                index += 1;
                continue;
            };
            let last = index + length - 1;
            let has_before = index > 0;
            let has_after = last + 1 < self.items.len();

            if has_before && !self.items[index - 1].protected && !self.ends_sentence(index - 1) {
                self.strip_closing_pauses(index - 1);
                self.items[index - 1].text.push('.');
            }
            self.remove(index, last);
            if has_before && has_after {
                self.items[index].separator = "\n\n".to_string();
            }
            if index < self.items.len() && !self.items[index].protected {
                self.capitalize_first_letter(index);
            }
            changed = true;
        }
        changed
    }

    /// How many tokens a paragraph command starting at `index` spans, when
    /// punctuation sets it apart: "…point. New paragraph. Second…" is a command,
    /// "added a new paragraph about…" is a sentence.
    fn paragraph_command_length(&self, index: usize) -> Option<usize> {
        for command in PARAGRAPH_COMMANDS {
            let last = index + command.len() - 1;
            if last >= self.items.len() {
                continue;
            }
            let tokens = &self.items[index..=last];
            let matches = tokens.iter().all(|token| !token.protected)
                && tokens
                    .iter()
                    .zip(command.iter())
                    .all(|(token, word)| token.word() == *word)
                && tokens[..tokens.len() - 1]
                    .iter()
                    .all(|token| token.punctuation().is_empty());
            if !matches {
                continue;
            }
            let apart_before = index == 0 || !self.items[index - 1].punctuation().is_empty();
            let apart_after =
                last == self.items.len() - 1 || !self.items[last].punctuation().is_empty();
            if apart_before && apart_after {
                return Some(command.len());
            }
        }
        None
    }

    // Pass 3: stutters

    /// Remove every word that broke off before it was said whole: "s s small",
    /// "th that", "you c you can", "it it's". What follows opens the sentence
    /// when the broken piece did.
    fn remove_broken_off(&mut self) -> bool {
        let english = self.reads_as_english() && !self.um_is_a_word();
        let russian = !cyrillic::is_not_russian(&self.rendered());
        let letters_are_meant = english && self.speaks_of_letters();
        let mut changed = false;
        let mut index = 0;
        while index + 1 < self.items.len() {
            let length = english
                .then(|| self.broken_off_length(index, letters_are_meant))
                .flatten()
                .or_else(|| {
                    russian
                        .then(|| self.russian_broken_off_length(index))
                        .flatten()
                });
            let Some(length) = length else {
                index += 1;
                continue;
            };
            let opener = self.opens_sentence(index) && !self.items[index].starts_lowercase();
            self.remove(index, index + length - 1);
            if opener {
                self.capitalize_first_letter(index);
            }
            changed = true;
        }
        changed
    }

    /// Where the bare copies of the word at `index` end, when they start there
    /// and run on into another word in the same line.
    fn copies_end(&self, index: usize) -> Option<usize> {
        let token = &self.items[index];
        let word = token.word();
        // A capital inside a sentence is a letter's name or a name, and what
        // touches a protected span belongs to it: "the `n`th thread".
        if self.is_kept(token)
            || (index > 0 && token.separator.is_empty())
            || !(token.starts_lowercase() || token.is_first_person() || self.opens_sentence(index))
            || (index > 0
                && self.items[index - 1].word() == word
                && self.items[index - 1].punctuation().is_empty())
        {
            return None;
        }
        let mut end = index;
        while self.runs_on(end) && self.items[end + 1].word() == word {
            end += 1;
        }
        self.runs_on(end).then_some(end)
    }

    /// The word at `index` has no mark after it, and the next word stands in
    /// the same line, is no name and is not protected.
    fn runs_on(&self, index: usize) -> bool {
        self.items[index].punctuation().is_empty()
            && self.items.get(index + 1).is_some_and(|next| {
                !self.is_kept(next)
                    && (next.starts_lowercase() || next.is_first_person())
                    && !next.separator.is_empty()
                    && !has_line_break(&next.separator)
            })
    }

    /// How many tokens at `index` are a word broken off, in English.
    fn broken_off_length(&self, index: usize, letters_are_meant: bool) -> Option<usize> {
        let end = self.copies_end(index)?;
        let copies = end - index + 1;
        let word = self.items[index].word();
        let word = word.as_str();
        let next = self.items[end + 1].word();
        let next = next.as_str();
        let whole = stem(next);
        let opens = self.clause_opens(index);

        // "But it it's", "I I'm".
        if whole == word
            && whole != next
            && SUBJECT_PRONOUNS.contains(&word)
            && (opens || word == "i" && self.restarts_anywhere(index))
        {
            return Some(copies);
        }
        if letters_are_meant {
            return None;
        }
        // "in in in all", "if if if we".
        if copies >= 3 && THRICE_WORDS.contains(&word) {
            return (!COUNTED_FOLLOWERS.contains(&next)).then_some(copies - 1);
        }
        // "you c you can", "The d the design".
        if copies == 1 && self.restarts_around(index + 1) {
            return Some(2);
        }
        if !self.is_whole(end + 1, word, ENGLISH_CONSONANTS) {
            return None;
        }
        let previous = index
            .checked_sub(1)
            .map(|at| &self.items[at])
            .filter(|token| token.punctuation().is_empty())
            .map(Token::word)
            .unwrap_or_default();
        let previous = previous.as_str();
        // "There is a qu question", "what was qu questioned".
        if word == "qu"
            && whole.starts_with("question")
            && (SUBJECT_DETERMINERS.contains(&previous) || BE_VERBS.contains(&previous))
        {
            return Some(copies);
        }
        // "But w we want", "Yeah y you can".
        if LETTER_BEGINNINGS
            .iter()
            .any(|(letter, words)| *letter == word && words.contains(&whole))
            && opens
            && (word != "y" || !["so", "but", "because"].contains(&previous))
        {
            return Some(copies);
        }
        // "th that was", "pr pr probably", "I know wh what".
        let broke_off = BROKEN_BEGINNINGS.contains(&word) || (copies >= 2 && is_said_twice(word));
        let stands = if opens || KNOWING_VERBS.contains(&previous) {
            CLAUSE_STARTERS.contains(&whole)
        } else {
            self.follows_a_subject(index)
        };
        (broke_off && stands).then_some(copies)
    }

    /// "teacher and i i'll": not the numeral of "World War I I'm told about".
    fn restarts_anywhere(&self, index: usize) -> bool {
        index == 0 || {
            let before = &self.items[index - 1];
            !self.follows_a_name(index)
                && !before.is_single_letter()
                && !names_a_letter(&before.word())
                && !self.follows_a_russian_numbered_noun(index)
        }
    }

    /// "Открой раздел I I'll explain": the "I" at `index` is the number of the
    /// section.
    fn follows_a_russian_numbered_noun(&self, index: usize) -> bool {
        index > 0
            && self.items[index - 1].punctuation().is_empty()
            && crate::little_words::is_russian_numbered_noun(&self.items[index - 1].word())
    }

    /// The word at `index` broke off, and the one before it is said again after
    /// it, with the broken word whole behind: "you c you can".
    fn restarts_around(&self, index: usize) -> bool {
        let word = self.items[index - 1].word();
        let beginning = self.items[index].word();
        let (word, beginning) = (word.as_str(), beginning.as_str());
        RESTART_WORDS.contains(&word)
            && (BROKEN_BEGINNINGS.contains(&beginning)
                || (beginning.len() == 1
                    && ENGLISH_CONSONANTS.contains(beginning)
                    && !NAMED_LETTERS.contains(&beginning)))
            && self.runs_on(index)
            && self.items[index + 1].word() == word
            && self.runs_on(index + 1)
            && self.is_whole(index + 2, beginning, ENGLISH_CONSONANTS)
            // Any other one can close what is before it: "call it c it
            // compiles", "Next to the d the door opens".
            && (self.clause_opens(index - 1) || ["we", "they", "he", "she"].contains(&word))
    }

    /// The word before `index` is a subject, so a verb follows: "And I th
    /// think", "Then you t t type". Not "the i th", "call it th that".
    fn follows_a_subject(&self, index: usize) -> bool {
        if index == 0 || !self.items[index - 1].punctuation().is_empty() {
            return false;
        }
        let previous = self.items[index - 1].word();
        let previous = previous.as_str();
        let before = self.word_at(index.checked_sub(2)).unwrap_or_default();
        let before = before.as_str();
        if previous == "i" {
            return !["the", "every", "each"].contains(&before);
        }
        RESTART_PRONOUNS.contains(&previous)
            || (["you", "it"].contains(&previous)
                && (self.clause_opens(index - 1) || SUBJECT_LEADS.contains(&before)))
    }

    /// How many tokens at `index` are a Russian word broken off twice: "п п
    /// потом", "пр пр просто".
    fn russian_broken_off_length(&self, index: usize) -> Option<usize> {
        let end = self.copies_end(index).filter(|&end| end > index)?;
        let word = self.items[index].word();
        let word = word.as_str();
        if !is_beginning(word, RUSSIAN_CONSONANTS)
            || (word.chars().count() == 1 && !RUSSIAN_BEGINNINGS.contains(&word))
            || !self.is_whole(end + 1, word, RUSSIAN_CONSONANTS)
        {
            return None;
        }
        // "две н н", "пять л л", "в п п": letters, a measure, a name.
        let stands = self.opens_sentence(index)
            || RUSSIAN_LEADS.contains(&self.items[index - 1].word().as_str());
        let spelled = self
            .items
            .iter()
            .any(|token| LETTER_WORDS.contains(&token.word().as_str()));
        (stands && !spelled).then_some(end - index + 1)
    }

    /// The word at `index` is `beginning` said whole: longer, in small letters
    /// only, with a vowel.
    fn is_whole(&self, index: usize, beginning: &str, consonants: &str) -> bool {
        let word = self.items[index].word();
        let word = stem(&word);
        word.len() > beginning.len()
            && word.starts_with(beginning)
            && word
                .chars()
                .all(|c| c.is_ascii_lowercase() || ('а'..='я').contains(&c) || c == 'ё')
            && !word.chars().all(|c| consonants.contains(c))
    }

    /// A repeat across a comma with no hesitation between: "It, it crashes",
    /// "Can we, can we move", "I don't, I don't know", or with no pause at all:
    /// "we need to we need to finish". The second copy runs on into the
    /// sentence ("No, no, no." stays).
    fn collapse_comma_restarts(&mut self) -> bool {
        let mut changed = false;
        let mut index = 0;
        while index + 1 < self.items.len() {
            let restart = if self.is_kept(&self.items[index]) {
                None
            } else if self.items[index].punctuation().is_empty() {
                self.bare_restart_length(index)
            } else {
                self.comma_restart_length(index)
            };
            let Some(length) = restart else {
                index += 1;
                continue;
            };
            let start = index + 1 - length;
            if self.quoted_restart(start, index) {
                index += 1;
                continue;
            }
            let opener = self.opens_sentence(start) && !self.items[start].starts_lowercase();
            self.remove(start, index);
            if opener && start < self.items.len() && !self.items[start].protected {
                self.capitalize_first_letter(start);
            }
            changed = true;
            index = start;
        }
        changed
    }

    /// How many words ending at `index`, a comma after them, are said again
    /// right after: "It, it crashes", "Honestly, we, we", "for the, for the
    /// one", "we need to, we need to", "I think we, we should" — not "you and
    /// I, I think", "you and I, and I mean this", nor the "no" of "Не, не
    /// надо".
    fn comma_restart_length(&self, index: usize) -> Option<usize> {
        if !self.items[index].ends_with_comma() {
            return None;
        }
        self.repeated_length(index, index + 1, false)
            .filter(|&length| {
                let tail = &self.items[index + length];
                let start = index + 1 - length;
                let last = self.items[index].word();
                let last = last.as_str();
                let clause_start = self.opens_sentence(start)
                    || self.items[start - 1].ends_with_comma()
                    || (length >= 2 && COMMA_STUTTER_WORDS.contains(&last))
                    || (length >= 2
                        && PAUSE_COMMA_WORDS.contains(&last)
                        && !AND_WORDS.contains(&self.items[start].word().as_str()))
                    || (length == 1
                        && RESTART_PRONOUNS.contains(&last)
                        && !JOINING_WORDS.contains(&self.items[index - 1].word().as_str()));
                let answers_no = length == 1 && last == "не";
                clause_start
                    && !answers_no
                    && tail.punctuation().is_empty()
                    && !self.items[index + 1..=index + length]
                        .iter()
                        .any(|token| self.is_kept(token))
            })
    }

    /// How many words ending at `end` are said again right after with no
    /// pause: "we need to we need to finish", "the main thing the main thing
    /// is". Two words or more, no number and no name, the second copy running
    /// on into something new ("again and again and again", "back to back to
    /// back" stay), not opening with "and" ("you and I and I mean"), and the
    /// first copy stopping where a phrase cannot end, three words long, or
    /// opening the sentence with a subject or a question: "Can you can you",
    /// "Мы решили мы решили".
    fn bare_restart_length(&self, end: usize) -> Option<usize> {
        (2..=4).rev().find(|&length| {
            if end + 1 < length || end + length + 1 >= self.items.len() {
                return false;
            }
            let start = end + 1 - length;
            let opens = self.opens_sentence(start);
            let first = &self.items[start..=end];
            let second = &self.items[end + 1..=end + length];
            let named = |offset: usize, token: &Token| {
                token.starts_uppercase() && !token.is_first_person() && !(offset == 0 && opens)
            };
            let matches = first
                .iter()
                .zip(second.iter())
                .all(|(a, b)| a.word() == b.word())
                && first.iter().all(|token| token.punctuation().is_empty())
                && second.iter().all(|token| token.punctuation().is_empty())
                && !first.iter().any(|token| self.is_kept(token))
                && !second.iter().any(|token| self.is_kept(token))
                && !first
                    .iter()
                    .any(|token| token.text.chars().any(|c| c.is_ascii_digit()))
                && !first
                    .iter()
                    .enumerate()
                    .any(|(offset, token)| named(offset, token))
                && !second
                    .iter()
                    .any(|token| token.starts_uppercase() && !token.is_first_person())
                // One word four times is weight or grammar: "had had had had".
                && first.iter().any(|token| token.word() != first[0].word())
                && !["and", "or", "but", "nor"].contains(&self.items[end].word().as_str())
                && !AND_WORDS.contains(&self.items[start].word().as_str())
                && self.items[end + length + 1].word() != self.items[start].word();
            if !matches {
                return false;
            }
            let last = self.items[end].word();
            PAUSE_COMMA_WORDS.contains(&last.as_str())
                || UNFINISHED_WORDS.contains(&last.as_str())
                || length >= 3
                || SHORTENED_SUBJECTS.contains(&self.items[start].word().as_str())
                || (opens && RESTART_OPENERS.contains(&self.items[start].word().as_str()))
        })
    }

    fn quoted_restart(&self, start: usize, end: usize) -> bool {
        let mut left = start;
        while left > 0 && !self.ends_sentence(left - 1) {
            left -= 1;
        }
        if left == start {
            return false;
        }
        let mut right = end;
        while right + 1 < self.items.len() && !self.ends_sentence(right) {
            right += 1;
        }
        crate::literal::quoted(
            &self.items[left..start],
            &self.items[start],
            &self.items[end + 1..right + 1],
            false,
            |t| &t.text,
            Token::word,
        )
    }

    fn collapse_stutters(&mut self) -> bool {
        let mut changed = false;
        let mut index = 1;
        while index < self.items.len() {
            if !self.is_stutter(index) || self.quoted_restart(index - 1, index) {
                index += 1;
                continue;
            }
            let punctuation = self.items[index].punctuation().to_string();
            if self.items[index - 1].ends_with_comma() {
                self.items[index - 1].text.pop();
            }
            self.items[index - 1].text.push_str(&punctuation);
            self.items.remove(index);
            changed = true;
        }
        changed
    }

    fn is_the_speaker(&self, index: usize) -> bool {
        self.items[index].punctuation().is_empty()
            && self
                .word_at(Some(index + 1))
                .is_some_and(|next| pronoun::follows_a_doubled_one(&next.replace('\u{2019}', "'")))
            && (index < 2 || !names_a_letter(&self.items[index - 2].word()))
            && self.reads_as_english()
            && !self.um_is_a_word()
    }

    fn is_stutter(&self, index: usize) -> bool {
        let previous = &self.items[index - 1];
        let current = &self.items[index];
        if self.is_kept(previous)
            || self.is_kept(current)
            || previous.word() != current.word()
            || has_line_break(&current.separator)
        {
            return false;
        }
        let word = current.word();
        // Laughter: "He he, that's funny", "He he he." — a run of "he" that
        // opens a sentence and ends with punctuation.
        if word == "he" {
            let mut first = index - 1;
            let mut last = index;
            while first > 0 && self.items[first - 1].word() == "he" {
                first -= 1;
            }
            while last + 1 < self.items.len()
                && self.items[last].punctuation().is_empty()
                && self.items[last + 1].word() == "he"
            {
                last += 1;
            }
            if self.opens_sentence(first) && !self.items[last].punctuation().is_empty() {
                return false;
            }
        }
        // A different case in mid-sentence is a different word: "220 В в сети".
        if previous.starts_uppercase() != current.starts_uppercase()
            && !self.opens_sentence(index - 1)
        {
            return false;
        }
        // Lowercase "i" can also be a conjunction in Polish or a numeral.
        if word == "i"
            && (self.follows_a_name(index - 1)
                || self.follows_a_russian_numbered_noun(index - 1)
                || !(previous.text.starts_with('I') && current.text.starts_with('I'))
                    && !self.is_the_speaker(index))
        {
            return false;
        }
        // A spelled letter: "spelled A A R O N".
        let spelled = |token: &Token| token.is_single_letter() && token.starts_uppercase();
        if word.chars().count() == 1
            && current.starts_uppercase()
            && ((index >= 2 && spelled(&self.items[index - 2]))
                || self.items.get(index + 1).is_some_and(spelled))
        {
            return false;
        }
        // A rhyme or notes: "a a b b".
        if word == "a"
            && [index.checked_sub(2), Some(index + 1)]
                .into_iter()
                .flatten()
                .filter_map(|at| self.items.get(at))
                .any(Token::is_consonant)
        {
            return false;
        }
        let shortened = SHORTENED_SUBJECTS.contains(&word.replace('\u{2019}', "'").as_str());
        if previous.punctuation().is_empty() {
            if shortened {
                return true;
            }
            if RUN_ON_STUTTER_WORDS.contains(&word.as_str()) {
                return current.punctuation().is_empty()
                    && (!ENGLISH_STUTTER_WORDS.contains(&word.as_str())
                        || self.reads_as_english());
            }
            let written = word.replace('\u{2019}', "'");
            if ENGLISH_RUN_ON_STUTTER_WORDS.contains(&written.as_str()) {
                // "Use and and or" and "the keyword from from" name the word.
                let named = CODE_WORDS.contains(&word.as_str())
                    && (self.speaks_of_letters()
                        || self
                            .word_at(Some(index + 1))
                            .is_some_and(|next| ["and", "or", "not"].contains(&next.as_str())));
                // "My my" opening a sentence is said in wonder.
                return current.punctuation().is_empty()
                    && !named
                    && !(word == "my" && self.opens_sentence(index - 1))
                    && self.reads_as_english();
            }
            if CLAUSE_OPENING_STUTTER_WORDS.contains(&word.as_str()) {
                return current.punctuation().is_empty()
                    && self.is_a_subject(index - 1)
                    && self.reads_as_english();
            }
            return STUTTER_WORDS.contains(&word.as_str());
        }
        if previous.punctuation() != "," {
            return false;
        }
        // "не, не" inside a sentence; opening one, "Не, не надо" says no.
        if shortened
            || COMMA_STUTTER_WORDS.contains(&word.as_str())
            || (word == "не" && !self.opens_sentence(index - 1))
        {
            return true;
        }
        self.opens_sentence(index - 1) && OPENING_COMMA_STUTTER_WORDS.contains(&word.as_str())
    }
}

#[cfg(test)]
mod tests {
    use super::{clean, protected_words, PromptMode};
    use std::collections::HashSet;

    fn plain(text: &str) -> String {
        clean(text, true, &HashSet::new(), PromptMode::Verbatim)
    }

    /// "i" is a word in Polish and a numeral after "part".
    #[test]
    fn a_small_pronoun_said_twice_collapses() {
        for (said, written) in [
            (
                "yeah so we need it i i think this is it",
                "yeah so we need it i think this is it",
            ),
            (
                "the design is great i i love them all",
                "the design is great i love them all",
            ),
            (
                "we could take the blue one and i i'll order it",
                "we could take the blue one and i'll order it",
            ),
            (
                "Now I I'm sure that this works.",
                "Now I'm sure that this works.",
            ),
        ] {
            assert_eq!(plain(said), written);
        }
        for text in [
            "Chcę to zrobić i i tak zrobię.",
            "Read part i i know about that.",
            "Read part i i of the book when you can.",
            "Открой раздел I I'll explain the rest.",
            "Открой раздел I I know the rest.",
            "Открой раздел i i know the rest.",
            "Раздел I I think is the best.",
            "Открой главу I I'm on the next page.",
            "Смотри приложение I I'll send the file.",
            "The letters a i i think are there.",
            "A war like World War I I'm told about.",
            "Before you run it it's slow.",
        ] {
            assert_eq!(plain(text), text);
        }
    }

    /// Broken-off letters elsewhere in a take say nothing about its hesitations.
    #[test]
    fn a_doubled_hesitation_goes_in_a_take_with_letters_too() {
        for (said, written) in [
            (
                "double check the build and uh uh send it when you can",
                "double check the build and send it when you can",
            ),
            (
                "s so we need b better lights and uh uh uh a table there",
                "s so we need b better lights and a table there",
            ),
            (
                "Press the green key uh uh and wait for the sound.",
                "Press the green key and wait for the sound.",
            ),
        ] {
            assert_eq!(plain(said), written);
        }
        for text in [
            "You make the sound uh uh uh when you think.",
            "The word is uh uh in their language.",
            "For her uh uh means no, you know.",
            "Is this the right key? Uh uh.",
            "Uh uh, that's not the word.",
        ] {
            assert_eq!(plain(text), text);
        }
    }

    /// "for" inside a taught name is no name of its own.
    #[test]
    fn a_joining_word_inside_a_taught_name_is_still_a_stutter() {
        let words = protected_words(["Tools For Schools"]);
        assert!(words.contains("tools") && words.contains("schools"));
        assert!(!words.contains("for"));
        assert!(protected_words(["For For"]).contains("for"));
    }

    /// The same cases as `CleanVerbatimTests.swift`. The conformance fixtures
    /// check the two against each other through the whole pipeline; these keep
    /// the stage readable on its own.
    #[test]
    fn removes_what_was_not_meant() {
        let cases = [
            ("Um, so the build passed.", "So the build passed."),
            ("We should, um, ship it.", "We should ship it."),
            ("Don't, uh, deploy on Friday.", "Don't deploy on Friday."),
            (
                "Мы, э, думаем, что, ээ, надо подождать.",
                "Мы думаем, что надо подождать.",
            ),
            ("Send me the, uh, the report.", "Send me the report."),
            (
                "Set the values to 10, 20, um, 30.",
                "Set the values to 10, 20, 30.",
            ),
            ("Set it to 10, um, 30.", "Set it to 10, 30."),
            ("I need you to um, fix it.", "I need you to fix it."),
            ("Ship it, um uh, now", "Ship it now"),
            ("We should um uh, ship it.", "We should ship it."),
            ("Купи хлеб, молоко, э, сыр.", "Купи хлеб, молоко, сыр."),
            ("Uh , the build passed.", "The build passed."),
            ("Ship it , uh , now", "Ship it now"),
            ("Я, э, не уверен.", "Я не уверен."),
            ("Es geht um, äh, Geld.", "Es geht um Geld."),
            (
                "Um, the battery will die soon.",
                "The battery will die soon.",
            ),
            ("Um, I studied at MIT.", "I studied at MIT."),
            ("I, I really think so.", "I really think so."),
            ("Я, я думаю.", "Я думаю."),
            ("The, the answer is yes.", "The answer is yes."),
            (
                "Meet at 3 p.m. Bring snacks. Scratch that. Bring drinks.",
                "Meet at 3 p.m. Bring drinks.",
            ),
            (
                "Are we shipping today? No. Scratch that. Yes.",
                "Are we shipping today? Yes.",
            ),
            ("We meet at 5. Scratch that. We meet at 6.", "We meet at 6."),
            (
                "I met Dr. Smith today. Scratch that. I met nobody.",
                "I met nobody.",
            ),
            ("Can we ship? No. Uh, not yet.", "Can we ship? No. Not yet."),
            ("He said no. Uh. Then he left.", "He said no. Then he left."),
            (
                "I will scratch that off the list, scratch that, I will keep it.",
                "I will keep it.",
            ),
            (
                "First paragraph.\r\n\r\nUh, second paragraph.",
                "First paragraph.\r\n\r\nSecond paragraph.",
            ),
            (
                "Um, so that the deploy failed. Ah, scratch that, the deploy passed.",
                "The deploy passed.",
            ),
        ];
        for (input, expected) in cases {
            assert_eq!(plain(input), expected, "input: {input:?}");
        }
    }

    #[test]
    fn keeps_what_was_meant() {
        let unchanged = [
            "Benenne die Funktion um.",
            "Quantos? Um, por favor.",
            "Dreh dich um, bitte.",
            "Ljudski um, kao i tijelo, treba odmor.",
            "Comprei só um, mas era caro.",
            "Ich will you to um, fix it.",
            "Format the date as dd mmm yyyy.",
            "Гласные: а, о, у, э, ы.",
            "Use a 3 mm drill bit and a 10 mm bolt.",
            "We trained an HMM on the data.",
            "Uh huh, ship it.",
            "Mm hmm, sounds good.",
            "Uh oh, the deploy failed.",
            "I told you you were right.",
            "When I saw it it was broken.",
            "Zmienne i i j są indeksami.",
            "Use i I mean j.",
            "My my, how you have grown.",
            "Read the\nthe report",
            "Try it, it works.",
            "What it is is a mess.",
            "No, no, no.",
            "Please scratch that line from the file.",
            "Run `uh` now.",
            "",
            "   ",
            "Hello,  world.",
        ];
        for text in unchanged {
            assert_eq!(plain(text), text, "input: {text:?}");
        }
    }

    #[test]
    fn dictionary_words_are_kept() {
        let words = protected_words(["The The", "Hmm Labs"]);
        assert_eq!(
            clean("I love The The band.", true, &words, PromptMode::Verbatim),
            "I love The The band."
        );
        assert_eq!(
            clean("I work at Hmm Labs.", true, &words, PromptMode::Verbatim),
            "I work at Hmm Labs."
        );
    }

    #[test]
    fn a_meeting_keeps_corrections_and_interjections() {
        let none = HashSet::new();
        assert_eq!(
            clean(
                "Um, the deploy failed. Scratch that. It passed.",
                false,
                &none,
                PromptMode::Verbatim
            ),
            "The deploy failed. Scratch that. It passed."
        );
        assert_eq!(clean("Hmm?", false, &none, PromptMode::Verbatim), "Hmm?");
    }

    /// Review round 3: every case a skeptic reproduced, as in
    /// `CleanVerbatimTests.swift`.
    #[test]
    fn review_round_three() {
        let cases = [
            (
                "I opened an MR. Ping the team about it. Scratch that.",
                "I opened an MR.",
            ),
            (
                "Review the MR. Merge it after lunch. Scratch that, merge it tomorrow.",
                "Review the MR. Merge it tomorrow.",
            ),
            (
                "Set the timeout to 500 ms. Use three retries. Scratch that.",
                "Set the timeout to 500 ms.",
            ),
            (
                "I asked the Mrs. She said no. Scratch that, she said yes.",
                "I asked the Mrs. She said yes.",
            ),
            ("Install MS. Office is great. Scratch that.", "Install MS."),
            ("Is it ready? No, scratch that, yes.", "Is it ready? Yes."),
            ("Ship it today. No, scratch that.", ""),
            (
                "Invite Anna, um, Maria and Bob.",
                "Invite Anna, Maria and Bob.",
            ),
            (
                "Пригласи Анну, э, Марию и Бориса.",
                "Пригласи Анну, Марию и Бориса.",
            ),
            ("I'm sorry, um, I love you.", "I'm sorry, I love you."),
            (
                "Hi John, um, can you review this?",
                "Hi John, can you review this?",
            ),
            ("Yes, um, that works for me.", "Yes, that works for me."),
            ("Да, ээ, это работает.", "Да, это работает."),
            (
                "We need milk, um, eggs and bread.",
                "We need milk, eggs and bread.",
            ),
            ("Купи хлеб, э, молоко и сыр.", "Купи хлеб, молоко и сыр."),
            (
                "Мы думаем, ээ, что надо подождать.",
                "Мы думаем, что надо подождать.",
            ),
            ("The build, uh, failed.", "The build failed."),
            ("Well, um, the build failed.", "The build failed."),
            (
                "We should, um, ship and celebrate.",
                "We should ship and celebrate.",
            ),
            (
                "Stell die Config um, that should fix it.",
                "Stell die Config um, that should fix it.",
            ),
            ("And I um, think that works.", "And I think that works."),
            (
                "Handle the edge cases, e.g. uh, empty input.",
                "Handle the edge cases, e.g. empty input.",
            ),
            (
                "Нужно всё переписать, т.е. э, начать заново.",
                "Нужно всё переписать, т.е. начать заново.",
            ),
            (
                "I think... uh, maybe tomorrow.",
                "I think... maybe tomorrow.",
            ),
            (
                "Let's meet at 10 a.m. uh, on Monday.",
                "Let's meet at 10 a.m. on Monday.",
            ),
            (
                "Meet me at 5 p.m. on Monday, scratch that, on Tuesday.",
                "Meet me at 5 p.m. on Tuesday.",
            ),
            (
                "Compare tea vs. coffee, scratch that, water.",
                "Compare tea vs. water.",
            ),
            ("I'll be there by 9 a.m., uh.", "I'll be there by 9 a.m."),
            ("Bring plates, cups, etc., uh.", "Bring plates, cups, etc."),
            (
                "If I were you I'd uh scratch that.",
                "If I were you I'd scratch that.",
            ),
            ("Гласные: а, о, у, э", "Гласные: а, о, у, э"),
            ("Date formats: dd, mm, mmm", "Date formats: dd, mm, mmm"),
            ("Напряжение 220 В в сети.", "Напряжение 220 В в сети."),
            (
                "After World War I I moved to Paris.",
                "After World War I I moved to Paris.",
            ),
            ("Then I I moved to Paris.", "Then I moved to Paris."),
            ("Um hmm.", "Um hmm."),
            ("Um hmm, sounds good.", "Um hmm, sounds good."),
            (
                "Um hmm, that's the plan you know.",
                "Um hmm, that's the plan you know.",
            ),
            ("Read the the report", "Read the the report"),
            (
                "First paragraph. Uh, second paragraph.",
                "First paragraph. Second paragraph.",
            ),
        ];
        for (input, expected) in cases {
            assert_eq!(plain(input), expected, "input: {input:?}");
        }
        let words = protected_words(["commit в", "The The"]);
        assert_eq!(words, HashSet::from(["the".to_string()]));
    }

    /// Review round 4, as in `CleanVerbatimTests.swift`.
    #[test]
    fn review_round_four() {
        let cases = [
            (
                "Is it ready? Uh. No, scratch that, yes.",
                "Is it ready? Yes.",
            ),
            ("Is it ready? Hmm. No, scratch that.", "Is it ready?"),
            (
                "She asked, \"Is it ready?\" No, scratch that, yes.",
                "She asked, \"Is it ready?\" Yes.",
            ),
            ("Is it ready?! No, scratch that, yes.", "Is it ready?! Yes."),
            (
                "I live at 5 Main Dr. The house is blue. Scratch that.",
                "I live at 5 Main Dr.",
            ),
            (
                "We met the new Prof. She seems nice. Scratch that.",
                "We met the new Prof.",
            ),
            (
                "Done. 3 tests failed. Scratch that, all passed.",
                "Done. All passed.",
            ),
            (
                "Okay. \"Ship it\" was the plan. Scratch that, we wait.",
                "Okay. We wait.",
            ),
            (
                "Thanks, John, um, see you tomorrow.",
                "Thanks, John, see you tomorrow.",
            ),
            ("Okay, Mike, um, I will check.", "Okay, Mike, I will check."),
            ("Hi, Anna, um, quick question.", "Hi, Anna, quick question."),
            ("Ну, э, Sentry, э, упал.", "Sentry упал."),
            (
                "We'll ship it on Friday, uh scratch that, on Monday.",
                "On Monday.",
            ),
            ("Ship it today, uh scratch that.", ""),
            (
                "Ship it on Friday. Scratch that uh, on Monday.",
                "On Monday.",
            ),
            ("Send it to Anna, um scratch that, to Bob.", "To Bob."),
            ("I think that um um um um", "I think that"),
            (
                "So I'm um, not sure about that.",
                "I'm not sure about that.",
            ),
            (
                "I think I'll um, call you tomorrow.",
                "I think I'll call you tomorrow.",
            ),
            ("Гласные: а́, о́, у́, э, ы́.", "Гласные: а́, о́, у́, э, ы́."),
        ];
        for (input, expected) in cases {
            assert_eq!(plain(input), expected, "input: {input:?}");
            assert_eq!(plain(&plain(input)), expected, "idempotent: {input:?}");
        }
    }

    /// Review round 5, as in `CleanVerbatimTests.swift`.
    #[test]
    fn review_round_five() {
        let cases = [
            ("No, no, um, that's wrong.", "No, no, that's wrong."),
            ("Well, actually, um, I think so.", "Actually, I think so."),
            ("Да, конечно, э, сделаю.", "Да, конечно, сделаю."),
            ("Okay, this, uh, looks good.", "This looks good."),
            ("Yes, it, um, works now.", "Yes, it works now."),
            ("Ну, это, э, работает.", "Это работает."),
            (
                "Yes, rename, um, it to FooBar.",
                "Yes, rename it to FooBar.",
            ),
            (
                "Thanks, um, for the quick reply.",
                "Thanks for the quick reply.",
            ),
            ("Sorry, uh, for the delay.", "Sorry for the delay."),
            ("Спасибо, э, за помощь.", "Спасибо за помощь."),
            (
                "Okay, thanks, uh, for the quick reply.",
                "Okay, thanks for the quick reply.",
            ),
            (
                "Let me know if that works for you, um.",
                "Let me know if that works for you.",
            ),
            (
                "We should ship it on Friday, um.",
                "We should ship it on Friday.",
            ),
            ("Um, I don't know, um.", "I don't know."),
            ("Надо подождать, э.", "Надо подождать."),
            ("Is it ready, um?", "Is it ready?"),
            ("Гласные: а, о, у, э.", "Гласные: а, о, у, э."),
            ("Quero mais, um.", "Quero mais, um."),
            ("Date formats: dd, mm, mmm.", "Date formats: dd, mm, mmm."),
            ("The The um, build failed.", "The build failed."),
            ("We We um, should ship it.", "We should ship it."),
            (
                "I met Dr. Will Smith today. Scratch that. I met nobody.",
                "I met nobody.",
            ),
            (
                "Call Ms. May tomorrow, scratch that, call her today.",
                "Call her today.",
            ),
            ("Ask Dr. Will Jones about it, scratch that.", ""),
            (
                "We met the new Prof. Students love her. Scratch that.",
                "We met the new Prof.",
            ),
        ];
        for (input, expected) in cases {
            assert_eq!(plain(input), expected, "input: {input:?}");
            assert_eq!(plain(&plain(input)), expected, "idempotent: {input:?}");
        }
    }

    /// Review round 6, as in `CleanVerbatimTests.swift`.
    #[test]
    fn review_round_six() {
        let cases = [
            ("Купи хлеб, ээ, молоко, сыр.", "Купи хлеб, молоко, сыр."),
            (
                "Invite Anna, um, Maria, and Bob.",
                "Invite Anna, Maria, and Bob.",
            ),
            (
                "Add tests for login, uh, signup, and logout.",
                "Add tests for login, signup, and logout.",
            ),
            ("I met John, um, Paul.", "I met John, Paul."),
            (
                "Thank you, um, I'll take a look.",
                "Thank you, I'll take a look.",
            ),
            (
                "Thank you um, I'll take a look.",
                "Thank you, I'll take a look.",
            ),
            (
                "Refactor the function, uh, it's too long.",
                "Refactor the function, it's too long.",
            ),
            (
                "Let's use SQLite for now, um, it's simpler.",
                "Let's use SQLite for now, it's simpler.",
            ),
            (
                "Я не знаю, ээ, может быть завтра.",
                "Я не знаю, может быть завтра.",
            ),
            (
                "Anna, um, can you review my PR?",
                "Anna, can you review my PR?",
            ),
            (
                "Claude, um, please refactor this function.",
                "Claude, please refactor this function.",
            ),
            (
                "Коллеги, ээ, завтра созвон в десять.",
                "Коллеги, завтра созвон в десять.",
            ),
            ("Hey team, um, quick update.", "Hey team, quick update."),
            (
                "However, um, the tests still fail.",
                "However, the tests still fail.",
            ),
            ("Кстати, ээ, я забыл ключи.", "Кстати, я забыл ключи."),
            (
                "Well, basically, um, we ship it on Friday.",
                "Basically, we ship it on Friday.",
            ),
            ("Ну, короче, э, давай завтра.", "Давай завтра."),
            (
                "Hi everyone, um, thanks for joining.",
                "Hi everyone, thanks for joining.",
            ),
            (
                "Привет, ребята, э, есть минутка?",
                "Привет, ребята, есть минутка?",
            ),
            (
                "Dear John, um, thanks for the note.",
                "Dear John, thanks for the note.",
            ),
            ("Honestly, um, I'm not sure.", "Honestly, I'm not sure."),
            ("So Sentry, uh, is down.", "So Sentry is down."),
            ("Es geht um, äh, Geld.", "Es geht um Geld."),
            ("It's a, uh, a memory leak.", "It's a memory leak."),
            ("I'm, uh, I'm not sure.", "I'm not sure."),
            (
                "I want you to, uh, to add logging.",
                "I want you to add logging.",
            ),
            (
                "Write a function that, um, that returns the sum.",
                "Write a function that returns the sum.",
            ),
            ("Это, э, это баг.", "Это баг."),
            ("Can you, um, can you check it?", "Can you check it?"),
            (
                "Make sure, um, make sure it compiles.",
                "Make sure it compiles.",
            ),
            ("Я хотел, э, я хотел сказать.", "Я хотел сказать."),
            ("It's, um, it's not ready.", "It's not ready."),
            (
                "I, um, I think we should ship it.",
                "I think we should ship it.",
            ),
            ("Я, э, я думаю, что да.", "Я думаю, что да."),
            ("Давай в, э, в субботу.", "Давай в субботу."),
            ("We need a, um, a new plan.", "We need a new plan."),
            ("И, э, и потом мы уйдём.", "И потом мы уйдём."),
            ("Can you come at 9 a.m., um?", "Can you come at 9 a.m.?"),
            ("Is it ready by 5 p.m., uh?", "Is it ready by 5 p.m.?"),
            ("Hi Anna, Dr. Lee is here. Scratch that.", ""),
            (
                "I asked the team. Dr. Smith said no. Scratch that.",
                "I asked the team.",
            ),
            (
                "On Monday Dr. Smith called. Scratch that, on Tuesday.",
                "On Tuesday.",
            ),
            ("Invite Anna, Dr. Smith and Bob. Scratch that.", ""),
            (
                "Call Dr. Uh scratch that, call the nurse.",
                "Call the nurse.",
            ),
            (
                "Book it with Dr. Scratch that. Book it with the nurse.",
                "Book it with the nurse.",
            ),
            (
                "That's the plan. Um. Let's see what you think.",
                "That's the plan. Let's see what you think.",
            ),
            (
                "I don't know. Um... maybe you should ask them.",
                "I don't know. Maybe you should ask them.",
            ),
            ("Is it safe to merge? Uh uh.", "Is it safe to merge? Uh uh."),
            ("Nuh uh, that's not true.", "Nuh uh, that's not true."),
            ("Uh uh, don't merge that.", "Uh uh, don't merge that."),
            (
                "The old migration is broken. Scratch that? Or fix it?",
                "The old migration is broken. Scratch that? Or fix it?",
            ),
            (
                "If I say, scratch that, it should delete the sentence.",
                "If I say, scratch that, it should delete the sentence.",
            ),
            (
                "When the user says, scratch that, remove the last sentence.",
                "When the user says, scratch that, remove the last sentence.",
            ),
            (
                "Use the format dd, mmm, yyyy.",
                "Use the format dd, mmm, yyyy.",
            ),
            (
                "The date tokens are dd, mmm, and yyyy.",
                "The date tokens are dd, mmm, and yyyy.",
            ),
            ("He he, that's funny.", "He he, that's funny."),
            ("He he he, nice one.", "He he he, nice one."),
            ("Гласные: а, о, у, э, ы.", "Гласные: а, о, у, э, ы."),
            ("Ask me and I I.", "Ask me and I."),
            ("The the the deploy failed.", "The deploy failed."),
        ];
        for (input, expected) in cases {
            assert_eq!(plain(input), expected, "input: {input:?}");
            assert_eq!(plain(&plain(input)), expected, "idempotent: {input:?}");
        }
    }

    /// Round eight: the comma before a hesitation goes unless something
    /// keeps it, measured on a judged corpus; restarts across a hesitation;
    /// letters set against letters.
    #[test]
    fn review_round_eight() {
        let cases = [
            ("Try it, um, it works.", "Try it, it works."),
            (
                "Ask Uma, uh, Uma knows the answer.",
                "Ask Uma, Uma knows the answer.",
            ),
            (
                "That's very, um, very kind of you.",
                "That's very, very kind of you.",
            ),
            (
                "Мы обсудили бюджет, э, бюджет утвердили в пятницу.",
                "Мы обсудили бюджет, бюджет утвердили в пятницу.",
            ),
            (
                "I bought milk, uh, milk is expensive now.",
                "I bought milk, milk is expensive now.",
            ),
            (
                "Version 10, um, 10 users signed up.",
                "Version 10, 10 users signed up.",
            ),
            (
                "I sent the file, um, file names are wrong.",
                "I sent the file, file names are wrong.",
            ),
            (
                "Я отправил, ммм, отправил договор юристу.",
                "Я отправил договор юристу.",
            ),
            (
                "Не длиннее пятнадцати, ээ, пятнадцати секунд.",
                "Не длиннее пятнадцати секунд.",
            ),
            (
                "Сделай отдельный, э, отдельный endpoint.",
                "Сделай отдельный endpoint.",
            ),
            ("So I, um, I think it's fine.", "I think it's fine."),
            ("It's a, um, an issue.", "It's an issue."),
            ("I gave it to the, to the team.", "I gave it to the team."),
            (
                "Between you and I, and I mean this, it's fine.",
                "Between you and I, and I mean this, it's fine.",
            ),
            (
                "The tests pass, um, and the build failed.",
                "The tests pass and the build failed.",
            ),
            (
                "Get milk, eggs, um, and the bread.",
                "Get milk, eggs, and the bread.",
            ),
            (
                "The API is done, uh, and the docs are live.",
                "The API is done, and the docs are live.",
            ),
            (
                "Call the vendor, uh, Sam has the number.",
                "Call the vendor, Sam has the number.",
            ),
            ("Пишется э, а не е.", "Пишется э, а не е."),
            (
                "Он сказал, э, а не пойти ли нам.",
                "Он сказал, а не пойти ли нам.",
            ),
            ("Напиши мне, э, если что.", "Напиши мне, если что."),
            ("Только, э, если успеем.", "Только если успеем."),
            (
                "Refer her to Dr. Haddad, uh, scratch that, to Dr. Moreau.",
                "To Dr. Moreau.",
            ),
            ("Не, не надо.", "Не, не надо."),
            ("Это не, не критично.", "Это не критично."),
            (
                "Use and and or instead of the symbols.",
                "Use and and or instead of the symbols.",
            ),
            ("Fruit, e.g., um, apples.", "Fruit, e.g., apples."),
            (
                "Нужен ноутбук, т. е., э, лёгкий.",
                "Нужен ноутбук, т. е. лёгкий.",
            ),
            ("Привет, ээ, хотел спросить.", "Привет, хотел спросить."),
            ("Марина, ээ, сказала, что да.", "Марина сказала, что да."),
            ("Маша, э, ты сделала?", "Маша, ты сделала?"),
            (
                "Я не буду, э, трогать модуль, пока нет тестов.",
                "Я не буду трогать модуль, пока нет тестов.",
            ),
            ("Eu queria uma, hmm, uma sopa.", "Eu queria uma sopa."),
            (
                "Can you, um, look at the failing test in auth.test.ts?",
                "Can you look at the failing test in auth.test.ts?",
            ),
            (
                "Добрый день, ээ, Наталья Сергеевна.",
                "Добрый день, Наталья Сергеевна.",
            ),
            (
                "Thanks, John, um, see you tomorrow.",
                "Thanks, John, see you tomorrow.",
            ),
            (
                "Я не знаю, ээ, может быть завтра.",
                "Я не знаю, может быть завтра.",
            ),
            (
                "На ревью три PR: от Лены, от Тимура, э, от Вадима.",
                "На ревью три PR: от Лены, от Тимура, от Вадима.",
            ),
            (
                "I booked the flights, uh, and Sam is handling the hotel.",
                "I booked the flights, and Sam is handling the hotel.",
            ),
            (
                "I like the red car, um, the one with stripes.",
                "I like the red car, the one with stripes.",
            ),
            (
                "Okay, if it fails, um, we roll back.",
                "If it fails, we roll back.",
            ),
            ("Okay, this, uh, looks good.", "This looks good."),
            (
                "I need, um, a new laptop, and a mouse.",
                "I need a new laptop, and a mouse.",
            ),
            (
                "Bring a tent, um, a warm jacket, and boots.",
                "Bring a tent, a warm jacket, and boots.",
            ),
            ("В общем, ээ, всё готово.", "Всё готово."),
            (
                "Of course, um, we can do that.",
                "Of course, we can do that.",
            ),
            (
                "Мы, эм, честно говоря, не ожидали.",
                "Мы, честно говоря, не ожидали.",
            ),
            (
                "Это, э, может быть, лучший вариант.",
                "Это, может быть, лучший вариант.",
            ),
            (
                "Сервер, который мы купили в мае, ээ, сломался.",
                "Сервер, который мы купили в мае, сломался.",
            ),
            (
                "Дом, который построили для, э, нас.",
                "Дом, который построили для нас.",
            ),
            (
                "The server, which we set up last week, um, crashed.",
                "The server, which we set up last week, crashed.",
            ),
            (
                "Tell me, which one, um, you want.",
                "Tell me, which one you want.",
            ),
            ("Высылаю, э, акт сверки.", "Высылаю акт сверки."),
            ("Думаю, э, это сработает.", "Думаю, это сработает."),
            (
                "Андрей, э, посмотри пулреквест.",
                "Андрей, посмотри пулреквест.",
            ),
            (
                "We're meeting with the, um, with Kowalski's team.",
                "We're meeting with Kowalski's team.",
            ),
            ("It's a, uh, it's an issue.", "It's an issue."),
            ("Put it in the, uh, in my bag.", "Put it in my bag."),
            ("Talk to the, um, to Anna.", "Talk to Anna."),
            (
                "It needs a 3 mm, uh, a 3 mm margin.",
                "It needs a 3 mm margin.",
            ),
            (
                "It fires every, every 15 minutes.",
                "It fires every 15 minutes.",
            ),
            (
                "Перенести приём на среду, ммм.",
                "Перенести приём на среду.",
            ),
            ("Нам нужны, ммм, два монитора.", "Нам нужны два монитора."),
            (
                "Meet me at 5 p.m. on Monday, scratch that, on Tuesday.",
                "Meet me at 5 p.m. on Tuesday.",
            ),
            (
                "When I asked, the agent said mm hmm, uh, and left.",
                "When I asked, the agent said mm hmm and left.",
            ),
            ("Every, um, every time it fails.", "Every time it fails."),
            ("I want the, um, the blue one.", "I want the blue one."),
            ("Use the format dd, mmm.", "Use the format dd, mmm."),
        ];
        for (input, expected) in cases {
            assert_eq!(plain(input), expected, "input: {input:?}");
            assert_eq!(plain(&plain(input)), expected, "idempotent: {input:?}");
        }
    }

    /// A conjunction or preposition opens a phrase of its own, so the word
    /// before it can close the phrase before: "shipped it and, um, it works"
    /// says "it" twice and means both. A phrase stopped on one is begun again
    /// only from a sentence's start or a comma.
    #[test]
    fn a_word_said_again_after_a_conjunction_and_a_hesitation_stays() {
        let none = HashSet::new();
        let cases = [
            (
                "We shipped it and, um, it works.",
                "We shipped it and it works.",
            ),
            (
                "So we, uh, shipped it and, um, it works.",
                "We shipped it and it works.",
            ),
            (
                "We shipped it and uh, it works.",
                "We shipped it and it works.",
            ),
            (
                "We shipped it but, uh, it crashed on launch.",
                "We shipped it but it crashed on launch.",
            ),
            (
                "I tested it so, um, it should be fine.",
                "I tested it so it should be fine.",
            ),
            (
                "We'll ship it when, uh, it is ready.",
                "We'll ship it when it is ready.",
            ),
            (
                "Ship it if, um, it passes review.",
                "Ship it if it passes review.",
            ),
            (
                "I can do it or, uh, it can wait.",
                "I can do it or it can wait.",
            ),
            (
                "We test it then, um, it ships.",
                "We test it then it ships.",
            ),
            (
                "I'll ask Sam and, uh, Sam will know.",
                "I'll ask Sam and Sam will know.",
            ),
            (
                "We moved the server and, uh, the server is faster now.",
                "We moved the server and the server is faster now.",
            ),
            (
                "I told you that, um, you should come.",
                "I told you that you should come.",
            ),
            (
                "We talked to them about, um, them joining.",
                "We talked to them about them joining.",
            ),
            (
                "Мы сделали это и, э, это работает.",
                "Мы сделали это и это работает.",
            ),
            (
                "Позвони ему или, э, ему напишет Лена.",
                "Позвони ему или ему напишет Лена.",
            ),
            // Begun again from the sentence's start or a comma, it is a restart.
            (
                "I think that, um, I think we should wait.",
                "I think we should wait.",
            ),
            (
                "Okay, I think that, um, I think we should wait.",
                "I think we should wait.",
            ),
            (
                "Let's meet at, uh, let's meet on Monday.",
                "Let's meet on Monday.",
            ),
        ];
        for (input, expected) in cases {
            assert_eq!(plain(input), expected, "input: {input:?}");
            assert_eq!(
                clean(input, false, &none, PromptMode::Verbatim),
                expected,
                "input: {input:?}"
            );
        }
    }

    #[test]
    fn new_paragraph_breaks_prose_and_stays_words_in_verbatim_apps() {
        let prose = [
            (
                "First point. New paragraph. Second point.",
                "First point.\n\nSecond point.",
            ),
            (
                "First point, new paragraph, second point.",
                "First point.\n\nSecond point.",
            ),
            (
                "Первый пункт. Новый абзац. Второй пункт.",
                "Первый пункт.\n\nВторой пункт.",
            ),
            (
                "First point. New paragraph. Um, second point.",
                "First point.\n\nSecond point.",
            ),
            ("New paragraph. Hello there.", "Hello there."),
            ("Hello there. New paragraph.", "Hello there."),
            (
                "I added a new paragraph about pricing.",
                "I added a new paragraph about pricing.",
            ),
        ];
        for (input, expected) in prose {
            assert_eq!(
                clean(input, true, &HashSet::new(), PromptMode::Prose),
                expected,
                "input: {input:?}"
            );
        }
        let text = "First point. New paragraph. Second point.";
        assert_eq!(plain(text), text);
    }

    #[test]
    fn hedges_that_were_not_meant_go() {
        for (input, expected) in [
            (
                "It was, like, really slow when I opened the dashboard.",
                "It was really slow when I opened the dashboard.",
            ),
            (
                "It was like really slow when I opened the dashboard.",
                "It was really slow when I opened the dashboard.",
            ),
            (
                "We have like a green button on the page, or like, a small arrow.",
                "We have a green button on the page, or a small arrow.",
            ),
            (
                "It works, but like you can't scroll the page.",
                "It works, but you can't scroll the page.",
            ),
            (
                "You can hold the button like if you want to scroll.",
                "You can hold the button if you want to scroll.",
            ),
            (
                "It's just for like the first screen.",
                "It's just for the first screen.",
            ),
            (
                "Like, I don't even know where to start.",
                "I don't even know where to start.",
            ),
            (
                "You know, we should ship this on Friday.",
                "We should ship this on Friday.",
            ),
            (
                "We should, you know, ship this on Friday.",
                "We should ship this on Friday.",
            ),
            (
                "I mean, the API works, but the docs are wrong.",
                "The API works, but the docs are wrong.",
            ),
            (
                "I like the idea, I mean, we'd just need legal to check it.",
                "I like the idea, we'd just need legal to check it.",
            ),
            (
                "I mean we could just order pizza for the team.",
                "We could just order pizza for the team.",
            ),
            (
                "The migration is, kind of, broken right now.",
                "The migration is broken right now.",
            ),
            (
                "So, I need you to rename the billing module.",
                "I need you to rename the billing module.",
            ),
            (
                "So I need you to rename the billing module.",
                "I need you to rename the billing module.",
            ),
            (
                "Okay, so the problem is in the auth middleware.",
                "The problem is in the auth middleware.",
            ),
            (
                "OK, so the plan for Saturday is brunch at 11.",
                "The plan for Saturday is brunch at 11.",
            ),
            (
                "Okay, the migration ran but the old column is still there.",
                "The migration ran but the old column is still there.",
            ),
            (
                "Oh, and also update the changelog.",
                "And also update the changelog.",
            ),
            (
                "Well, I think we should wait for the review.",
                "I think we should wait for the review.",
            ),
            (
                "Ну, я думаю, что надо подождать до пятницы.",
                "Я думаю, что надо подождать до пятницы.",
            ),
            (
                "Это, типа, очень медленно работает.",
                "Это очень медленно работает.",
            ),
            ("Короче, сервер упал ночью.", "Сервер упал ночью."),
            ("Я, как бы, не против.", "Я не против."),
            (
                "В общем, давайте перенесём релиз.",
                "Давайте перенесём релиз.",
            ),
            (
                "Мы тут, в общем, собираемся на дачу. Мы, ну, поедем в субботу.",
                "Мы тут собираемся на дачу. Мы поедем в субботу.",
            ),
            (
                "Ну вот я нашёл старые фотографии.",
                "Вот я нашёл старые фотографии.",
            ),
            ("Там ну соседи опять шумят.", "Там соседи опять шумят."),
            ("Ну и давайте начнём.", "И давайте начнём."),
            (
                "Он приедет к нам, там, завтра вечером.",
                "Он приедет к нам завтра вечером.",
            ),
            (
                "Такое у них теперь правило, да, для новых людей.",
                "Такое у них теперь правило для новых людей.",
            ),
            ("Вот, я нашёл ключи.", "Я нашёл ключи."),
            ("Он, вот, сегодня приехал.", "Он сегодня приехал."),
            ("Собственно, я об этом и говорю.", "Я об этом и говорю."),
            ("Это, так сказать, первый вариант.", "Это первый вариант."),
            ("Он, знаете, давно не звонил.", "Он давно не звонил."),
            ("Вот эти вот старые книги.", "Вот эти старые книги."),
            ("Здесь вот есть калькулятор.", "Здесь есть калькулятор."),
        ] {
            assert_eq!(plain(input), expected, "input: {input:?}");
            assert_eq!(plain(expected), expected, "idempotent: {input:?}");
        }
    }

    #[test]
    fn hedges_that_might_be_meant_stay() {
        for text in [
            "Ну что, поехали?",
            "Ну как тебе фильм?",
            "А ну иди сюда.",
            "Да ну его.",
            "Это было ну очень вкусно.",
            "Ну и что ты сделал?",
            "Ну и ну, сколько снега.",
            "Ну да, это он.",
            "Ну вот.",
            "Встретимся вечером, там, за рекой.",
            "Он сидит там, где всегда.",
            "Да, приходи завтра.",
            "Я бы пошёл с вами, но, да, конечно, занят.",
            "Мы завтра идём в кино, да, Маша?",
            "Это вот тот дом.",
            "Вы знаете, где он живёт?",
            "Это вот так работает.",
            "И вот мы приехали.",
            "Это вот этот дом.",
            "I like the new design. It looks like rain. He was like, no way.",
            "The build takes like 10 minutes and it took, like, 10 minutes today.",
            "I'm running like fifteen minutes late. It took like a week, or like half of it.",
            "We waited for like an hour, or like twenty-five minutes. It was, like, a month ago.",
            "It looks like two people. I like 10 of them, and users like two of the options.",
            "Grab one or like this one. We have like minds. It was used or like new.",
            "So like I said, it works. But like we discussed, it can wait. And like magic, it runs.",
            "I'd like if you could check it. It's like if you drop a table. I just like it.",
            "Try it and like it so much that you stay. It's kind of like a shell. Something like a button. People like a good story.",
            "He was hopping about like a cat. I should so like one of them.",
            "Things like colour matter. Do you like the logo? She would like a refund.",
            "If you know the answer, send it to me. Do you know where the keys are?",
            "Let's meet on Tuesday, I mean Wednesday, at three.",
            "Grab the red one, I mean, the blue one.",
            "Send it Tuesday. I mean, Wednesday.",
            "It's a kind of bird. That kind of thing. What sort of fix? It's kind of you to help.",
            "I'm kind of nervous about it, and I sort of fixed the login page.",
            "So it is likely that the notation was added as a label.",
            "So far the results look good. So that's settled. Well done on the launch.",
            "Okay. Okay, thanks, I'll merge it once the checks go green. Is that okay?",
            "Oh, no, the build broke. Oh, my god.",
            "Ну, конечно, сервер упал именно в пятницу.",
            "Есть два типа ошибок. Сделай текст короче, пожалуйста. Как бы нам не опоздать.",
            "Это в общем и целом готово.",
        ] {
            assert_eq!(plain(text), text);
        }
    }

    #[test]
    fn repeated_starts_keep_one_copy() {
        for (input, expected) in [
            (
                "I think we, we should roll back the release.",
                "I think we should roll back the release.",
            ),
            (
                "We need to, we need to finish the report today.",
                "We need to finish the report today.",
            ),
            (
                "We need to we need to finish the report today.",
                "We need to finish the report today.",
            ),
            (
                "I think the cache key is, the cache key is missing the locale.",
                "I think the cache key is missing the locale.",
            ),
            (
                "Can you can you check why the build is failing?",
                "Can you check why the build is failing?",
            ),
            (
                "So the main thing the main thing is that it works offline.",
                "So the main thing is that it works offline.",
            ),
            (
                "I'm not sure it's, like, I'm not sure it's worth it.",
                "I'm not sure it's worth it.",
            ),
            (
                "It's still it's still not working on my phone.",
                "It's still not working on my phone.",
            ),
            (
                "I'm I'm not sure that's that's the right file.",
                "I'm not sure that's the right file.",
            ),
            (
                "I think it's, it's better if if we wait.",
                "I think it's better if we wait.",
            ),
            (
                "Just just make the text bigger because because I can't read it.",
                "Just make the text bigger because I can't read it.",
            ),
            (
                "Мы решили мы решили переехать на Postgres.",
                "Мы решили переехать на Postgres.",
            ),
        ] {
            assert_eq!(plain(input), expected, "input: {input:?}");
        }
        for text in [
            "We tried it again and again and it still crashes.",
            "Back to back to back meetings all day.",
            "Between you and I, and I mean this, it's fine.",
            "You and I, I think, should talk.",
            "Send it to New York New York by Friday.",
            "Count one two one two three.",
        ] {
            assert_eq!(plain(text), text);
        }
    }

    /// The same cases as `testKeepsOneCopyOfAnEnglishWordSaidTwice`.
    #[test]
    fn keeps_one_copy_of_an_english_word_said_twice() {
        for (input, expected) in [
            ("And and then we tested it.", "And then we tested it."),
            ("That's what what I meant.", "That's what I meant."),
            (
                "They ship on Monday or or on Tuesday.",
                "They ship on Monday or on Tuesday.",
            ),
            ("I know how how they did it.", "I know how they did it."),
            (
                "Take the file from from the server.",
                "Take the file from the server.",
            ),
            (
                "So my my feeling is that we wait.",
                "So my feeling is that we wait.",
            ),
            ("Let’s let’s try it again.", "Let’s try it again."),
            (
                "If you you need more, call me.",
                "If you need more, call me.",
            ),
            (
                "It it works because it it has to.",
                "It works because it has to.",
            ),
        ] {
            assert_eq!(plain(input), expected, "input: {input:?}");
        }
        for text in [
            "I'll tell you you can go home.",
            "When I saw it it was too late.",
            "If you start using it it says hello.",
            "My my how you have grown.",
            "The keyword from from the query is missing.",
            "Write or or and in the filter.",
            "What it is is a test.",
            "I log in in the morning.",
            "I am not not happy.",
            "Tu as as et roi.",
        ] {
            assert_eq!(plain(text), text);
        }
    }

    /// The same cases as `testRemovesAWordThatBrokeOff`.
    #[test]
    fn removes_a_word_that_broke_off() {
        for (input, expected) in [
            (
                "not from a capital uh uh uh I think",
                "not from a capital I think",
            ),
            ("Uh uh uh, the design is ready.", "The design is ready."),
            (
                "We could uh um uh uh ship the build.",
                "We could ship the build.",
            ),
            ("The uh uh uh the design is ready.", "The design is ready."),
            (
                "I asked them and uh uh they won't.",
                "I asked them and they won't.",
            ),
            (
                "The buttons are uh uh soft rubber, I think.",
                "The buttons are soft rubber, I think.",
            ),
            ("Because um it was late.", "Because it was late."),
            ("Um so we're ready.", "So we're ready."),
            (
                "I've been there two days um last year.",
                "I've been there two days last year.",
            ),
            ("Well th that was the idea.", "Well that was the idea."),
            ("th th there are some", "there are some"),
            ("Th there are some left.", "There are some left."),
            ("I know wh what you want.", "I know what you want."),
            (
                "There is a qu question about that.",
                "There is a question about that.",
            ),
            ("And I th think it works.", "And I think it works."),
            (
                "more than what was qu questioned and i really know that",
                "more than what was questioned and i really know that",
            ),
            ("They th think it's fine.", "They think it's fine."),
            (
                "Okay th the next one is yours.",
                "Okay the next one is yours.",
            ),
            ("We s s should go there.", "We should go there."),
            (
                "Yeah th that's fine with you.",
                "Yeah that's fine with you.",
            ),
            ("Then you t t type the text.", "Then you type the text."),
            (
                "I think it pr pr probably works.",
                "I think it probably works.",
            ),
            ("Yeah I w w would ask them.", "Yeah I would ask them."),
            (
                "So yeah you c you can park there.",
                "So yeah you can park there.",
            ),
            ("The d the design is ready.", "The design is ready."),
            (
                "I think we c we could do that.",
                "I think we could do that.",
            ),
            ("But I d I don't know.", "But I don't know."),
            ("W we want to ship that.", "We want to ship that."),
            ("But w we want this.", "But we want this."),
            ("Well, s so far this works.", "So far this works."),
            ("Yeah y you can do that.", "Yeah you can do that."),
            ("I I'm not sure about that.", "I'm not sure about that."),
            ("But it it's fine with you.", "But it's fine with you."),
            ("yeah i i i'm with you", "yeah i'm with you"),
            ("Ask them if if if you see one.", "Ask them if you see one."),
            (
                "They sell that in in in in every town.",
                "They sell that in every town.",
            ),
            ("Mm, I think that works.", "I think that works."),
            (
                "Mm, I see. Mm, okay, that works.",
                "I see. Okay, that works.",
            ),
            (
                "Mm so for example the design.",
                "So for example the design.",
            ),
            ("But, mm, the design is ready.", "But the design is ready."),
            ("Это п п потом сделаем.", "Это потом сделаем."),
            ("И п п потом позвоним.", "И потом позвоним."),
            ("Я пр пр просто спросил.", "Я просто спросил."),
            ("Но п п почему?", "Но почему?"),
        ] {
            assert_eq!(plain(input), expected, "input: {input:?}");
        }
    }

    /// The same cases as `testKeepsLettersThatAreMeant`.
    #[test]
    fn keeps_letters_that_are_meant() {
        for text in [
            "Uh uh, I don't think so.",
            "I asked them and, uh uh, they won't.",
            "He said uh uh to that.",
            "They want this? I think uh uh.",
            "Das Meeting ist um drei.",
            "Die WHO tagt um drei.",
            "I think uh uh uh huh means yes.",
            "Take vitamin c cream with you.",
            "Go with plan b build and the rest.",
            "Open the c code you wrote.",
            "Bring the x x-ray with you.",
            "Then run t tests on that.",
            "What about a s curve?",
            "Take that from the s s small letters.",
            "Send me the d the design.",
            "Write the l like this.",
            "Press the b button there.",
            "They sell it as size s so buy that.",
            "Is that option b because of the price?",
            "Then w what is it, a letter?",
            "Go from a to b to build that.",
            "Is the s shape what you want?",
            "You press f five there.",
            "Please c c customers on that.",
            "The c s s styles are what you see.",
            "Is there an r s s subscription?",
            "The w w w website is down.",
            "Cut the 5 m m metal there.",
            "Cut the five m m metal there.",
            "This is the s s seven.",
            "It is spelled s t t stephen, you know.",
            "Is it spelled with t t twice?",
            "The f f five key is there.",
            "The time is h h hours and m m minutes.",
            "Turn the A A B battery there.",
            "Write S S small there.",
            "This is the 5 th thread.",
            "This is the n th thread.",
            "Take every i th thread there.",
            "Wait until the `n`th thread is there.",
            "Wait until the `n` th thread is there.",
            "Call it c it compiles with that.",
            "The i p i put there is wrong.",
            "Before you run it it's slow.",
            "World War I I'm told about.",
            "Log in in Safari with that.",
            "Use the k the key and the v the value.",
            "We lock that so that that's safe.",
            "Mm, cm and inches are what you see.",
            "Mm, dd and yyyy are what they use.",
            "The gap is 5 mm so that fits.",
            "Mm hmm, that works.",
            "Use cm, mm, or inches there.",
            "The gap is 5. mm so that fits.",
            "Mm.",
            "W w wir gehen und das ist gut.",
            "S s small.",
            "Но в п п правилах это есть.",
            "Купи 5 л л лимонада.",
            "Це п п потім зробимо.",
            "Това п п после.",
        ] {
            assert_eq!(plain(text), text, "input: {text:?}");
        }
    }

    /// The same cases as `testKeepsBeginningsThatAreMeant`: "th", "wh" and "qu"
    /// in spelling, units, code, keys and phonetics.
    #[test]
    fn keeps_beginnings_that_are_meant() {
        for text in [
            "It is spelled with th then an e, you know.",
            "Set the unit to wh when you charge.",
            "Convert joules to wh when you print the bill.",
            "Energy is in wh which you know.",
            "So wh which is energy, you know.",
            "I know wh when I see it, you know.",
            "Show the wh when the battery is full.",
            "How many wh when it is full?",
            "This one ends in th that is why it's odd.",
            "The sound th that you hear in this is voiced.",
            "You hear the th three times.",
            "Words that begin with qu quite often come from Latin, you know.",
            "The letters qu question you.",
            "Teach them th this week.",
            "Use a th there and a td here.",
            "Every th that you add needs a scope.",
            "Change td to th there.",
            "Not td but th there, you know.",
            "So th then, not f, you know.",
            "Set the locale to th then reload, you know.",
            "The parameter th that you pass is the threshold.",
            "The function qu queries the table, you know.",
            "Return wh when the unit is energy, you know.",
            "Pick wh when you see the list.",
            "Call it th that is short enough.",
            "The code wh white means white, you know.",
            "Is it th this time?",
            "Wh when you ask is a question word.",
            "Th that is how you spell it.",
        ] {
            assert_eq!(plain(text), text, "input: {text:?}");
        }
    }

    /// The same cases as `testKeepsRepeatsThatAreMeant`: switches, gates, songs,
    /// names, plates, and an abbreviation of one letter twice.
    #[test]
    fn keeps_repeats_that_are_meant() {
        for text in [
            "The pattern is on on on off, you know.",
            "Breathe in in in out, you know.",
            "The gates are and and and or, you know.",
            "There are three keywords for for for in that file.",
            "No no no that is wrong.",
            "It is very very good, you know.",
            "This is very very very important.",
            "All the faith he had had had had no effect.",
            "The fact that that works is great.",
            "The rhyme scheme is a a b b, you know.",
            "The s s section is about safety, you know.",
            "The t t team won, you know.",
            "The h h hydrogen bond, you know.",
            "I love m m milk chocolate ones, you know.",
            "The f f flag means fast forward, you know.",
            "In Spanish l l like in lluvia is y, you know.",
            "That is t t for tango tango, you know.",
            "Sh sh she is asleep, you know.",
            "Ch ch changes is that song by Bowie.",
            "Run ls ls lsof and see that.",
            "The pr pr process is slow, you know.",
            "Next to the d the design looks big, you know.",
            "When you press the s the screen saves, you know.",
            "Take the f the ferry is slow, you know.",
            "The t the temperature in that formula, you know.",
            "See what c what code does, you know.",
            "Not a but b but bigger, you know.",
            "So c so cool, you know.",
            "V is done. W we skip, you know.",
            "W what does it stand for, you know?",
            "But w we write with two v, you know.",
            "The baby says uh uh uh all day, you know.",
            "What unit is that? Mm, I guess.",
            "Is it mm? Mm I think.",
            "Mm, then dd, then yyyy, you know.",
            "Буква п п потом другая.",
            "Пишется с двумя н н нужно проверить.",
            "Удвоенная л л легко теряется.",
            "Нажми ф ф файл откроется.",
            "Пять л л литров.",
            "Говорит п п пожалуйста, вот так.",
        ] {
            assert_eq!(plain(text), text, "input: {text:?}");
        }
    }

    #[test]
    fn a_broken_word_never_reaches_a_dictionary_word_or_another_line() {
        let taught = "The d the design you made is open.";
        for word in ["d", "design"] {
            let protected = HashSet::from([word.to_string()]);
            assert_eq!(
                clean(taught, true, &protected, PromptMode::Verbatim),
                taught
            );
        }
        let lines = "This is what I wrote th\nthat was all.";
        assert_eq!(plain(lines), lines);
    }

    #[test]
    fn is_idempotent() {
        for text in [
            "Um, so the the deploy failed, uh, scratch that. The deploy passed.",
            "We should, um, ship it.",
            "Set the values to 10, 20, um, 30.",
            "Ship it, um uh, now",
        ] {
            let once = plain(text);
            assert_eq!(plain(&once), once, "input: {text:?}");
        }
    }
}
