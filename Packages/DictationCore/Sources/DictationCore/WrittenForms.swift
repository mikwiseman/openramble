import Foundation

/// Writes a spoken e-mail address or link the way it is written.
///
/// The recognizer already turns a spoken "dot" into a full stop inside a name:
/// it writes "john.smith", "billing.ts", "example.com". What stays spoken is
/// the "at" of an e-mail address and the "slash", "colon" and "underscore" of
/// a link or an address, so that is all this stage rewrites:
///
/// - "anna at gmail.com" becomes "anna@gmail.com", and "anna underscore lee
///   at gmail dot com" becomes "anna_lee@gmail.com". An address needs a
///   domain this stage can read, one that ends in a common top-level domain,
///   and a name before "at" that is one: a dot, an underscore or a digit in it
///   ("john.smith at example.com"), any plain word at a domain only mail has
///   ("maria at outlook.com"), or one after "to", "is", "email", "cc" or the
///   like in a sentence about mail ("Email maria at example.com"). It is
///   written in small letters, and a pause inside the name goes: "john. Smith
///   at example.com" is "john.smith@example.com".
///   "I bought it at amazon.com" and "Sign up at example.com" stay words.
/// - "github.com slash openramble slash releases" becomes
///   "github.com/openramble/releases", "localhost colon 3000 slash api"
///   becomes "localhost:3000/api", "http colon slash slash 192.168.1.20 colon
///   8000" becomes "http://192.168.1.20:8000", and "https colon slash slash
///   example.com" becomes "https://example.com".
///
/// `SpokenMarks` runs first and joins what a pause broke ("gmail. Dot com").
/// An address, a link or a handle said in Russian ("анна собака джимейл точка
/// ком") is written by `RussianAddresses`, which runs next, and the numbers
/// said in words are written in digits last, by `RussianNumbers` and
/// `EnglishNumbers`.
///
/// A rule rewrites only the words of the form it matches, and never touches
/// text in backticks, a path or a command-line flag.
enum WrittenForms {
    static func write(_ said: String) -> String {
        let text = RussianAddresses.write(SpokenMarks.join(said))
        var pieces = Pieces(text)
        let addressed = pieces.writeAddresses()
        let linked = pieces.writeLinks()
        let numbered = RussianNumbers.write(addressed || linked ? pieces.rendered : text)
        let written = EnglishNumbers.write(numbered)
        // "Localhost colon three thousand" has its port only now.
        guard written != numbered, written.contains(" colon ") else { return written }
        var again = Pieces(written)
        return again.writeLinks() ? again.rendered : written
    }

    /// Top-level domains common enough to be dictated. Ones that are also
    /// file extensions ("md", "py", "sh", "rs", "zip", "mov") are left out.
    static let topLevelDomains: Set<String> = [
        "com", "org", "net", "edu", "gov", "mil", "int", "io", "co", "ai", "app", "dev", "me", "info", "biz",
        "xyz", "tech", "online", "site", "store", "cloud", "email", "school", "team", "studio", "design", "us",
        "uk", "ca", "de", "fr", "es", "it", "nl", "be", "ch", "at", "se", "no", "fi", "dk", "pl", "cz", "ru",
        "ua", "by", "kz", "il", "is", "ie", "eu", "jp", "cn", "kr", "in", "br", "au", "nz", "mx", "ar",
    ]

    /// Words that make a sentence one about mail: "Email maria at outlook.com".
    static let mailWords: Set<String> = [
        "email", "e-mail", "emails", "emailed", "mail", "address", "cc", "bcc", "contact", "reach", "write",
        "send", "sent", "forward", "reply", "message", "ping",
    ]

    /// What can stand right before a plain name in an address: "to anna at",
    /// "is anna at", "cc anna at", "and anna at", "me at anna at".
    static let addressIntroducers: Set<String> = [
        "to", "is", "email", "e-mail", "mail", "cc", "bcc", "contact", "reach", "write", "ping", "message",
        "forward", "and", "or", "at",
    ]

    /// Plain words that are never the name in an address: "Send it to me at
    /// example.com" means where, not who.
    static let notNames: Set<String> = [
        "me", "us", "you", "him", "her", "them", "it", "this", "that", "the", "a", "an", "all", "everyone",
        "someone", "anyone", "here", "there", "home", "work", "up", "in", "out", "on", "off", "back", "now",
        "later", "once", "again", "least", "most",
    ]

