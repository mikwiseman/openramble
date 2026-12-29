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
//!    "uh huh", "uh oh", "mm hmm" and "um hmm" are words, "hm"/"hmm"/"хм"/"хмм"
//!    stay when they stand alone as an answer or thought or open a sentence
//!    before a comma (going only inside a sentence), and "uh uh" is "no"
//!    where it stands for itself or is spoken of ("the word uh uh"), while
//!    inside a phrase, or "uh" three times, is a hesitation in an English take. "mm" is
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
//! opened a sentence itself. Text with nothing to remove comes back exactly as it went in, cleanup
//! never turns a take into an empty result unless a spoken correction took it back, and a
//! line break survives the removal of whatever followed it. A meeting
//! transcript turns spoken corrections off and keeps a turn that is nothing but
//! an interjection. The text is assumed to be NFC, as the recognizer writes it.

use std::collections::{HashSet, VecDeque};

use crate::letters::{is_capital, is_letter, lowercase};
use crate::{cyrillic, en_numbers, pronoun, ru_numbers, span};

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
    "uh", "uhh", "uhm", "umm", "erm", "ээ", "эээ", "эмм", "äh", "ähm", "euh",
];

/// Thinking hums that stay when they are an answer or a thought of their own
/// (alone, or opening a sentence before a comma), and go only inside a
/// sentence.
const HM_FILLERS: &[&str] = &["hm", "hmm", "хм", "хмм"];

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
/// "hat", "will", "war" and "die" would, too, but they are English words.
const UM_IS_A_WORD_MARKERS: &[&str] = &[
    "der", "das", "und", "ist", "nicht", "ich", "wir", "sich", "auch", "ein", "eine", "mit", "es",
    "geht", "dann", "dich", "oder", "aber", "nein", "bitte", "danke", "não", "você", "uma", "eu",
    "quero", "também", "são", "dois", "três", "quatro", "por", "favor", "obrigado", "obrigada",
    "muito", "isso", "está", "para", "kommt", "kommst", "ruft", "sagt", "sagte", "macht", "wird",
    "wurde", "kann", "muss", "soll", "steht", "liegt", "bleibt", "braucht", "arbeitet", "wartet",
    "habe", "haben", "sind", "dem", "zum", "zur", "vom", "auf", "aus", "bei", "beim", "nach",
    "noch", "nur", "schon", "wie", "wo", "wann", "warum", "heute", "morgen", "gestern", "abend",
    "uhr", "eins", "zwei", "drei", "vier", "sechs", "sieben", "acht", "neun", "zehn", "halb",
    "sie", "ihn", "ihm", "ihr", "mich", "meine", "einen", "einem", "einer", "kein", "keine",
    "hier", "jetzt", "wenn", "weil", "dass", "immer", "wieder", "alles", "gerade", "treffen",
    "termin", "tenho", "temos", "tem", "quer", "preciso", "vou", "vai", "foi", "ele", "ela", "meu",
    "minha", "hoje", "agora", "aqui", "mais", "bom", "depois",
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

/// English words of which a bare double, running on, is always a slip: "of
/// the these these two cars", "it didn't didn't react". Chosen on told stories
/// with every slip written down and on a million written sentences. Not here,
/// because their doubles are meant or grammar: "that that", "had had", "her
/// her", "not not", "do do", "no no", "very very", "even even" ("break even
/// even if"), numbers, and every noun and adjective ("a long long road").
#[rustfmt::skip]
const ENGLISH_SAID_TWICE: &[&str] = &[
    "his", "whose", "who", "another", "every", "everyone", "everybody", "someone", "somebody",
    "anyone", "anybody", "nobody", "into", "onto", "without", "between", "behind", "during",
    "until", "toward", "towards", "against", "across", "also", "actually", "basically", "almost",
    "already", "since", "whether", "gonna", "wanna", "gotta",
];
/// Short verbs of which a double is a slip where the first has only its
/// subject before it: "this accident was was not my fault", "he didn't didn't
/// react". Elsewhere it is grammar: "what it is is a test", "the way it is is
/// fine", "the ones that didn't didn't matter".
#[rustfmt::skip]
const SHORT_VERBS: &[&str] = &[
    "is", "was", "are", "were", "isn't", "wasn't", "aren't", "weren't", "don't", "doesn't",
    "didn't", "can't", "couldn't", "won't", "wouldn't", "shouldn't", "haven't", "hasn't", "hadn't",
];
/// What a clause can open with as its subject, besides a noun with "the" or
/// "my" before it.
#[rustfmt::skip]
const CLAUSE_OPENING_SUBJECTS: &[&str] = &[
    "i", "we", "you", "they", "he", "she", "it", "there", "this", "that", "these", "those", "one",
    "everyone", "everybody", "someone", "somebody", "nobody",
];
/// Words between a subject and its past verb: "and went went", "they just hit
/// hit".
#[rustfmt::skip]
const BEFORE_PAST_VERBS: &[&str] = &[
    "and", "then", "just", "also", "almost", "already", "finally", "suddenly", "never",
];
/// What makes the verb before it close a clause of its own.
#[rustfmt::skip]
const RELATIVES: &[&str] = &[
    "what", "whatever", "who", "whoever", "whom", "which", "where", "wherever", "how", "as", "all",
    "than", "everything", "anything", "something", "nothing", "anyone", "way",
];
/// Asked too where the double is a full verb: "the people that called called
/// again", "those invited came came late", "when I went went".
#[rustfmt::skip]
const RELATIVES_BEFORE_VERBS: &[&str] = &[
    "that", "when", "whenever", "if", "those", "people", "once", "after", "before", "while",
];
/// Past verbs of which a double is a slip unless a clause ends between them.
#[rustfmt::skip]
const PAST_VERBS: &[&str] = &[
    "went", "got", "came", "saw", "took", "made", "gave", "told", "said", "sent", "found", "felt",
    "brought", "kept", "hit", "ran", "bought", "built", "broke", "became", "began", "wrote",
];
/// Words in "-ed" and "-ing" that are no verb, or one said twice for weight.
#[rustfmt::skip]
const NO_VERB_FORMS: &[&str] = &[
    "hundred", "tired", "bored", "excited", "worried", "scared", "naked", "sacred", "wicked",
    "crooked", "beloved", "blessed", "limited", "advanced", "united", "confused", "pleased",
    "surprised", "annoyed", "interested", "something", "anything", "everything", "nothing",
    "morning", "evening", "meeting", "building", "boring", "amazing", "interesting", "exciting",
    "annoying", "charming", "confusing", "disgusting", "freezing", "boiling", "stunning", "spring",
    "string", "testing", "running", "training", "painting", "wedding", "clothing", "ceiling",
    "pricing", "billing", "marketing", "engineering", "warning", "beijing",
];
/// Verbs of which a double is a slip after "to" or after the pronoun a clause
/// opens with: "I need need to", "to get get the". Elsewhere it is grammar:
/// "the tools I need need a home".
#[rustfmt::skip]
const PRESENT_VERBS: &[&str] = &[
    "want", "need", "think", "get", "take", "give", "find", "tell", "send", "feel", "keep",
    "bring", "know", "see", "guess", "have", "has", "will", "would", "could", "should", "can",
];
/// Verbs that end in "by": "she came by by car".
#[rustfmt::skip]
const CAME_BY: &[&str] = &[
    "come", "came", "comes", "coming", "stop", "stopped", "stops", "stopping", "go", "goes",
    "went", "going", "gone", "pass", "passed", "passes", "passing", "drop", "dropped", "drops",
    "swing", "swung", "stand", "stands", "standing", "stood", "fly", "flew", "drive", "drove",
    "run", "ran", "get", "gets", "got", "walk", "walked", "walking", "near", "close",
];
/// Words after which "in", "on", "at" and "for" open a phrase: "and in in the
/// corner". After a verb the first can be its own: "log in in the morning".
#[rustfmt::skip]
const PLACE_LEADS: &[&str] = &[
    "and", "or", "then", "just", "only", "especially", "right", "somewhere", "along", "that",
];
/// What "so so" runs into when it is no "very": "and so so I went", "so so as
/// to".
#[rustfmt::skip]
const SO_GOES_ON: &[&str] = &[
    "i", "we", "you", "they", "he", "she", "it", "the", "this", "there", "i'm", "it's", "we're",
    "they're", "you're", "he's", "she's", "that's", "that", "my", "our", "if", "when",
];
/// Verbs after "there": "so there there was a car".
#[rustfmt::skip]
const THERE_VERBS: &[&str] = &[
    "is", "was", "are", "were", "isn't", "wasn't", "aren't", "weren't", "has", "have", "will",
    "would", "might", "may", "must", "should", "could", "can", "seems", "used",
];

/// Russian words of which a bare double, running on, is always a slip. Not
/// here: "очень очень", "да да", "ну ну", "вот вот", "так так", "только
/// только", "сейчас сейчас", "ещё ещё", "всё всё", "надо надо мной", "то есть
/// есть", numbers, nouns and adjectives.
#[rustfmt::skip]
const RUSSIAN_SAID_TWICE: &[&str] = &[
    "там", "тут", "когда", "если", "чтобы", "или", "потому", "поэтому", "потом", "короче", "может",
    "нужно", "тоже", "также", "просто", "под", "над", "об", "со", "во", "ко", "через", "после",
    "перед", "около", "без", "для", "при", "между", "из-за", "вокруг", "против", "свой", "своя",
    "своё", "свое", "свои", "свою", "своего", "своей", "своих", "своим", "своём", "своем", "мой",
    "моя", "моё", "мое", "мои", "моей", "моего", "наш", "наша", "наше", "наши", "нашей", "нашего",
    "этого", "этому", "этом", "этой", "эту", "этих", "этим", "той", "того", "который", "которая",
    "которое", "которые", "которого", "которой", "которую", "которых", "которым", "котором",
    "какой-то", "какая-то", "какое-то", "какие-то", "какую-то", "каких-то", "буду",
];
/// Pronouns that end one clause and open the next as well: "без меня меня
/// женили", "позвони мне мне нужно поговорить", "увидел его его брат". So they
/// go only where a clause starts or a verb waits for them.
#[rustfmt::skip]
const RUSSIAN_OBJECTS: &[&str] = &[
    "меня", "мне", "тебя", "тебе", "нас", "нам", "вас", "вам", "ему", "ей", "им", "его", "её",
    "ее", "их",
];
#[rustfmt::skip]
const RUSSIAN_PREPOSITIONS: &[&str] = &[
    "в", "во", "на", "с", "со", "к", "ко", "у", "по", "за", "из", "от", "до", "о", "об", "обо",
    "при", "для", "под", "над", "про", "через", "между", "без", "перед", "около", "вместо",
    "кроме", "после", "из-за",
];
/// Words before a verb that are doubled for good and are no noun: "еле еле
/// успел".
#[rustfmt::skip]
const RUSSIAN_NO_NOUNS: &[&str] = &[
    "еле", "чуть", "вот", "ещё", "еще", "уже", "всё", "все", "опять", "сам", "сама", "сами", "раз",
    "так", "вдруг", "лишь", "где", "кто", "весь", "вся",
];
const RUSSIAN_BE: &[&str] = &["был", "была", "было", "были"];
/// Verbs of one finished step: a double is no "ждал ждал".
#[rustfmt::skip]
const RUSSIAN_FINISHED: &[&str] = &[
    "сказал", "сказала", "сказали", "сделал", "сделала", "сделали", "написал", "написала",
    "написали", "отправил", "отправила", "отправили", "получил", "получила", "получили",
    "получилось", "поставил", "поставила", "поставили", "забыл", "забыла", "забыли", "понял",
    "поняла", "поняли", "нашёл", "нашел", "нашла", "нашли", "стал", "стала", "стало", "стали",
    "начал", "начала", "начали", "начался", "началась", "началось", "смог", "смогла", "смогли",
    "пришёл", "пришел", "пришла", "пришли", "приехал", "приехала", "приехали", "решил", "решила",
    "решили", "взял", "взяла", "взяли", "увидел", "увидела", "увидели", "купил", "купила",
    "купили", "позвонил", "позвонила", "позвонили", "набрал", "набрала", "набрали", "упал",
    "упала", "упало", "упали", "вышел", "вышла", "вышли", "открыл", "открыла", "открыли", "закрыл",
    "закрыла", "закрыли", "остановился", "остановилась", "остановились", "врезался", "врезалась",
    "врезались", "посмотрел", "посмотрела", "посмотрели", "спросил", "спросила", "спросили",
    "ответил", "ответила", "ответили", "попросил", "попросила", "попросили",
];
#[rustfmt::skip]
const RUSSIAN_RELATIVES: &[&str] = &[
    "кто", "кого", "кому", "кем", "что", "чего", "чему", "чем", "как", "какой", "какая", "какое",
    "какие", "каким", "где", "куда", "когда", "который", "которая", "которое", "которые",
    "которого", "которой", "которую", "которых", "все", "всё", "те",
];
/// What makes "что" before it a clause of its own: "что что бы ни случилось",
/// "так что что хочу".
#[rustfmt::skip]
const WHATEVER_FOLLOWERS: &[&str] = &[
    "бы", "ни", "угодно", "хочу", "хочешь", "хочет", "хотят", "есть", "надо", "нужно", "будет",
    "попало",
];
/// "вариант а а потом": the first names something.
#[rustfmt::skip]
const NAMED_BY_A_LETTER: &[&str] = &[
    "вариант", "варианта", "варианту", "варианте", "пункт", "пункта", "пункте", "группа", "группы",
    "группе", "группу", "класс", "класса", "классе", "витамин", "витамина", "команда", "план",
    "плана", "точка", "точки", "буква", "буквы", "букву",
];

/// Doubles across a comma that are slips when they run on. Not here: words
/// that can end a clause ("I told you, you need", "the ones I have, have",
/// "If they don't, don't worry", "come in, in the kitchen", "Ну и что, что
/// дождь?", "не этот, этот тоже").
#[rustfmt::skip]
const ENGLISH_COMMA_SAID_TWICE: &[&str] = &[
    "a", "an", "my", "their", "and", "but", "or", "if", "because", "of", "with", "from", "into",
    "to", "just", "gonna", "wanna", "gotta", "every", "onto", "during", "until", "toward",
    "towards", "against", "between", "without", "whether", "also", "actually", "basically",
    "almost",
];
/// Words that stand alone between two pauses only while the next one loads:
/// "and basically, this, this man", "There, there was a car".
#[rustfmt::skip]
const ALONE_BETWEEN_COMMAS: &[&str] = &[
    "this", "that", "these", "those", "it", "you", "he", "she", "they", "we", "i", "his", "her",
    "in", "on", "at", "for", "by", "это", "этот", "эта", "эти", "эту", "там", "тут", "потом", "он",
    "она", "они", "мы", "я", "ты", "вы", "его", "её", "ее", "их", "не", "мне", "меня",
];
#[rustfmt::skip]
const RUSSIAN_COMMA_SAID_TWICE: &[&str] = &[
    "и", "а", "но", "или", "как", "если", "когда", "чтобы", "под", "над", "со", "во", "о", "об",
    "при", "для", "без", "через",
];

/// Words said twice in a group that stop it as short as "the" does: "right
/// behind the", "in this in this same", "and the other and the other car".
#[rustfmt::skip]
const BARE_UNFINISHED_WORDS: &[&str] = &[
    "behind", "without", "between", "during", "until", "against", "toward", "towards", "onto",
    "across", "under", "his", "her", "these", "those", "other", "same", "whole", "entire", "этот",
    "этом", "этой", "эту", "этих", "этим", "этого", "своей", "своём", "своем", "свою", "свой",
    "свои", "своих", "своего", "моей", "моём", "моем", "моего", "нашей", "нашем", "нашего",
    "какой-то", "какая-то", "какие-то", "какую-то", "каких-то", "под", "над", "со", "во",
];
/// Short words that are doubled for good: "the win win is", "the dot dot is".
#[rustfmt::skip]
const DOUBLE_SOUNDS: &[&str] = &[
    "win", "cha", "dot", "tab", "pom", "tut", "yum", "blah", "beep", "knock", "dash", "plus",
    "star", "slash", "hash", "colon", "pipe", "test",
];
/// Words that join a clause on.
#[rustfmt::skip]
const CLAUSE_JOINERS: &[&str] = &[
    "and", "but", "so", "because", "then", "и", "а", "но", "потому", "поэтому", "потом",
];
const RUSSIAN_SUBJECTS: &[&str] = &["я", "мы", "ты", "вы", "он", "она", "оно", "они"];
/// Words that open a noun phrase, so where a clause starts its double is no
/// object of a verb before it: "and the dog the dog barked".
#[rustfmt::skip]
const PHRASE_OPENERS: &[&str] = &[
    "the", "a", "an", "this", "these", "those", "my", "our", "your", "their", "his",
];
/// Verbs that take a clause without a word between: "he said he said it".
#[rustfmt::skip]
const REPORTING_VERBS: &[&str] = &[
    "said", "says", "say", "think", "thinks", "thought", "know", "knows", "knew", "hope", "hopes",
    "hoped", "feel", "feels", "felt", "believe", "believes", "believed", "claimed", "told",
    "guess", "сказал", "сказала", "сказали", "говорит", "говорил", "думает", "думал", "думала",
    "знает", "знал", "знала", "знаю", "считает", "считал",
];
/// Words nothing ends with and no subject follows.
const ARTICLES: &[&str] = &["the", "a", "an", "my", "our", "your", "their"];
#[rustfmt::skip]
const PLAIN_PREPOSITIONS: &[&str] = &[
    "with", "in", "on", "at", "to", "for", "from", "of", "by", "into",
];
/// Verbs that have said nothing before what follows them.
#[rustfmt::skip]
const EMPTY_VERBS: &[&str] = &[
    "is", "was", "are", "were", "am", "has", "have", "had", "will", "would", "can", "could",
    "should", "might", "want", "need",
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

/// Small words that stand on both sides of a "you know" only when it is said
/// while the next words load. Not "what", "that", "if" ("the thing that you
/// know that I like").
#[rustfmt::skip]
const KEPT_AROUND: &[&str] = &[
    "i", "we", "they", "he", "she", "the", "a", "an", "my", "our", "and", "but", "or", "with",
    "to", "in", "it's", "i'm", "we're", "they're", "he's", "she's", "there's", "is", "was",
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

/// Keep the first hearing through the last possible take-back. Only cleanup
/// knows how many sentences successive commands will reach, skipping fillers.
/// Keep each command's full range, including any hesitation in it.
pub(crate) fn correction_summary(
    words: impl Iterator<Item = String>,
) -> (Vec<std::ops::Range<usize>>, usize) {
    let mut previous = String::new();
    let mut previous_index = 0;
    let mut commands = Vec::new();
    for (index, word) in words.enumerate() {
        if FILLERS.contains(&word.as_str())
            || HM_FILLERS.contains(&word.as_str())
            || GUARDED_FILLERS.contains(&word.as_str())
        {
            continue;
        }
        if CORRECTIONS.contains(&[previous.as_str(), word.as_str()].as_slice()) {
            commands.push(previous_index..index + 1);
        }
        previous = word;
        previous_index = index;
    }
    let end = commands.last().map_or(0, |command| command.end);
    (commands, end)
}

/// Which sentence each word belongs to and which command, if any, removes
/// it. Follow the real removals: a sentence of hesitation is skipped over
/// and a second take-back can reach past the first one.
pub(crate) struct CorrectionWord {
    pub word: String,
    pub place: (usize, usize),
}

pub(crate) fn through_last_correction(text: &str) -> Vec<CorrectionWord> {
    let protected = HashSet::new();
    let mut tokens = Tokens::new(text, &protected);
    let mut sentence = 0;
    let mut words: Vec<_> = tokens
        .items
        .iter()
        .enumerate()
        .map(|(i, token)| {
            if i > 0 && tokens.ends_sentence(i - 1) {
                sentence += 1;
            }
            CorrectionWord {
                word: token.word().to_string(),
                place: (sentence, 0),
            }
        })
        .collect();
    let (mut command, mut end) = (0, 0);
    tokens.remove_corrections(|places| {
        command += 1;
        for place in places {
            words[place].place.1 = command;
            end = end.max(place + 1);
        }
    });
    words.truncate(end);
    words
}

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

/// A number said in words: it is read out, so its double is meant.
fn is_a_number(word: &str) -> bool {
    NUMBER_WORDS.contains(&word)
        || en_numbers::small(word).is_some()
        || ["zero", "oh", "double", "triple"].contains(&word)
        || ru_numbers::is_number_word(word)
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

    let corrected = spoken_corrections && tokens.remove_corrections(|_| {});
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
    let broken = mode == PromptMode::Prose && tokens.apply_paragraph_commands();
    if !(corrected || unfilled || unstuttered || broken) {
        return text.to_string();
    }
    if !corrected
        && (tokens.items.is_empty()
            || tokens
                .items
                .iter()
                .all(|token| !token.protected && token.word().is_empty()))
    {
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
                    // "for" inside "Meet For Charity" is still the word that
                    // people say twice.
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
    word: String,
    punctuation_start: usize,
    protected: bool,
    /// Which one of the take it was.
    place: usize,
}

impl Token {
    fn new(separator: String, text: String, protected: bool) -> Self {
        let (word, punctuation_start) = Self::parts(&text);
        Self {
            separator,
            text,
            word,
            punctuation_start,
            protected,
            place: 0,
        }
    }

    fn parts(text: &str) -> (String, usize) {
        let stem = text.trim_end_matches(|c: char| TRAILING_PUNCTUATION.contains(&c));
        (lowercase(stem), stem.len())
    }

    fn refresh(&mut self) {
        let (word, punctuation_start) = Self::parts(&self.text);
        self.word = word;
        self.punctuation_start = punctuation_start;
    }

    fn is_english_marker(&self) -> bool {
        !self.protected && ENGLISH_MARKERS.contains(&self.word.as_str())
    }

    fn is_um_word_marker(&self) -> bool {
        !self.protected
            && !self.is_shouting()
            && (UM_IS_A_WORD_MARKERS.contains(&self.word.as_str())
                || lowercase(&self.text)
                    .chars()
                    .any(|c| UM_IS_A_WORD_LETTERS.contains(&c)))
    }

    fn is_not_russian_token(&self) -> bool {
        cyrillic::is_not_russian(&self.text)
    }

    /// The word without its closing punctuation, lowercased.
    fn word(&self) -> &str {
        &self.word
    }

    /// The closing punctuation alone.
    fn punctuation(&self) -> &str {
        &self.text[self.punctuation_start..]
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
        word == "y" || (word.len() == 1 && ENGLISH_CONSONANTS.contains(word))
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
    english_markers: usize,
    um_word_markers: usize,
    not_russian_tokens: usize,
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
                items.push(Token::new(
                    std::mem::take(&mut separator),
                    characters[index..end].iter().collect(),
                    true,
                ));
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
            let token = Token::new(std::mem::take(&mut separator), word, false);
            // Punctuation the recognizer detached belongs to the word before it.
            let attach = token.is_detached_punctuation()
                && !token.separator.is_empty()
                && !has_line_break(&token.separator)
                && items.last().is_some_and(|last| !last.protected);
            if attach {
                if let Some(last) = items.last_mut() {
                    last.text.push_str(&token.text);
                    last.refresh();
                }
            } else {
                items.push(token);
            }
        }

        let mut tokens = Self {
            items,
            trailing: separator,
            protected_words,
            english_markers: 0,
            um_word_markers: 0,
            not_russian_tokens: 0,
        };
        for (place, token) in tokens.items.iter_mut().enumerate() {
            token.place = place;
            tokens.english_markers += usize::from(token.is_english_marker());
            tokens.um_word_markers += usize::from(token.is_um_word_marker());
            tokens.not_russian_tokens += usize::from(token.is_not_russian_token());
        }
        tokens
    }

    fn update_text(&mut self, index: usize, edit: impl FnOnce(&mut String)) {
        let old_en = self.items[index].is_english_marker();
        let old_um = self.items[index].is_um_word_marker();
        let old_nr = self.items[index].is_not_russian_token();
        edit(&mut self.items[index].text);
        self.items[index].refresh();
        self.english_markers = self.english_markers - usize::from(old_en)
            + usize::from(self.items[index].is_english_marker());
        self.um_word_markers = self.um_word_markers - usize::from(old_um)
            + usize::from(self.items[index].is_um_word_marker());
        self.not_russian_tokens = self.not_russian_tokens - usize::from(old_nr)
            + usize::from(self.items[index].is_not_russian_token());
    }

    fn remove_at(&mut self, index: usize) {
        let token = self.items.remove(index);
        self.english_markers -= usize::from(token.is_english_marker());
        self.um_word_markers -= usize::from(token.is_um_word_marker());
        self.not_russian_tokens -= usize::from(token.is_not_russian_token());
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
        self.discard(start, end);
        if start >= self.items.len() {
            return;
        }
        let next_has_break = has_line_break(&self.items[start].separator);
        if start == 0 || (has_line_break(&leading) && !next_has_break) {
            self.items[start].separator = leading;
        }
    }

    /// A run of corrections already moved the separators as each command acted.
    fn discard(&mut self, start: usize, end: usize) {
        for token in self.items.drain(start..=end) {
            self.english_markers -= usize::from(token.is_english_marker());
            self.um_word_markers -= usize::from(token.is_um_word_marker());
            self.not_russian_tokens -= usize::from(token.is_not_russian_token());
        }
    }

    fn is_kept(&self, token: &Token) -> bool {
        token.protected || token.is_shouting() || self.protected_words.contains(token.word())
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
            || NOT_NAMES.contains(&next.word())
            || self.is_any_filler_word(index + 1)
            || next.word() == "scratch"
        {
            return true;
        }
        // "the Mrs.", "the new Prof." are nouns; look back inside the sentence
        // only. "her to Dr." is no noun phrase.
        if index > 0 && DETERMINERS.contains(&self.items[index - 1].word()) {
            return true;
        }
        index > 1
            && self.items[index - 1].punctuation().is_empty()
            && !PAUSE_COMMA_WORDS.contains(&self.items[index - 1].word())
            && DETERMINERS.contains(&self.items[index - 2].word())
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
        self.um_word_markers > 0
    }

    /// Whether this take reads as English, where "um" is only a hesitation.
    fn reads_as_english(&self) -> bool {
        self.english_markers > 0
    }

    fn word_at(&self, index: Option<usize>) -> Option<&str> {
        index.and_then(|i| self.items.get(i)).map(Token::word)
    }

    /// Whether "hm" / "hmm" / "хм" / "хмм" at `index` stands inside a sentence
    /// rather than as an answer or a thought of its own (alone, or opening a
    /// sentence before a comma).
    fn hm_is_inside_sentence(&self, index: usize) -> bool {
        let token = &self.items[index];
        let starts = self.opens_sentence(index)
            || (index > 0 && matches!(self.items[index - 1].text.as_str(), "—" | "–" | "-"));
        let alone = starts && (self.ends_sentence(index) || index + 1 == self.items.len());
        let opening_comma = starts && token.ends_with_comma();
        let trailing_question = self.ends_sentence(index) && token.ends_asking();
        !(alone || opening_comma || trailing_question)
    }

    fn is_filler(&self, index: usize, um_is_a_word: bool, reads_as_english: bool) -> bool {
        let token = &self.items[index];
        if self.is_kept(token) {
            return false;
        }
        let word = token.word();
        // "uh huh", "uh oh", "mm hmm" are words.
        if INTERJECTION_HEADS.contains(&word) && token.punctuation().is_empty() {
            if let Some(next) = self.word_at(Some(index + 1)) {
                if INTERJECTION_TAILS.contains(&next) {
                    return false;
                }
            }
        }
        if INTERJECTION_TAILS.contains(&word)
            && index > 0
            && self.items[index - 1].punctuation().is_empty()
        {
            if let Some(previous) = self.word_at(index.checked_sub(1)) {
                if INTERJECTION_HEADS.contains(&previous) {
                    return false;
                }
            }
        }
        // "Uh uh", "nuh uh": no.
        if word == "uh"
            && index > 0
            && self.items[index - 1].punctuation().is_empty()
            && NO_HEADS.contains(&self.items[index - 1].word())
        {
            return false;
        }
        if NO_HEADS.contains(&word)
            && token.punctuation().is_empty()
            && self.word_at(Some(index + 1)) == Some("uh")
        {
            return false;
        }
        if FILLERS.contains(&word) {
            return true;
        }
        if HM_FILLERS.contains(&word) {
            return self.hm_is_inside_sentence(index);
        }
        if word == "mm" {
            return reads_as_english && !um_is_a_word && self.is_hum(index);
        }
        if !GUARDED_FILLERS.contains(&word) {
            return false;
        }
        if ENGLISH_HESITATIONS.contains(&word) && um_is_a_word {
            return false;
        }
        // In an English take "um" and "er" are only hesitation.
        if ENGLISH_HESITATIONS.contains(&word) && reads_as_english && !self.follows_a_name(index) {
            return true;
        }
        // "э", "эм" are letters only next to a letter or after "буква".
        let listed_letter = |token: &Token| token.is_single_letter() && token.punctuation() == ",";
        let letter_name = |token: &Token| LETTER_NAMES.contains(&token.word());
        let letter_context = index > 0
            && (listed_letter(&self.items[index - 1])
                || letter_name(&self.items[index - 1])
                || LETTER_WORDS.contains(&self.items[index - 1].word()))
            || self.items.get(index + 1).is_some_and(letter_name)
            || (token.punctuation() == ","
                && self
                    .items
                    .get(index + 1)
                    .is_some_and(|next| next.is_single_letter() && !next.punctuation().is_empty()))
            // Set against another letter: "пишется э, а не е", "через э, а не через е".
            || (token.punctuation() == ","
                && self.word_at(Some(index + 1)) == Some("а")
                && self.word_at(Some(index + 2)) == Some("не")
                && self.items.iter().skip(index + 3).take(2).any(|other| {
                    other.is_single_letter() && !ONE_LETTER_WORDS.contains(&other.word())
                }));
        if LETTER_HESITATIONS.contains(&word)
            && (token.punctuation().is_empty() || token.punctuation() == ",")
            && !letter_context
        {
            return true;
        }
        // A letter among different letters: "а, о, у, э, ы". The same word on
        // both sides is a restart: "Я, э, я думаю".
        if LETTER_HESITATIONS.contains(&word)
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
                        .is_some_and(|word| DATE_TOKENS.contains(&word))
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
        if !ENDING_HESITATIONS.contains(&word)
            || (LETTER_HESITATIONS.contains(&word) && letter_context)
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
        FILLERS.contains(&word) || HM_FILLERS.contains(&word) || GUARDED_FILLERS.contains(&word)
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
        if PAUSE_COMMA_WORDS.contains(&previous_word) {
            return false;
        }
        let Some(next) = self.items.get(index + 1) else {
            return false;
        };
        let next_word = next.word();
        // "Thanks, um, for" is one phrase; a title keeps its name ("Mr. Henderson").
        if (THANKING_WORDS.contains(&previous_word) && THANKING_OBJECTS.contains(&next_word))
            || previous.is_title_before_comma()
        {
            return false;
        }
        // English writes a comma after "e.g." and "i.e."; after any other
        // abbreviation's full stop the comma is the pause: "т. е., э, не".
        if ["e.g", "i.e"].contains(&previous_word) {
            return true;
        }
        if previous.text.ends_with(".,") {
            return false;
        }
        // Russian "и"/"или" joining a last item takes no comma: "фронтендер и тестировщик".
        if ["и", "или"].contains(&next_word)
            && !self
                .word_at(Some(index + 2))
                .is_some_and(|word| SUBJECT_WORDS.contains(&word))
        {
            return false;
        }
        // The same word on both sides keeps its comma rather than glue "it
        // it". An appositive restates the noun: "the old flag, er, the one".
        if next_word == previous_word
            || INTRO_WORDS.contains(&previous_word)
            || self.intro_phrase_ending(index - 1)
            || CLAUSE_WORDS.contains(&next_word)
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
        if AND_WORDS.contains(&next_word)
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
                || GREETINGS.contains(&self.items[index - 2].word()))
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
            && !GREETINGS.contains(&previous_word)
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
        CLAUSE_WORDS.contains(&next)
            || (AND_WORDS.contains(&next) && self.and_opens_a_clause(index + 1))
    }

    /// The "and" at `index` opens a clause: a new subject ("and I", "и
    /// они", "and Sam is"), or a noun phrase with its verb ("and the docs
    /// are live", not "and the tire pressure").
    fn and_opens_a_clause(&self, index: usize) -> bool {
        let Some(subject) = self.items.get(index + 1) else {
            return false;
        };
        let word = subject.word();
        if !SUBJECT_WORDS.contains(&word) {
            return subject.starts_uppercase()
                && !subject.is_first_person()
                && self.verb_follows(index + 2);
        }
        if !NOUN_PHRASE_OPENERS.contains(&word) {
            return true;
        }
        let mut at = index + 1;
        while at < self.items.len() && at <= index + 4 && self.items[at].punctuation().is_empty() {
            at += 1;
            if self
                .word_at(Some(at))
                .is_some_and(|word| CLAUSE_VERBS.contains(&word))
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
            .or_else(|| INTRO_WORDS.contains(&first).then_some(start))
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
                    && (opener.starts_with("котор") || ["which", "who"].contains(&opener));
            }
        }
        false
    }

    /// The word at `index` is a verb that follows its subject: "is",
    /// "сделал".
    fn verb_follows(&self, index: usize) -> bool {
        self.word_at(Some(index))
            .is_some_and(|word| SUBJECT_VERBS.contains(&word) || is_russian_past_tense(word))
    }

    /// One or two words after the hesitation, three after "a" or "the",
    /// then a comma or "and": the next item of a list, written the same way
    /// as the one before it (both bare, or both after "the").
    fn continues_a_list(&self, index: usize) -> bool {
        let determined = |token: &Token| SUBJECT_DETERMINERS.contains(&token.word());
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
                        .is_some_and(|word| AND_WORDS.contains(&word)))
        });
        if item_end.is_none()
            || OBJECT_PRONOUNS.contains(&self.items[index - 1].word())
            || is_russian_infinitive(self.items[index - 1].word())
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
            return start + 1 < end && LEADING_PHRASE_WORDS.contains(&self.items[start + 1].word());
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
                && !THINKING_VERBS.contains(&first);
            // A subject is no vocative either: "Это, типа, медленно".
            return GREETINGS.contains(&first)
                || !is_russian_infinitive(first)
                    && !acts
                    && !self.verb_follows(index + 1)
                    && !SUBJECT_WORDS.contains(&first);
        }
        (GREETINGS.contains(&first) && end - start < 4) || LEADING_PHRASE_WORDS.contains(&first)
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
            (PAUSE_COMMA_WORDS.contains(&last_word) || UNFINISHED_WORDS.contains(&last_word))
                && (!JOINING_WORDS.contains(&last_word)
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
                && (PAUSE_COMMA_WORDS.contains(&last_word)
                    || UNFINISHED_WORDS.contains(&last_word));
            let first_word = before[0].word();
            // A verb right after the second copy makes it a new subject:
            // "milk, uh, milk is", "бюджет, э, бюджет утвердили".
            let verb_at = |at: usize| {
                self.word_at(Some(at)).is_some_and(|word| {
                    CLAUSE_VERBS.contains(&word)
                        || SUBJECT_VERBS.contains(&word)
                        || is_russian_past_tense(word)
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
                && !SUBJECT_WORDS.contains(&first_word)
                && !OBJECT_PRONOUNS.contains(&first_word)
                && !WEIGHT_WORDS.contains(&last_word)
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
                        || (["a", "an"].contains(&first) && ["a", "an"].contains(&second))
                })
        })
    }

    // Pass 1: corrections

    /// The first correction goes first, then the first one in what is left. A
    /// removal changes nothing in the sentences before it, so the search goes on
    /// where it was, and only the sentences read so far are held together: a
    /// take of a thousand corrections would be moved a thousand times. `report`
    /// hears which tokens each of them removes.
    fn remove_corrections(&mut self, mut report: impl FnMut(Vec<usize>)) -> bool {
        let mut rest = std::mem::take(&mut self.items).into_iter();
        let mut sentences: Vec<(usize, usize)> = Vec::new();
        let mut changed = false;
        loop {
            let start = sentences.last().map_or(0, |last| last.1 + 1);
            let mut end = start;
            loop {
                // The word behind a title tells whether a sentence ends there.
                let missing = (end + 2).saturating_sub(self.items.len());
                self.items.extend(rest.by_ref().take(missing));
                if end + 1 >= self.items.len() || self.ends_sentence(end) {
                    break;
                }
                end += 1;
            }
            if end >= self.items.len() {
                return changed;
            }
            sentences.push((start, end));
            let Some((start, end)) = self.take_back(&mut sentences, &mut report) else {
                continue;
            };
            self.discard(start, end);
            changed = true;
            // Another word stands behind it now: "Mr." may go on.
            if sentences
                .last()
                .is_some_and(|last| self.items[last.1].is_title())
            {
                sentences.pop();
            }
        }
    }

    /// Follow the corrections in the last of `sentences`, one after the other,
    /// and say which tokens are gone then. They still stand there: a sentence
    /// of a thousand corrections would be moved a thousand times as well.
    fn take_back(
        &mut self,
        sentences: &mut Vec<(usize, usize)>,
        report: &mut impl FnMut(Vec<usize>),
    ) -> Option<(usize, usize)> {
        let (mut start, end) = *sentences.last()?;
        let words: Vec<_> = (start..=end)
            .filter(|&index| !self.is_any_filler_word(index))
            .collect();
        let spoken: Vec<_> = words
            .iter()
            .map(|&index| {
                let token = &self.items[index];
                if token.protected {
                    token.text.as_str()
                } else {
                    token.word()
                }
            })
            .collect();

        // The commands with an end or a pause behind them, by their first word.
        // Each acts where it opens the sentence, and those `inside` anywhere.
        let mut opening: Vec<Option<usize>> = vec![None; spoken.len() + 1];
        let mut inside = vec![VecDeque::new(); CORRECTIONS.len()];
        for (kind, command) in CORRECTIONS.iter().enumerate() {
            for (at, said) in spoken.windows(command.len()).enumerate() {
                let last = at + command.len() - 1;
                // A question is not a command: "Scratch that? Or fix it?"
                if said != *command
                    || self.items[words[last]].ends_with_question()
                    || last + 1 < spoken.len() && !self.comma_after(words[last], end)
                {
                    continue;
                }
                opening[at] = Some(kind);
                // Quoted after a speech verb: "If I say, scratch that, …"
                if at > 0
                    && !SPEECH_VERBS.contains(&self.items[words[at - 1]].word())
                    && self.comma_before(words[at], start)
                {
                    inside[kind].push_back(at);
                }
            }
        }
        if opening.iter().all(Option::is_none) {
            return None;
        }

        // A correction can capitalize the word behind it. Keep only the
        // lead-in tests here so we can release the borrowed spellings.
        let leads: Vec<_> = spoken
            .iter()
            .map(|&word| {
                (
                    CORRECTION_LEAD_INS.contains(&word),
                    matches!(word, "no" | "нет"),
                )
            })
            .collect();
        sentences.pop();
        let mut previous = self.previous_sentence(sentences);
        let mut gone: Option<(usize, usize)> = None;
        let mut next = 0;
        loop {
            let after_question =
                previous.is_some_and(|at| self.items[sentences[at].1].ends_with_question());
            let open = next
                + leads[next..]
                    .iter()
                    .take_while(|&&(lead, answer)| lead && !(answer && after_question))
                    .count();
            for places in &mut inside {
                while places.front().is_some_and(|&at| at < next) {
                    places.pop_front();
                }
            }
            let first = inside.iter().enumerate();
            let first = first.filter_map(|(kind, places)| Some((kind, *places.front()?)));
            let first = first.chain(opening[open].map(|kind| (kind, open)));
            let Some((kind, at)) = first.min() else {
                break;
            };

            // Where it opens the sentence it takes the one before as well.
            // Sentences of nothing but hesitation go with it.
            let from = match sentences.get(previous.unwrap_or(0)) {
                Some(sentence) if at == open => sentence.0,
                _ => start,
            };
            next = at + CORRECTIONS[kind].len();
            let closes = next == leads.len();
            let to = if closes { end } else { words[next - 1] };
            let seam = gone.map_or(start, |gone| gone.0);
            let taken = (from..seam).chain(start..=to);
            report(taken.map(|index| self.items[index].place).collect());
            let opener = !self.items[from].starts_lowercase();
            let leading = self.items[from].separator.clone();
            let seam = seam.min(from);
            gone = Some((seam, to));
            start = to + 1;
            if at == open {
                sentences.truncate(sentences.partition_point(|sentence| sentence.0 < from));
                previous = self.previous_sentence(sentences);
            }
            if start == self.items.len() {
                break;
            }
            // The text's leading whitespace stays where it was, and a line break
            // in front of the removed piece survives it.
            let left = &mut self.items[start];
            if seam == 0 || has_line_break(&leading) && !has_line_break(&left.separator) {
                left.separator = leading;
            }
            // What is left opens the sentence when the removed piece did
            // ("vs. coffee, scratch that, water" did not).
            if opener && !left.protected {
                self.capitalize_first_letter(start);
            }
            // With other words beside it "Mr." can end a sentence, and with a
            // capital a hesitation can be a word. Then it is read again.
            if closes
                || self.is_any_filler_word(start) == (words[next] == start)
                || !self.ends_the_same_without(seam, to)
            {
                break;
            }
        }
        if gone.is_none() {
            sentences.push((start, end));
        }
        gone
    }

    /// Whether the sentences around `from..=to` end where they do now once it
    /// is gone. Only the words next to one another count for that.
    fn ends_the_same_without(&self, from: usize, to: usize) -> bool {
        let before = &self.items[from.saturating_sub(3)..from];
        let behind = &self.items[to + 1..self.items.len().min(to + 4)];
        let near = Tokens {
            items: [before, behind].concat(),
            trailing: String::new(),
            protected_words: self.protected_words,
            // Only sentence boundaries are queried on this small window.
            english_markers: 0,
            um_word_markers: 0,
            not_russian_tokens: 0,
        };
        let same = |index: usize, now: usize| near.ends_sentence(index) == self.ends_sentence(now);
        (before.is_empty() || same(before.len() - 1, from - 1))
            && (0..behind.len().min(2)).all(|at| same(before.len() + at, to + 1 + at))
    }

    /// The last of `sentences` that is more than hesitation.
    fn previous_sentence(&self, sentences: &[(usize, usize)]) -> Option<usize> {
        let spoken = |&(start, end): &(usize, usize)| {
            !(start..=end).all(|index| self.is_any_filler_word(index))
        };
        sentences.iter().rposition(spoken)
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

        let measures = index > 0 && {
            let previous = &self.items[index - 1];
            previous.text.chars().any(|c| c.is_ascii_digit())
                || NUMBER_WORDS.contains(&previous.word())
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
            UNIT_TALK.contains(&word) || (word == "mm" && !self.clause_opens(at))
        })
    }

    /// The take speaks of letters, or names two of them ("not plan b but plan
    /// c"), so a short piece in it can be meant.
    fn speaks_of_letters(&self) -> bool {
        let mut letters = HashSet::new();
        for token in self.items.iter().filter(|token| !token.protected) {
            let word = token.word();
            if LETTER_TALK.contains(&word) {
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
                && CLAUSE_LEADS.contains(&lead)
                && !(lead == "but" && index >= 3 && self.items[index - 3].word() == "not")
        }
    }

    /// Whether "you" or "it" at `index` does something and has nothing done to
    /// it: a clause opens, or a comma or a joining word stands before it.
    fn is_a_subject(&self, index: usize) -> bool {
        self.clause_opens(index) || {
            let before = &self.items[index - 1];
            before.punctuation() == ","
                || (before.punctuation().is_empty() && SUBJECT_LEADS.contains(&before.word()))
        }
    }

    /// Where a run of bare hesitations starting at `index` ends, when it has
    /// "uh" three times, or twice inside a phrase: "uh uh" that stands for
    /// itself can be "no".
    fn long_hesitation_end(&self, index: usize) -> Option<usize> {
        if index > 0 {
            let previous = self.items[index - 1].word();
            if ["nuh", "goes"].contains(&previous) || SPEECH_VERBS.contains(&previous) {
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
            if self.is_kept(token) || !HESITATION_SOUNDS.contains(&word) {
                break;
            }
            // The last one can be half of "uh huh".
            if bare
                && self
                    .word_at(Some(at + 1))
                    .is_some_and(|next| INTERJECTION_TAILS.contains(&next))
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
        // Not letters somewhere in the take: who stutters says those as well.
        let end = end.filter(|&end| !self.names_a_sound(index, end));
        // "Uh uh, don't merge that."
        let stands_apart = meets_uh_huh
            || self.opens_sentence(index)
            || self.items[index - 1].ends_with_comma()
            || HESITATION_SOUNDS.contains(&self.items[index - 1].word())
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
                .is_some_and(|next| ["means", "meant"].contains(&next))
        {
            return true;
        }
        if start == 0 || !bare(start - 1) {
            return false;
        }
        let before = self.items[start - 1].word();
        SOUND_TALK.contains(&before)
            || start > 1
                && bare(start - 2)
                && ["is", "was", "like", "of", "as"].contains(&before)
                && SOUND_TALK.contains(&self.items[start - 2].word())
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
                    self.update_text(previous, |text| text.push_str(&terminal));
                }
            } else if self.items[previous].ends_with_comma()
                && (is_last || (filler.ends_with_comma() && !self.comma_before_is_grammar(index)))
            {
                // The commas around a hesitation are its pause.
                self.update_text(previous, |text| {
                    text.pop();
                });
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
                self.update_text(previous, |text| text.push(','));
            }
        } else if index > 0 && !terminal.is_empty() && !self.ends_sentence(index - 1) {
            self.items
                .insert(index, Token::new(String::new(), terminal, false));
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
                && !self.protected_words.contains(token.word())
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

        let runs_on = has_after && closing.is_empty();
        let comma_after = closing == "," && has_after;
        let opens = self.opens_sentence(start);
        let after_comma = start > 0
            && self.items[start - 1].ends_with_comma()
            && !self.items[start - 1].protected;
        let previous = if start > 0 {
            self.items[start - 1].word()
        } else {
            ""
        };

        let bare_previous = start > 0 && self.items[start - 1].punctuation().is_empty();
        // Words left in the sentence after the hedge (only checked up to 4).
        let mut rest = 0;
        if has_after && !self.ends_sentence(end) {
            let mut at = end + 1;
            while at < self.items.len() && rest < 4 {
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
                        || (after == "и" && NU_I_MEANT_BEFORE.contains(&second)));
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
                    token.text.chars().any(|c| c.is_ascii_digit()) || amount(token.word())
                }) || (["a", "an"].contains(&after)
                    && self.word_at(Some(end + 2)).is_some_and(amount));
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
            // "and I you know I think": the word around it is one said twice.
            "you know"
                if runs_on
                    && bare_previous
                    && previous == after
                    && KEPT_AROUND.contains(&after) =>
            {
                true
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
                .is_some_and(|word| LIKE_SAYING.contains(&word))
        });
        if next.protected || points_back {
            return false;
        }
        let after = next.word();

        (LIKE_AFTER.contains(&previous) && !LIKE_MEANT_BEFORE.contains(&after))
            || (after == "if" && !LIKE_IF_MEANT_AFTER.contains(&previous))
            || (LIKE_AFTER_CONJUNCTION.contains(&previous)
                && LIKE_CLAUSES.contains(&after)
                && next.punctuation().is_empty())
    }

    fn strip_closing_pauses(&mut self, index: usize) {
        self.update_text(index, |text| {
            while matches!(text.chars().last(), Some(',' | ';' | ':')) {
                text.pop();
            }
        });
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
        self.update_text(index, |text| *text = capitalized);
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
                self.update_text(index - 1, |text| text.push('.'));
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
        let russian = self.not_russian_tokens == 0;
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

        let next = self.items[end + 1].word();

        let whole = stem(next);
        let opens = self.clause_opens(index);

        // "But it it's", "I I'm". Only "I" can't be what was seen or run before
        // it ("run it it's slow"), so it restarts anywhere.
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
                && !names_a_letter(before.word())
                && !self.follows_a_russian_numbered_noun(index)
        }
    }

    /// "Открой раздел I I'll explain": the "I" at `index` is the number of the
    /// section.
    fn follows_a_russian_numbered_noun(&self, index: usize) -> bool {
        index > 0
            && self.items[index - 1].punctuation().is_empty()
            && crate::little_words::is_russian_numbered_noun(self.items[index - 1].word())
    }

    /// The word at `index` broke off, and the one before it is said again after
    /// it, with the broken word whole behind: "you c you can".
    fn restarts_around(&self, index: usize) -> bool {
        let word = self.items[index - 1].word();
        let beginning = self.items[index].word();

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

        let before = self.word_at(index.checked_sub(2)).unwrap_or_default();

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

        if !is_beginning(word, RUSSIAN_CONSONANTS)
            || (word.chars().count() == 1 && !RUSSIAN_BEGINNINGS.contains(&word))
            || !self.is_whole(end + 1, word, RUSSIAN_CONSONANTS)
        {
            return None;
        }
        // "две н н", "пять л л", "в п п": letters, a measure, a name.
        let stands =
            self.opens_sentence(index) || RUSSIAN_LEADS.contains(&self.items[index - 1].word());
        let spelled = self
            .items
            .iter()
            .any(|token| LETTER_WORDS.contains(&token.word()));
        (stands && !spelled).then_some(end - index + 1)
    }

    /// The word at `index` is `beginning` said whole: longer, in small letters
    /// only, with a vowel.
    fn is_whole(&self, index: usize, beginning: &str, consonants: &str) -> bool {
        let word = self.items[index].word();
        let word = stem(word);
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
            let restart = if self.items[index].text == "--" {
                self.dash_restart_length(index)
            } else if self.is_kept(&self.items[index]) {
                None
            } else if self.items[index].punctuation().is_empty() {
                self.bare_restart_length(index)
                    .or_else(|| self.begun_again_length(index))
            } else {
                self.comma_restart_length(index)
                    .or_else(|| self.comma_group_length(index))
                    .or_else(|| self.around_a_piece_length(index))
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

                let clause_start = self.opens_sentence(start)
                    || self.items[start - 1].ends_with_comma()
                    || (length >= 2 && COMMA_STUTTER_WORDS.contains(&last))
                    || (length >= 2
                        && PAUSE_COMMA_WORDS.contains(&last)
                        && !AND_WORDS.contains(&self.items[start].word()))
                    || (length == 1
                        && RESTART_PRONOUNS.contains(&last)
                        && !JOINING_WORDS.contains(&self.items[index - 1].word()));
                let answers_no = length == 1 && last == "не";
                clause_start
                    && !answers_no
                    && tail.punctuation().is_empty()
                    && !self.items[index + 1..=index + length]
                        .iter()
                        .any(|token| self.is_kept(token))
            })
    }

    /// The double hyphen at `index`, the recognizer's own mark, shows where a
    /// phrase broke off, when what stands before it stops short and is said
    /// again: "Move the -- move the budget". Counts the dash.
    fn dash_restart_length(&self, index: usize) -> Option<usize> {
        let length = self.restart_length(index)?;
        let last = self.items[index - 1].word();
        (PAUSE_COMMA_WORDS.contains(&last)
            || UNFINISHED_WORDS.contains(&last)
            || (length > 1 && self.opens_sentence(index - length)))
        .then_some(length + 1)
    }

    /// How many words ending at `index`, a comma after them, are said again and
    /// go on, when they are a phrase that stands for itself: "And the car, the
    /// car behind it", or three words and more that stop
    /// short, a comma among them or not: "just, rounded the, just rounded the
    /// corner".
    fn comma_group_length(&self, index: usize) -> Option<usize> {
        if self.items[index].punctuation() != "," {
            return None;
        }
        (2..=6).rev().find(|&length| {
            if index + 1 < length || index + length + 1 >= self.items.len() {
                return false;
            }
            let start = index + 1 - length;
            let first = &self.items[start..=index];
            let second = &self.items[index + 1..=index + length];
            let same = first.iter().zip(second.iter()).all(|(a, b)| {
                a.word() == b.word()
                    && b.punctuation().is_empty()
                    && !self.is_kept(a)
                    && !self.is_kept(b)
                    && a.unquoted() == a.text
                    && (!b.starts_uppercase() || b.is_first_person())
            });
            if !same
                || !self.goes_on(index + length)
                || self.items[index + length + 1].word() == self.items[start].word()
                || first.iter().any(|token| {
                    is_a_number(token.word()) || token.text.chars().any(|c| c.is_ascii_digit())
                })
            {
                return false;
            }
            let opener = self.items[start].word();

            let last = self.items[index].word();

            let bare = first[..length - 1]
                .iter()
                .all(|token| token.punctuation().is_empty());
            let commas = first[..length - 1]
                .iter()
                .all(|token| ["", ","].contains(&token.punctuation()));
            // Not what a clause ends with: "When I open the app, the app
            // crashes.", nor poetic repetition after a comma: ", my eyes, my eyes".
            let phrase = (PHRASE_OPENERS.contains(&opener)
                || (length >= 3
                    && (PLAIN_PREPOSITIONS.contains(&opener)
                        || RUSSIAN_PREPOSITIONS.contains(&opener))))
                && self.a_new_clause_starts(start);
            let stops_short = (PAUSE_COMMA_WORDS.contains(&last)
                || BARE_UNFINISHED_WORDS.contains(&last))
                && !SUBJECT_PRONOUNS.contains(&last)
                && !AND_WORDS.contains(&opener);
            (bare && phrase) || (length >= 3 && commas && stops_short)
        })
    }

    /// A word, its beginning and the word again: "a minor car, ca, car crash".
    /// Both the first and the piece go. The piece is no word of its own ("then,
    /// the, then").
    fn around_a_piece_length(&self, index: usize) -> Option<usize> {
        if index + 2 >= self.items.len() || !self.items[index].ends_with_comma() {
            return None;
        }
        // Seen from the piece: the word before it and the one after are the same.
        let (first, piece, again) = (index.checked_sub(1)?, index, index + 1);
        let word = self.items[again].word();
        let start = self.items[piece].word();
        let short = start.chars().count();
        let same = self.items[first].word() == word
            && ["", ","].contains(&self.items[first].punctuation())
            && self.goes_on(again)
            && word.starts_with(start)
            && (2..word.chars().count()).contains(&short)
            && word.chars().all(is_letter)
            && ![PAUSE_COMMA_WORDS, SUBJECT_WORDS, WEIGHT_WORDS]
                .iter()
                .any(|words| words.contains(&start))
            && ![first, piece, again].iter().any(|&at| {
                self.is_kept(&self.items[at]) || (at > first && self.items[at].starts_uppercase())
            });
        same.then_some(2)
    }

    /// How many words ending at `end` are said again right after with no
    /// pause: "we need to we need to finish", "the main thing the main thing
    /// is". Two words or more, no number and no name, the second copy running
    /// on into something new ("again and again and again", "back to back to
    /// back" stay), not opening with "and" ("you and I and I mean") unless it
    /// stops where nothing can ("and a and a white car"), and the first copy
    /// stopping where a phrase cannot end, three words long, or opening the
    /// sentence with a subject or a question: "Can you can you", "Мы решили мы
    /// решили".
    fn bare_restart_length(&self, end: usize) -> Option<usize> {
        (2..=6).rev().find(|&length| {
            if end + 1 < length || end + length + 1 >= self.items.len() {
                return false;
            }
            let start = end + 1 - length;
            // Repeated entries on separate lines are not a spoken restart.
            if self.items[start + 1..=end + length]
                .iter()
                .any(|token| has_line_break(&token.separator))
            {
                return false;
            }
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
                // A quote that closes hides the mark inside it.
                && !first.iter().any(|token| token.unquoted() != token.text)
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
                && !["and", "or", "but", "nor"].contains(&self.items[end].word())
                && self.items[end + length + 1].word() != self.items[start].word();
            if !matches {
                return false;
            }
            let first_word = self.items[start].word();

            let last = self.items[end].word();

            // "four one two four one two seven" is read out.
            if first.iter().all(|token| is_a_number(token.word())) {
                return false;
            }
            let stops_short = PAUSE_COMMA_WORDS.contains(&last)
                || BARE_UNFINISHED_WORDS.contains(&last)
                || (last == "это" && RUSSIAN_PREPOSITIONS.contains(&first_word));
            if AND_WORDS.contains(&first_word) {
                // Not "on and on and on we go", "you and I and I mean", "less
                // and less and less time". Longer ones say who does it: "and
                // they were going and they were going fast".
                return (stops_short
                    && !SUBJECT_PRONOUNS.contains(&last)
                    && (start == 0 || self.items[start - 1].word() != last))
                    || (length >= 3
                        && first[1..length - 1]
                            .iter()
                            .any(|token| SUBJECT_WORDS.contains(&token.word())));
            }
            stops_short
                || UNFINISHED_WORDS.contains(&last)
                || length >= 3
                || SHORTENED_SUBJECTS.contains(&first_word)
                || (((opens && RESTART_OPENERS.contains(&first_word))
                    || (self.a_new_clause_starts(start)
                        && !is_a_number(last)
                        // "a b a b c"
                        && !self.items[end].is_single_letter()
                        && (RESTART_PRONOUNS.contains(&first_word)
                            || RUSSIAN_SUBJECTS.contains(&first_word)
                            || PHRASE_OPENERS.contains(&first_word))))
                    && !(REPORTING_VERBS.contains(&last) && !["i", "я"].contains(&first_word)))
        })
    }

    /// A sentence starts at `index`, or a word before it joins a clause on:
    /// what is said there is no object of a verb before it, as in "I opened
    /// the app the app crashed".
    fn a_new_clause_starts(&self, index: usize) -> bool {
        self.opens_sentence(index) || CLAUSE_JOINERS.contains(&self.items[index - 1].word())
    }

    /// How many words ending at `end` were given up before the same start came
    /// again with something else: "he misplaced the | he dropped the ball",
    /// "there was | there were", "with a | with an older woman". The first
    /// piece has to stop where nothing can end, so that no clause is lost.
    fn begun_again_length(&self, end: usize) -> Option<usize> {
        // The language is asked last: that reads the whole take.
        self.given_up_length(end).filter(|_| {
            let last = self.items[end].word();
            if last.starts_with(cyrillic::is_russian_letter) {
                self.is_russian(last)
            } else {
                self.reads_as_english()
            }
        })
    }

    fn given_up_length(&self, end: usize) -> Option<usize> {
        let again = end + 1;
        if again + 1 >= self.items.len() || !self.goes_on(end) {
            return None;
        }
        // Bare words in one line, no name, number or taught word among them.
        let free = |from: usize, to: usize| {
            (from..=to).all(|at| {
                let token = &self.items[at];
                token.punctuation().is_empty()
                    && !self.is_kept(token)
                    && !token.text.chars().any(|c| c.is_ascii_digit())
                    && (at == from || !has_line_break(&token.separator))
                    && (!token.starts_uppercase()
                        || token.is_first_person()
                        || (at == from && self.opens_sentence(from)))
            })
        };
        let word = |at: usize| self.items[at].word().replace('\u{2019}', "'");
        let (last, subject) = (word(end), word(again));
        let (last, subject) = (last.as_str(), subject.as_str());
        if !free(end, again) {
            return None;
        }
        let russian = last.chars().next().is_some_and(cyrillic::is_russian_letter);
        // An article runs into a subject, which no sentence does: "he misplaced
        // the he dropped the ball". Not "the I in team".
        if ARTICLES.contains(&last)
            && (RESTART_PRONOUNS.contains(&stem(subject))
                || (["it", "you", "there"].contains(&stem(subject))
                    && (stem(subject) != subject
                        || THERE_VERBS.contains(&word(again + 1).as_str()))))
            && !["is", "in", "on", "and", "or", "said"].contains(&word(again + 1).as_str())
        {
            let found = (2..=6).find(|&length| {
                length <= end + 1
                    && stem(&word(end + 1 - length)) == stem(subject)
                    && free(end + 1 - length, end)
            });
            if found.is_some() {
                return found;
            }
        }
        // "with a with an older woman", never "from the from field".
        if end >= 1
            && ARTICLES.contains(&last)
            && PLAIN_PREPOSITIONS.contains(&subject)
            && word(end - 1) == subject
            && SUBJECT_DETERMINERS.contains(&word(again + 1).as_str())
            && word(again + 1) != last
            && free(end - 1, end)
        {
            return Some(2);
        }
        // Two to four words, one that ends nothing, and the same two to four:
        // "the ball hit the | the ball hit his shoe", "it was just | it was".
        let ends_nothing = if russian {
            RUSSIAN_PREPOSITIONS.contains(&last)
        } else {
            ARTICLES.contains(&last)
                || ["very", "just", "gonna", "every", "kinda"].contains(&last)
                // "it was basically it was like a family"
                || (["basically", "actually", "like", "probably", "literally"].contains(&last)
                    && end >= 2
                    && BE_VERBS.contains(&word(end - 1).as_str())
                    && ["it", "there", "i", "we", "they", "he", "she"]
                        .contains(&word(end - 2).as_str())
                    && self.a_new_clause_starts(end - 2)
                    && !self.sentence_has_before(end - 2, &[RELATIVES, RELATIVES_BEFORE_VERBS]))
        };
        if ends_nothing {
            let found = (2..=4).rev().find(|&length| {
                if end < length || again + length >= self.items.len() {
                    return false;
                }
                let start = end - length;
                free(start, end)
                    && free(again, again + length - 1)
                    && (0..length).all(|at| word(start + at) == word(again + at))
                    && word(again + length) != last
                    && !(start..end).all(|at| is_a_number(&word(at)))
            });
            if let Some(length) = found {
                return Some(length + 1);
            }
        }
        // A subject and a verb that has said nothing yet, and the subject again
        // with another verb: "There was there were", "I want I would like".
        if end >= 1
            && again + 2 < self.items.len()
            && EMPTY_VERBS.contains(&last)
            && word(end - 1) == stem(subject)
            && (RESTART_PRONOUNS.contains(&stem(subject))
                || ["it", "there"].contains(&stem(subject)))
            && self.a_new_clause_starts(end - 1)
            && free(end - 1, end)
            && !self.sentence_has_before(end - 1, &[RELATIVES, RELATIVES_BEFORE_VERBS])
        {
            let verb = word(again + 1);
            let verb = verb.as_str();
            let goes_on = stem(subject) != subject
                || (stem(subject) != "there" || THERE_VERBS.contains(&verb))
                    && (EMPTY_VERBS.contains(&verb) || BE_VERBS.contains(&verb));
            if goes_on && verb != last && !SPEECH_VERBS.contains(&verb) {
                return Some(2);
            }
        }
        None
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
            |t| &t.word,
        )
    }

    fn collapse_stutters(&mut self) -> bool {
        let mut changed = false;
        let mut speaks_of_letters = None;
        let mut index = 1;
        while index < self.items.len() {
            if !self.is_stutter(index, &mut speaks_of_letters)
                || self.quoted_restart(index - 1, index)
            {
                index += 1;
                continue;
            }
            let punctuation = self.items[index].punctuation().to_string();
            self.update_text(index - 1, |text| {
                if text.ends_with(',') {
                    text.pop();
                }
                text.push_str(&punctuation);
            });
            self.remove_at(index);
            changed = true;
        }
        changed
    }

    /// A small "i" at `index`, said from `first` on, is the speaker: an English
    /// take, what "I" does right after it, and no numeral before.
    fn is_the_speaker(&self, index: usize, first: usize) -> bool {
        self.reads_as_english()
            && !self.um_is_a_word()
            && self.items[index].punctuation().is_empty()
            && self
                .word_at(Some(index + 1))
                .is_some_and(|next| pronoun::follows_a_doubled_one(&next.replace('\u{2019}', "'")))
            && (first == 0 || !names_a_letter(self.items[first - 1].word()))
    }

    fn is_stutter(&self, index: usize, speaks_of_letters: &mut Option<bool>) -> bool {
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
        // "i" is the pronoun only: Polish "i i" is "and i", and after a name it
        // is a numeral: "World War I I moved". A small one counts where what
        // follows is said of the speaker: "so i i think".
        if word == "i"
            && (self.follows_a_name(index - 1)
                || self.follows_a_russian_numbered_noun(index - 1)
                || !(previous.text.starts_with('I') && current.text.starts_with('I'))
                    && !self.is_the_speaker(index, index - 1))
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
            if RUN_ON_STUTTER_WORDS.contains(&word) {
                return current.punctuation().is_empty()
                    && (!ENGLISH_STUTTER_WORDS.contains(&word) || self.reads_as_english());
            }
            let written = word.replace('\u{2019}', "'");
            if ENGLISH_RUN_ON_STUTTER_WORDS.contains(&written.as_str()) {
                // "Use and and or" and "the keyword from from" name the word.
                let named = CODE_WORDS.contains(&word)
                    && (*speaks_of_letters.get_or_insert_with(|| self.speaks_of_letters())
                        || self
                            .word_at(Some(index + 1))
                            .is_some_and(|next| ["and", "or", "not"].contains(&next)));
                // "My my" opening a sentence is said in wonder.
                return current.punctuation().is_empty()
                    && !named
                    && !(word == "my" && self.opens_sentence(index - 1))
                    && self.reads_as_english();
            }
            if CLAUSE_OPENING_STUTTER_WORDS.contains(&word) {
                return current.punctuation().is_empty()
                    && self.is_a_subject(index - 1)
                    && self.reads_as_english();
            }
            // "The one I'm thinking of of course is yours."
            let of_course = word == "of" && self.word_at(Some(index + 1)) == Some("course");
            return (STUTTER_WORDS.contains(&word) && !of_course)
                || self.is_said_twice_by_a_slip(index, &written);
        }
        if previous.punctuation() != "," {
            return false;
        }
        if self.is_said_twice_across_a_comma(index, word) {
            return true;
        }
        // "не, не" inside a sentence; opening one, "Не, не надо" says no.
        if shortened
            || COMMA_STUTTER_WORDS.contains(&word)
            || (word == "не" && !self.opens_sentence(index - 1))
        {
            return true;
        }
        self.opens_sentence(index - 1) && OPENING_COMMA_STUTTER_WORDS.contains(&word)
    }

    /// The words before `index` in its sentence hold one of `words`, or a short
    /// form of one ("what's").
    fn sentence_has_before(&self, index: usize, words: &[&[&str]]) -> bool {
        for at in (0..index).rev() {
            if self.ends_sentence(at) {
                return false;
            }
            let word = self.items[at].word();
            if words.iter().any(|list| list.contains(&stem(word))) {
                return true;
            }
        }
        false
    }

    /// The word right before `index`, when no mark stands between them.
    fn bare_word_before(&self, index: usize) -> &str {
        index
            .checked_sub(1)
            .map(|at| &self.items[at])
            .filter(|token| token.punctuation().is_empty())
            .map(|token| token.word().trim_start_matches(|c: char| !is_letter(c)))
            .unwrap_or("")
    }

    /// The word at `index` goes on into another one in the same line.
    fn goes_on(&self, index: usize) -> bool {
        self.items[index].punctuation().is_empty()
            && self
                .items
                .get(index + 1)
                .is_some_and(|next| !has_line_break(&next.separator))
    }

    /// Russian letters in the word, and nothing in the take that is another
    /// Cyrillic language.
    fn is_russian(&self, word: &str) -> bool {
        word.chars().next().is_some_and(cyrillic::is_russian_letter) && self.not_russian_tokens == 0
    }

    /// Whether the word at `index`, the same as the one before it with nothing
    /// between them, was said twice by a slip.
    fn is_said_twice_by_a_slip(&self, index: usize, word: &str) -> bool {
        if !self.goes_on(index) {
            return false;
        }
        let first = index - 1;
        let next = self.items[index + 1].word();

        let before = self.bare_word_before(first);

        // Three times is weight or play for all but the small words.
        let twice = next != word && (first == 0 || self.items[first - 1].word() != word);
        if self.is_russian(word) {
            return self.is_russian_said_twice(index, word, before, next, twice);
        }
        if !self.reads_as_english() {
            return false;
        }
        if ENGLISH_SAID_TWICE.contains(&word) {
            return true;
        }
        let plain_clause = |words: &[&[&str]]| !self.sentence_has_before(first, words);
        match word {
            // "It's for me me and my wife", "trust me me too".
            "me" | "us" | "him" | "them" => {
                return twice && !["and", "or", "too", "neither", "either"].contains(&next);
            }
            // "maybe maybe not"
            "maybe" | "probably" => return next != "not",
            // "I want those those are nice"
            "these" | "those" => return !BE_VERBS.contains(&next),
            // "I'll tell you when when I know."
            "when" | "where" => {
                return self.a_new_clause_starts(first) || ["that", "or"].contains(&before);
            }
            "by" => return !self.opens_sentence(first) && !CAME_BY.contains(&before),
            "cause" => return !DETERMINERS.contains(&before) && before != "root",
            "so" => {
                return next == "as"
                    || (SO_GOES_ON.contains(&next)
                        && (self.opens_sentence(first) || before == "and" || before == "but"));
            }
            // "Here and there there are trees."
            "there" => {
                return THERE_VERBS.contains(&next)
                    && !(before == "and" && self.bare_word_before(first - 1) == "here")
                    && (self.clause_opens(first) || SUBJECT_LEADS.contains(&before));
            }
            "in" | "on" | "at" | "for" => {
                return (self.clause_opens(first) || PLACE_LEADS.contains(&before))
                    && !COUNTED_FOLLOWERS.contains(&next)
                    && !["loop", "loops"].contains(&next);
            }
            "be" | "been" | "being" => return plain_clause(&[RELATIVES, RELATIVES_BEFORE_VERBS]),
            _ => {}
        }
        if first == 0 {
            return false;
        }
        if SHORT_VERBS.contains(&word) {
            return self.is_the_subject(first - 1) && plain_clause(&[RELATIVES]);
        }
        // From here on small letters only, twice only, and running on.
        if !twice || !self.items[first].starts_lowercase() || !self.runs_on(index) {
            return false;
        }
        // "the report report is late": no adjective stands before a verb.
        if SUBJECT_DETERMINERS.contains(&before)
            && self.a_new_clause_starts(first - 1)
            && [CLAUSE_VERBS, SUBJECT_VERBS, PAST_VERBS]
                .iter()
                .any(|verbs| verbs.contains(&next))
            && word.len() >= 3
            && word.chars().all(|c| c.is_ascii_lowercase())
            && !is_a_number(word)
            && ![DOUBLE_SOUNDS, PAUSE_COMMA_WORDS, WEIGHT_WORDS]
                .iter()
                .any(|words| words.contains(&word))
        {
            return true;
        }
        // A verb never goes where the first closes a clause of its own: "the
        // man I saw saw me", "the changes the team made made it worse".
        if NO_VERB_FORMS.contains(&word) || !plain_clause(&[RELATIVES, RELATIVES_BEFORE_VERBS]) {
            return false;
        }
        if PRESENT_VERBS.contains(&word) {
            return before == "to"
                || (SUBJECT_PRONOUNS.contains(&before) && self.is_the_subject(first - 1));
        }
        if PAST_VERBS.contains(&word)
            || (word.len() >= 5 && word.ends_with("ed") && !word.ends_with("eed"))
        {
            return BEFORE_PAST_VERBS.contains(&before) || self.is_the_subject(first - 1);
        }
        word.len() >= 6
            && word.ends_with("ing")
            && (word != "going" || next == "to")
            && !SUBJECT_DETERMINERS.contains(&before)
            && !INTENSIFIERS.contains(&before)
            && !(before.contains('\'') && !self.clause_opens(first - 1))
    }

    /// The words up to `end` are the subject a clause opens with: "he", "my
    /// case number", "and the white car".
    fn is_the_subject(&self, end: usize) -> bool {
        let opens = |at: usize| {
            self.a_new_clause_starts(at)
                || ["that", "if", "when"].contains(&self.bare_word_before(at))
        };
        if !self.items[end].punctuation().is_empty() {
            return false;
        }
        if opens(end) && CLAUSE_OPENING_SUBJECTS.contains(&self.items[end].word()) {
            return true;
        }
        // A noun with its "the", and no other subject or phrase in between:
        // not "the man he", "the changes the team".
        (1..=3)
            .take_while(|&back| {
                let word = self.items[end + 1 - back].word();

                end >= back
                    && self.items[end - back].punctuation().is_empty()
                    && ![SUBJECT_WORDS, JOINING_WORDS, SUBJECT_DETERMINERS]
                        .iter()
                        .any(|words| words.contains(&word))
            })
            .any(|back| {
                SUBJECT_DETERMINERS.contains(&self.items[end - back].word()) && opens(end - back)
            })
    }

    /// The Russian half of [`Self::is_said_twice_by_a_slip`].
    fn is_russian_said_twice(
        &self,
        index: usize,
        word: &str,
        before: &str,
        next: &str,
        twice: bool,
    ) -> bool {
        let first = index - 1;
        if RUSSIAN_SAID_TWICE.contains(&word) {
            return true;
        }
        if RUSSIAN_OBJECTS.contains(&word) {
            return twice
                && !RUSSIAN_PREPOSITIONS.contains(&before)
                && (self.a_new_clause_starts(first)
                    || JOINING_WORDS.contains(&before)
                    || is_russian_infinitive(next));
        }
        if RUSSIAN_BE.contains(&word) || RUSSIAN_FINISHED.contains(&word) {
            return twice
                && !["и", "а", "но", "да", "пока"].contains(&next)
                && !self.sentence_has_before(first, &[RUSSIAN_RELATIVES]);
        }
        // "и мужчина мужчина играл": who did it, said twice. Not "быстро быстро
        // побежал", "шёл шёл упал".
        if twice
            && word.chars().count() >= 3
            && !word.ends_with('о')
            && !is_russian_past_tense(word)
            && !is_a_number(word)
            && !WEIGHT_WORDS.contains(&word)
            && !RUSSIAN_NO_NOUNS.contains(&word)
            && self.runs_on(index)
            && is_russian_past_tense(next)
            && (self.a_new_clause_starts(first)
                || (["этот", "эта", "эти", "тот", "та"].contains(&before)
                    && self.a_new_clause_starts(first - 1)))
        {
            return true;
        }
        match word {
            // "Не не надо" says no, "Я не не хочу, а не могу" says it twice.
            // "не знаю, как как раз это сделать"
            "как" => next != "раз",
            // "Надеюсь, я не не вовремя" is one word.
            "не" => {
                !self.opens_sentence(first)
                    && twice
                    && next != "вовремя"
                    && !self.denies_the_denial(index)
            }
            "что" => {
                twice
                    && !WHATEVER_FOLLOWERS.contains(&next)
                    && !["так", "потому", "то", "тем"].contains(&before)
            }
            // "вариант а а потом", "а а б б".
            "а" => {
                !NAMED_BY_A_LETTER.contains(&before)
                    && ![first.checked_sub(1), Some(index + 1)]
                        .into_iter()
                        .flatten()
                        .any(|at| {
                            let token = &self.items[at];
                            token.is_single_letter() && !ONE_LETTER_WORDS.contains(&token.word())
                        })
            }
            _ => false,
        }
    }

    /// "Я не не хочу, а не могу", "он не не пришёл, просто опоздал": a comma and
    /// the real reason follow.
    fn denies_the_denial(&self, index: usize) -> bool {
        (index..self.items.len().saturating_sub(1))
            .take_while(|&at| !self.ends_sentence(at))
            .any(|at| {
                self.items[at].ends_with_comma()
                    && ["а", "просто", "но", "я"].contains(&self.items[at + 1].word())
            })
    }

    /// Whether the word at `index`, the same as the one before the comma, was
    /// said twice by a slip: "with, with the team", "и, и потом".
    fn is_said_twice_across_a_comma(&self, index: usize, word: &str) -> bool {
        if !self.goes_on(index) {
            return false;
        }
        let first = index - 1;
        let next = self.items[index + 1].word();

        if RUSSIAN_COMMA_SAID_TWICE.contains(&word) {
            return next != word
                && !self.opens_sentence(first)
                && !(word == "что" && WHATEVER_FOLLOWERS.contains(&next))
                && self.is_russian(word);
        }
        // Alone between two pauses, or alone at the start of a sentence.
        if ALONE_BETWEEN_COMMAS.contains(&word)
            && next != word
            && !["and", "or", "too", "и", "или", "тоже"].contains(&next)
            && (self.opens_sentence(first) || self.items[first - 1].ends_with_comma())
            && !(["не", "там"].contains(&word) && self.opens_sentence(first))
        {
            return self.is_russian(word) || self.reads_as_english();
        }
        if word == "there" {
            return self.opens_sentence(first)
                && THERE_VERBS.contains(&next)
                && self.reads_as_english();
        }
        // "The car was, was coming": not "He is, is he?", "If they don't,
        // don't worry".
        if SHORT_VERBS.contains(&word) {
            return first > 0
                && next != word
                && !SUBJECT_PRONOUNS.contains(&next)
                && self.is_the_subject(first - 1)
                && !self.sentence_has_before(first, &[RELATIVES, RELATIVES_BEFORE_VERBS])
                && self.reads_as_english();
        }
        // "I don't want to, to be honest", "what it's made of, of course".
        let set_phrase = matches!((word, next), ("to", "be") | ("of", "course"));
        ENGLISH_COMMA_SAID_TWICE.contains(&word)
            && next != word
            && !set_phrase
            && !(word == "my" && self.opens_sentence(first))
            && !(["of", "with", "from", "into", "to", "without", "against"].contains(&word)
                && self.sentence_has_before(first, &[RELATIVES, RELATIVES_BEFORE_VERBS]))
            && self.reads_as_english()
    }
}

