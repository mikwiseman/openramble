import Foundation

/// Cleanup that only ever deletes.
///
/// Speech carries traces that typing never does: hesitations, a word said
/// twice while the next one loads, a sentence taken back out loud. This stage
/// removes exactly those and nothing else. It never rewords, reorders or adds a
/// word, which is the whole difference from cleanup done by a language model:
/// that kind can turn "don't" into "do", this kind cannot, because it has no
/// way to write a word that was not said.
///
/// **When in doubt, keep.** A false deletion is the worse failure, so every
/// rule leans towards keeping. Two adversarial review rounds tried to make the
/// stage delete something real — German separable verbs, the Portuguese "one",
/// millimetres, acronyms, grammatical doubles, sentences glued across "p.m." —
/// and each of those is a test.
///
/// Three passes, in this order:
///
/// 1. **Spoken corrections.** "Scratch that" takes back what was just said: as
///    its own sentence or opening one, the sentence before it; at the end of a
///    sentence, or between commas in the middle of one, everything before it in
///    that sentence. The commas are what make it a command rather than the
///    verb. English only. Every full stop ends a sentence except a title's
///    ("Dr. Smith", written so, before a name): when that guess is wrong a
///    correction takes back too little, never a sentence the person meant to
///    keep.
/// 2. **Fillers.** Words that are hesitation and nothing else. "um", "э" and
///    "mmm" are words too (a German particle, the Portuguese "one", a Russian
///    letter, a date format), so each goes only where it cannot be the word.
///    "um" never goes from a take with German or Portuguese in it. In a take
///    that reads as English it goes wherever it stands, except in "um hmm"
///    and right after a name; after a name, and in any other take, it goes
///    only when punctuation sets it apart on both sides. "э" and "эм", bare
///    or before a comma, go wherever they stand unless a letter is meant: in
///    a list of letters written with commas ("а, о, э, ы"), after a single
///    letter and a comma, next to a letter's name ("эс", "бэ"), after
///    "буква", or set against another letter ("пишется э, а не е"). "mmm" goes only when
///    punctuation sets it apart on both sides, and never in a date format.
///    An all-caps token is an acronym; "uh huh", "uh oh", "mm hmm" and
///    "um hmm" are words, "hm"/"hmm"/"хм"/"хмм" stay when they stand alone as
///    an answer or thought or open a sentence before a comma (going only inside
///    a sentence), and "uh uh" is "no" where it stands for itself or is spoken
///    of ("the word uh uh"), while inside a phrase, or "uh" three times, is a
///    hesitation in an English take. "mm" is millimetres; in an English take
///    it goes only where a clause opens and no unit can stand ("Mm, I
///    agree", "Mm so for example", "But, mm, we could"). The
///    comma after a hesitation goes with it; the one before stays, because the
///    recognizer wrote it, unless it can only be the pause: after a word that
///    cannot end a phrase ("should, um,"), in "Thanks, um, for", or after the
///    sentence's opening subject ("The build, uh,"). A restart around a
///    hesitation keeps one copy ("It's a, uh, a leak"), but a word said again
///    after a conjunction or preposition is two words ("shipped it and, um, it
///    works"). Repeated until nothing changes, so a hesitation that was hiding
///    another one goes in the same pass.
///
///    **Hedges** go the same way, each only where it cannot be the word:
///    "like", "you know" and "I mean" set apart by commas ("it was, like,
///    slow") or opening a sentence with a comma; "like" between a form of "to
///    be" and an intensifier ("was like really slow"), after "have", "or",
///    "for" and "mean", before "if", and between a conjunction and
///    its clause ("but like you can't"), never before a number and never where
///    it compares ("so like I said"); "I mean" never before a correction
///    ("Tuesday, I mean Wednesday", "Tuesday. I mean, Wednesday."); "kind of"
///    and "sort of" only set apart by commas ("it's, kind of, a mess"), since
///    bare they soften what is said ("I'm kind of nervous"); a
///    sentence-opening "Well,", "Oh," (not "Oh, no"), "So" before the speaker
///    or the listener ("So, I need you to", bare only opening the take; "So it
///    is likely" draws a conclusion), and "Okay," before a clause ("Okay, the
///    migration ran", not "Okay, thanks"); "типа", "как бы", "в общем",
///    "короче", "вот", "там", "знаете", "собственно" and "так сказать" only
///    where commas set them apart ("Это, типа, медленно", never "два типа",
///    "сделай короче" or the place in "Там, за рекой"); a "да" between commas
///    that answers nobody ("Такое правило, да, для новых"); a bare "вот" that
///    points a second time ("вот эти вот ноты"); and "ну" between commas and
///    bare ("Ну вот я нашёл"), but not in "Ну, конечно", "Ну что, поехали?",
///    "ну очень вкусно".
/// 3. **Stutters.** A short function word said twice in a row, from a list of
///    words whose doubles are never grammatical ("the the", "я я", "I, I",
///    "it's it's"), in English also "and and then" and "what what I mean" but
///    not "use and and or", and "you you" where a clause opens but not "tell
///    you you can"; and a restart of up to four words, with a comma between the copies
///    ("we need to, we need to finish", "I think we, we should") or none
///    ("we need to we need to finish"). Without a comma the first copy stops
///    where a phrase cannot end, is three words long, or opens the sentence
///    with a subject or a question ("Can you can you"); "again and again and
///    again", "back to back to back" and "you and I, and I mean this" stay.
///
///    **A word broken off** before it is said whole goes in an English take
///    only where no letter's name can stand: opening a clause ("Well th that
///    was") or right after its subject ("I th think", "you t t type"). There
///    "th", "wh" and "qu" go before a word they begin, any other beginning
///    when it is said twice, and "w", "s" or "y" before "we", "so" or "you"
///    ("But w we want"). A subject said again around the broken word goes too
///    ("you c you can", "The d the design"), and so does a pronoun before its
///    own short form ("But it it's"). "in in in" keeps one copy, but not "on
///    on on off". A take that speaks of letters, units or a song, or names two
///    letters, keeps them all: "spelled with th then an e". In Russian only a
///    beginning said twice goes ("п п потом").
/// 4. **"New paragraph"** ("Новый абзац"), set apart by punctuation, becomes a
///    paragraph break — in prose apps only. In a terminal a newline can run a
///    command, so verbatim apps keep the words. Last, so a hesitation after the
///    command is already gone and cannot take the break with it.
///
/// Protected spans and every name the person's own dictionary wrote are never
/// touched. A removal capitalizes what follows only when the removed piece
/// opened a sentence itself. Text with nothing to remove comes back exactly as it went in, cleanup
/// never turns a take into an empty result unless a spoken correction took it back, and a
/// line break survives the removal of whatever followed it. A meeting
/// transcript turns spoken corrections off and keeps a turn that is nothing but
/// an interjection. The text is assumed to be NFC, as the recognizer writes it.
enum CleanVerbatim {
    static func clean(
        _ text: String,
        spokenCorrections: Bool = true,
        protectedWords: Set<String> = [],
        mode: PromptMode = .verbatim
    ) -> String {
        var tokens = Tokens(text, protectedWords: protectedWords)
        guard !tokens.items.isEmpty else { return text }

        let corrected = spokenCorrections && tokens.removeCorrections()
        var unfilled = false
        var unstuttered = false
        // Fillers and stutters until neither changes: removing one can expose
        // the other ("The The um,"). Each pass removes at least one token, so
        // the token count bounds it.
        for _ in 0...tokens.items.count {
            let unhesitated = tokens.removeFillers()
            let filled = tokens.removeHedges() || unhesitated
            let brokenOff = tokens.removeBrokenOff()
            let restarted = tokens.collapseCommaRestarts() || brokenOff
            let stuttered = tokens.collapseStutters()
            unfilled = unfilled || filled
            unstuttered = unstuttered || restarted || stuttered
            guard filled || restarted || stuttered else { break }
        }
        let broken = mode == .prose && tokens.applyParagraphCommands()
        guard corrected || unfilled || unstuttered || broken else { return text }
        if !corrected,
           tokens.items.isEmpty || tokens.items.allSatisfy({ !$0.isProtected && $0.word.isEmpty }) {
            return text
        }
        return tokens.rendered
    }

    /// Every word a dictionary entry writes with a capital, lowercased: a name
    /// the person asked for ("The The", "Hmm Labs") is never a filler or a
    /// stutter. Lowercase connecting words ("commit в") are not names.
    /// A function word counts only when the name doubles it ("The The"), so
    /// "The Verge" does not stop "the the" from collapsing everywhere else.
    static func protectedWords(from replacements: [DictionaryReplacement]) -> Set<String> {
        Set(replacements.flatMap { replacement -> [String] in
            let words = replacement.written.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
            return replacement.written.split(whereSeparator: \.isWhitespace).enumerated().compactMap { offset, word in
                guard word.unicodeScalars.contains(where: \.properties.isUppercase) else { return nil }
                let lower = word.lowercased()
                let doubled = (offset > 0 && words[offset - 1] == lower)
                    || (offset + 1 < words.count && words[offset + 1] == lower)
                // "for" inside "Meet For Charity" is still the word that people say twice.
                let joins = offset > 0 && offset + 1 < words.count && joiningWords.contains(lower)
                return (stutterWords.contains(lower) || joins) && !doubled ? nil : lower
            }
        })
    }

    /// Whether every word of `text` is a hesitation, counting the ones that
    /// are also words ("Um.", "Э."), which cleanup keeps when they stand alone.
    static func isOnlyHesitation(_ text: String) -> Bool {
        let tokens = Tokens(text)
        return !tokens.items.isEmpty && tokens.items.indices.allSatisfy { tokens.isAnyFillerWord(at: $0) }
    }

    /// How many words of `text` are hesitations, also those that can be words.
    static func hesitationCount(_ text: String) -> Int {
        let tokens = Tokens(text)
        return tokens.items.indices.count { tokens.isAnyFillerWord(at: $0) }
    }

    // MARK: - Vocabulary

    /// Hesitation in every language Parakeet speaks: none of these is a word.
    static let fillers: Set<String> = [
        "uh", "uhh", "uhm", "umm", "erm",
        "ээ", "эээ", "эмм",
        "äh", "ähm", "euh",
    ]

    /// Thinking hums that stay when they are an answer or a thought of their
    /// own (alone, or opening a sentence before a comma), and go only inside a
    /// sentence.
    static let hmFillers: Set<String> = ["hm", "hmm", "хм", "хмм"]

    /// Hesitations that are also words: "um" (a German particle, the
    /// Portuguese "one", the Slavic "mind"), "э" (a Russian letter), "mmm"
    /// (a date format). Each goes only where it cannot be the word, as the
    /// type's doc comment spells out.
    static let guardedFillers: Set<String> = ["um", "er", "э", "эм", "mmm", "ммм"]

    /// Hesitations that are words in German or Portuguese ("um", the German
    /// "er"): in an English take they go wherever they stand.
    static let englishHesitations: Set<String> = ["um", "er"]

    /// Words that leave a phrase unfinished besides the pause words: "order
    /// more, um, more coffee", "Это такая, ээ, такая".
    static let unfinishedWords: Set<String> = [
        "more", "most", "some", "any", "many", "much", "every", "few", "less", "such", "этот", "эта", "эти", "такой",
        "такая", "такое", "такие", "самый", "самая", "um", "uma", "un", "una", "ein", "eine", "einen", "der",
        "die", "das", "le", "la", "les", "el", "los", "las",
    ]

    /// Russian hesitations that are also letter names ("э", "эм"): they go bare
    /// too, except next to a letter or after "буква".
    static let letterHesitations: Set<String> = ["э", "эм"]
    static let letterWords: Set<String> = ["буква", "букву", "буквы", "букве", "буквой"]

    /// Russian words of one letter, never a letter's name: "в", "и", "я".
    static let oneLetterWords: Set<String> = ["в", "к", "с", "у", "о", "и", "а", "я"]

    /// Hesitation words that are half of a two-word interjection: "uh huh"
    /// (yes), "uh oh", "mm hmm", "um hmm".
    static let interjectionHeads: Set<String> = ["uh", "um", "uhm", "mm", "mmm", "hm", "hmm"]
    static let interjectionTails: Set<String> = ["huh", "oh", "hmm", "hm"]

    /// "Uh uh" and "nuh uh" mean no.
    static let noHeads: Set<String> = ["uh", "nuh"]

    /// Words that mark a take as German or Portuguese, where "um" is a word.
    /// "hat", "will", "war" and "die" would, too, but they are English words.
    static let umIsAWordMarkers: Set<String> = [
        "der", "das", "und", "ist", "nicht", "ich", "wir", "sich", "auch", "ein", "eine", "mit",
        "es", "geht", "dann", "dich", "oder", "aber", "nein", "bitte", "danke",
        "não", "você", "uma", "eu", "quero", "também", "são", "dois", "três", "quatro",
        "por", "favor", "obrigado", "obrigada", "muito", "isso", "está", "para",
        "kommt", "kommst", "ruft", "sagt", "sagte", "macht", "wird", "wurde", "kann", "muss", "soll", "steht",
        "liegt", "bleibt", "braucht", "arbeitet", "wartet", "habe", "haben", "sind", "dem", "zum", "zur", "vom",
        "auf", "aus", "bei", "beim", "nach", "noch", "nur", "schon", "wie", "wo", "wann", "warum", "heute",
        "morgen", "gestern", "abend", "uhr", "eins", "zwei", "drei", "vier", "sechs", "sieben", "acht", "neun",
        "zehn", "halb", "sie", "ihn", "ihm", "ihr", "mich", "meine", "einen", "einem", "einer",
        "kein", "keine", "hier", "jetzt", "wenn", "weil", "dass", "immer", "wieder", "alles", "gerade",
        "treffen", "termin",
        "tenho", "temos", "tem", "quer", "preciso", "vou", "vai", "foi", "ele", "ela", "meu", "minha",
        "hoje", "agora", "aqui", "mais", "bom", "depois",     ]

    /// Letters that only German or Portuguese write, among the languages here.
    static let umIsAWordLetters: Set<Character> = ["ä", "ö", "ü", "ß", "ã", "õ"]

    /// Words no other language the model speaks writes. One of them makes a
    /// take English, where "um" is never a word. ("need" and "said" are
    /// Estonian, "want" Dutch, "from" Swedish, "have" and "and" Danish, "gonna"
    /// Italian, "much" Polish, and WHO meets in German, so they are not here.)
    static let englishMarkers: Set<String> = [
        "the", "you", "your", "that", "this", "with", "what", "would", "should", "could", "they",
        "about", "think", "know", "there", "their", "it's", "don't", "i'm", "let's", "we're",
        "we've", "we'll", "i've", "i'll", "i'd", "you're", "you've", "they're", "that's", "there's",
        "he's", "she's", "what's", "can't", "won't", "didn't", "doesn't", "isn't", "wasn't",
        "because", "which", "when", "where", "why", "how", "our", "them", "those", "then", "than",
        "were", "does", "really", "very", "another", "every", "always", "already", "again",
        "before", "any", "anything", "something", "everything", "other", "going", "got", "she",
        "maybe", "probably", "actually", "yeah", "people", "different", "right", "three",
    ]

    /// Words that cannot end a phrase, so a comma after one before a
    /// hesitation can only be the pause: "should, um,", "что, э,".
    static let pauseCommaWords: Set<String> = [
        "a", "an", "the", "to", "of", "in", "on", "at", "for", "with", "from", "by", "into", "about", "and",
        "or", "but", "so", "because", "if", "when", "that", "than", "i", "we", "he", "she", "they", "my",
        "your", "our", "their", "its", "am", "is", "are", "was", "were", "be", "been", "do", "does", "did",
        "have", "has", "had", "will", "would", "shall", "should", "can", "could", "may", "might", "must",
        "not", "don't", "doesn't", "didn't", "can't", "won't", "wouldn't", "shouldn't", "couldn't", "isn't",
        "aren't", "wasn't", "weren't", "i'm", "i'll", "we're", "you're", "they're", "let's", "please", "just",
        "it's", "that's", "there's", "here's", "he's", "she's", "what's",
        "я", "мы", "ты", "вы", "он", "она", "оно", "они", "не", "ни", "бы", "в", "во", "на", "с", "со", "к",
        "ко", "у", "по", "за", "из", "от", "до", "о", "об", "при", "для", "и", "а", "но", "или", "что",
        "чтобы", "если", "когда", "потому", "как", "который", "которая", "которое", "которые", "можешь",
        "можете", "может", "могу", "буду", "будешь", "будет", "будем", "будете", "будут", "нужно", "нужны", "нужен", "нужна", "надо",
        "только", "должен", "хочу", "which", "who", "whom", "whose", "кроме",
        "через", "между", "без", "перед", "около", "вместо", "then",
    ]

    /// Conjunctions and prepositions, which open a phrase of their own: the
    /// word before one can close the phrase before it, so "shipped it and, um,
    /// it works" says "it" twice and means both.
    static let joiningWords: Set<String> = [
        "and", "or", "but", "so", "because", "if", "when", "that", "than", "then", "which", "who", "whom",
        "whose", "to", "of", "in", "on", "at", "for", "with", "from", "by", "into", "about", "и", "или", "а",
        "но", "что", "чтобы", "если", "когда", "потому", "как", "который", "которая", "которое", "которые",
        "в", "во", "на", "с", "со", "к", "ко", "у", "по", "за", "из", "от", "до", "о", "об", "при", "для",
        "кроме", "через", "между", "без", "перед", "около", "вместо",
    ]

    /// What can open a sentence's subject before its one word: "So Sentry,",
    /// "The build,".
    /// Words that open a phrase the comma after it belongs to: an introductory
    /// word anywhere ("Honestly, um,", "а во-вторых, э,").
    static let introWords: Set<String> = [
        "actually", "honestly", "however", "unfortunately", "basically", "anyway", "also", "besides",
        "frankly", "кстати", "конечно", "наверное", "короче", "во-первых", "во-вторых", "в-третьих", "впрочем",
        "кажется", "честно", "например", "huh", "sorry",
    ]

    /// Introductory phrases of two or three words: "в общем", "of course".
    static let introPhrases: Set<String> = [
        "в общем", "в итоге", "в целом", "в принципе", "по сути", "честно говоря", "на самом деле", "может быть",
        "к сожалению", "к счастью", "скорее всего", "кстати говоря", "of course", "for example", "by the way",
        "in fact", "to be honest",
    ]

    /// First-person verbs that introduce a thought, so the comma after one
    /// opening a sentence is grammar: "Думаю, э, это сработает".
    static let thinkingVerbs: Set<String> = [
        "думаю", "полагаю", "считаю", "понимаю", "повторяю", "признаю", "знаю", "слушаю",
    ]

    /// First words of a sentence-opening phrase whose comma is grammar: a
    /// greeting ("Hi team,") or a leading clause or phrase ("If the linter
    /// complains,", "In the meantime,").
    static let greetings: Set<String> = [
        "hi", "hey", "hello", "dear", "good", "привет", "здравствуйте", "доброе", "добрый",
    ]
    static let leadingPhraseWords: Set<String> = [
        "if", "when", "once", "after", "before", "while", "since", "until", "unless", "although", "because",
        "by", "in", "for", "on", "at", "during", "если", "когда", "после", "пока", "хотя",
    ]

    /// Words after a hesitation that open a new clause, so the comma before
    /// stays: "works, um, but", "функцию, э, которая".
    static let clauseWords: Set<String> = [
        "but", "so", "yet", "not", "which", "who", "а", "но", "чтобы", "потому", "который", "которая",
        "которое", "которые", "чем", "что", "не", "если", "когда", "хотя", "sonst", "aber", "weil", "dass", "denn", "i'll", "i'm",
        "i've", "i'd", "it's", "that's", "there's", "we'll", "we're", "let's", "you'll", "they're", "he's",
        "she's", "we'd", "you'd", "they'd", "we've", "you've", "they've",
    ]