    /// Domains that are only for mail: whoever stands before "at" is the name
    /// in an address, also where the sentence has no word about mail.
    static let mailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "yahoo.com", "icloud.com", "proton.me",
        "protonmail.com", "mail.ru", "yandex.ru",
    ]

    /// What a person has at a mail domain, besides a name.
    static let mailThings: Set<String> = [
        "account", "accounts", "email", "e-mail", "emails", "mail", "address", "addresses", "inbox", "mailbox", "login",
        "registered", "username", "working", "works", "looking", "look", "available", "people",
    ]

    /// Spoken joiners inside an address: "anna underscore lee", "gmail dot com".
    static let joiners: [String: String] = ["underscore": "_", "dot": ".", "dash": "-", "hyphen": "-", "plus": "+"]

    /// Words that go on with the sentence after a dash that is meant.
    static let afterADash: Set<String> = [
        "a", "an", "and", "are", "but", "for", "he", "i", "if", "in", "is", "it", "it's", "not", "on", "or", "she",
        "so", "that", "the", "then", "there", "they", "this", "to", "we", "what", "which", "with", "you",
    ]

    /// What stands before the name of a site.
    static let siteBefore: Set<String> = ["at", "visit", "open", "to", "on", "from", "www"]

    /// Where "my dash garden dash shop.com" begins, whose last part is at
    /// `end`, if one of `before` leads to it: a dash also goes on with a
    /// sentence.
    static func startOfDashed(_ items: [Piece], end: Int, before: Set<String>) -> Int? {
        func isBare(_ index: Int) -> Bool { !items[index].locked && items[index].tail.isEmpty }
        var start = end
        while start >= 2, ["dash", "hyphen"].contains(items[start - 1].word), isBare(start - 1), isBare(start - 2),
              isSegment(items[start - 2].core), !afterADash.contains(items[start - 2].word) {
            start -= 2
        }
        guard start < end, start >= 1, isBare(start - 1), before.contains(items[start - 1].word) else { return nil }
        return start
    }

    static let trailingPunctuation: Set<Character> = [",", ".", ";", ":", "!", "?", "…"]
    static let sentenceEnding: Set<Character> = [".", "!", "?", "…"]

    /// A domain: labels of letters, digits and hyphens joined by full stops,
    /// the last one a common top-level domain.
    static func isDomain(_ text: String) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last, topLevelDomains.contains(last.lowercased()) else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    /// An IPv4 address: "192.168.1.20".
    static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            (1...3).contains(part.count) && part.allSatisfy { $0.isASCII && $0.isNumber } && Int(part)! <= 255
        }
    }

    /// The name of an address as written: "anna", "john.smith", "tom123".
    static func isMailbox(_ text: String) -> Bool {
        guard let first = text.first, let last = text.last, first.isASCII, first.isLetter || first.isNumber,
              last != "." else { return false }
        return text.contains(where: \.isLetter)
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._%+-".contains($0)) }
    }

    /// One segment of a link's path: "openramble", "v1", "health-check".
    static func isSegment(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._~-".contains($0)) }
    }

    /// One word with the whitespace in front of it. `locked` marks a word
    /// inside backticks, a path or a flag, which no rule touches.
    struct Piece {
        var separator: String
        /// The rules ask for the parts below many times over, so they are cut
        /// once for each text.
        var text: String { didSet { cut() } }
        var locked: Bool

        /// The word without its closing punctuation.
        private(set) var core = ""
        /// The closing punctuation alone.
        private(set) var tail = ""
        /// The core in small letters.
        private(set) var word = ""

        init(separator: String, text: String, locked: Bool) {
            (self.separator, self.text, self.locked) = (separator, text, locked)
            cut()
        }

        private mutating func cut() {
            let last = text.lastIndex { !WrittenForms.trailingPunctuation.contains($0) }
            let end = last.map(text.index(after:)) ?? text.startIndex
            core = String(text[..<end])
            tail = String(text[end...])
            word = core.lowercased()
        }
    }

    struct Pieces {
        var items: [Piece] = []
        var trailing = ""

        init(_ text: String) {
            let characters = Array(text)
            let locked = ProtectedSpanDetector.detect(in: text).filter { $0.kind != .identifier }.map(\.range)
            var separator = ""
            var index = 0
            while index < characters.count {
                if CleanVerbatim.isSpace(characters[index]) {
                    separator.append(characters[index])
                    index += 1
                    continue
                }
                let start = index
                while index < characters.count, !CleanVerbatim.isSpace(characters[index]) { index += 1 }
                let range = start..<index
                items.append(Piece(
                    separator: separator,
                    text: String(characters[range]),
                    locked: locked.contains { $0.overlaps(range) }
                ))
                separator = ""
            }
            trailing = separator
        }

        var rendered: String {
            items.map { $0.separator + $0.text }.joined() + trailing
        }

        /// A free word with nothing closing it: one a rule may join.
        private func isBare(_ index: Int) -> Bool {
            items.indices.contains(index) && !items[index].locked && items[index].tail.isEmpty
        }

        /// Replace the words from `start` to `end` with `text`.
        private mutating func replace(_ start: Int, _ end: Int, with text: String) {
            items[start].text = text
            items.removeSubrange((start + 1)...end)
        }

        // MARK: E-mail addresses

        mutating func writeAddresses() -> Bool {
            var changed = false
            var index = 1
            while index + 1 < items.count {
                guard let found = address(at: index) else {
                    index += 1
                    continue
                }
                replace(found.start, found.end, with: found.text + items[found.end].tail)
                let start = found.start
                changed = true
                index = start + 1
            }
            return changed
        }

        /// The address whose "at" is the word at `index`: where it starts,
        /// where it ends, and how it is written.
        private func address(at index: Int) -> (start: Int, end: Int, text: String)? {
            guard items[index].word == "at", isBare(index), isBare(index - 1),
                  let found = domain(from: index + 1)
            else { return nil }
            let (end, domain) = (found.end, found.text)
            // The name, with any "underscore" or "dot" said inside it.
            let last = items[index - 1].core
            guard WrittenForms.isMailbox(last), WrittenForms.joiners[last.lowercased()] == nil else { return nil }
            var start = index - 1
            var name = last
            while start >= 2, isBare(start - 1), isBare(start - 2),
                  let joiner = WrittenForms.joiners[items[start - 1].word],
                  WrittenForms.isMailbox(items[start - 2].core), WrittenForms.joiners[items[start - 2].word] == nil,
                  // "John plus Anna at gmail.com" are two people.
                  joiner != "+" || items[start - 2].core.contains(where: { "._-".contains($0) }) {
                name = items[start - 2].core + joiner + name
                start -= 2
            }
            // "My email is john. Smith at example.com": a pause inside the name.
            if start == index - 1, start >= 2, !items[start - 1].locked, items[start - 1].tail == ".",
               items[start].text.first?.isUppercase == true, WrittenForms.isMailbox(items[start - 1].core),
               isNamedInMail(at: start - 1) {
                name = items[start - 1].core + "." + name
                start -= 1
            }
            // "My address is j smith at example.com": a letter for the first name.
            if start == index - 1, start >= 2, isBare(start - 1), case let letter = items[start - 1].word,
               letter.utf8.count == 1, letter.first?.isLetter == true, letter != "a", letter != "i",
               isNamedInMail(at: start - 1) {
                name = letter + name
                start -= 1
            }
            let isDashed = name.contains("-") && !WrittenForms.afterADash.contains(items[start].word)
            let plain = name.lowercased()
            let isMail = WrittenForms.mailDomains.contains(domain.lowercased())
                && !WrittenForms.notNames.contains(plain) && !WrittenForms.mailThings.contains(plain)
            guard isMail || isDashed || name.contains(where: { "._+".contains($0) || $0.isNumber })
                || isNamedInMail(at: start)
                || (!WrittenForms.notNames.contains(plain) && isKnown(domain.lowercased(), before: start))
            else { return nil }
            return (start, end, plain + "@" + domain.lowercased())
        }

        /// "Write to info at acme.com and put press at acme.com in copy": an
        /// address at this domain is already written.
        private func isKnown(_ domain: String, before start: Int) -> Bool {
            items[..<start].contains { $0.word.hasSuffix("@" + domain) }
        }

        /// A plain word as an address's name: after "to", "is", "cc" or a
        /// comma, in a sentence about mail, and no word like "me" or "it".
        private func isNamedInMail(at start: Int) -> Bool {
            guard start > 0, !WrittenForms.notNames.contains(items[start].word) else { return false }
            let before = items[start - 1]
            guard WrittenForms.addressIntroducers.contains(before.word) || before.tail == "," else { return false }
            var at = start - 1
            while at >= 0 {
                if at < start - 1, items[at].tail.contains(where: { WrittenForms.sentenceEnding.contains($0) }) { break }
                if WrittenForms.mailWords.contains(items[at].word) { return true }
                at -= 1
            }
            return false
        }

        /// The domain starting at `start`, as one word ("gmail.com") or said
        /// with "dot" ("gmail dot com"): where it ends and how it is written.
        private func domain(from start: Int) -> (end: Int, text: String)? {
            guard items.indices.contains(start), !items[start].locked else { return nil }
            var end = start
            var domain = items[start].core
            var found: (end: Int, text: String)? = WrittenForms.isDomain(domain) ? (start, domain) : nil
            while isBare(end), items.indices.contains(end + 2), items[end + 1].word == "dot", isBare(end + 1),
                  !items[end + 2].locked {
                domain += "." + items[end + 2].core
                end += 2
                if WrittenForms.isDomain(domain) { found = (end, domain) }
            }
            return found
        }

        // MARK: Links

        mutating func writeLinks() -> Bool {
            var changed = false
            var index = 0
            while index < items.count {
                guard let found = link(at: index) else {
                    index += 1
                    continue
                }
                replace(found.start, found.end, with: found.text + items[found.end].tail)
                let start = found.start
                changed = true
                index = start + 1
            }
            return changed
        }

        /// The link whose host is the word at `index`, with a scheme said
        /// before it ("https colon slash slash"), a port ("colon 3000") or a
        /// path ("slash api slash health") said after it.
        private func link(at index: Int) -> (start: Int, end: Int, text: String)? {
            guard !items[index].locked else { return nil }
            // The host as one word, or said with "dot" ("example dot com"),
            // which counts only with a path, a port or a scheme around it:
            // "the dot com bubble" stays words.
            var hostEnd = index
            var host = items[index].core
            if !(WrittenForms.isDomain(host) || WrittenForms.isAddress(host) || host.lowercased() == "localhost") {
                guard let found = domain(from: index), found.end > index else { return nil }
                (hostEnd, host) = (found.end, found.text)
            }
            // The dictionary writes "GitHub"; the host of a link is small.
            host = host.lowercased()
            var start = index
            var link = host
            // "https colon slash slash example.com"
            if index >= 4, (index - 4..<index).allSatisfy(isBare),
               ["http", "https"].contains(items[index - 4].word), items[index - 3].word == "colon",
               items[index - 2].word == "slash", items[index - 1].word == "slash" {
                start = index - 4
                link = items[index - 4].word + "://" + host
            }
            var end = hostEnd
            if isBare(end), isBare(end + 1), items[end + 1].word == "colon", items.indices.contains(end + 2),
               !items[end + 2].locked, !items[end + 2].core.isEmpty, items[end + 2].core.allSatisfy(\.isASCII),
               items[end + 2].core.allSatisfy(\.isNumber) {
                link += ":" + items[end + 2].core
                end += 2
            }
            while isBare(end), isBare(end + 1), items[end + 1].word == "slash", items.indices.contains(end + 2),
                  !items[end + 2].locked {
                // "medium.com slash at waiwai": a handle.
                if items[end + 2].word == "at", isBare(end + 2), items.indices.contains(end + 3), !items[end + 3].locked,
                   WrittenForms.isSegment(items[end + 3].core) {
                    link += "/@" + items[end + 3].core
                    end += 3
                } else if WrittenForms.isSegment(items[end + 2].core) {
                    // "docs.python.org slash three", "slash four five one two"
                    guard let segment = SpokenMarks.numberInAName(items, from: end + 2) else { break }
                    link += "/" + segment.text
                    end = segment.end
                    // "payment underscore intents", "maria dash lopez"
                    while isBare(end), isBare(end + 1), items.indices.contains(end + 2), !items[end + 2].locked,
                          WrittenForms.isSegment(items[end + 2].core), let mark = markInAPath(at: end + 1) {
                        link += mark + items[end + 2].core
                        end += 2
                    }
                } else {
                    break
                }
            }
            // "at my dash school.edu slash register"
            if start == index,
               let first = WrittenForms.startOfDashed(items, end: index, before: WrittenForms.siteBefore) {
                start = first
                link = stride(from: first, to: index, by: 2).map { items[$0].word + "-" }.joined() + link
            }
            guard end > hostEnd || start < index else { return nil }
            return (start, end, link)
        }

        /// The mark said at `index` between two words of a path.
        private func markInAPath(at index: Int) -> String? {
            switch items[index].word {
            case "underscore": "_"
            case "dash", "hyphen": WrittenForms.afterADash.contains(items[index + 1].word) ? nil : "-"
            default: nil
            }
        }
    }
}