#[cfg(test)]
mod tests {
    use super::{clean, protected_words, PromptMode};
    use std::collections::HashSet;

    fn plain(text: &str) -> String {
        clean(text, true, &HashSet::new(), PromptMode::Verbatim)
    }

    /// "Thank you" made the whole take English, and the German "he" and "at" were gone.
    #[test]
    fn german_and_portuguese_words_stay_beside_an_english_sentence() {
        for text in [
            "Er kommt um acht. Thank you.",
            "Er ruft um acht an. See you tomorrow.",
            "Um acht kommt er. Okay, thank you.",
            "Kommt er um neun? You can call me.",
            "Thank you. Er kommt um zwei.",
            "Tenho um carro. Thank you.",
            "Preciso de um café. See you tomorrow.",
        ] {
            assert_eq!(plain(text), text);
        }
        for (said, written) in [
            ("Um, yes. Thank you.", "Yes. Thank you."),
            ("Thank you. I, er, think so.", "Thank you. I think so."),
            ("Er, can you send me the file?", "Can you send me the file?"),
        ] {
            assert_eq!(plain(said), written);
        }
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
    /// Commas where the full stops should be: every command is in one
    /// sentence, which must not be read again for each of them.
    #[test]
    fn a_sentence_of_corrections_costs_no_more_than_its_length() {
        let text = ["Запиши адрес, забудь это,"].repeat(2_000).join(" ");
        let start = std::time::Instant::now();
        let left = clean(&text, true, &HashSet::new(), PromptMode::Verbatim);
        assert_eq!(left, "");
        assert!(start.elapsed() < std::time::Duration::from_secs(2));
    }

    /// A removal gives "Mr." another word on either side, and a hesitation a
    /// capital. The next command goes by the sentence as it is then.
    #[test]
    fn a_correction_in_a_long_sentence_sees_what_is_left() {
        for (said, left) in [
            (
                "Call the, scratch that, Mr. Smith, scratch that, now.",
                "Now.",
            ),
            (
                "Ask her about the. No, scratch that, Mr. Smith left, scratch that, now.",
                "Now.",
            ),
            ("Buy milk, scratch that, uM, scratch that, go.", "go."),
            (
                "Купи хлеб. Возьми, забудь это, зонт, забудь это, и иди.",
                "Купи хлеб. И иди.",
            ),
            (
                "Он ушёл? Нет, забудь это, хлеб, нет, забудь это, иди.",
                "Он ушёл? Иди.",
            ),
        ] {
            let result = clean(said, true, &HashSet::new(), PromptMode::Verbatim);
            assert_eq!(result, left, "{said}");
        }
    }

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
            ("Is it ready? Hmm. No, scratch that.", "Is it ready? Hmm."),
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

    /// Told stories with every slip written down showed these.
    #[test]
    #[rustfmt::skip]
    fn removes_what_was_said_twice_or_begun_again() {
        for (input, expected) in [
            ("And of these these two cars the first stopped.", "And of these two cars the first stopped."),
            ("This accident was was not my fault.", "This accident was not my fault."),
            ("My case number is is seventeen, you know.", "My case number is seventeen, you know."),
            ("The car behind him didn't didn't react quickly.", "The car behind him didn't react quickly."),
            ("They went into into the garage.", "They went into the garage."),
            ("So there there was a family with a dog.", "So there was a family with a dog."),
            ("He came down that road and in in the corner he stopped.", "He came down that road and in the corner he stopped."),
            ("It will be decided by by the court.", "It will be decided by the court."),
            ("Then the dog saw saw it and the man stopped stopped the car.", "Then the dog saw it and the man stopped the car."),
            ("I saw the ball rolling rolling across the street.", "I saw the ball rolling across the street."),
            ("I need need to get get the report to you.", "I need to get the report to you."),
            ("And the dog the dog started barking at them.", "And the dog started barking at them."),
            ("And a and a white car came with it.", "And a white car came with it."),
            ("It is in the middle of the in the middle of the parking lot, you know.", "It is in the middle of the parking lot, you know."),
            ("And they were going and they were going really fast.", "And they were going really fast."),
            ("And I saw I saw one of them there.", "And I saw one of them there."),
            ("And he misplaced the he dropped the ball there.", "And he dropped the ball there."),
            ("I was walking towards the I was walking to the store.", "I was walking to the store."),
            ("There was there were just two cars.", "There were just two cars."),
            ("I want I would like to order a table with that.", "I would like to order a table with that."),
            ("And it was just it was crazy, you know.", "And it was crazy, you know."),
            ("It was basically it was like a family of three.", "It was like a family of three."),
            ("Walking with a with an older woman, you know.", "Walking with an older woman, you know."),
            ("And the ball hit the the ball hit his shoe.", "And the ball hit his shoe."),
            ("The report report is late, you know.", "The report is late, you know."),
            ("And basically, this, this man dropped a ball there.", "And basically, this man dropped a ball there."),
            ("It is a minor car, ca, car crash, you know.", "It is a minor car crash, you know."),
            ("Two cars have, just, rounded the, just rounded the corner there.", "Two cars have, just rounded the corner there."),
            ("They drove without, without slowing down there.", "They drove without slowing down there."),
            ("The car was, was coming from there.", "The car was coming from there."),
            ("Move the -- move the budget section above the timeline.", "Move the budget section above the timeline."),
            ("And I, you know, I you know I think that is it.", "And I think that is it."),
            ("То есть я не не мог распознать.", "То есть я не мог распознать."),
            ("Он упал об об землю.", "Он упал об землю."),
            ("Там был был слышен удар.", "Там был слышен удар."),
            ("А потом потом собака побежала.", "А потом собака побежала."),
            ("Это выглядело так как как будто бы люди ушли.", "Это выглядело так как будто бы люди ушли."),
            ("Мне сказать что что произошло?", "Мне сказать что произошло?"),
            ("И она сразу она сразу остановилась.", "И она сразу остановилась."),
            ("И мужчина мужчина играл в футбол.", "И мужчина играл в футбол."),
            ("Она выгружала свои свои покупки.", "Она выгружала свои покупки."),
            ("В этом в этом же доме есть кафе.", "В этом же доме есть кафе."),
            ("Он набрал набрал номер.", "Он набрал номер."),
            ("Мы встретимся с другой стороны на другой стороне улицы.", "Мы встретимся с другой стороны на другой стороне улицы."),
            ("И, и потом мы пошли домой.", "И потом мы пошли домой."),
        ] {
            assert_eq!(plain(input), expected, "input: {input:?}");
        }
    }

    /// Doubles that are meant, or where one clause ends and the next begins.
    #[test]
    #[rustfmt::skip]
    fn keeps_doubles_that_are_meant_or_grammar() {
        for text in [
            "That is very very good, you know.",
            "Да да, я приду.",
            "Он да да приходил.",
            "I know that that works.",
            "I had had enough of that.",
            "All the faith he had had had had no effect.",
            "What it is is a test.",
            "The way it is is fine with me.",
            "The man he was was gone when they came.",
            "The best there is is yours.",
            "How old she is is not your business.",
            "Those who left left early.",
            "The man I saw saw me too.",
            "The changes the team made made things worse, you know.",
            "The file they sent sent me into a rage.",
            "The ones that didn't didn't matter.",
            "If they don't, don't worry about it.",
            "He is, is he?",
            "I don't want to, to be honest.",
            "What is it made of, of course I know.",
            "The one I'm thinking of of course is yours.",
            "When I open the app the app crashes.",
            "When you open the app, the app crashes.",
            "I opened the door the door squeaked, you know.",
            "Send the client the client report, please.",
            "Show the user the user settings there.",
            "I gave her her purse.",
            "I'll tell you when when I know.",
            "Tell me me and my brother can come, you know.",
            "Maybe maybe not, you know.",
            "Here and there there are trees.",
            "When we got there there was nobody.",
            "Log in in the morning, you know.",
            "They moved in in June, you know.",
            "Search for for loops in that file.",
            "She came by by car, you know.",
            "We stand by by default, you know.",
            "It was a long long road, you know.",
            "The no no list is what you see.",
            "It is a win win situation, you know.",
            "The big big problem is that.",
            "Go go go, you know.",
            "Call four one two four one two seven, you know.",
            "Call five five five, five five five, one two three, you know.",
            "The code is one two one two three, you know.",
            "Twenty twenty was a year they know.",
            "C plus plus is what they use.",
            "Type dash dash help there.",
            "The Who who they saw was good.",
            "I love New York New York is what they sing.",
            "Duran Duran are what you hear there.",
            "Tom Tom Club is what they play.",
            "\"No, no, no,\" she said, \"you know.\"",
            "We tried it again and again and it still crashes.",
            "More and more people know, and less and less time is there.",
            "He said he said it, you know.",
            "And he said he said it, you know.",
            "He walked and walked and walked there.",
            "You and I and I mean you know.",
            "On and on and on we go, you know.",
            "What I need need not be new.",
            "The tools I need need a home, you know.",
            "I'll do what I can I will be there.",
            "If you can you should come there.",
            "Whenever I can I will help, you know.",
            "As it was it is still there.",
            "I love you I love her, you know.",
            "Is it a he or a she, you know?",
            "Hello hello, can you hear me there?",
            "Bye bye, you know.",
            "There, there, it will be fine.",
            "Knock knock, who's there?",
            "Ha ha ha, that is good.",
            "We shall fight on the beaches, we shall fight on the landing grounds, you know.",
            "It takes two to tango, two to fight, you know.",
            "To be or not to be, that is the question.",
            "Testing testing one two three, you know.",
            "Take it from the from field, you know.",
            "Copy the list the list is long, you know.",
            "The cat in the hat the cat came back, you know.",
            "They need new running running shoes, you know.",
            "Очень очень хорошо.",
            "Это очень очень важно.",
            "Быстро быстро побежал домой.",
            "Я ждал ждал тебя весь день.",
            "Ну и что, что дождь?",
            "Так что что хочу, то и делаю.",
            "Без меня меня женили.",
            "Позвони мне мне нужно поговорить.",
            "Я видел его его брат приехал.",
            "Я не не хочу, а не могу.",
            "Надеюсь, я не не вовремя.",
            "Не надо надо мной смеяться.",
            "То есть есть ещё один вариант.",
            "Вот вот начнётся.",
            "Только только пришёл.",
            "Так так, что тут у нас.",
            "Не этот, этот тоже не очень.",
            "Мне, пожалуйста, эту, эту и вон ту.",
            "Ехали ехали и приехали.",
            "Один два один два три.",
            "Номер пять пять пять.",
            "Чуть чуть подвинь.",
            "Еле еле успел.",
            "Вариант а а потом вариант б.",
            "Не знаю как как раз это сделать.",
            "Шёл шёл упал.",
            "Мы шли по улице, улица была пустой.",
            "Кто кто в теремочке живёт?",
            "Он сказал он сказал правду.",
            "Тихо тихо ползи.",
            "Жили были дед и баба.",
            "Синий синий иней.",
        ] {
            assert_eq!(plain(text), text);
        }
    }

    #[test]
    fn only_words_left_after_corrections_decide_which_fillers_to_remove() {
        assert_eq!(
            plain("Bücher. Scratch hmm that. I um think so."),
            "I think so."
        );
        assert_eq!(plain("The book. Scratch that. Я я думаю."), "Я думаю.");
        assert_eq!(plain("Книга. Забудь хм это. Я я думаю."), "Я думаю.");
    }

    #[test]
    fn hm_stays_alone_or_at_start_before_a_comma_and_goes_inside_a_sentence() {
        for kept in [
            "Hm.",
            "Hmm.",
            "Hmm?",
            "Hm?",
            "Хм.",
            "Хмм?",
            "Хм...",
            "Хм!",
            "Хм. Я тоже так думаю.",
            "Хм! Вы правы!",
            "Hm, interesting.",
            "Hmm, I think so.",
            "Хм, интересно.",
            "Хм, ты действительно хочешь это знать?",
            "— Хм, интересно.",
            "А ну-ка дай попробовать... Хм, действительно вода.",
            "Done. Hmm, let me check.",
            "That makes sense. Hmm.",
            "Что думаешь, хм?",
        ] {
            assert_eq!(plain(kept), kept, "kept: {kept:?}");
        }
        for (input, expected) in [
            ("It is hmm fine.", "It is fine."),
            ("We should, hm, wait.", "We should wait."),
            (
                "Слушай, хм, я хотел спросить, что вы делаете?",
                "Слушай, я хотел спросить, что вы делаете?",
            ),
            ("Мы, хм, не уверены.", "Мы не уверены."),
            ("Он так хм играл с ним.", "Он так играл с ним."),
            ("Eu queria uma, hmm, uma sopa.", "Eu queria uma sopa."),
        ] {
            assert_eq!(plain(input), expected, "input: {input:?}");
        }
    }

    #[test]
    fn cleanup_never_turns_a_take_into_an_empty_result() {
        for kept in ["Uh.", "Uh, uh.", "Uh, uhm.", "Ээ.", "Хм.", "Хмм?"] {
            assert_eq!(plain(kept), kept, "input: {kept:?}");
        }
        assert_eq!(plain("Uh, um."), "Um.");
        assert_eq!(
            clean("New paragraph.", true, &HashSet::new(), PromptMode::Prose),
            "New paragraph."
        );
    }

    #[test]
    fn keeps_poetic_comma_repeats_and_russian_placeholder_idiom() {
        for kept in [
            "For these things I weep, my eyes, my eyes shed tears.",
            "Я видела это в такой-то такой-то день.",
        ] {
            assert_eq!(plain(kept), kept, "kept: {kept:?}");
        }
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