    /// "and"/"и" followed by a new subject opens a clause: "email, um, and I".
    static let andWords: Set<String> = [
        "and", "or", "и", "или",
    ]
    static let subjectWords: Set<String> = [
        "i", "we", "you", "he", "she", "they", "it", "the", "this", "that", "there", "my", "our", "your",
        "their", "я", "мы", "ты", "вы", "он", "она", "оно", "они", "это", "этот", "эта", "там", "тут",
    ]

    /// Subject words that also open a noun phrase: a clause only with its
    /// verb ("and the docs are live", not "and the tire pressure").
    static let nounPhraseOpeners: Set<String> = ["the", "this", "that", "my", "our", "your", "their"]
    static let clauseVerbs: Set<String> = [
        "is", "are", "was", "were", "has", "have", "had", "will", "would", "can", "could", "should",
        "isn't", "aren't", "wasn't", "weren't", "won't", "can't", "don't", "doesn't", "didn't",
    ]

    /// Words said twice for weight, even across a hesitation: "very, um, very".
    static let weightWords: Set<String> = [
        "very", "really", "yes", "yeah", "no", "okay", "ok", "bye", "да", "нет", "очень", "ага", "ладно",
    ]

    /// Object pronouns never start a list: "у нас, э, демо".
    static let objectPronouns: Set<String> = [
        "me", "us", "him", "them", "нас", "вас", "нам", "вам", "мне", "тебе", "ему", "ей", "им",
    ]

    /// Verbs that follow a sentence's subject: "Sentry, uh, is down" is no
    /// vocative.
    static let subjectVerbs: Set<String> = [
        "is", "was", "has", "isn't", "wasn't", "hasn't", "keeps", "seems", "looks",
    ]

    /// A Russian past-tense verb ("сделал") or infinitive ("купить"): a verb,
    /// so the word before it is no vocative.
    static func isRussianPastTense(_ word: String) -> Bool {
        word.count >= 3 && word.allSatisfy(isRussianLowercase)
            && ["л", "ла", "ло", "ли"].contains(where: word.hasSuffix)
    }

    static func isRussianInfinitive(_ word: String) -> Bool {
        word.count >= 4 && word.allSatisfy(isRussianLowercase)
            && ["ть", "ти", "чь"].contains(where: word.hasSuffix)
    }

    private static func isRussianLowercase(_ character: Character) -> Bool {
        ("а"..."я").contains(character) || character == "ё"
    }

