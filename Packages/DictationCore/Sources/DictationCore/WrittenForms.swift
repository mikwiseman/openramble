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
///   ("john.smith at example.com"), or a plain word after "to", "is", "email",
///   "cc" or the like in a sentence about mail ("Email maria at outlook.com").
///   "I bought it at amazon.com" and "Sign up at example.com" stay words.
/// - "github.com slash openramble slash releases" becomes
///   "github.com/openramble/releases", "localhost colon 3000 slash api"
///   becomes "localhost:3000/api", "http colon slash slash 192.168.1.20 colon
///   8000" becomes "http://192.168.1.20:8000", and "https colon slash slash
///   example.com" becomes "https://example.com".
///
/// An address, a link or a handle said in Russian ("анна собака джимейл
/// точка ком") is written by `RussianAddresses`, which runs first here, and a
/// Russian number said in words is written in digits by `RussianNumbers`,
/// which runs last.
///
/// A rule rewrites only the words of the form it matches, and never touches
/// text in backticks, a path or a command-line flag. File names need no rule:
/// the recognizer writes "billing.ts" itself.
enum WrittenForms {
    static func write(_ said: String) -> String {
        let text = RussianAddresses.write(said)
        var pieces = Pieces(text)
        let addressed = pieces.writeAddresses()
        let linked = pieces.writeLinks()
        return RussianNumbers.write(addressed || linked ? pieces.rendered : text)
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

    /// Spoken joiners inside an address: "anna underscore lee", "gmail dot com".
    static let joiners: [String: String] = ["underscore": "_", "dot": "."]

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
                  WrittenForms.isMailbox(items[start - 2].core), WrittenForms.joiners[items[start - 2].word] == nil {
                name = items[start - 2].core + joiner + name
                start -= 2
            }
            guard name.contains(where: { $0 == "." || $0 == "_" || $0.isNumber }) || isNamedInMail(at: start)
            else { return nil }
            return (start, end, name + "@" + domain)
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
                    link += "/" + items[end + 2].core
                    end += 2
                    // "payment underscore intents"
                    while isBare(end), isBare(end + 1), items[end + 1].word == "underscore",
                          items.indices.contains(end + 2), !items[end + 2].locked,
                          WrittenForms.isSegment(items[end + 2].core) {
                        link += "_" + items[end + 2].core
                        end += 2
                    }
                } else {
                    break
                }
            }
            guard end > hostEnd || start < index else { return nil }
            return (start, end, link)
        }
    }
}