    static let subjectDeterminers: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "our", "their", "its", "this", "that", "these", "those",
        "мой", "моя", "моё", "мои", "наш", "наша", "наше", "наши", "твой", "твоя", "ваш", "ваша",
        "этот", "эта", "эти",
    ]

    /// Opening words that take an object: "Thanks for", "Спасибо за".
    static let thankingWords: Set<String> = ["thanks", "sorry", "спасибо", "извини"]
    static let thankingObjects: Set<String> = ["for", "about", "за"]

    /// Hesitations that also end a sentence or a take: "…for you, um."
    static let endingHesitations: Set<String> = ["um", "er", "э", "эм", "ммм"]

    /// Date-format tokens: "dd, mmm, yyyy" is not a hesitation.
    static let dateTokens: Set<String> = ["d", "dd", "m", "mm", "y", "yy", "yyyy", "hh", "ss"]

    /// Words after which "scratch that" or Russian corrections are quoted, not said: "If I say, scratch that".
    static let speechVerbs: Set<String> = [
        "say", "says", "said", "saying", "type", "types", "typed", "typing",
        "скажу", "сказал", "сказала", "говорю", "говоришь", "напишу",
    ]

    /// Short function words whose doubles are never grammatical. Words that do
    /// double for a reason — "is is", "it it", "you you", "in in", "on on",
    /// "so so", "that that", "had had", "my my", "да да", "это это" — are left
    /// out. "i" counts only as the capital pronoun: Polish "i i" is "and i".
    static let stutterWords: Set<String> = [
        "i", "the", "we", "he", "she", "they", "our", "your", "but", "of", "with", "я", "мы", "ты", "вы", "он",
        "она", "оно", "они", "и", "но", "в", "на", "с", "к", "у", "по", "за", "из", "от", "до",
    ]

    /// A subject with its shortened verb: said twice it is always a stutter, with
    /// a comma or without ("it's it's fine", "I'm, I'm not sure").
    static let shortenedSubjects: Set<String> = [
        "i'm", "it's", "that's", "they're", "we're", "you're", "he's", "she's", "there's", "i've", "we've",
        "you've", "they've", "i'll", "we'll", "you'll", "they'll", "he'll", "she'll", "it'll", "i'd", "we'd",
        "you'd", "they'd", "he'd", "she'd",
    ]

    /// Doubles that are stutters only when the second copy runs on into the
    /// sentence ("это это известный", not "Это это?"), and the first seven
    /// only in English ("Il y a a priori", Polish "to to" are grammar).
    static let runOnStutterWords: Set<String> = [
        "to", "a", "an", "if", "just", "because", "like", "this", "этот", "эта", "эти", "это",
    ]
    static let englishStutterWords: Set<String> = ["to", "a", "an", "if", "just", "because", "like"]

    /// English words whose double, running on into the sentence, was a slip
    /// every time in twenty hand-marked meetings ("and and then", "what what I
    /// mean"). Not here, because their doubles are also grammar or meant: "that
    /// that", "is is", "log in in the morning", "very very", "for for", "not not".
    static let englishRunOnStutterWords: Set<String> = [
        "and", "or", "what", "how", "then", "about", "which", "some", "my", "than", "why", "would",
        "from", "as", "through", "any", "let's",
    ]

    /// The ones that are also words of code: "use and and or".
    static let codeWords: Set<String> = ["and", "or", "then", "from", "as", "any"]

    /// "you you" and "it it" are grammar after a verb ("I'll tell you you can",
    /// "when I saw it it was late"), so they go only where a clause opens.
    static let clauseOpeningStutterWords: Set<String> = ["you", "it"]

    /// Russian letter names: "эс эм эс" is spelled, not hesitated.
    static let letterNames: Set<String> = [
        "эс", "эн", "эр", "эль", "эл", "эф", "ка", "тэ", "пэ", "бэ", "вэ", "гэ", "дэ", "зэ", "цэ", "ха", "ша",
    ]

    /// English words of which a bare double, running on, is always a slip: "of
    /// the these these two cars", "it didn't didn't react". Chosen on told stories
    /// with every slip written down and on a million written sentences. Not here,
    /// because their doubles are meant or grammar: "that that", "had had", "her
    /// her", "not not", "do do", "no no", "very very", "even even" ("break even
    /// even if"), numbers, and every noun and adjective ("a long long road").
    static let englishSaidTwice: Set<String> = [
        "his", "whose", "who", "another", "every", "everyone", "everybody", "someone", "somebody", "anyone",
        "anybody", "nobody", "into", "onto", "without", "between", "behind", "during", "until", "toward", "towards",
        "against", "across", "also", "actually", "basically", "almost", "already", "since", "whether", "gonna",
        "wanna", "gotta",
    ]

    /// Short verbs of which a double is a slip where the first has only its
    /// subject before it: "this accident was was not my fault", "he didn't didn't
    /// react". Elsewhere it is grammar: "what it is is a test", "the way it is is
    /// fine", "the ones that didn't didn't matter".
    static let shortVerbs: Set<String> = [
        "is", "was", "are", "were", "isn't", "wasn't", "aren't", "weren't", "don't", "doesn't", "didn't", "can't",
        "couldn't", "won't", "wouldn't", "shouldn't", "haven't", "hasn't", "hadn't",
    ]

    /// What a clause can open with as its subject, besides a noun with "the" or
    /// "my" before it.
    static let clauseOpeningSubjects: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "there", "this", "that", "these", "those", "one", "everyone",
        "everybody", "someone", "somebody", "nobody",
    ]

    /// Words between a subject and its past verb: "and went went", "they just hit
    /// hit".
    static let beforePastVerbs: Set<String> = [
        "and", "then", "just", "also", "almost", "already", "finally", "suddenly", "never",
    ]

    /// What makes the verb before it close a clause of its own.
    static let relatives: Set<String> = [
        "what", "whatever", "who", "whoever", "whom", "which", "where", "wherever", "how", "as", "all", "than",
        "everything", "anything", "something", "nothing", "anyone", "way",
    ]

    /// Asked too where the double is a full verb: "the people that called called
    /// again", "those invited came came late", "when I went went".
    static let relativesBeforeVerbs: Set<String> = [
        "that", "when", "whenever", "if", "those", "people", "once", "after", "before", "while",
    ]

    /// Past verbs of which a double is a slip unless a clause ends between them.
    static let pastVerbs: Set<String> = [
        "went", "got", "came", "saw", "took", "made", "gave", "told", "said", "sent", "found", "felt", "brought",
        "kept", "hit", "ran", "bought", "built", "broke", "became", "began", "wrote",
    ]

    /// Words in "-ed" and "-ing" that are no verb, or one said twice for weight.
    static let noVerbForms: Set<String> = [
        "hundred", "tired", "bored", "excited", "worried", "scared", "naked", "sacred", "wicked", "crooked",
        "beloved", "blessed", "limited", "advanced", "united", "confused", "pleased", "surprised", "annoyed",
        "interested", "something", "anything", "everything", "nothing", "morning", "evening", "meeting", "building",
        "boring", "amazing", "interesting", "exciting", "annoying", "charming", "confusing", "disgusting",
        "freezing", "boiling", "stunning", "spring", "string", "testing", "running", "training", "painting",
        "wedding", "clothing", "ceiling", "pricing", "billing", "marketing", "engineering", "warning", "beijing",
    ]

    /// Verbs of which a double is a slip after "to" or after the pronoun a clause
    /// opens with: "I need need to", "to get get the". Elsewhere it is grammar:
    /// "the tools I need need a home".
    static let presentVerbs: Set<String> = [
        "want", "need", "think", "get", "take", "give", "find", "tell", "send", "feel", "keep", "bring", "know",
        "see", "guess", "have", "has", "will", "would", "could", "should", "can",
    ]

    /// Verbs that end in "by": "she came by by car".
    static let cameBy: Set<String> = [
        "come", "came", "comes", "coming", "stop", "stopped", "stops", "stopping", "go", "goes", "went", "going",
        "gone", "pass", "passed", "passes", "passing", "drop", "dropped", "drops", "swing", "swung", "stand",
        "stands", "standing", "stood", "fly", "flew", "drive", "drove", "run", "ran", "get", "gets", "got", "walk",
        "walked", "walking", "near", "close",
    ]

    /// Words after which "in", "on", "at" and "for" open a phrase: "and in in the
    /// corner". After a verb the first can be its own: "log in in the morning".
    static let placeLeads: Set<String> = [
        "and", "or", "then", "just", "only", "especially", "right", "somewhere", "along", "that",
    ]

    /// What "so so" runs into when it is no "very": "and so so I went", "so so as
    /// to".
    static let soGoesOn: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "the", "this", "there", "i'm", "it's", "we're", "they're",
        "you're", "he's", "she's", "that's", "that", "my", "our", "if", "when",
    ]

    /// Verbs after "there": "so there there was a car".
    static let thereVerbs: Set<String> = [
        "is", "was", "are", "were", "isn't", "wasn't", "aren't", "weren't", "has", "have", "will", "would", "might",
        "may", "must", "should", "could", "can", "seems", "used",
    ]

    /// Russian words of which a bare double, running on, is always a slip. Not
    /// here: "очень очень", "да да", "ну ну", "вот вот", "так так", "только
    /// только", "сейчас сейчас", "ещё ещё", "всё всё", "надо надо мной", "то есть
    /// есть", numbers, nouns and adjectives.
    static let russianSaidTwice: Set<String> = [
        "там", "тут", "когда", "если", "чтобы", "или", "потому", "поэтому", "потом", "короче", "может", "нужно",
        "тоже", "также", "просто", "под", "над", "об", "со", "во", "ко", "через", "после", "перед", "около", "без",
        "для", "при", "между", "из-за", "вокруг", "против", "свой", "своя", "своё", "свое", "свои", "свою", "своего",
        "своей", "своих", "своим", "своём", "своем", "мой", "моя", "моё", "мое", "мои", "моей", "моего", "наш",
        "наша", "наше", "наши", "нашей", "нашего", "этого", "этому", "этом", "этой", "эту", "этих", "этим", "той",
        "того", "который", "которая", "которое", "которые", "которого", "которой", "которую", "которых", "которым",
        "котором", "какой-то", "какая-то", "какое-то", "какие-то", "какую-то", "каких-то", "буду",
    ]

    /// Pronouns that end one clause and open the next as well: "без меня меня
    /// женили", "позвони мне мне нужно поговорить", "увидел его его брат". So they
    /// go only where a clause starts or a verb waits for them.
    static let russianObjects: Set<String> = [
        "меня", "мне", "тебя", "тебе", "нас", "нам", "вас", "вам", "ему", "ей", "им", "его", "её", "ее", "их",
    ]

    static let russianPrepositions: Set<String> = [
        "в", "во", "на", "с", "со", "к", "ко", "у", "по", "за", "из", "от", "до", "о", "об", "обо", "при", "для",
        "под", "над", "про", "через", "между", "без", "перед", "около", "вместо", "кроме", "после", "из-за",
    ]

    /// Words before a verb that are doubled for good and are no noun: "еле еле
    /// успел".
    static let russianNoNouns: Set<String> = [
        "еле", "чуть", "вот", "ещё", "еще", "уже", "всё", "все", "опять", "сам", "сама", "сами", "раз", "так",
        "вдруг", "лишь", "где", "кто", "весь", "вся",
    ]

    static let russianBe: Set<String> = ["был", "была", "было", "были"]

    /// Verbs of one finished step: a double is no "ждал ждал".
    static let russianFinished: Set<String> = [
        "сказал", "сказала", "сказали", "сделал", "сделала", "сделали", "написал", "написала", "написали",
        "отправил", "отправила", "отправили", "получил", "получила", "получили", "получилось", "поставил",
        "поставила", "поставили", "забыл", "забыла", "забыли", "понял", "поняла", "поняли", "нашёл", "нашел",
        "нашла", "нашли", "стал", "стала", "стало", "стали", "начал", "начала", "начали", "начался", "началась",
        "началось", "смог", "смогла", "смогли", "пришёл", "пришел", "пришла", "пришли", "приехал", "приехала",
        "приехали", "решил", "решила", "решили", "взял", "взяла", "взяли", "увидел", "увидела", "увидели", "купил",
        "купила", "купили", "позвонил", "позвонила", "позвонили", "набрал", "набрала", "набрали", "упал", "упала",
        "упало", "упали", "вышел", "вышла", "вышли", "открыл", "открыла", "открыли", "закрыл", "закрыла", "закрыли",
        "остановился", "остановилась", "остановились", "врезался", "врезалась", "врезались", "посмотрел",
        "посмотрела", "посмотрели", "спросил", "спросила", "спросили", "ответил", "ответила", "ответили", "попросил",
        "попросила", "попросили",
    ]

    static let russianRelatives: Set<String> = [
        "кто", "кого", "кому", "кем", "что", "чего", "чему", "чем", "как", "какой", "какая", "какое", "какие",
        "каким", "где", "куда", "когда", "который", "которая", "которое", "которые", "которого", "которой",
        "которую", "которых", "все", "всё", "те",
    ]

    /// What makes "что" before it a clause of its own: "что что бы ни случилось",
    /// "так что что хочу".
    static let whateverFollowers: Set<String> = [
        "бы", "ни", "угодно", "хочу", "хочешь", "хочет", "хотят", "есть", "надо", "нужно", "будет", "попало",
    ]

    /// "вариант а а потом": the first names something.
    static let namedByALetter: Set<String> = [
        "вариант", "варианта", "варианту", "варианте", "пункт", "пункта", "пункте", "группа", "группы", "группе",
        "группу", "класс", "класса", "классе", "витамин", "витамина", "команда", "план", "плана", "точка", "точки",
        "буква", "буквы", "букву",
    ]

    /// Doubles across a comma that are slips when they run on. Not here: words
    /// that can end a clause ("I told you, you need", "the ones I have, have",
    /// "If they don't, don't worry", "come in, in the kitchen", "Ну и что, что
    /// дождь?", "не этот, этот тоже").
    static let englishCommaSaidTwice: Set<String> = [
        "a", "an", "my", "their", "and", "but", "or", "if", "because", "of", "with", "from", "into", "to", "just",
        "gonna", "wanna", "gotta", "every", "onto", "during", "until", "toward", "towards", "against", "between",
        "without", "whether", "also", "actually", "basically", "almost",
    ]

    /// Words that stand alone between two pauses only while the next one loads:
    /// "and basically, this, this man", "There, there was a car".
    static let aloneBetweenCommas: Set<String> = [
        "this", "that", "these", "those", "it", "you", "he", "she", "they", "we", "i", "his", "her", "in", "on",
        "at", "for", "by", "это", "этот", "эта", "эти", "эту", "там", "тут", "потом", "он", "она", "они", "мы", "я",
        "ты", "вы", "его", "её", "ее", "их", "не", "мне", "меня",
    ]

    static let russianCommaSaidTwice: Set<String> = [
        "и", "а", "но", "или", "как", "если", "когда", "чтобы", "под", "над", "со", "во", "о", "об", "при", "для",
        "без", "через",
    ]

    /// Words said twice in a group that stop it as short as "the" does: "right
    /// behind the", "in this in this same", "and the other and the other car".
    static let bareUnfinishedWords: Set<String> = [
        "behind", "without", "between", "during", "until", "against", "toward", "towards", "onto", "across", "under",
        "his", "her", "these", "those", "other", "same", "whole", "entire", "этот", "этом", "этой", "эту", "этих",
        "этим", "этого", "своей", "своём", "своем", "свою", "свой", "свои", "своих", "своего", "моей", "моём",
        "моем", "моего", "нашей", "нашем", "нашего", "какой-то", "какая-то", "какие-то", "какую-то", "каких-то",
        "под", "над", "со", "во",
    ]

    /// Short words that are doubled for good: "the win win is", "the dot dot is".
    static let doubleSounds: Set<String> = [
        "win", "cha", "dot", "tab", "pom", "tut", "yum", "blah", "beep", "knock", "dash", "plus", "star", "slash",
        "hash", "colon", "pipe", "test",
    ]

    /// Words that join a clause on.
    static let clauseJoiners: Set<String> = [
        "and", "but", "so", "because", "then", "и", "а", "но", "потому", "поэтому", "потом",
    ]

    static let russianSubjects: Set<String> = ["я", "мы", "ты", "вы", "он", "она", "оно", "они"]

    /// Words that open a noun phrase, so where a clause starts its double is no
    /// object of a verb before it: "and the dog the dog barked".
    static let phraseOpeners: Set<String> = [
        "the", "a", "an", "this", "these", "those", "my", "our", "your", "their", "his",
    ]

    /// Verbs that take a clause without a word between: "he said he said it".
    static let reportingVerbs: Set<String> = [
        "said", "says", "say", "think", "thinks", "thought", "know", "knows", "knew", "hope", "hopes", "hoped",
        "feel", "feels", "felt", "believe", "believes", "believed", "claimed", "told", "guess", "сказал", "сказала",
        "сказали", "говорит", "говорил", "думает", "думал", "думала", "знает", "знал", "знала", "знаю", "считает",
        "считал",
    ]

    /// Words nothing ends with and no subject follows.
    static let articles: Set<String> = ["the", "a", "an", "my", "our", "your", "their"]

    static let plainPrepositions: Set<String> = ["with", "in", "on", "at", "to", "for", "from", "of", "by", "into"]

    /// Verbs that have said nothing before what follows them.
    static let emptyVerbs: Set<String> = [
        "is", "was", "are", "were", "am", "has", "have", "had", "will", "would", "can", "could", "should", "might",
        "want", "need",
    ]

    /// Small words that stand on both sides of a "you know" only when it is said
    /// while the next words load. Not "what", "that", "if" ("the thing that you
    /// know that I like").
    static let keptAround: Set<String> = [
        "i", "we", "they", "he", "she", "the", "a", "an", "my", "our", "and", "but", "or", "with", "to", "in",
        "it's", "i'm", "we're", "they're", "he's", "she's", "there's", "is", "was",
    ]

    /// Doubles with a comma between them that are still stutters: "the, the".
    static let commaStutterWords: Set<String> = [
        "the", "our", "your", "every", "в", "на", "с", "к", "у", "по", "за", "из", "от", "до",
    ]

    /// Pronouns that stutter with a comma when they open a sentence: "I, I think".
    static let openingCommaStutterWords: Set<String> = ["i", "we", "я", "мы"]

    /// Hedges: words said while the next thought loads, as consecutive words,
    /// longest first. Each is also a word someone means ("I like it", "a kind
    /// of bird", "so far"), so each goes only where the type's doc comment
    /// says it cannot be meant.
    static let hedges: [[String]] = [
        ["you", "know"], ["i", "mean"], ["kind", "of"], ["sort", "of"], ["okay", "so"], ["ok", "so"],
        ["как", "бы"], ["в", "общем"], ["так", "сказать"], ["скажем", "так"],
        ["like"], ["kinda"], ["sorta"], ["so"], ["okay"], ["ok"], ["well"], ["oh"], ["ну"], ["типа"], ["короче"],
        ["вот"], ["да"], ["там"], ["знаете"], ["собственно"],
    ]

    /// The same, for a word that is asked about: nearly none opens a hedge.
    static let hedgesByFirstWord = Dictionary(grouping: hedges) { $0[0] }

    /// Hedges that go when they open a sentence and a comma closes them:
    /// "So, I need you to", "Короче, сервер упал".
    static let openingHedges: Set<String> = [
        "like", "you know", "i mean", "so", "well", "oh", "okay so", "ok so",
        "ну", "типа", "короче", "как бы", "в общем", "вот", "собственно",
    ]

    /// A bare "ну" means something before these ("Ну что, поехали?", "ну очень
    /// вкусно", "ну же, иди"), before these after "и" ("ну и что") and after
    /// these ("а ну иди сюда", "да ну его").
    static let nuMeantBefore: Set<String> = [
        "что", "чо", "чё", "че", "чего", "как", "кто", "где", "когда", "почему", "зачем", "да", "нет", "не", "очень",
        "просто", "прям", "прямо", "же", "ка", "его", "ее", "их", "тебя", "вас", "нафиг", "пожалуйста",
    ]
    static let nuAndMeantBefore: Set<String> = ["ну", "что", "как", "ладно", "пусть", "дела", "точка", "все", "всё"]
    static let nuMeantAfter: Set<String> = ["а", "да", "ой", "ай"]

    /// A bare "вот" after one of these points a second time and goes: "вот эти
    /// вот ноты", "здесь вот есть калькулятор". Not before what it introduces
    /// itself: "это вот так", "это вот этот дом".
    static let votOnlyFillsAfter: Set<String> = [
        "здесь", "тут", "там", "это", "этот", "эта", "эту", "эти", "этих", "этой", "этого", "этим", "этом", "такой",
        "такая", "такие", "таких", "такую", "такого", "такое", "я", "мы",
    ]
    static let votMeantBefore: Set<String> = [
        "так", "такой", "такая", "такие", "таких", "такую", "такого", "такое", "это", "этот", "эта", "эту", "эти",
        "этих", "этой", "этого", "этим", "этом", "тот", "та", "то", "те", "что", "как", "и", "уже", "только",
    ]

    /// Before these a "там" between commas is a place: "Там, за рекой".
    static let thereBefore: Set<String> = [
        "в", "во", "на", "за", "у", "под", "над", "где", "куда", "около", "возле", "внизу", "наверху",
    ]

    /// Beside these a "да" between commas is an answer: "Да, да, иду", "я бы,
    /// но, да, конечно".
    static let daAnswersBeside: Set<String> = [
        "да", "нет", "ага", "ну", "что", "и", "но", "а", "конечно", "не", "согласен", "согласна",
    ]

    /// Hedges that go when commas set them apart inside a sentence: "it was,
    /// like, slow", "Это, типа, медленно". "kind of" goes only so: bare, as
    /// in "I'm kind of nervous", it softens what is said and is meant.
    static let commaHedges: Set<String> = [
        "like", "you know", "i mean", "kind of", "sort of", "kinda", "sorta", "ну", "типа", "короче", "как бы",
        "в общем", "вот", "знаете", "собственно", "так сказать", "скажем так",
    ]

    /// Forms of "to be": a bare "like" between one and an intensifier is a
    /// hedge ("it was like really slow"); after anything else, or before
    /// anything else, "like" can be the word.
    static let beVerbs: Set<String> = [
        "is", "was", "are", "were", "am", "be", "been", "it's", "that's", "he's", "she's", "they're",
        "we're", "i'm", "you're", "there's",
    ]
    static let intensifiers: Set<String> = [
        "really", "super", "totally", "literally", "very", "so", "actually", "basically", "completely",
        "extremely", "pretty", "just", "kinda",
    ]

    /// Numbers: "like" before one is "about" ("like, 10 minutes"), so it stays.
    /// "It takes 10 minutes" would be a fact where the speaker gave a guess.
    static let numberWords: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "fifteen", "twenty", "thirty", "forty", "fifty", "hundred", "thousand", "million", "dozen",
        "couple", "few", "half",
    ]

    /// More words that tell how much or how long, asked only after "like":
    /// "for like a week", "or like sixteen people".
    static let likeAmounts: Set<String> = [
        "thirteen", "fourteen", "sixteen", "seventeen", "eighteen", "nineteen", "sixty", "seventy", "eighty",
        "ninety", "billion", "second", "seconds", "minute", "minutes", "hour", "hours", "day", "days", "week",
        "weeks", "month", "months", "year", "years", "decade", "decades", "mile", "miles", "meter", "meters", "metre",
        "metres", "kilometer", "kilometers", "kilometre", "kilometres", "quarter", "third",
    ]

    /// Words that need something after them, so "like" there is a filler: "we have
    /// like a button", "or like a shop".
    static let likeAfter: Set<String> = [
        "have", "has", "had", "having", "got", "or", "for", "mean",
    ]

    /// Words before "like if" that make it a comparison or a wish: "it's like if
    /// you", "I'd like if". After anything else "like" only leads into the case.
    static let likeIfMeantAfter: Set<String> = [
        "look", "looks", "looked", "looking", "sound", "sounds", "sounded", "feel", "feels", "felt", "feeling",
        "seem", "seems", "seemed", "something", "nothing", "anything", "is", "was", "are", "were", "be", "been",
        "it's", "that's", "i", "we", "you", "they", "he", "she", "who", "people", "would", "wouldn't", "i'd",
        "we'd", "you'd", "they'd", "he'd", "she'd", "to", "don't", "didn't", "doesn't", "do", "did", "does",
        "just", "not", "more", "much", "bit", "exactly", "act", "acts", "really", "might", "may", "will",
        "things", "thing", "stuff", "cases", "case",
    ]

    /// The ones no other language writes, so a short take needs no other sign that
    /// it is English. Norwegian says "for like" and "og like".
    static let likeEnglishBefore: Set<String> = [
        "have", "has", "had", "having", "got", "because", "where",
    ]

    /// Conjunctions after which "like" is a filler when a clause starts: "but like
    /// it crashes". Not before a thing: "and like magic", "but like the last one".
    static let likeAfterConjunction: Set<String> = [
        "and", "but", "so", "because", "cause", "'cause", "if", "when", "where",
    ]

    static let likeClauses: Set<String> = [
        "i", "we", "you", "they", "he", "she", "i'm", "we're", "you're", "they're", "he's", "she's", "it's",
        "that's", "there's", "i'll", "we'll", "you'll", "i've", "we've", "you've", "i'd", "we'd", "you'd", "if",
        "maybe", "what", "how",
    ]

    /// Words after a "like" that is meant: "or like this", "have like minds", "or
    /// like new", "but like most people".
    static let likeMeantBefore: Set<String> = [
        "this", "that", "these", "those", "it", "him", "her", "them", "me", "us", "you", "to", "said", "minded",
        "minds", "new", "terms", "most", "many", "all", "any", "every", "everyone", "everybody", "other",
        "others", "before", "always", "crazy", "hell", "uh", "um", "and", "or", "but",
    ]

    /// Words that show "like" points back to what was said or done: "so like I
    /// said", "but like we discussed".
    static let likeSaying: Set<String> = [
        "said", "say", "says", "mentioned", "told", "explained", "discussed", "described", "wrote", "agreed",
        "talked", "planned", "promised", "expected", "did", "do", "does", "always", "used",
    ]

    /// A subject or a determiner that opens a clause: what a hedge before it
    /// only leads into ("Okay, the migration ran", "I mean we could").
    static let clauseOpeners: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "the", "this", "there", "my", "our", "your", "their",
        "let's", "i'm", "we're", "you're", "they're", "it's", "there's", "i'll", "we'll", "i've", "we've",
        "i'd", "we'd", "basically", "if", "when",
    ]

    /// What "So" runs into when it only opens the sentence: the speaker or the
    /// listener, or a question to them ("So I need you to", "So, can you").
    /// "So it is likely that" draws a conclusion, and "So far", "So that",
    /// "So do I" are words.
    static let soFollowers: Set<String> = [
        "i", "we", "you", "i'm", "we're", "you're", "i'll", "we'll", "you'll", "i've", "we've", "you've",
        "i'd", "we'd", "you'd", "let's", "basically", "what", "how", "can", "could", "would",
    ]

    /// Words after "Oh," or "Ну," that make it part of what is said: "Oh,
    /// no", "Ну, конечно".
    static let interjectionPhrases: Set<String> = [
        "no", "my", "dear", "well", "man", "boy", "god", "gosh", "конечно", "да", "нет", "ладно", "вот", "что",
        "и", "хорошо", "давай", "естественно", "разумеется", "ничего",
    ]

    /// What a bare "I mean" opening the take runs into when it is a hedge: "I
    /// mean we could". Not "I mean what I say".
    static let iMeanFollowers = clauseOpeners

    /// What "Okay," runs into when it only opens the sentence: "Okay, the
    /// migration ran", "Okay, can you". Before anything else it can be the
    /// answer: "Okay, thanks", "Okay, sounds good".
    static let okayFollowers: Set<String> = clauseOpeners.union([
        "what", "how", "why", "can", "could", "would", "now", "do", "does", "did", "is", "are",
    ])

    /// A subject that opens a clause after "I mean,": "I like it, I mean, we'd
    /// need legal". A correction names a thing instead: "the red one, I mean,
    /// the blue one".
    static let clauseSubjects: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "i'm", "we're", "you're", "they're", "he's", "she's",
        "it's", "that's", "there's", "i'll", "we'll", "i'd", "we'd", "i've", "we've",
    ]

    /// Words a sentence-opening restart without a pause starts with: "Can
    /// you can you", "Мы решили мы решили".
    static let restartOpeners: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "can", "could", "would", "will", "is", "are", "do", "does",
        "did", "should", "what", "where", "how", "why", "when", "who", "я", "мы", "ты", "вы", "он", "она", "они",
        "надо", "нужно", "можно",
    ]

    /// Subject pronouns said twice across a comma mid-sentence: "I think we,
    /// we should". Not after "and" ("you and I, I think" is two words).
    static let restartPronouns: Set<String> = ["i", "we", "they", "he", "she"]

    /// Hesitations that can stand between the "uh"s of one long pause.
    static let hesitationSounds: Set<String> = ["uh", "uhh", "uhm", "um", "umm", "er", "erm"]

    /// Words that open a clause, so the word after one is its subject and
    /// never a letter, a unit or an object: "but w we want", "so, mm, I think".
    static let clauseLeads: Set<String> = ["so", "but", "because", "well", "yeah", "okay", "ok", "oh"]

    /// What "Mm" runs into without a comma when it is a hum, not a unit.
    static let humFollowers: Set<String> = ["so", "i", "we", "yeah", "well", "okay"]

    /// Units and joining words that make "mm" millimetres: "Mm, cm and inches".
    static let unitNeighbors: Set<String> = [
        "cm", "km", "m", "nm", "inch", "inches", "meters", "metres", "centimeters", "centimetres", "points",
        "pixels", "px", "month", "months", "and", "or", "not", "but",
    ]

    /// Words anywhere in a take that make "mm" a unit or a date in all of it:
    /// "What unit is that? Mm, I guess."
    static let unitTalk: Set<String> = [
        "cm", "km", "nm", "inch", "inches", "millimeter", "millimeters", "millimetre", "millimetres", "unit", "units",
        "dd", "hh", "yyyy", "lowercase", "uppercase",
    ]

    /// Words anywhere in a take that make a short piece in it meant: letters
    /// and their sounds, keys, units, code and songs.
    static let letterTalk: Set<String> = [
        "letter", "letters", "spell", "spells", "spelled", "spelling", "spelt", "initials", "alphabet", "vowel",
        "vowels", "consonant", "consonants", "digraph", "digraphs", "phoneme", "phonemes", "syllable", "syllables",
        "sound", "pronounce", "pronounced", "pronunciation", "abbreviation", "abbreviated", "prefix", "suffix",
        "word", "words", "keyword", "keywords", "stand", "stands", "double", "triple", "uppercase", "lowercase",
        "press", "key", "keys", "tag", "tags", "td", "tr", "html", "flag", "flags", "plate", "size", "sizes", "unit",
        "units", "kwh", "watt", "watts", "joules", "axis", "formula", "song", "songs", "sing", "sings", "sang", "lyrics",
    ]

    /// Words that a numeral follows, so "i i" can be two: "part i i".
    static let numbered: Set<String> = [
        "war", "part", "chapter", "section", "phase", "stage", "type", "class", "volume", "act", "scene", "level",
        "step", "title", "article", "book", "option", "group", "category", "grade",
    ]

    /// Words that name what is heard, right before a hesitation: "the word uh uh".
    static let soundTalk: Set<String> = [
        "word", "sound", "sounds", "letter", "letters", "syllable", "syllables", "spelled", "spelt", "pronounced",
        "sing", "sings", "sang", "grunt", "grunts",
    ]

    /// Beginnings that are no word, no letter's name and no common
    /// abbreviation: one is enough. The rest ("pr", "st", "tr") can each be one.
    static let brokenBeginnings: Set<String> = ["th", "wh", "qu"]

    /// Letters whose doubles stand for nothing in common use. "cc", "BB",
    /// "dd", "GG", "JJ", "NN", "pp", "RR", "xx" do, so "I c c customers" stays.
    static let doubledLetters: Set<String> = ["s", "w", "t", "f", "h", "l", "m"]

    /// Whether `word` said twice is a word that broke off: one of those
    /// letters, or how an English word starts ("pr", "st", "wr"). "ls", "cp"
    /// and "js" are commands and files, and "sh sh" asks for quiet.
    static func isSaidTwice(_ word: String) -> Bool {
        guard isBeginning(word, englishConsonants), let first = word.first, let last = word.last else { return false }
        if word.count == 1 { return doubledLetters.contains(word) }
        return word != "sh" && (first == "s" || "hlnrw".contains(last))
    }

    /// One letter before a word it begins, where a clause opens. No letter
    /// stands before these words there: "But w we want", "S so what".
    static let letterBeginnings: [String: Set<String>] = [
        "w": ["we", "what", "well", "why"],
        "s": ["so"],
        "y": ["you", "yeah"],
    ]

    /// Words a clause starts with, so what broke off before one was no
    /// abbreviation: "Well th that was", but "The t t team" and "S s section".
    /// Not "then", "when" and "which", which go on from a letter or a unit:
    /// "So th then an e", "So wh which is energy".
    static let clauseStarters: Set<String> = [
        "that", "the", "there", "they", "this", "these", "those", "think", "thanks", "what", "where", "who", "why", "we",
        "well", "so", "she", "some", "should", "let", "maybe", "my", "he", "how", "here", "for", "from", "first",
        "probably", "please",
    ]

    /// Verbs a clause can follow and a letter hardly: "I know wh what you want".
    static let knowingVerbs: Set<String> = ["know", "knew", "think", "thought"]

    /// Words before "you" or "it" that make it the subject and not an object:
    /// "Then you t t type", but not "call it th that".
    static let subjectLeads: Set<String> = [
        "and", "then", "if", "when", "while", "that", "what", "how", "where", "why", "know", "think",
    ]

    /// Words said again after the next one broke off: "you c you can", "The
    /// d the design".
    static let restartWords: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "the", "my", "your", "our", "their", "if", "how", "what", "when",
        "where", "why",
    ]

    /// Letters that name a thing more often than they begin a word: axes,
    /// "the k the key".
    static let namedLetters: Set<String> = ["k", "q", "v", "x", "y", "z"]

    /// Subject pronouns, which restart as their short form: "I I'm", "it it's".
    static let subjectPronouns: Set<String> = ["i", "we", "you", "they", "he", "she", "it"]

    /// Small words that can be doubled for a reason ("log in in Safari",
    /// "search for for loops") but never said three times.
    static let thriceWords: Set<String> = ["in", "on", "at", "for", "as", "if", "and", "or"]

    /// What follows a small word that is named or counted, not begun again:
    /// "on on on off", "and and and or", "for for for in that file".
    static let countedFollowers: Set<String> = [
        "off", "out", "in", "on", "at", "by", "and", "or", "not", "else", "then", "is", "are",
    ]

    /// Russian letters that are no word and no unit, so two of them before a
    /// word they begin are its beginning: "п п потом".
    static let russianBeginnings: Set<String> = [
        "д", "л", "н", "п", "р", "т", "ф", "х", "ц", "ч", "ш", "щ",
    ]

    /// Words a clause goes on from in Russian, so two letters after one are no
    /// name: "Это п п потом", but "две н н нужны" and "нажми ф ф".
    static let russianLeads: Set<String> = [
        "я", "мы", "ты", "вы", "он", "она", "оно", "они", "это", "и", "а", "но", "ну", "да", "что", "как", "если",
        "когда", "вот",
    ]

    static let englishConsonants: Set<Character> = Set("bcdfghjklmnpqrstvwxz")
    static let russianConsonants: Set<Character> = Set("бвгджзйклмнпрстфхцчшщъь")

    /// Spoken corrections, as consecutive words, in English and Russian.
    static let corrections: [[String]] = [
        ["scratch", "that"],
        ["отмени", "последнее"],
        ["удали", "последнее"],
        ["сотри", "последнее"],
        ["забудь", "это"],
    ]

    /// Keep the first hearing through the last possible take-back. Only cleanup
    /// knows how many sentences successive commands will reach, skipping fillers.
    /// Keep each command's full range, including any hesitation in it.
    static func correctionSummary(_ words: some Sequence<String>) -> (commands: [Range<Int>], end: Int) {
        var previous = "", previousIndex = 0
        var commands: [Range<Int>] = []
        for (index, word) in words.enumerated() {
            if fillers.contains(word) || hmFillers.contains(word) || guardedFillers.contains(word) { continue }
            if corrections.contains([previous, word]) {
                commands.append(previousIndex..<(index + 1))
            }
            previous = word
            previousIndex = index
        }
        return (commands, commands.last?.upperBound ?? 0)
    }

    /// Which sentence each word belongs to and which command, if any, removes
    /// it. Follow the real removals: a sentence of hesitation is skipped over
    /// and a second take-back can reach past the first one.
    static func throughLastCorrection(_ text: String) -> [(word: String, place: (sentence: Int, takenBy: Int))] {
        var tokens = Tokens(text)
        var sentence = 0
        var words = tokens.items.indices.map { i in
            if i > 0, tokens.endsSentence(at: i - 1) { sentence += 1 }
            return (word: tokens.items[i].word, place: (sentence: sentence, takenBy: 0))
        }
        var command = 0, end = 0
        _ = tokens.removeCorrections { places in
            command += 1
            for place in places {
                words[place].place.takenBy = command
                end = max(end, place + 1)
            }
        }
        return Array(words.prefix(end))
    }

    /// Words people lead a correction with: "Sorry, scratch that" or "Ой, отмени последнее".
    /// Before the command they do not stop it from opening the sentence. "ah" is here
    /// because the model writes a spoken "uh" that way.
    /// "no" / "нет" counts too, except right after a question, where it is the
    /// answer being corrected: "Is it ready? No, scratch that, yes."
    static let correctionLeadIns: Set<String> = [
        "ah", "oh", "okay", "ok", "so", "well", "sorry", "no", "actually", "wait", "oops",
        "ой", "нет", "сорри", "прости", "извини", "подожди", "стоп", "ладно",
    ]

    /// Spoken paragraph breaks, as consecutive words.
    static let paragraphCommands: [[String]] = [
        ["new", "paragraph"],
        ["новый", "абзац"],
    ]

    /// Titles whose full stop does not end a sentence, written exactly so:
    /// "MR." is a merge request and "ms." milliseconds.
    static let titles: Set<String> = ["Dr", "Mr", "Mrs", "Ms", "Prof"]

    /// Words before a title that make it a noun ending its sentence: "the Mrs."
    static let determiners: Set<String> = ["the", "a", "an", "my", "your", "his", "her", "our", "their"]

    /// Capitalized words after a title that are no name: "Dr. The house".
    static let notNames: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "it", "he", "she", "we", "they", "i", "you",
        "his", "her", "its", "our", "their", "my", "your", "there", "here", "then",
    ]

    /// A word up to its apostrophe: "we" of "we'll".
    static func stem(_ word: String) -> String {
        String(word.prefix(while: { $0 != "'" && $0 != "’" }))
    }

    /// A number said in words: it is read out, so its double is meant.
    static func isANumber(_ word: String) -> Bool {
        numberWords.contains(word)
            || EnglishNumbers.small(word) != nil
            || ["zero", "oh", "double", "triple"].contains(word)
            || RussianNumbers.isNumberWord(word)
    }

    /// A Russian Cyrillic letter (matching Rust `cyrillic::is_russian_letter`).
    static func isRussianLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("\u{0410}"..."\u{044F}").contains(scalar) || scalar == "\u{0401}" || scalar == "\u{0451}"
    }

    /// A small letter of the English or the Russian alphabet.
    static func isPlainLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("а"..."я").contains(scalar) || scalar == "ё"
    }

    /// One to three consonants: what is left of a word that broke off at its
    /// start.
    static func isBeginning(_ word: String, _ consonants: Set<Character>) -> Bool {
        (1...3).contains(word.count) && word.allSatisfy(consonants.contains)
    }

    static let trailingPunctuation: Set<Character> = [",", ".", ";", ":", "!", "?", "…"]
    static let sentenceEnding: Set<Character> = [".", "!", "?", "…"]
    static let closers: Set<Character> = ["\"", "'", "”", "’", "»", ")", "]"]
}

// MARK: - Tokens

extension CleanVerbatim {
    /// Whitespace as the Rust port sees it: every scalar of the character is
    /// whitespace, so a combining mark after a space starts a word.
    static func isSpace(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy(\.properties.isWhitespace)
    }

    /// One word, or one protected span, with the whitespace in front of it.
    struct Token {
        var separator: String
        var text: String { didSet { (word, punctuation) = Self.parts(of: text) } }
        let isProtected: Bool
        /// Which one of the take it was.
        let place: Int
        /// The word without its closing punctuation, lowercased. Kept, because
        /// the rules ask for it hundreds of times.
        private(set) var word: String
        /// The closing punctuation alone.
        private(set) var punctuation: String

        init(separator: String, text: String, isProtected: Bool, place: Int = 0) {
            (self.separator, self.text, self.isProtected, self.place) = (separator, text, isProtected, place)
            (word, punctuation) = Self.parts(of: text)
        }

        private static func parts(of text: String) -> (word: String, punctuation: String) {
            let last = text.lastIndex { !CleanVerbatim.trailingPunctuation.contains($0) }
            let end = last.map(text.index(after:)) ?? text.startIndex
            return (text[..<end].lowercased(), String(text[end...]))
        }

        var endsWithComma: Bool { text.last == "," }

        /// An acronym: two or more letters, all capitals (per scalar, as Rust).
        var isShouting: Bool {
            var letters = 0
            for letter in text.unicodeScalars where letter.properties.isAlphabetic {
                guard letter.properties.isUppercase else { return false }
                letters += 1
            }
            return letters >= 2
        }

        /// A title with the comma a hesitation left after it: "Mr.,".
        var isTitleBeforeComma: Bool {
            guard text.hasSuffix(".,") else { return false }
            return CleanVerbatim.titles.contains(String(text.dropLast(2)))
        }

        /// The text without closing quotes and brackets.
        var unquoted: Substring {
            let last = text.lastIndex { !CleanVerbatim.closers.contains($0) }
            return text[..<(last.map(text.index(after:)) ?? text.startIndex)]
        }

        var isEnglishMarker: Bool {
            !isProtected && CleanVerbatim.englishMarkers.contains(word)
        }

        var isUmWordMarker: Bool {
            !isProtected && !isShouting
                && (CleanVerbatim.umIsAWordMarkers.contains(word)
                    || text.lowercased().contains(where: { CleanVerbatim.umIsAWordLetters.contains($0) }))
        }

        var isNotRussianToken: Bool {
            CyrillicLanguage.isNotRussian(text)
        }

        /// A full stop, question mark, exclamation or ellipsis closes this
        /// token, possibly inside a closing quote or bracket.
        var endsWithSentencePunctuation: Bool {
            unquoted.last.map { CleanVerbatim.sentenceEnding.contains($0) } ?? false
        }

        /// A title as written, full stop and all: "Dr.", "Mrs."
        var isTitle: Bool {
            let unquoted = unquoted
            guard unquoted.last == "." else { return false }
            return CleanVerbatim.titles.contains(String(unquoted.dropLast()))
        }

        /// Written with an ASCII digit: "10", "v2".
        var hasDigit: Bool { text.unicodeScalars.contains { (48...57).contains($0.value) } }

        var startsUppercase: Bool { text.unicodeScalars.first?.properties.isUppercase ?? false }

        /// Starts with a lowercase letter: what a removal before it did not
        /// open as a sentence ("e.g. uh, empty").
        var startsLowercase: Bool { text.unicodeScalars.first?.properties.isLowercase ?? false }

        /// Closes with a question mark or an exclamation, possibly quoted.
        var endsAsking: Bool { unquoted.last.map { $0 == "?" || $0 == "!" } ?? false }

        /// Asks a question, possibly inside a closing quote: "ready?", "ready?!"
        var endsWithQuestion: Bool {
            unquoted.reversed().prefix(while: { CleanVerbatim.trailingPunctuation.contains($0) }).contains("?")
        }

        /// One letter, perhaps with accents: "а", "у́", "э".
        var isSingleLetter: Bool {
            let scalars = word.unicodeScalars
            return scalars.filter(\.properties.isAlphabetic).count == 1
                && scalars.allSatisfy { $0.properties.isAlphabetic || (0x300...0x36F).contains($0.value) }
        }

        /// One English letter that is no word: "b", not "a" or "I".
        var isConsonant: Bool {
            word == "y" || (word.count == 1 && word.allSatisfy(CleanVerbatim.englishConsonants.contains))
        }

        /// "I" and its contractions: "I'm", "I'll".
        var isFirstPerson: Bool {
            word == "i" || word.hasPrefix("i'") || word.hasPrefix("i’")
        }


        /// Only punctuation, detached from the word it closes: "Uh , the".
        var isDetachedPunctuation: Bool {
            !isProtected && !text.isEmpty && text.allSatisfy({ CleanVerbatim.trailingPunctuation.contains($0) })
        }
    }

    struct Tokens {
        var items: [Token] = []
        var trailing = ""
        let protectedWords: Set<String>
        private var englishMarkers = 0
        private var umWordMarkers = 0
        private var notRussianTokens = 0

        init(_ text: String, protectedWords: Set<String> = []) {
            self.protectedWords = protectedWords
            let characters = Array(text)
            let spans = ProtectedSpanDetector.detect(in: text)
            var spanIndex = 0
            var separator = ""
            var index = 0

            while index < characters.count {
                while spanIndex < spans.count, spans[spanIndex].range.upperBound <= index {
                    spanIndex += 1
                }
                if spanIndex < spans.count, spans[spanIndex].range.lowerBound == index {
                    let range = spans[spanIndex].range
                    let text = String(characters[range])
                    items.append(Token(separator: separator, text: text, isProtected: true, place: items.count))
                    separator = ""
                    index = range.upperBound
                    continue
                }
                if CleanVerbatim.isSpace(characters[index]) {
                    separator.append(characters[index])
                    index += 1
                    continue
                }
                var word = ""
                while index < characters.count, !CleanVerbatim.isSpace(characters[index]) {
                    if spanIndex < spans.count, spans[spanIndex].range.lowerBound == index { break }
                    word.append(characters[index])
                    index += 1
                }
                let token = Token(separator: separator, text: word, isProtected: false, place: items.count)
                // Punctuation the recognizer detached belongs to the word before it.
                if token.isDetachedPunctuation, !separator.isEmpty, let last = items.last, !last.isProtected,
                   !separator.contains(where: \.isNewline) {
                    items[items.count - 1].text += word
                } else {
                    items.append(token)
                }
                separator = ""
            }
            trailing = separator
            for token in items {
                if token.isEnglishMarker { englishMarkers += 1 }
                if token.isUmWordMarker { umWordMarkers += 1 }
                if token.isNotRussianToken { notRussianTokens += 1 }
            }
        }

        private mutating func updateText(at index: Int, _ edit: (inout String) -> Void) {
            let oldEn = items[index].isEnglishMarker
            let oldUm = items[index].isUmWordMarker
            let oldNr = items[index].isNotRussianToken
            edit(&items[index].text)
            if oldEn != items[index].isEnglishMarker { englishMarkers += oldEn ? -1 : 1 }
            if oldUm != items[index].isUmWordMarker { umWordMarkers += oldUm ? -1 : 1 }
            if oldNr != items[index].isNotRussianToken { notRussianTokens += oldNr ? -1 : 1 }
        }

        private mutating func removeAt(_ index: Int) {
            let token = items.remove(at: index)
            if token.isEnglishMarker { englishMarkers -= 1 }
            if token.isUmWordMarker { umWordMarkers -= 1 }
            if token.isNotRussianToken { notRussianTokens -= 1 }
        }

        var rendered: String {
            items.map { $0.separator + $0.text }.joined() + trailing
        }

        // MARK: Removal

        /// Remove `range`. The text's leading whitespace stays where it was,
        /// and a line break in front of the removed piece survives it.
        mutating func remove(_ range: ClosedRange<Int>) {
            let leading = items[range.lowerBound].separator
            discard(range)
            guard range.lowerBound < items.count else { return }
            let next = items[range.lowerBound].separator
            if range.lowerBound == 0
                || (leading.contains(where: \.isNewline) && !next.contains(where: \.isNewline)) {
                items[range.lowerBound].separator = leading
            }
        }

        /// A run of corrections already moved the separators as each command acted.
        private mutating func discard(_ range: ClosedRange<Int>) {
            for token in items[range] {
                if token.isEnglishMarker { englishMarkers -= 1 }
                if token.isUmWordMarker { umWordMarkers -= 1 }
                if token.isNotRussianToken { notRussianTokens -= 1 }
            }
            items.removeSubrange(range)
        }

        private func isKept(_ token: Token) -> Bool {
            token.isProtected || token.isShouting || protectedWords.contains(token.word)
        }

        /// Whether the token at `index` closes a sentence. A title's full stop
        /// is the one exception: written exactly so, before a capitalized name,
        /// and not after "the" ("I asked the Mrs. She said…" ends one). A
        /// word like "The" or "She" after it is no name ("5 Main Dr. The house").
        func endsSentence(at index: Int) -> Bool {
            let token = items[index]
            guard token.endsWithSentencePunctuation else { return false }
            guard token.isTitle, items.indices.contains(index + 1) else { return true }
            let next = items[index + 1]
            guard next.startsUppercase, !CleanVerbatim.notNames.contains(next.word),
                  !isAnyFillerWord(at: index + 1), next.word != "scratch"
            else { return true }
            // "the Mrs.", "the new Prof." are nouns; look back inside the sentence
            // only. "her to Dr." is no noun phrase.
            if index > 0, CleanVerbatim.determiners.contains(items[index - 1].word) { return true }
            return index > 1 && items[index - 1].punctuation.isEmpty
                && !CleanVerbatim.pauseCommaWords.contains(items[index - 1].word)
                && CleanVerbatim.determiners.contains(items[index - 2].word)
        }

        private func opensSentence(at index: Int) -> Bool {
            index == 0 || endsSentence(at: index - 1)
        }

        /// Whether "um" is a word in this take: German or Portuguese in it.
        private var umIsAWord: Bool { umWordMarkers > 0 }

        /// Whether this take reads as English, where "um" is only a hesitation.
        private var readsAsEnglish: Bool { englishMarkers > 0 }

        /// Whether "hm" / "hmm" / "хм" / "хмм" at `index` stands inside a sentence
        /// rather than as an answer or a thought of its own (alone, or opening a
        /// sentence before a comma).
        private func hmIsInsideSentence(at index: Int) -> Bool {
            let token = items[index]
            let starts = opensSentence(at: index)
                || (index > 0 && ["—", "–", "-"].contains(items[index - 1].text))
            let alone = starts && (endsSentence(at: index) || index + 1 == items.count)
            let openingComma = starts && token.endsWithComma
            let trailingQuestion = endsSentence(at: index) && token.endsAsking
            return !(alone || openingComma || trailingQuestion)
        }

        private func word(at index: Int) -> String? {
            items.indices.contains(index) ? items[index].word : nil
        }

        private func isFiller(at index: Int, umIsAWord: Bool, readsAsEnglish: Bool) -> Bool {
            let token = items[index]
            guard !isKept(token) else { return false }
            let word = token.word
            // "uh huh", "uh oh", "mm hmm" are words.
            if CleanVerbatim.interjectionHeads.contains(word), token.punctuation.isEmpty,
               let next = self.word(at: index + 1), CleanVerbatim.interjectionTails.contains(next) {
                return false
            }
            if CleanVerbatim.interjectionTails.contains(word), index > 0, items[index - 1].punctuation.isEmpty,
               let previous = self.word(at: index - 1), CleanVerbatim.interjectionHeads.contains(previous) {
                return false
            }
            // "Uh uh", "nuh uh": no.
            if word == "uh", index > 0, items[index - 1].punctuation.isEmpty,
               let previous = self.word(at: index - 1), CleanVerbatim.noHeads.contains(previous) {
                return false
            }
            if CleanVerbatim.noHeads.contains(word), token.punctuation.isEmpty, self.word(at: index + 1) == "uh" {
                return false
            }
            if CleanVerbatim.fillers.contains(word) { return true }
            if CleanVerbatim.hmFillers.contains(word) { return hmIsInsideSentence(at: index) }
            if word == "mm" { return readsAsEnglish && !umIsAWord && isHum(at: index) }
            guard CleanVerbatim.guardedFillers.contains(word) else { return false }
            if CleanVerbatim.englishHesitations.contains(word), umIsAWord { return false }
            // In an English take "um" and "er" are only hesitation.
            if CleanVerbatim.englishHesitations.contains(word), readsAsEnglish, !followsAName(index) { return true }
            // "э", "эм" are letters only in a letter list or after "буква".
            let listedLetter = { (token: Token) in token.isSingleLetter && token.punctuation == "," }
            let letterName = { (token: Token) in CleanVerbatim.letterNames.contains(token.word) }
            let letterContext = (index > 0
                && (listedLetter(items[index - 1]) || letterName(items[index - 1])
                    || CleanVerbatim.letterWords.contains(items[index - 1].word)))
                || (items.indices.contains(index + 1) && letterName(items[index + 1]))
                || (token.punctuation == "," && items.indices.contains(index + 1)
                    && items[index + 1].isSingleLetter && !items[index + 1].punctuation.isEmpty)
                // Set against another letter: "пишется э, а не е", "через э, а не через е".
                || (token.punctuation == "," && self.word(at: index + 1) == "а" && self.word(at: index + 2) == "не"
                    && items.dropFirst(index + 3).prefix(2).contains {
                        $0.isSingleLetter && !CleanVerbatim.oneLetterWords.contains($0.word)
                    })
            if CleanVerbatim.letterHesitations.contains(word),
               token.punctuation.isEmpty || token.punctuation == ",", !letterContext {
                return true
            }
            // A letter among different letters: "а, о, у, э, ы". The same word
            // on both sides is a restart: "Я, э, я думаю".
            if CleanVerbatim.letterHesitations.contains(word), index > 0, items.indices.contains(index + 1),
               items[index - 1].isSingleLetter, items[index + 1].isSingleLetter,
               items[index - 1].word != items[index + 1].word {
                return false
            }
            // A date format: "dd, mmm, yyyy".
            if word == "mmm", [index - 1, index + 1].contains(where: { CleanVerbatim.dateTokens.contains(self.word(at: $0) ?? "") }) {
                return false
            }
            // Hesitations in a row are one pause: "um uh, now", "um um, we".
            var runEnd = index + 1
            while runEnd < items.count, items[runEnd].punctuation.isEmpty, isAnyFillerWord(at: runEnd) { runEnd += 1 }
            let carriesComma = token.endsWithComma
                || (runEnd > index + 1 && runEnd < items.count && isAnyFillerWord(at: runEnd) && items[runEnd].endsWithComma)
                || (token.punctuation.isEmpty && items.indices.contains(index + 1)
                    && isAnyFillerWord(at: index + 1) && items[index + 1].endsWithComma)
            let apartBefore = opensSentence(at: index) || items[index - 1].endsWithComma
                || (word == "um" && readsAsEnglish && !followsAName(index))
            if carriesComma, apartBefore { return true }
            // A sentence of its own in English: "That's the plan. Um. Let's see."
            if word == "um", readsAsEnglish, opensSentence(at: index), endsSentence(at: index) { return true }
            guard CleanVerbatim.endingHesitations.contains(word),
                  !(CleanVerbatim.letterHesitations.contains(word) && letterContext)
            else { return false }
            // One a sentence end sets apart after a comma: "…for you, um."
            let punctuation = token.punctuation
            if !punctuation.isEmpty, !punctuation.contains(","), index > 0, items[index - 1].endsWithComma {
                return true
            }
            // One the end of the text sets apart, where a trailing command took
            // its comma: "…the end um" from "…the end um, new line."
            return punctuation.isEmpty && index == items.count - 1 && apartBefore
        }

        /// Whether "mm" at `index` is a hum and not millimetres: it opens a
        /// clause, not after a number, and what follows is no unit and no date
        /// format.
        private func isHum(at index: Int) -> Bool {
            guard clauseOpens(at: index),
                  index == 0 || !(items[index - 1].hasDigit || CleanVerbatim.numberWords.contains(items[index - 1].word)),
                  let next = word(at: index + 1), !speaksOfUnits
            else { return false }
            guard items[index].punctuation == "," else {
                return items[index].punctuation.isEmpty && opensSentence(at: index)
                    && CleanVerbatim.humFollowers.contains(CleanVerbatim.stem(next))
            }
            return !CleanVerbatim.unitNeighbors.contains(next) && !CleanVerbatim.dateTokens.contains(next)
                && !CleanVerbatim.interjectionTails.contains(next)
        }

        /// The take names a unit or a date format, or "mm" where no clause
        /// opens.
        private var speaksOfUnits: Bool {
            items.indices.contains {
                CleanVerbatim.unitTalk.contains(items[$0].word) || (items[$0].word == "mm" && !clauseOpens(at: $0))
            }
        }

        /// The take speaks of letters, or names two of them ("not plan b but
        /// plan c"), so a short piece in it can be meant.
        private var speaksOfLetters: Bool {
            var letters: Set<String> = []
            for token in items where !token.isProtected {
                if CleanVerbatim.letterTalk.contains(token.word) { return true }
                if token.isConsonant { letters.insert(token.word) }
            }
            return letters.count > 1
        }

        /// A sentence starts at `index`, or a word before it opens a clause:
        /// not the "but" of "not td but th".
        private func clauseOpens(at index: Int) -> Bool {
            opensSentence(at: index)
                || (["", ","].contains(items[index - 1].punctuation)
                    && CleanVerbatim.clauseLeads.contains(items[index - 1].word)
                    && !(items[index - 1].word == "but" && index >= 3 && items[index - 3].word == "not"))
        }

        /// Whether "you" or "it" at `index` does something and has nothing done
        /// to it: a clause opens, or a comma or a joining word stands before it.
        private func isASubject(at index: Int) -> Bool {
            if clauseOpens(at: index) { return true }
            let before = items[index - 1]
            return before.punctuation == ","
                || (before.punctuation.isEmpty && CleanVerbatim.subjectLeads.contains(before.word))
        }

        /// Where a run of bare hesitations starting at `index` ends, when it
        /// has "uh" three times, or twice inside a phrase: "uh uh" that stands
        /// for itself can be "no".
        private func longHesitationEnd(at index: Int) -> Int? {
            guard index == 0 || !(["nuh", "goes"].contains(items[index - 1].word)
                || CleanVerbatim.speechVerbs.contains(items[index - 1].word))
            else { return nil }
            var end = index - 1, said = 0, meetsUhHuh = false
            while end + 1 < items.count, !isKept(items[end + 1]),
                  CleanVerbatim.hesitationSounds.contains(items[end + 1].word) {
                // The last one can be half of "uh huh".
                if items[end + 1].punctuation.isEmpty, let next = word(at: end + 2),
                   CleanVerbatim.interjectionTails.contains(next) {
                    meetsUhHuh = true
                    break
                }
                end += 1
                if items[end].word == "uh" { said += 1 }
                if !items[end].punctuation.isEmpty { break }
            }
            // Not letters somewhere in the take: who stutters says those as well.
            guard end >= index, !namesASound(at: index, through: end) else { return nil }
            if said >= 3 { return end }
            // "Uh uh, don't merge that."
            let standsApart = meetsUhHuh || opensSentence(at: index) || items[index - 1].endsWithComma
                || CleanVerbatim.hesitationSounds.contains(items[index - 1].word) || endsSentence(at: end)
            return said == 2 && !standsApart ? end : nil
        }

        /// The hesitations from `start` to `end` are spoken of, not made: "the
        /// word uh uh", "it sounds like uh uh uh", "uh uh means no".
        private func namesASound(at start: Int, through end: Int) -> Bool {
            if items[end].punctuation.isEmpty, let next = word(at: end + 1), ["means", "meant"].contains(next) { return true }
            guard start > 0, items[start - 1].punctuation.isEmpty else { return false }
            let before = items[start - 1].word
            if CleanVerbatim.soundTalk.contains(before) { return true }
            return start > 1 && items[start - 2].punctuation.isEmpty && ["is", "was", "like", "of", "as"].contains(before)
                && CleanVerbatim.soundTalk.contains(items[start - 2].word)
        }

        /// A capitalized word just before, in the middle of a sentence: a German
        /// noun with its separable verb ("Stell die Config um"), or a name.
        private func followsAName(_ index: Int) -> Bool {
            index > 0 && !opensSentence(at: index) && items[index - 1].startsUppercase
                && !items[index - 1].isFirstPerson && !opensSentence(at: index - 1)
        }

        /// Whether the comma before the hesitation at `index` is grammar, so it
        /// stays. A hesitation's commas are its pause and go with it, unless the
        /// one before closes something a careful writer would close with a
        /// comma: an opening word or clause, an introductory word, a clause that
        /// follows, a name, a list.
        private func commaBeforeIsGrammar(at index: Int) -> Bool {
            let previous = items[index - 1]
            let previousWord = previous.word
            // Russian sets every introductory word off, the comma before it
            // included: "Мы, эм, честно говоря, не ожидали".
            if let end = russianIntro(at: index + 1), items[end].endsWithComma { return true }
            if CleanVerbatim.pauseCommaWords.contains(previousWord) { return false }
            guard items.indices.contains(index + 1) else { return false }
            let next = items[index + 1]
            let nextWord = next.word
            // "Thanks, um, for" is one phrase; a title keeps its name ("Mr. Henderson").
            if (CleanVerbatim.thankingWords.contains(previousWord) && CleanVerbatim.thankingObjects.contains(nextWord))
                || previous.isTitleBeforeComma {
                return false
            }
            // English writes a comma after "e.g." and "i.e."; after any other
            // abbreviation's full stop the comma is the pause: "т. е., э, не".
            if ["e.g", "i.e"].contains(previousWord) { return true }
            if previous.text.hasSuffix(".,") { return false }
            // Russian "и"/"или" joining a last item takes no comma: "фронтендер и тестировщик".
            if ["и", "или"].contains(nextWord), !CleanVerbatim.subjectWords.contains(word(at: index + 2) ?? "") {
                return false
            }
            // The same word on both sides keeps its comma rather than glue "it
            // it". An appositive restates the noun: "the old flag, er, the one".
            if nextWord == previousWord || CleanVerbatim.introWords.contains(previousWord)
                || introPhraseEnds(at: index - 1)
                || CleanVerbatim.clauseWords.contains(nextWord)
                || (nextWord == "the" && ["one", "ones"].contains(word(at: index + 2) ?? "")) {
                return true
            }
            // "не знаю, ээ, может быть завтра".
            if russianIntro(at: index + 1) != nil || closesARelativeClause(at: index) { return true }
            // "and I", "и они", "and Sam is": a new clause. The last item of a
            // list of three keeps its comma too: "the flights, uh, and the car".
            if CleanVerbatim.andWords.contains(nextWord),
               andOpensAClause(at: index + 1) || afterAListComma(at: index) {
                return true
            }
            // A name that closes the phrase: "Thanks again, um, Jordan,", or
            // opens a clause: "the vendor call, uh, Hannah is out". German
            // capitalizes every noun, so not there ("Es geht um, äh, Geld.").
            if next.startsUppercase, !next.isFirstPerson,
               !next.punctuation.isEmpty || verbFollows(at: index + 2), !umIsAWord {
                return true
            }
            // A list: "eggs, milk, uh, butter", "10, um, 30", "chips, um, soda,".
            // An opening word before is no list item ("Okay, this, uh,"), unless
            // a greeting names someone ("Привет, ребята, э,").
            if index >= 2, items[index - 2].endsWithComma,
               !opensSentence(at: index - 2) || CleanVerbatim.greetings.contains(items[index - 2].word) {
                return true
            }
            // A name set off by commas: "Thanks, John, um, see you". Not a
            // subject before its verb: "Ну, Sentry, э, упал".
            if index >= 2, previous.startsUppercase, !previous.isFirstPerson, !opensSentence(at: index - 1),
               items[index - 2].endsWithComma, !verbFollows(at: index + 1), !umIsAWord {
                return true
            }
            // Items that repeat their first word: "от Лены, от Тимура, э, от Вадима".
            if index >= 4, items[index - 2].punctuation.isEmpty, items[index - 2].word == nextWord,
               items[index - 3].endsWithComma, items[index - 4].word == nextWord {
                return true
            }
            if previous.hasDigit, next.hasDigit { return true }
            // A subject before its verb is no list item: "Марина, ээ, сказала".
            // A greeting keeps its comma: "Привет, ээ, хотел".
            if opensSentence(at: index - 1), !CleanVerbatim.greetings.contains(previousWord),
               verbFollows(at: index + 1) {
                return false
            }
            if continuesAList(at: index) { return true }
            return openingComma(at: index)
        }

        /// A clause starts right after the hesitation: "but", "I'll", "and I".
        private func opensAClause(at index: Int) -> Bool {
            let next = word(at: index + 1) ?? ""
            return CleanVerbatim.clauseWords.contains(next)
                || (CleanVerbatim.andWords.contains(next) && andOpensAClause(at: index + 1))
        }

        /// The "and" at `index` opens a clause: a new subject ("and I", "и
        /// они", "and Sam is"), or a noun phrase with its verb ("and the docs
        /// are live", not "and the tire pressure").
        private func andOpensAClause(at index: Int) -> Bool {
            guard items.indices.contains(index + 1) else { return false }
            let subject = items[index + 1]
            guard CleanVerbatim.subjectWords.contains(subject.word) else {
                return subject.startsUppercase && !subject.isFirstPerson && verbFollows(at: index + 2)
            }
            guard CleanVerbatim.nounPhraseOpeners.contains(subject.word) else { return true }
            var at = index + 1
            while at < items.count, at <= index + 4, items[at].punctuation.isEmpty {
                at += 1
                if CleanVerbatim.clauseVerbs.contains(word(at: at) ?? "") { return true }
            }
            return false
        }

        /// An earlier comma in this sentence sets off a list item, so the
        /// comma before the hesitation at `index` is the list's.
        private func afterAListComma(at index: Int) -> Bool {
            var at = index - 1
            while at > 0, !endsSentence(at: at - 1) {
                at -= 1
                if items[at].endsWithComma { return !opensSentence(at: at) && index - 1 - at <= 3 }
            }
            return false
        }

        /// An introductory phrase of two or three words ends at `end`: "в
        /// общем", "of course".
        private func introPhraseEnds(at end: Int) -> Bool {
            (2...3).contains { length in
                guard end + 1 >= length else { return false }
                let words = items[(end + 1 - length)...end]
                return !words.dropLast().contains(where: { !$0.punctuation.isEmpty })
                    && CleanVerbatim.introPhrases.contains(words.map(\.word).joined(separator: " "))
            }
        }

        /// Where a Russian introductory word or phrase starting at `start`
        /// ends: "кстати", "честно говоря".
        private func russianIntro(at start: Int) -> Int? {
            guard let first = word(at: start), first.contains(where: { ("а"..."я").contains($0) }) else { return nil }
            for length in stride(from: 3, through: 2, by: -1) where start + length <= items.count {
                let words = items[start..<(start + length)]
                if !words.dropLast().contains(where: { !$0.punctuation.isEmpty }),
                   CleanVerbatim.introPhrases.contains(words.map(\.word).joined(separator: " ")) {
                    return start + length - 1
                }
            }
            return CleanVerbatim.introWords.contains(first) ? start : nil
        }

        /// The comma before the hesitation at `index` closes a relative clause
        /// the sentence opened with a comma: "Переводчик, которого нам
        /// посоветовали в Ташкенте, ээ, берёт".
        private func closesARelativeClause(at index: Int) -> Bool {
            var at = index - 1
            while at > 0, !endsSentence(at: at - 1) {
                at -= 1
                if items[at].endsWithComma {
                    let opener = items[at + 1].word
                    return index - 1 - at >= 3 && (opener.hasPrefix("котор") || ["which", "who"].contains(opener))
                }
            }
            return false
        }

        /// The word at `index` is a verb that follows its subject: "is",
        /// "сделал".
        private func verbFollows(at index: Int) -> Bool {
            guard let word = word(at: index) else { return false }
            return CleanVerbatim.subjectVerbs.contains(word) || CleanVerbatim.isRussianPastTense(word)
        }

        /// One or two words after the hesitation, three after "a" or "the",
        /// then a comma or "and": the next item of a list, written the same
        /// way as the one before it (both bare, or both after "the").
        private func continuesAList(at index: Int) -> Bool {
            let determined = { (token: Token) in CleanVerbatim.subjectDeterminers.contains(token.word) }
            let continues = (1...3).contains { length in
                let last = index + length
                guard last < items.count, length < 3 || determined(items[index + 1]),
                      !items[(index + 1)..<last].contains(where: { !$0.punctuation.isEmpty })
                else { return false }
                return items[last].endsWithComma || CleanVerbatim.andWords.contains(word(at: last + 1) ?? "")
            }
            guard continues, !CleanVerbatim.objectPronouns.contains(items[index - 1].word),
                  !CleanVerbatim.isRussianInfinitive(items[index - 1].word)
            else { return false }
            let previousDetermined = index >= 2 && items[index - 2].punctuation.isEmpty && determined(items[index - 2])
            return previousDetermined == determined(items[index + 1])
        }

        /// The comma closes the opening of the sentence: a single word
        /// ("Okay,", "Sarah,", "Кстати,"), a greeting ("Hi team,"), or a leading
        /// clause or phrase ("If the linter complains,", "In the meantime,").
        private func openingComma(at index: Int) -> Bool {
            let end = index - 1
            var start = end
            while start > 0, !endsSentence(at: start - 1) { start -= 1 }
            let bare = { (from: Int) in !self.items[from..<end].contains(where: { !$0.punctuation.isEmpty }) }
            // A leading phrase after an opening word: "Claude, before you
            // change anything, uh,".
            if start < end, items[start].endsWithComma, bare(start + 1) {
                return start + 1 < end && CleanVerbatim.leadingPhraseWords.contains(items[start + 1].word)
            }
            guard bare(start) else { return false }
            let first = items[start].word
            if start == end {
                // A subject before its verb is no vocative: "Sentry, uh, is
                // down", "Дима, э, сделал". A greeting always is: "Привет,
                // хотел". A first-person verb takes its object: "Высылаю, э,
                // акт", unless it introduces a thought: "Думаю, э, это".
                let acts = first.hasSuffix("ю") && first.count >= 4
                    && first.allSatisfy({ ("а"..."я").contains($0) || $0 == "ё" })
                    && !CleanVerbatim.thinkingVerbs.contains(first)
                // A subject is no vocative either: "Это, типа, медленно".
                return CleanVerbatim.greetings.contains(first)
                    || !CleanVerbatim.isRussianInfinitive(first) && !acts && !verbFollows(at: index + 1)
                        && !CleanVerbatim.subjectWords.contains(first)
            }
            return (CleanVerbatim.greetings.contains(first) && end - start < 4)
                || CleanVerbatim.leadingPhraseWords.contains(first)
        }

        /// How many words before the hesitation at `index` are said again
        /// right after it — a restart: "It's a, uh, a leak", "Can you, um, can you".
        private func restartLength(around index: Int) -> Int? {
            guard index > 0, !endsSentence(at: index) else { return nil }
            return repeatedLength(endingAt: index - 1, againAt: index + 1, acrossHesitation: true)
                ?? revisedLength(around: index)
        }

        /// How many words before the hesitation at `index` start a phrase that
        /// stops on a word that cannot end it and is begun again with another
        /// ending: "with the, um, with Kowalski's", "It's a, uh, it's an". One
        /// that stops on a conjunction or preposition is begun again only from
        /// a sentence's start or a comma ("I think that, um, I think we"), not
        /// "shipped it and, um, it works".
        private func revisedLength(around index: Int) -> Int? {
            for length in stride(from: 3, through: 2, by: -1) {
                guard index >= length, index + length < items.count else { continue }
                let before = items[(index - length)..<index]
                let again = items[(index + 1)..<(index + length)]
                let last = items[index - 1]
                let lastWord = last.word
                guard CleanVerbatim.pauseCommaWords.contains(lastWord) || CleanVerbatim.unfinishedWords.contains(lastWord),
                      !CleanVerbatim.joiningWords.contains(lastWord) || opensSentence(at: index - length)
                        || items[index - length - 1].endsWithComma,
                      !last.startsUppercase,
                      last.punctuation.isEmpty || last.punctuation == ",",
                      !before.dropLast().contains(where: { !$0.punctuation.isEmpty }),
                      !before.contains(where: isKept), !again.contains(where: isKept),
                      zip(again, before).allSatisfy({ $0.punctuation.isEmpty && $0.word == $1.word })
                else { continue }
                return length
            }
            return nil
        }

        /// How many words ending at `beforeEnd` are said again starting at
        /// `afterStart`: a restart when the first copy opens the sentence or
        /// stops on a word that cannot end a phrase ("It's a, a leak", "Can
        /// you, can you"), never a clause boundary ("Try it, it works"). Across
        /// a hesitation any other phrase is a restart too when the second copy
        /// runs on, unless it is said for weight or could open the next clause
        /// ("the ERP, uh, the ERP migration", "отправил, ммм, отправил договор").
        private func repeatedLength(endingAt beforeEnd: Int, againAt afterStart: Int, acrossHesitation: Bool) -> Int? {
            for length in stride(from: 4, through: 1, by: -1) {
                guard beforeEnd + 1 >= length, afterStart + length <= items.count else { continue }
                let beforeStart = beforeEnd + 1 - length
                let before = items[beforeStart...beforeEnd]
                let after = items[afterStart..<(afterStart + length)]
                let last = items[beforeEnd]
                let lastWord = last.word
                // Capitalized inside a sentence it is a name: "Ask Uma, uh, Uma knows".
                let named = last.startsUppercase && !last.isFirstPerson && !opensSentence(at: beforeEnd)
                let unfinished = !named
                    && (CleanVerbatim.pauseCommaWords.contains(lastWord) || CleanVerbatim.unfinishedWords.contains(lastWord))
                let firstWord = items[beforeStart].word
                // A verb right after the second copy makes it a new subject:
                // "milk, uh, milk is", "бюджет, э, бюджет утвердили".
                let verbAt = { (at: Int) -> Bool in
                    guard let word = self.word(at: at) else { return false }
                    return CleanVerbatim.clauseVerbs.contains(word) || CleanVerbatim.subjectVerbs.contains(word)
                        || CleanVerbatim.isRussianPastTense(word)
                }
                let next = afterStart + length
                let subject = verbAt(next)
                    || (items.indices.contains(next) && items[next].punctuation.isEmpty && verbAt(next + 1))
                let restarts = acrossHesitation
                    && after.last!.punctuation.isEmpty
                    && next < items.count
                    && !subject
                    && !items[beforeStart].startsUppercase
                    && !CleanVerbatim.subjectWords.contains(firstWord)
                    && !CleanVerbatim.objectPronouns.contains(firstWord)
                    && !CleanVerbatim.weightWords.contains(lastWord)
                    && (length > 1 || !before.contains(where: \.hasDigit))
                guard opensSentence(at: beforeStart) || unfinished || restarts,
                      !before.contains(where: isKept), !after.contains(where: isKept),
                      !before.dropLast().contains(where: { !$0.punctuation.isEmpty }),
                      before.last.map({ $0.punctuation.isEmpty || $0.punctuation == "," }) ?? false,
                      !after.dropLast().contains(where: { !$0.punctuation.isEmpty }),
                      // "a, um, an": the article said again for the next sound.
                      zip(before, after).allSatisfy({
                          $0.word == $1.word || (["a", "an"].contains($0.word) && ["a", "an"].contains($1.word))
                      })
                else { continue }
                return length
            }
            return nil
        }

        /// A hesitation, as far as a correction is concerned: any filler word,
        /// guarded or not, because it can only stand between words here.
        func isAnyFillerWord(at index: Int) -> Bool {
            let token = items[index]
            guard !isKept(token) else { return false }
            return CleanVerbatim.fillers.contains(token.word)
                || CleanVerbatim.hmFillers.contains(token.word)
                || CleanVerbatim.guardedFillers.contains(token.word)
        }

        // MARK: Pass 1: corrections

        /// The first correction goes first, then the first one in what is left. A
        /// removal changes nothing in the sentences before it, so the search goes
        /// on where it was, and only the sentences read so far are held together:
        /// a take of a thousand corrections would be moved a thousand times.
        /// `report` hears which tokens each of them removes.
        mutating func removeCorrections(report: ([Int]) -> Void = { _ in }) -> Bool {
            var rest = items[...]
            items = []
            var sentences: [ClosedRange<Int>] = []
            var changed = false
            while true {
                let start = sentences.last.map { $0.upperBound + 1 } ?? 0
                var end = start
                while true {
                    // The word behind a title tells whether a sentence ends there.
                    let missing = max(0, end + 2 - items.count)
                    items += rest.prefix(missing)
                    rest = rest.dropFirst(missing)
                    if end + 1 >= items.count || endsSentence(at: end) { break }
                    end += 1
                }
                guard end < items.count else { return changed }
                sentences.append(start...end)
                guard let gone = takeBack(in: &sentences, report: report) else { continue }
                discard(gone)
                changed = true
                // Another word stands behind it now: "Mr." may go on.
                if let last = sentences.last, items[last.upperBound].isTitle { sentences.removeLast() }
            }
        }

        /// Follow the corrections in the last of `sentences`, one after the other,
        /// and say which tokens are gone then. They still stand there: a sentence
        /// of a thousand corrections would be moved a thousand times as well.
        private mutating func takeBack(
            in sentences: inout [ClosedRange<Int>], report: ([Int]) -> Void
        ) -> ClosedRange<Int>? {
            guard let sentence = sentences.last else { return nil }
            var start = sentence.lowerBound
            let end = sentence.upperBound
            let words = sentence.filter { !isAnyFillerWord(at: $0) }
            let spoken = words.map { items[$0].isProtected ? items[$0].text : items[$0].word }

            // The commands with an end or a pause behind them, by their first word.
            // Each acts where it opens the sentence, and those `inside` anywhere.
            var opening = [Int?](repeating: nil, count: spoken.count + 1)
            var inside = [ArraySlice<Int>](repeating: [], count: CleanVerbatim.corrections.count)
            for (kind, command) in CleanVerbatim.corrections.enumerated() where spoken.count >= command.count {
                for at in 0...(spoken.count - command.count)
                where spoken[at..<(at + command.count)].elementsEqual(command) {
                    let last = at + command.count - 1
                    // A question is not a command: "Scratch that? Or fix it?"
                    guard !items[words[last]].endsWithQuestion,
                          last + 1 == spoken.count || commaAfter(words[last], to: end) else { continue }
                    opening[at] = kind
                    // Quoted after a speech verb: "If I say, scratch that, …"
                    if at > 0, !CleanVerbatim.speechVerbs.contains(items[words[at - 1]].word),
                       commaBefore(words[at], from: start) {
                        inside[kind].append(at)
                    }
                }
            }
            guard opening.contains(where: { $0 != nil }) else { return nil }

            sentences.removeLast()
            var previous = previousSentence(in: sentences)
            var gone: ClosedRange<Int>?
            var next = 0
            while true {
                let afterQuestion = previous.map { items[sentences[$0].upperBound].endsWithQuestion } ?? false
                let open = spoken[next...].firstIndex {
                    !CleanVerbatim.correctionLeadIns.contains($0) || ($0 == "no" || $0 == "нет") && afterQuestion
                } ?? spoken.count
                for kind in inside.indices { inside[kind] = inside[kind].drop { $0 < next } }
                // The first kind that acts, and its first place.
                let acting = inside.indices.first { !inside[$0].isEmpty || opening[open] == $0 }
                guard let kind = acting else { break }
                let at = min(inside[kind].first ?? open, opening[open] == kind ? open : .max)

                // Where it opens the sentence it takes the one before as well.
                // Sentences of nothing but hesitation go with it.
                let from = at == open && !sentences.isEmpty ? sentences[previous ?? 0].lowerBound : start
                next = at + CleanVerbatim.corrections[kind].count
                let closes = next == spoken.count
                let to = closes ? end : words[next - 1]
                let left = min(gone?.lowerBound ?? start, from)
                report((items[from..<max(from, gone?.lowerBound ?? start)] + items[start...to]).map(\.place))
                let opener = !items[from].startsLowercase
                let leading = items[from].separator
                gone = left...to
                start = to + 1
                if at == open {
                    while let last = sentences.last, last.lowerBound >= from { sentences.removeLast() }
                    previous = previousSentence(in: sentences)
                }
                guard start < items.count else { break }
                // The text's leading whitespace stays where it was, and a line
                // break in front of the removed piece survives it.
                if left == 0 || leading.contains(where: \.isNewline)
                    && !items[start].separator.contains(where: \.isNewline) {
                    items[start].separator = leading
                }
                // What is left opens the sentence when the removed piece did
                // ("vs. coffee, scratch that, water" did not).
                if opener, !items[start].isProtected { capitalizeFirstLetter(at: start) }
                // With other words beside it "Mr." can end a sentence, and with a
                // capital a hesitation can be a word. Then it is read again.
                if closes || isAnyFillerWord(at: start) == (words[next] == start) || !endsTheSame(without: left...to) {
                    break
                }
            }
            if gone == nil { sentences.append(sentence) }
            return gone
        }

        /// Whether the sentences around `gone` end where they do now once it is
        /// gone. Only the words next to one another count for that.
        private func endsTheSame(without gone: ClosedRange<Int>) -> Bool {
            let before = items[max(0, gone.lowerBound - 3)..<gone.lowerBound]
            let behind = items[(gone.upperBound + 1)..<min(items.count, gone.upperBound + 4)]
            var near = self
            near.items = Array(before + behind)
            return (before.isEmpty || near.endsSentence(at: before.count - 1) == endsSentence(at: gone.lowerBound - 1))
                && behind.indices.prefix(2).allSatisfy {
                    near.endsSentence(at: before.count + $0 - behind.startIndex) == endsSentence(at: $0)
                }
        }

        /// The last of `sentences` that is more than hesitation.
        private func previousSentence(in sentences: [ClosedRange<Int>]) -> Int? {
            sentences.lastIndex { !$0.allSatisfy(isAnyFillerWord) }
        }

        /// A comma closes the word before `index`, perhaps behind bare
        /// hesitations: "Friday, uh scratch that".
        private func commaBefore(_ index: Int, from start: Int) -> Bool {
            var before = index - 1
            while before > start, !items[before].endsWithComma, isAnyFillerWord(at: before) { before -= 1 }
            return items[before].endsWithComma
        }

        /// A comma closes the word at `index`, or a bare hesitation right
        /// after it: "scratch that uh, on Monday".
        private func commaAfter(_ index: Int, to end: Int) -> Bool {
            var after = index
            while !items[after].endsWithComma, after < end, isAnyFillerWord(at: after + 1) { after += 1 }
            return items[after].endsWithComma
        }

        // MARK: Pass 2: fillers

        mutating func removeFillers() -> Bool {
            let umIsAWord = umIsAWord
            let readsAsEnglish = readsAsEnglish
            let pausesAreMeant = !readsAsEnglish || umIsAWord
            var changed = false
            var index = 0
            while index < items.count {
                if !pausesAreMeant, let end = longHesitationEnd(at: index) {
                    let startsSentence = opensSentence(at: index) && !items[index].startsLowercase
                    remove(index...(end - 1))
                    index = removeHesitation(at: index, startsSentence: startsSentence)
                    changed = true
                    continue
                }
                guard isFiller(at: index, umIsAWord: umIsAWord, readsAsEnglish: readsAsEnglish) else {
                    index += 1
                    continue
                }
                index = removeHesitation(at: index, startsSentence: opensSentence(at: index) && !items[index].startsLowercase)
                changed = true
            }
            return changed
        }

        /// Remove the hesitation at `index` and the pause it leaves: a restart
        /// around it keeps one copy, the commas that were its pause go with
        /// it, and a sentence end it carried moves to the word before. What
        /// follows opens the sentence when `startsSentence`. Returns where to
        /// look next.
        private mutating func removeHesitation(at index: Int, startsSentence: Bool) -> Int {
            if let length = restartLength(around: index) {
                // Keep the second copy; it opens the sentence if the first did.
                let opener = opensSentence(at: index - length) && !items[index - length].startsLowercase
                remove((index - length)...index)
                let next = index - length
                if opener, next < items.count, !items[next].isProtected { capitalizeFirstLetter(at: next) }
                return next
            }
            let filler = items[index]
            let terminal = String(filler.punctuation.filter { CleanVerbatim.sentenceEnding.contains($0) })
            let opens = opensSentence(at: index)
            let isLast = index == items.count - 1

            var removal = index...index
            if index > 0, !items[index - 1].isProtected {
                let previous = index - 1
                if !terminal.isEmpty {
                    stripClosingPauses(at: previous)
                    // "9 a.m., um?" keeps its question mark.
                    let asks = terminal.contains { $0 == "?" || $0 == "!" }
                    if !items[previous].endsWithSentencePunctuation || (asks && !opens && !items[previous].endsAsking) {
                        updateText(at: previous) { $0 += terminal }
                    }
                } else if items[previous].endsWithComma,
                          isLast || (filler.endsWithComma && !commaBeforeIsGrammar(at: index)) {
                    // The commas around a hesitation are its pause.
                    updateText(at: previous) { $0.removeLast() }
                    if items[previous].text.isEmpty { removal = previous...index }
                } else if items[previous].punctuation.isEmpty, filler.endsWithComma, !isLast,
                          opensAClause(at: index), commaBeforeIsGrammar(at: index) {
                    // "Thank you um, I'll": the comma belongs to the clause.
                    updateText(at: previous) { $0 += "," }
                }
            } else if index > 0, !terminal.isEmpty, !endsSentence(at: index - 1) {
                items.insert(Token(separator: "", text: terminal, isProtected: false), at: index)
                removal = (index + 1)...(index + 1)
            }

            remove(removal)
            let next = removal.lowerBound
            if startsSentence, next < items.count, !items[next].isProtected {
                capitalizeFirstLetter(at: next)
            }
            return next
        }

        // MARK: Pass 2b: hedges

        /// Remove every hedge the speaker did not mean. A hedge of two words
        /// goes as one hesitation: its first word first, then the last with
        /// the pause around it.
        mutating func removeHedges() -> Bool {
            var changed = false
            var index = 0
            while index < items.count {
                guard let length = hedgeLength(at: index) else {
                    index += 1
                    continue
                }
                let startsSentence = opensSentence(at: index) && !items[index].startsLowercase
                if length > 1 { remove(index...(index + length - 2)) }
                index = removeHesitation(at: index, startsSentence: startsSentence)
                changed = true
            }
            return changed
        }

        /// How many tokens the hedge starting at `index` spans, when it is
        /// one here. "OK" is no acronym in "OK, so".
        private func hedgeLength(at index: Int) -> Int? {
            let words = { (token: Token) in
                !token.isProtected && !protectedWords.contains(token.word) && (!token.isShouting || token.word == "ok")
            }
            for hedge in CleanVerbatim.hedgesByFirstWord[items[index].word] ?? [] {
                let last = index + hedge.count - 1
                guard last < items.count else { continue }
                let tokens = items[index...last]
                guard tokens.allSatisfy(words), tokens.map(\.word) == hedge,
                      // A comma may close "Okay," inside "Okay, so"; nothing else inside a hedge.
                      tokens.dropLast().allSatisfy({ $0.punctuation.isEmpty || (hedge[0].hasPrefix("ok") && $0.punctuation == ",") })
                else { continue }
                if isHedge(hedge.joined(separator: " "), from: index, to: last) { return hedge.count }
            }
            return nil
        }

        /// Whether the words from `start` to `end` are said as a hedge here.
        private func isHedge(_ hedge: String, from start: Int, to end: Int) -> Bool {
            let closing = items[end].punctuation
            let after = word(at: end + 1)
            let runsOn = after != nil && closing.isEmpty
            let commaAfter = closing == "," && after != nil
            let opens = opensSentence(at: start)
            let afterComma = start > 0 && items[start - 1].endsWithComma && !items[start - 1].isProtected
            // Words left in the sentence after the hedge (only checked up to 4).
            var rest = 0
            if end + 1 < items.count, !endsSentence(at: end) {
                var at = end + 1
                while at < items.count, rest < 4 {
                    rest += 1
                    if endsSentence(at: at) { break }
                    at += 1
                }
            }
            switch hedge {
            case "so":
                // "So, I need you to"; bare only opening the take: "So I need you to".
                return opens && CleanVerbatim.soFollowers.contains(after ?? "") && rest >= 3
                    && (commaAfter || (start == 0 && runsOn))
            case "okay so", "ok so":
                return opens && CleanVerbatim.okayFollowers.contains(after ?? "") && rest >= 3 && (commaAfter || runsOn)
            case "oh", "ну":
                // "Oh, and", "Мы, ну, поедем"; never "Oh, no", "Ну, конечно".
                // Bare, as it mostly comes: "Ну вот я нашёл", "там ну соседи шумят".
                if hedge == "ну", runsOn, rest >= 2, let after {
                    return !CleanVerbatim.nuMeantAfter.contains(word(at: start - 1) ?? "")
                        && !CleanVerbatim.nuMeantBefore.contains(after)
                        && !(after == "и" && CleanVerbatim.nuAndMeantBefore.contains(word(at: end + 2) ?? ""))
                }
                guard commaAfter, !CleanVerbatim.interjectionPhrases.contains(after ?? "") else { return false }
                return (opens && rest >= 1) || (hedge == "ну" && afterComma)
            case "вот" where runsOn && start > 0 && items[start - 1].punctuation.isEmpty:
                return rest >= 1
                    && CleanVerbatim.votOnlyFillsAfter.contains(items[start - 1].word)
                    && !CleanVerbatim.votMeantBefore.contains(after ?? "")
            case "там":
                return afterComma && commaAfter && !CleanVerbatim.thereBefore.contains(after ?? "")
            case "да":
                // "Такое убеждение, да, у них" asks nobody. "Да, приходи" and "Я
                // бы, но, да, конечно" answer, "Идём, да, Маша?" asks.
                return afterComma && commaAfter
                    && !CleanVerbatim.daAnswersBeside.contains(items[start - 1].word)
                    && !CleanVerbatim.daAnswersBeside.contains(after ?? "")
                    && rest >= 2 && start >= 3
                    && !((start - 2)...start).contains(where: opensSentence(at:))
            case "okay", "ok":
                return opens && commaAfter && rest >= 3 && CleanVerbatim.okayFollowers.contains(after ?? "")
            case "i mean":
                // Before a correction it is meant: "Tuesday, I mean Wednesday",
                // "…on Tuesday. I mean, Wednesday." Before a clause it is not:
                // "I like it, I mean, we'd need legal", "I mean we could".
                let clause = CleanVerbatim.clauseSubjects.contains(after ?? "")
                if !commaAfter {
                    return start == 0 && runsOn && rest >= 4 && CleanVerbatim.iMeanFollowers.contains(after ?? "")
                }
                return (opens && rest >= 4)
                    || (afterComma && (clause || CleanVerbatim.pauseCommaWords.contains(items[start - 1].word)
                        || CleanVerbatim.introWords.contains(items[start - 1].word)))
            case "like":
                let next = end + 1 < items.count ? items[end + 1] : nil
                func amount(_ word: String) -> Bool {
                    let word = word.split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? word
                    return CleanVerbatim.numberWords.contains(word) || CleanVerbatim.likeAmounts.contains(word)
                }
                let number = next.map { $0.hasDigit || amount($0.word) } ?? false
                    || (["a", "an"].contains(after ?? "") && amount(word(at: end + 2) ?? ""))
                // "about" before a number: "like, 10 minutes".
                if commaAfter, (opens && rest >= 1) || afterComma { return !number }
                if !number, start > 0, items[start - 1].punctuation.isEmpty, runsOn || commaAfter,
                   readsAsEnglish || CleanVerbatim.likeEnglishBefore.contains(items[start - 1].word),
                   likeOnlyFills(after: items[start - 1].word, at: end) {
                    return true
                }
                // Between a verb "to be" and an intensifier: "was like really slow".
                return start > 0 && items[start - 1].punctuation.isEmpty && runsOn
                    && CleanVerbatim.beVerbs.contains(items[start - 1].word)
                    && CleanVerbatim.intensifiers.contains(after ?? "")
                    && next.map(\.punctuation.isEmpty) ?? false && end + 2 < items.count
            // "and I you know I think": the word around it is one said twice.
            case "you know" where runsOn && start > 0 && items[start - 1].punctuation.isEmpty
                && items[start - 1].word == (after ?? "") && CleanVerbatim.keptAround.contains(after ?? ""):
                return true
            default:
                guard commaAfter else { return false }
                return (CleanVerbatim.openingHedges.contains(hedge) && opens && rest >= 1)
                    || (CleanVerbatim.commaHedges.contains(hedge) && afterComma)
            }
        }

        /// Whether a "like" with no comma before it is only a filler, told by
        /// its neighbours. Chosen on 574 real ones from meetings, held on 720
        /// of other people: a filler stands between a word that needs
        /// something after it ("have", "or", "for") and that something. What
        /// is compared or liked stays: "looks like rain", "or like this one",
        /// "so like I said".
        private func likeOnlyFills(after previous: String, at end: Int) -> Bool {
            let next = items[end + 1]
            // "so like I said", "but like we've discussed": the next words tell.
            let pointsBack = (2...3).contains { step in
                word(at: end + step).map(CleanVerbatim.likeSaying.contains) ?? false
            }
            guard !next.isProtected, !pointsBack else { return false }
            let after = next.word
            return (CleanVerbatim.likeAfter.contains(previous) && !CleanVerbatim.likeMeantBefore.contains(after))
                || (after == "if" && !CleanVerbatim.likeIfMeantAfter.contains(previous))
                || (CleanVerbatim.likeAfterConjunction.contains(previous) && CleanVerbatim.likeClauses.contains(after)
                    && next.punctuation.isEmpty)
        }

        /// Drop the commas, semicolons and colons that close a word, so a full
        /// stop can take their place.
        private mutating func stripClosingPauses(at index: Int) {
            updateText(at: index) { text in
                while let last = text.last, last == "," || last == ";" || last == ":" {
                    text.removeLast()
                }
            }
        }

        /// Uppercase the first scalar only, as the Rust port does, so a
        /// combining mark is never turned into a letter.
        private mutating func capitalizeFirstLetter(at index: Int) {
            let scalars = items[index].text.unicodeScalars
            guard let first = scalars.first, first.properties.isLowercase else { return }
            let capitalized = String(first).uppercased() + String(String.UnicodeScalarView(scalars.dropFirst()))
            updateText(at: index) { $0 = capitalized }
        }

        // MARK: Pass 4: paragraph commands

        mutating func applyParagraphCommands() -> Bool {
            var changed = false
            var index = 0
            while index < items.count {
                guard let length = paragraphCommandLength(at: index) else {
                    index += 1
                    continue
                }
                let last = index + length - 1
                let hasBefore = index > 0
                let hasAfter = last + 1 < items.count

                if hasBefore, !items[index - 1].isProtected, !endsSentence(at: index - 1) {
                    stripClosingPauses(at: index - 1)
                    updateText(at: index - 1) { $0 += "." }
                }
                remove(index...last)
                if hasBefore, hasAfter {
                    items[index].separator = "\n\n"
                }
                if index < items.count, !items[index].isProtected {
                    capitalizeFirstLetter(at: index)
                }
                changed = true
            }
            return changed
        }

        /// How many tokens a paragraph command starting at `index` spans, when
        /// punctuation sets it apart: "…point. New paragraph. Second…" is a
        /// command, "added a new paragraph about…" is a sentence.
        private func paragraphCommandLength(at index: Int) -> Int? {
            for command in CleanVerbatim.paragraphCommands {
                let last = index + command.count - 1
                guard last < items.count else { continue }
                let tokens = items[index...last]
                guard tokens.allSatisfy({ !$0.isProtected }),
                      tokens.map(\.word) == command,
                      tokens.dropLast().allSatisfy({ $0.punctuation.isEmpty })
                else { continue }
                let apartBefore = index == 0 || !items[index - 1].punctuation.isEmpty
                let apartAfter = last == items.count - 1 || !items[last].punctuation.isEmpty
                if apartBefore, apartAfter { return command.count }
            }
            return nil
        }

        // MARK: Pass 3: stutters

        /// Remove every word that broke off before it was said whole: "s s
        /// small", "th that", "you c you can", "it it's". What follows opens
        /// the sentence when the broken piece did.
        mutating func removeBrokenOff() -> Bool {
            let english = readsAsEnglish && !umIsAWord
            let russian = notRussianTokens == 0
            let lettersAreMeant = english && speaksOfLetters
            var changed = false
            var index = 0
            while index + 1 < items.count {
                guard let length = (english ? brokenOffLength(at: index, lettersAreMeant: lettersAreMeant) : nil)
                    ?? (russian ? russianBrokenOffLength(at: index) : nil)
                else {
                    index += 1
                    continue
                }
                let opener = opensSentence(at: index) && !items[index].startsLowercase
                remove(index...(index + length - 1))
                if opener { capitalizeFirstLetter(at: index) }
                changed = true
            }
            return changed
        }

        /// Where the bare copies of the word at `index` end, when they start
        /// there and run on into another word in the same line.
        private func copiesEnd(from index: Int) -> Int? {
            let word = items[index].word
            // A capital inside a sentence is a letter's name or a name, and
            // what touches a protected span belongs to it: "the `n`th thread".
            guard !isKept(items[index]), index == 0 || !items[index].separator.isEmpty,
                  items[index].startsLowercase || items[index].isFirstPerson || opensSentence(at: index),
                  index == 0 || items[index - 1].word != word || !items[index - 1].punctuation.isEmpty
            else { return nil }
            var end = index
            while runsOn(from: end), items[end + 1].word == word { end += 1 }
            return runsOn(from: end) ? end : nil
        }

        /// The word at `index` has no mark after it, and the next word stands
        /// in the same line, is no name and is not protected.
        private func runsOn(from index: Int) -> Bool {
            guard items[index].punctuation.isEmpty, items.indices.contains(index + 1) else { return false }
            let next = items[index + 1]
            return !isKept(next) && (next.startsLowercase || next.isFirstPerson)
                && !next.separator.isEmpty && !next.separator.contains(where: \.isNewline)
        }

        /// How many tokens at `index` are a word broken off, in English.
        private func brokenOffLength(at index: Int, lettersAreMeant: Bool) -> Int? {
            guard let end = copiesEnd(from: index) else { return nil }
            let copies = end - index + 1
            let word = items[index].word, next = items[end + 1].word
            let whole = CleanVerbatim.stem(next)
            let opens = clauseOpens(at: index)

            // "But it it's", "I I'm". Only "I" can't be what was seen or run
            // before it ("run it it's slow"), so it restarts anywhere.
            if whole == word, whole != next, CleanVerbatim.subjectPronouns.contains(word),
               opens || (word == "i" && restartsAnywhere(at: index)) { return copies }
            guard !lettersAreMeant else { return nil }
            // "in in in all", "if if if we".
            if copies >= 3, CleanVerbatim.thriceWords.contains(word) {
                return CleanVerbatim.countedFollowers.contains(next) ? nil : copies - 1
            }
            // "you c you can", "The d the design".
            if copies == 1, restarts(around: index + 1) { return 2 }
            guard isWhole(at: end + 1, of: word, CleanVerbatim.englishConsonants) else { return nil }
            let previous = index > 0 && items[index - 1].punctuation.isEmpty ? items[index - 1].word : ""
            // "There is a qu question", "what was qu questioned".
            if word == "qu", whole.hasPrefix("question"),
               CleanVerbatim.subjectDeterminers.contains(previous) || CleanVerbatim.beVerbs.contains(previous) {
                return copies
            }
            // "But w we want", "Yeah y you can".
            if CleanVerbatim.letterBeginnings[word]?.contains(whole) ?? false, opens,
               word != "y" || !["so", "but", "because"].contains(previous) {
                return copies
            }
            // "th that was", "pr pr probably", "I know wh what".
            guard CleanVerbatim.brokenBeginnings.contains(word)
                    || (copies >= 2 && CleanVerbatim.isSaidTwice(word)),
                  opens || CleanVerbatim.knowingVerbs.contains(previous)
                    ? CleanVerbatim.clauseStarters.contains(whole) : followsASubject(index)
            else { return nil }
            return copies
        }

        /// "teacher and i i'll": not the numeral of "World War I I'm told about".
        private func restartsAnywhere(at index: Int) -> Bool {
            guard index > 0 else { return true }
            let before = items[index - 1]
            return !followsAName(index) && !before.isSingleLetter && !CleanVerbatim.numbered.contains(before.word)
                && !EnglishPronoun.namingWords.contains(before.word) && !followsARussianNumberedNoun(index)
        }

        /// "Открой раздел I I'll explain": the "I" at `index` is the number of the section.
        private func followsARussianNumberedNoun(_ index: Int) -> Bool {
            index > 0 && items[index - 1].punctuation.isEmpty && LittleWords.isRussianNumberedNoun(items[index - 1].word)
        }

        /// The word at `index` broke off, and the one before it is said again
        /// after it, with the broken word whole behind: "you c you can".
        private func restarts(around index: Int) -> Bool {
            let word = items[index - 1].word, beginning = items[index].word
            return CleanVerbatim.restartWords.contains(word)
                && (CleanVerbatim.brokenBeginnings.contains(beginning)
                    || (beginning.count == 1 && CleanVerbatim.englishConsonants.contains(beginning.first!)
                        && !CleanVerbatim.namedLetters.contains(beginning)))
                && runsOn(from: index) && items[index + 1].word == word && runsOn(from: index + 1)
                && isWhole(at: index + 2, of: beginning, CleanVerbatim.englishConsonants)
                // Any other one can close what is before it: "call it c it
                // compiles", "Next to the d the door opens".
                && (clauseOpens(at: index - 1) || ["we", "they", "he", "she"].contains(word))
        }

        /// The word before `index` is a subject, so a verb follows: "And I th
        /// think", "Then you t t type". Not "the i th", "call it th that".
        private func followsASubject(_ index: Int) -> Bool {
            guard index > 0, items[index - 1].punctuation.isEmpty else { return false }
            let previous = items[index - 1].word, before = index > 1 ? items[index - 2].word : ""
            if previous == "i" { return !["the", "every", "each"].contains(before) }
            return CleanVerbatim.restartPronouns.contains(previous)
                || (["you", "it"].contains(previous)
                    && (clauseOpens(at: index - 1) || CleanVerbatim.subjectLeads.contains(before)))
        }

        /// How many tokens at `index` are a Russian word broken off twice: "п
        /// п потом", "пр пр просто".
        private func russianBrokenOffLength(at index: Int) -> Int? {
            guard let end = copiesEnd(from: index), end > index else { return nil }
            let word = items[index].word
            guard CleanVerbatim.isBeginning(word, CleanVerbatim.russianConsonants),
                  word.count > 1 || CleanVerbatim.russianBeginnings.contains(word),
                  isWhole(at: end + 1, of: word, CleanVerbatim.russianConsonants)
            else { return nil }
            // "две н н", "пять л л", "в п п": letters, a measure, a name.
            guard opensSentence(at: index) || CleanVerbatim.russianLeads.contains(items[index - 1].word),
                  !items.contains(where: { CleanVerbatim.letterWords.contains($0.word) })
            else { return nil }
            return end - index + 1
        }

        /// The word at `index` is `beginning` said whole: longer, in small
        /// letters only, with a vowel.
        private func isWhole(at index: Int, of beginning: String, _ consonants: Set<Character>) -> Bool {
            let word = CleanVerbatim.stem(items[index].word)
            return word.count > beginning.count && word.hasPrefix(beginning)
                && word.unicodeScalars.allSatisfy(CleanVerbatim.isPlainLetter)
                && !word.allSatisfy(consonants.contains)
        }

        /// A repeat across a comma with no hesitation between: "It, it
        /// crashes", "Can we, can we move", "I don't, I don't know", or with no
        /// pause at all: "we need to we need to finish". The second copy runs on
        /// into the sentence ("No, no, no." stays).
        mutating func collapseCommaRestarts() -> Bool {
            var changed = false
            var index = 0
            while index + 1 < items.count {
                let restart: Int?
                if items[index].text == "--" {
                    restart = dashRestartLength(at: index)
                } else if isKept(items[index]) {
                    restart = nil
                } else if items[index].punctuation.isEmpty {
                    restart = bareRestartLength(endingAt: index) ?? begunAgainLength(endingAt: index)
                } else {
                    restart = commaRestartLength(endingAt: index)
                        ?? commaGroupLength(endingAt: index)
                        ?? aroundAPieceLength(at: index)
                }
                guard let length = restart else {
                    index += 1
                    continue
                }
                let start = index + 1 - length
                guard !quotedRestart(from: start, to: index) else {
                    index += 1
                    continue
                }
                let opener = opensSentence(at: start) && !items[start].startsLowercase
                remove(start...index)
                if opener, start < items.count, !items[start].isProtected { capitalizeFirstLetter(at: start) }
                changed = true
                index = start
            }
            return changed
        }

        /// How many words ending at `index`, a comma after them, are said
        /// again right after: "It, it crashes", "Honestly, we, we", "for the,
        /// for the one", "we need to, we need to", "I think we, we should" —
        /// not "you and I, I think", "you and I, and I mean this", nor the
        /// "no" of "Не, не надо".
        private func commaRestartLength(endingAt index: Int) -> Int? {
            guard items[index].endsWithComma,
                  let length = repeatedLength(endingAt: index, againAt: index + 1, acrossHesitation: false),
                  opensSentence(at: index + 1 - length) || items[index - length].endsWithComma
                    || (length >= 2 && CleanVerbatim.commaStutterWords.contains(items[index].word))
                    || (length >= 2 && CleanVerbatim.pauseCommaWords.contains(items[index].word)
                        && !CleanVerbatim.andWords.contains(items[index + 1 - length].word))
                    || (length == 1 && CleanVerbatim.restartPronouns.contains(items[index].word)
                        && !CleanVerbatim.joiningWords.contains(items[index - 1].word)),
                  !(length == 1 && items[index].word == "не"),
                  items[index + length].punctuation.isEmpty,
                  !items[(index + 1)...(index + length)].contains(where: isKept)
            else { return nil }
            return length
        }

        /// The double hyphen at `index`, the recognizer's own mark, shows where
        /// a phrase broke off, when what stands before it stops short and is
        /// said again: "Move the -- move the budget". Counts the dash.
        private func dashRestartLength(at index: Int) -> Int? {
            guard let length = restartLength(around: index) else { return nil }
            let last = items[index - 1].word
            let ok = CleanVerbatim.pauseCommaWords.contains(last)
                || CleanVerbatim.unfinishedWords.contains(last)
                || (length > 1 && opensSentence(at: index - length))
            return ok ? length + 1 : nil
        }

        /// How many words ending at `index`, a comma after them, are said again
        /// and go on, when they are a phrase that stands for itself: "And the
        /// car, the car behind it", or three words and more that stop short, a
        /// comma among them or not: "just, rounded the, just rounded the corner".
        private func commaGroupLength(endingAt index: Int) -> Int? {
            guard items[index].punctuation == "," else { return nil }
            for length in stride(from: 6, through: 2, by: -1) {
                guard index + 1 >= length, index + length + 1 < items.count else { continue }
                let start = index + 1 - length
                let first = items[start...index]
                let second = items[(index + 1)...(index + length)]
                let same = zip(first, second).allSatisfy { a, b in
                    a.word == b.word
                        && b.punctuation.isEmpty
                        && !isKept(a)
                        && !isKept(b)
                        && a.unquoted == a.text[...]
                        && (!b.startsUppercase || b.isFirstPerson)
                }
                guard same,
                      goesOn(from: index + length),
                      items[index + length + 1].word != items[start].word,
                      !first.contains(where: { CleanVerbatim.isANumber($0.word) || $0.hasDigit })
                else { continue }
                let opener = items[start].word
                let last = items[index].word
                let bare = first.dropLast().allSatisfy(\.punctuation.isEmpty)
                let commas = first.dropLast().allSatisfy { $0.punctuation.isEmpty || $0.punctuation == "," }
                // Not what a clause ends with: "When I open the app, the app
                // crashes.", nor poetic repetition after a comma: ", my eyes, my eyes".
                let phrase = (CleanVerbatim.phraseOpeners.contains(opener)
                    || (length >= 3
                        && (CleanVerbatim.plainPrepositions.contains(opener)
                            || CleanVerbatim.russianPrepositions.contains(opener))))
                    && aNewClauseStarts(at: start)
                let stopsShort = (CleanVerbatim.pauseCommaWords.contains(last)
                    || CleanVerbatim.bareUnfinishedWords.contains(last))
                    && !CleanVerbatim.subjectPronouns.contains(last)
                    && !CleanVerbatim.andWords.contains(opener)
                if (bare && phrase) || (length >= 3 && commas && stopsShort) {
                    return length
                }
            }
            return nil
        }

        /// A word, its beginning and the word again: "a minor car, ca, car
        /// crash". Both the first and the piece go. The piece is no word of its
        /// own ("then, the, then").
        private func aroundAPieceLength(at index: Int) -> Int? {
            guard index > 0, index + 2 < items.count, items[index].endsWithComma else { return nil }
            let first = index - 1, piece = index, again = index + 1
            let word = items[again].word
            let start = items[piece].word
            let short = start.unicodeScalars.count
            let same = items[first].word == word
                && ["", ","].contains(items[first].punctuation)
                && goesOn(from: again)
                && word.hasPrefix(start)
                && (2..<word.unicodeScalars.count).contains(short)
                && word.unicodeScalars.allSatisfy(\.properties.isAlphabetic)
                && ![CleanVerbatim.pauseCommaWords, CleanVerbatim.subjectWords, CleanVerbatim.weightWords]
                    .contains(where: { $0.contains(start) })
                && ![first, piece, again].contains(where: { at in
                    isKept(items[at]) || (at > first && items[at].startsUppercase)
                })
            return same ? 2 : nil
        }

        /// How many words ending at `end` are said again right after with no
        /// pause: "we need to we need to finish", "the main thing the main
        /// thing is". Two words or more, no number and no name, the second
        /// copy running on into something new ("again and again and again",
        /// "back to back to back" stay), not opening with "and" ("you and I
        /// and I mean") unless it stops where nothing can ("and a and a white
        /// car"), and the first copy stopping where a phrase cannot end, three
        /// words long, or opening the sentence with a subject or a question:
        /// "Can you can you", "Мы решили мы решили".
        private func bareRestartLength(endingAt end: Int) -> Int? {
            for length in stride(from: 6, through: 2, by: -1) {
                let start = end + 1 - length
                guard start >= 0, end + length + 1 < items.count else { continue }
                let opens = opensSentence(at: start)
                // Repeated entries on separate lines are not a spoken restart.
                if items[(start + 1)...(end + length)].contains(where: { $0.separator.contains(where: \.isNewline) }) {
                    continue
                }
                let first = items[start...end], second = items[(end + 1)...(end + length)]
                let named = { (offset: Int, token: Token) in
                    token.startsUppercase && !token.isFirstPerson && !(offset == 0 && opens)
                }
                guard zip(first, second).allSatisfy({ $0.word == $1.word }),
                      !first.contains(where: { !$0.punctuation.isEmpty }),
                      !second.contains(where: { !$0.punctuation.isEmpty }),
                      !first.contains(where: isKept), !second.contains(where: isKept),
                      // A quote that closes hides the mark inside it.
                      !first.contains(where: { $0.unquoted != $0.text[...] }),
                      !first.contains(where: \.hasDigit),
                      !first.enumerated().contains(where: named),
                      !second.contains(where: { $0.startsUppercase && !$0.isFirstPerson }),
                      // One word four times is weight or grammar: "had had had had".
                      first.contains(where: { $0.word != items[start].word }),
                      !["and", "or", "but", "nor"].contains(items[end].word),
                      items[end + length + 1].word != items[start].word
                else { continue }
                let firstWord = items[start].word
                let last = items[end].word
                // "four one two four one two seven" is read out.
                if first.allSatisfy({ CleanVerbatim.isANumber($0.word) }) { continue }
                let stopsShort = CleanVerbatim.pauseCommaWords.contains(last)
                    || CleanVerbatim.bareUnfinishedWords.contains(last)
                    || (last == "это" && CleanVerbatim.russianPrepositions.contains(firstWord))
                if CleanVerbatim.andWords.contains(firstWord) {
                    // Not "on and on and on we go", "you and I and I mean", "less
                    // and less and less time". Longer ones say who does it: "and
                    // they were going and they were going fast".
                    let ok = (stopsShort
                        && !CleanVerbatim.subjectPronouns.contains(last)
                        && (start == 0 || items[start - 1].word != last))
                        || (length >= 3
                            && items[(start + 1)..<end].contains(where: { CleanVerbatim.subjectWords.contains($0.word) }))
                    if ok { return length }
                    continue
                }
                let ok = stopsShort
                    || CleanVerbatim.unfinishedWords.contains(last)
                    || length >= 3
                    || CleanVerbatim.shortenedSubjects.contains(firstWord)
                    || (((opens && CleanVerbatim.restartOpeners.contains(firstWord))
                        || (aNewClauseStarts(at: start)
                            && !CleanVerbatim.isANumber(last)
                            // "a b a b c"
                            && !items[end].isSingleLetter
                            && (CleanVerbatim.restartPronouns.contains(firstWord)
                                || CleanVerbatim.russianSubjects.contains(firstWord)
                                || CleanVerbatim.phraseOpeners.contains(firstWord))))
                        && !(CleanVerbatim.reportingVerbs.contains(last) && !["i", "я"].contains(firstWord)))
                if ok { return length }
            }
            return nil
        }

        /// A sentence starts at `index`, or a word before it joins a clause on:
        /// what is said there is no object of a verb before it, as in "I opened
        /// the app the app crashed".
        private func aNewClauseStarts(at index: Int) -> Bool {
            opensSentence(at: index) || CleanVerbatim.clauseJoiners.contains(items[index - 1].word)
        }

        /// How many words ending at `end` were given up before the same start
        /// came again with something else: "he misplaced the | he dropped the
        /// ball", "there was | there were", "with a | with an older woman". The
        /// first piece has to stop where nothing can end, so that no clause is
        /// lost.
        private func begunAgainLength(endingAt end: Int) -> Int? {
            guard let length = givenUpLength(endingAt: end) else { return nil }
            let last = items[end].word
            let ok = last.unicodeScalars.first.map(CleanVerbatim.isRussianLetter) == true
                ? isRussian(last) : readsAsEnglish
            return ok ? length : nil
        }

        private func givenUpLength(endingAt end: Int) -> Int? {
            let again = end + 1
            guard again + 1 < items.count, goesOn(from: end) else { return nil }
            // Bare words in one line, no name, number or taught word among them.
            let free = { (from: Int, to: Int) -> Bool in
                (from...to).allSatisfy { at in
                    let token = self.items[at]
                    return token.punctuation.isEmpty
                        && !self.isKept(token)
                        && !token.hasDigit
                        && (at == from || !token.separator.contains(where: \.isNewline))
                        && (!token.startsUppercase
                            || token.isFirstPerson
                            || (at == from && self.opensSentence(at: from)))
                }
            }
            let word = { (at: Int) in self.items[at].word.replacingOccurrences(of: "\u{2019}", with: "'") }
            let last = word(end), subject = word(again)
            guard free(end, again) else { return nil }
            let russian = last.unicodeScalars.first.map(CleanVerbatim.isRussianLetter) == true
            // An article runs into a subject, which no sentence does: "he
            // misplaced the he dropped the ball". Not "the I in team".
            let subjectStem = CleanVerbatim.stem(subject)
            if CleanVerbatim.articles.contains(last),
               CleanVerbatim.restartPronouns.contains(subjectStem)
                || (["it", "you", "there"].contains(subjectStem)
                    && (subjectStem != subject || CleanVerbatim.thereVerbs.contains(word(again + 1)))),
               !["is", "in", "on", "and", "or", "said"].contains(word(again + 1)) {
                if let found = (2...6).first(where: { length in
                    length <= end + 1
                        && CleanVerbatim.stem(word(end + 1 - length)) == subjectStem
                        && free(end + 1 - length, end)
                }) {
                    return found
                }
            }
            // "with a with an older woman", never "from the from field".
            if end >= 1,
               CleanVerbatim.articles.contains(last),
               CleanVerbatim.plainPrepositions.contains(subject),
               word(end - 1) == subject,
               CleanVerbatim.subjectDeterminers.contains(word(again + 1)),
               word(again + 1) != last,
               free(end - 1, end) {
                return 2
            }
            // Two to four words, one that ends nothing, and the same two to
            // four: "the ball hit the | the ball hit his shoe", "it was just | it was".
            let endsNothing: Bool
            if russian {
                endsNothing = CleanVerbatim.russianPrepositions.contains(last)
            } else {
                endsNothing = CleanVerbatim.articles.contains(last)
                    || ["very", "just", "gonna", "every", "kinda"].contains(last)
                    // "it was basically it was like a family"
                    || (["basically", "actually", "like", "probably", "literally"].contains(last)
                        && end >= 2
                        && CleanVerbatim.beVerbs.contains(word(end - 1))
                        && ["it", "there", "i", "we", "they", "he", "she"].contains(word(end - 2))
                        && aNewClauseStarts(at: end - 2)
                        && !sentenceHasBefore(end - 2, in: [CleanVerbatim.relatives, CleanVerbatim.relativesBeforeVerbs]))
            }
            if endsNothing {
                if let found = stride(from: 4, through: 2, by: -1).first(where: { length in
                    guard end >= length, again + length < items.count else { return false }
                    let start = end - length
                    return free(start, end)
                        && free(again, again + length - 1)
                        && (0..<length).allSatisfy { word(start + $0) == word(again + $0) }
                        && word(again + length) != last
                        && !(start..<end).allSatisfy { CleanVerbatim.isANumber(word($0)) }
                }) {
                    return found + 1
                }
            }
            // A subject and a verb that has said nothing yet, and the subject
            // again with another verb: "There was there were", "I want I would like".
            if end >= 1,
               again + 2 < items.count,
               CleanVerbatim.emptyVerbs.contains(last),
               word(end - 1) == subjectStem,
               CleanVerbatim.restartPronouns.contains(subjectStem) || ["it", "there"].contains(subjectStem),
               aNewClauseStarts(at: end - 1),
               free(end - 1, end),
               !sentenceHasBefore(end - 1, in: [CleanVerbatim.relatives, CleanVerbatim.relativesBeforeVerbs]) {
                let verb = word(again + 1)
                let goesOn = subjectStem != subject
                    || ((subjectStem != "there" || CleanVerbatim.thereVerbs.contains(verb))
                        && (CleanVerbatim.emptyVerbs.contains(verb) || CleanVerbatim.beVerbs.contains(verb)))
                if goesOn, verb != last, !CleanVerbatim.speechVerbs.contains(verb) {
                    return 2
                }
            }
            return nil
        }

        private func quotedRestart(from start: Int, to end: Int) -> Bool {
            var left = start
            while left > 0, !endsSentence(at: left - 1) { left -= 1 }
            guard left < start else { return false }
            var right = end
            while right + 1 < items.count, !endsSentence(at: right) { right += 1 }
            return LiteralRequest.quoted(
                before: items[left..<start], first: items[start], after: items[(end + 1)..<(right + 1)],
                text: \.text, word: \.word
            )
        }

        mutating func collapseStutters() -> Bool {
            var changed = false
            var cachedSpeaksOfLetters: Bool?
            var index = 1
            while index < items.count {
                let previous = items[index - 1]
                let current = items[index]
                guard isStutter(previous, current, at: index, speaksOfLetters: &cachedSpeaksOfLetters),
                      !quotedRestart(from: index - 1, to: index) else {
                    index += 1
                    continue
                }
                let punctuation = current.punctuation
                updateText(at: index - 1) { text in
                    if text.last == "," { text.removeLast() }
                    text += punctuation
                }
                removeAt(index)
                changed = true
            }
            return changed
        }

        private func isStutter(
            _ previous: Token,
            _ current: Token,
            at index: Int,
            speaksOfLetters cachedSpeaksOfLetters: inout Bool?
        ) -> Bool {
            guard !isKept(previous), !isKept(current), previous.word == current.word,
                  !current.separator.contains(where: \.isNewline)
            else { return false }
            let word = current.word
            // Laughter: "He he, that's funny", "He he he." — a run of "he" that
            // opens a sentence and ends with punctuation.
            if word == "he" {
                var first = index - 1, last = index
                while first > 0, items[first - 1].word == "he" { first -= 1 }
                while last + 1 < items.count, items[last].punctuation.isEmpty, items[last + 1].word == "he" { last += 1 }
                if opensSentence(at: first), !items[last].punctuation.isEmpty { return false }
            }
            // A different case in mid-sentence is a different word: "220 В в сети".
            if previous.startsUppercase != current.startsUppercase, !opensSentence(at: index - 1) { return false }
            // "i" is the pronoun only: Polish "i i" is "and i", and after a
            // name it is a numeral: "World War I I moved". A small one counts
            // where what follows is said of the speaker: "so i i think".
            if word == "i", followsAName(index - 1) || followsARussianNumberedNoun(index - 1)
                || !(previous.text.hasPrefix("I") && current.text.hasPrefix("I")) && !isTheSpeaker(at: index, from: index - 1) {
                return false
            }
            // A spelled letter: "spelled A A R O N".
            let spelled = { (token: Token) in token.isSingleLetter && token.startsUppercase }
            if word.count == 1, current.startsUppercase,
               (index >= 2 && spelled(items[index - 2])) || (items.indices.contains(index + 1) && spelled(items[index + 1])) {
                return false
            }
            // A rhyme or notes: "a a b b".
            if word == "a", [index - 2, index + 1].contains(where: { items.indices.contains($0) && items[$0].isConsonant }) {
                return false
            }
            let written = word.replacingOccurrences(of: "\u{2019}", with: "'")
            let shortened = CleanVerbatim.shortenedSubjects.contains(written)
            if previous.punctuation.isEmpty {
                if shortened { return true }
                if CleanVerbatim.runOnStutterWords.contains(word) {
                    return current.punctuation.isEmpty
                        && (!CleanVerbatim.englishStutterWords.contains(word) || readsAsEnglish)
                }
                if CleanVerbatim.englishRunOnStutterWords.contains(written) {
                    // "Use and and or" and "the keyword from from" name the word.
                    let named: Bool
                    if CleanVerbatim.codeWords.contains(word) {
                        let letters = cachedSpeaksOfLetters ?? {
                            let value = self.speaksOfLetters
                            cachedSpeaksOfLetters = value
                            return value
                        }()
                        named = letters || ["and", "or", "not"].contains(self.word(at: index + 1))
                    } else {
                        named = false
                    }
                    // "My my" opening a sentence is said in wonder.
                    return current.punctuation.isEmpty && !named
                        && !(word == "my" && opensSentence(at: index - 1)) && readsAsEnglish
                }
                if CleanVerbatim.clauseOpeningStutterWords.contains(word) {
                    return current.punctuation.isEmpty && isASubject(at: index - 1) && readsAsEnglish
                }
                // "The one I'm thinking of of course is yours."
                let ofCourse = word == "of" && self.word(at: index + 1) == "course"
                return (CleanVerbatim.stutterWords.contains(word) && !ofCourse)
                    || isSaidTwiceByASlip(at: index, word: written)
            }
            guard previous.punctuation == "," else { return false }
            if isSaidTwiceAcrossAComma(at: index, word: word) { return true }
            // "не, не" inside a sentence; opening one, "Не, не надо" says no.
            if shortened || CleanVerbatim.commaStutterWords.contains(word) || (word == "не" && !opensSentence(at: index - 1)) {
                return true
            }
            return opensSentence(at: index - 1) && CleanVerbatim.openingCommaStutterWords.contains(word)
        }

        /// A small "i" at `index`, said from `first` on, is the speaker: an
        /// English take, what "I" does right after it, and no numeral before.
        private func isTheSpeaker(at index: Int, from first: Int) -> Bool {
            guard readsAsEnglish, !umIsAWord, items[index].punctuation.isEmpty, let next = word(at: index + 1),
                  EnglishPronoun.doubledFollowers.contains(next.replacing("\u{2019}", with: "'"))
            else { return false }
            return first == 0 || !CleanVerbatim.numbered.contains(items[first - 1].word)
                && !EnglishPronoun.namingWords.contains(items[first - 1].word)
        }

        /// The words before `index` in its sentence hold one of `lists`, or a
        /// short form of one ("what's").
        private func sentenceHasBefore(_ index: Int, in lists: [Set<String>]) -> Bool {
            var at = index
            while at > 0 {
                at -= 1
                if endsSentence(at: at) { return false }
                let stemmed = CleanVerbatim.stem(items[at].word)
                if lists.contains(where: { $0.contains(stemmed) }) { return true }
            }
            return false
        }

        /// The word right before `index`, when no mark stands between them.
        private func bareWordBefore(_ index: Int) -> String {
            guard index > 0, items[index - 1].punctuation.isEmpty else { return "" }
            return String(items[index - 1].word.unicodeScalars.drop(while: { !$0.properties.isAlphabetic }))
        }

        /// The word at `index` goes on into another one in the same line.
        private func goesOn(from index: Int) -> Bool {
            items[index].punctuation.isEmpty
                && items.indices.contains(index + 1)
                && !items[index + 1].separator.contains(where: \.isNewline)
        }

        /// Russian letters in the word, and nothing in the take that is another
        /// Cyrillic language.
        private func isRussian(_ word: String) -> Bool {
            word.unicodeScalars.first.map(CleanVerbatim.isRussianLetter) == true && notRussianTokens == 0
        }

        /// Whether the word at `index`, the same as the one before it with
        /// nothing between them, was said twice by a slip.
        private func isSaidTwiceByASlip(at index: Int, word: String) -> Bool {
            guard goesOn(from: index) else { return false }
            let first = index - 1
            let next = items[index + 1].word
            let before = bareWordBefore(first)
            // Three times is weight or play for all but the small words.
            let twice = next != word && (first == 0 || items[first - 1].word != word)
            if isRussian(word) {
                return isRussianSaidTwice(at: index, word: word, before: before, next: next, twice: twice)
            }
            guard readsAsEnglish else { return false }
            if CleanVerbatim.englishSaidTwice.contains(word) { return true }
            let plainClause = { (lists: [Set<String>]) in !self.sentenceHasBefore(first, in: lists) }
            switch word {
            // "It's for me me and my wife", "trust me me too".
            case "me", "us", "him", "them":
                return twice && !["and", "or", "too", "neither", "either"].contains(next)
            // "maybe maybe not"
            case "maybe", "probably":
                return next != "not"
            // "I want those those are nice"
            case "these", "those":
                return !CleanVerbatim.beVerbs.contains(next)
            // "I'll tell you when when I know."
            case "when", "where":
                return aNewClauseStarts(at: first) || ["that", "or"].contains(before)
            case "by":
                return !opensSentence(at: first) && !CleanVerbatim.cameBy.contains(before)
            case "cause":
                return !CleanVerbatim.determiners.contains(before) && before != "root"
            case "so":
                return next == "as"
                    || (CleanVerbatim.soGoesOn.contains(next)
                        && (opensSentence(at: first) || before == "and" || before == "but"))
            // "Here and there there are trees."
            case "there":
                return CleanVerbatim.thereVerbs.contains(next)
                    && !(before == "and" && bareWordBefore(first - 1) == "here")
                    && (clauseOpens(at: first) || CleanVerbatim.subjectLeads.contains(before))
            case "in", "on", "at", "for":
                return (clauseOpens(at: first) || CleanVerbatim.placeLeads.contains(before))
                    && !CleanVerbatim.countedFollowers.contains(next)
                    && !["loop", "loops"].contains(next)
            case "be", "been", "being":
                return plainClause([CleanVerbatim.relatives, CleanVerbatim.relativesBeforeVerbs])
            default:
                break
            }
            guard first > 0 else { return false }
            if CleanVerbatim.shortVerbs.contains(word) {
                return isTheSubject(endingAt: first - 1) && plainClause([CleanVerbatim.relatives])
            }
            // From here on small letters only, twice only, and running on.
            guard twice, items[first].startsLowercase, runsOn(from: index) else { return false }
            // "the report report is late": no adjective stands before a verb.
            if CleanVerbatim.subjectDeterminers.contains(before),
               aNewClauseStarts(at: first - 1),
               [CleanVerbatim.clauseVerbs, CleanVerbatim.subjectVerbs, CleanVerbatim.pastVerbs]
                   .contains(where: { $0.contains(next) }),
               word.utf8.count >= 3,
               word.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }),
               !CleanVerbatim.isANumber(word),
               ![CleanVerbatim.doubleSounds, CleanVerbatim.pauseCommaWords, CleanVerbatim.weightWords]
                   .contains(where: { $0.contains(word) }) {
                return true
            }
            // A verb never goes where the first closes a clause of its own: "the
            // man I saw saw me", "the changes the team made made it worse".
            guard !CleanVerbatim.noVerbForms.contains(word),
                  plainClause([CleanVerbatim.relatives, CleanVerbatim.relativesBeforeVerbs])
            else { return false }
            if CleanVerbatim.presentVerbs.contains(word) {
                return before == "to"
                    || (CleanVerbatim.subjectPronouns.contains(before) && isTheSubject(endingAt: first - 1))
            }
            if CleanVerbatim.pastVerbs.contains(word)
                || (word.utf8.count >= 5 && word.hasSuffix("ed") && !word.hasSuffix("eed")) {
                return CleanVerbatim.beforePastVerbs.contains(before) || isTheSubject(endingAt: first - 1)
            }
            return word.utf8.count >= 6
                && word.hasSuffix("ing")
                && (word != "going" || next == "to")
                && !CleanVerbatim.subjectDeterminers.contains(before)
                && !CleanVerbatim.intensifiers.contains(before)
                && !(before.contains("'") && !clauseOpens(at: first - 1))
        }

        /// The words up to `end` are the subject a clause opens with: "he", "my
        /// case number", "and the white car".
        private func isTheSubject(endingAt end: Int) -> Bool {
            let opens = { (at: Int) in
                self.aNewClauseStarts(at: at)
                    || ["that", "if", "when"].contains(self.bareWordBefore(at))
            }
            guard items[end].punctuation.isEmpty else { return false }
            if opens(end), CleanVerbatim.clauseOpeningSubjects.contains(items[end].word) {
                return true
            }
            // A noun with its "the", and no other subject or phrase in between:
            // not "the man he", "the changes the team".
            for back in 1...3 {
                let word = items[end + 1 - back].word
                guard end >= back,
                      items[end - back].punctuation.isEmpty,
                      ![CleanVerbatim.subjectWords, CleanVerbatim.joiningWords, CleanVerbatim.subjectDeterminers]
                          .contains(where: { $0.contains(word) })
                else { break }
                if CleanVerbatim.subjectDeterminers.contains(items[end - back].word), opens(end - back) {
                    return true
                }
            }
            return false
        }

        /// The Russian half of `isSaidTwiceByASlip`.
        private func isRussianSaidTwice(
            at index: Int,
            word: String,
            before: String,
            next: String,
            twice: Bool
        ) -> Bool {
            let first = index - 1
            if CleanVerbatim.russianSaidTwice.contains(word) { return true }
            if CleanVerbatim.russianObjects.contains(word) {
                return twice
                    && !CleanVerbatim.russianPrepositions.contains(before)
                    && (aNewClauseStarts(at: first)
                        || CleanVerbatim.joiningWords.contains(before)
                        || CleanVerbatim.isRussianInfinitive(next))
            }
            if CleanVerbatim.russianBe.contains(word) || CleanVerbatim.russianFinished.contains(word) {
                return twice
                    && !["и", "а", "но", "да", "пока"].contains(next)
                    && !sentenceHasBefore(first, in: [CleanVerbatim.russianRelatives])
            }
            // "и мужчина мужчина играл": who did it, said twice. Not "быстро
            // быстро побежал", "шёл шёл упал".
            if twice,
               word.unicodeScalars.count >= 3,
               !word.hasSuffix("о"),
               !CleanVerbatim.isRussianPastTense(word),
               !CleanVerbatim.isANumber(word),
               !CleanVerbatim.weightWords.contains(word),
               !CleanVerbatim.russianNoNouns.contains(word),
               runsOn(from: index),
               CleanVerbatim.isRussianPastTense(next),
               aNewClauseStarts(at: first)
                   || (["этот", "эта", "эти", "тот", "та"].contains(before) && aNewClauseStarts(at: first - 1)) {
                return true
            }
            switch word {
            // "Не не надо" says no, "Я не не хочу, а не могу" says it twice.
            // "не знаю, как как раз это сделать"
            case "как":
                return next != "раз"
            // "Надеюсь, я не не вовремя" is one word.
            case "не":
                return !opensSentence(at: first) && twice && next != "вовремя" && !deniesTheDenial(from: index)
            case "что":
                return twice
                    && !CleanVerbatim.whateverFollowers.contains(next)
                    && !["так", "потому", "то", "тем"].contains(before)
            // "вариант а а потом", "а а б б".
            case "а":
                let neighbors = [first > 0 ? first - 1 : nil, index + 1 < items.count ? index + 1 : nil].compactMap { $0 }
                return !CleanVerbatim.namedByALetter.contains(before)
                    && !neighbors.contains(where: { at in
                        items[at].isSingleLetter && !CleanVerbatim.oneLetterWords.contains(items[at].word)
                    })
            default:
                return false
            }
        }

        /// "Я не не хочу, а не могу", "он не не пришёл, просто опоздал": a
        /// comma and the real reason follow.
        private func deniesTheDenial(from index: Int) -> Bool {
            guard index + 1 < items.count else { return false }
            for at in index..<(items.count - 1) {
                if endsSentence(at: at) { return false }
                if items[at].endsWithComma, ["а", "просто", "но", "я"].contains(items[at + 1].word) {
                    return true
                }
            }
            return false
        }

        /// Whether the word at `index`, the same as the one before the comma,
        /// was said twice by a slip: "with, with the team", "и, и потом".
        private func isSaidTwiceAcrossAComma(at index: Int, word: String) -> Bool {
            guard goesOn(from: index) else { return false }
            let first = index - 1
            let next = items[index + 1].word
            if CleanVerbatim.russianCommaSaidTwice.contains(word) {
                return next != word
                    && !opensSentence(at: first)
                    && !(word == "что" && CleanVerbatim.whateverFollowers.contains(next))
                    && isRussian(word)
            }
            // Alone between two pauses, or alone at the start of a sentence.
            if CleanVerbatim.aloneBetweenCommas.contains(word),
               next != word,
               !["and", "or", "too", "и", "или", "тоже"].contains(next),
               opensSentence(at: first) || items[first - 1].endsWithComma,
               !(["не", "там"].contains(word) && opensSentence(at: first)) {
                return isRussian(word) || readsAsEnglish
            }
            if word == "there" {
                return opensSentence(at: first) && CleanVerbatim.thereVerbs.contains(next) && readsAsEnglish
            }
            // "The car was, was coming": not "He is, is he?", "If they don't,
            // don't worry".
            if CleanVerbatim.shortVerbs.contains(word) {
                return first > 0
                    && next != word
                    && !CleanVerbatim.subjectPronouns.contains(next)
                    && isTheSubject(endingAt: first - 1)
                    && !sentenceHasBefore(first, in: [CleanVerbatim.relatives, CleanVerbatim.relativesBeforeVerbs])
                    && readsAsEnglish
            }
            // "I don't want to, to be honest", "what it's made of, of course".
            let setPhrase = (word == "to" && next == "be") || (word == "of" && next == "course")
            return CleanVerbatim.englishCommaSaidTwice.contains(word)
                && next != word
                && !setPhrase
                && !(word == "my" && opensSentence(at: first))
                && !(["of", "with", "from", "into", "to", "without", "against"].contains(word)
                    && sentenceHasBefore(first, in: [CleanVerbatim.relatives, CleanVerbatim.relativesBeforeVerbs]))
                && readsAsEnglish
        }
    }
}
