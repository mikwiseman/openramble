import Foundation

/// Joins the marks said inside an address, a file name or a command, also
/// where a short pause made the recognizer break them apart.
///
/// It runs first in `WrittenForms`, which then finds whole domains to make
/// addresses and links of:
///
/// - "gmail. Dot com" is "gmail.com", "deployment dot yaml" is
///   "deployment.yaml", "ramble. Dot is" is "ramble.is".
/// - "https. Colon slash, slash example.com" loses its pauses, and so does
///   "local host, colon 3000", which is "localhost colon 3000".
/// - "user underscore id" is "user_id".
/// - "git commit dash m" is "git commit -m", "dash dash dry dash run" is
///   "--dry-run".
/// - "a $4.29 error" is "a 429 error": the recognizer writes a status code as
///   a price.
///
/// **When in doubt, keep.** "A red dot in the middle", "the dot com bubble",
/// "an underscore at the end" and "a dash of salt" stay words, and nothing in
/// backticks, a path or a flag is touched.
enum SpokenMarks {
    /// Join the marks said in `text`.
    static func join(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "$")) || markWords.isIn(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        var changed = joinDots(&pieces.items)
        changed = joinCountryEndings(&pieces.items) || changed
        changed = joinPlus(&pieces.items) || changed
        changed = joinDashesOfAFile(&pieces.items) || changed
        changed = joinPaths(&pieces.items) || changed
        changed = joinSchemes(&pieces.items) || changed
        changed = joinUnderscores(&pieces.items) || changed
        changed = joinOptions(&pieces.items) || changed
        changed = writeStatusCodes(&pieces.items) || changed
        return changed ? pieces.rendered : text
    }

    private static let markWords = AsciiWords(["dot", "colon", "underscore", "dash", "plus", "co", "com", "slash"])

    /// Domain endings that are no English word, and file name endings.
    private static let plainEndings: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "ai", "dev", "app", "co", "uk", "de", "fr", "ru", "ua", "kz", "eu",
        "xyz", "yaml", "yml", "json", "toml", "txt", "md", "py", "js", "ts", "tsx", "jsx", "html", "css", "swift", "rs",
        "sh", "csv", "pdf", "xml", "sql", "kt", "rb", "php", "ini", "cfg", "conf", "lock", "png", "jpg", "jpeg", "svg",
        "mp3", "mp4", "wav", "zip", "docx", "xlsx", "pptx", "gguf", "ipynb", "env",
    ]

    /// Domain endings that are words too: only after a mark the recognizer put
    /// there ("ramble. Dot is"), or in an address or a link.
    private static let wordEndings: Set<String> = [
        "is", "me", "it", "in", "at", "be", "no", "us", "info", "team", "design", "school", "store", "site", "studio",
        "online", "cloud", "email", "tech",
    ]

    /// What stands before a "dot" or an "underscore" that is itself meant.
    private static let noNames: Set<String> = [
        "the", "a", "an", "this", "that", "each", "every", "one", "no", "another", "first", "second", "last", "red",
        "blue", "green", "black", "white", "yellow", "little", "small", "big", "single", "double", "leading", "trailing",
        "with", "and", "or", "of", "to", "in", "on", "by", "use", "add", "is", "called", "as", "without", "put", "type",
        "say", "then", "not", "remove", "it", "any", "polka", "tiny", "i", "you", "we", "they", "which", "will", "can",
        "must", "should", "also",
    ]

    /// What stands after an "underscore" that is itself meant, or that is a
    /// verb: "the results underscore how".
    private static let noEndings: Set<String> = [
        "character", "characters", "symbol", "sign", "key", "is", "in", "between", "and", "or", "before", "after", "to",
        "at", "for", "instead", "not", "here", "there", "on", "as", "with", "the", "a", "then", "an", "its", "their",
        "his", "her", "our", "your", "my", "how", "why", "what", "that", "this", "these", "those", "both", "just",
    ]

    /// Programs that take options.
    private static let commands: Set<String> = [
        "git", "npm", "npx", "pnpm", "yarn", "docker", "kubectl", "curl", "ls", "rm", "cp", "mv", "grep", "cargo", "pip",
        "python", "ssh", "brew", "tar", "chmod", "helm", "terraform", "claude", "codex", "ffmpeg", "uv", "sudo", "psql",
        "commit", "install",
    ]

    /// Options of several words: "dash dash dry run".
    private static let longOptions: [[String]] = [
        ["dry", "run"], ["no", "verify"], ["no", "edit"], ["force", "with", "lease"], ["warnings", "as", "errors"],
        ["all", "targets"], ["set", "upstream"], ["build", "tests"], ["package", "path"],
    ]

    /// Short words that are never an option.
    private static let noOptions: Set<String> = ["and", "the", "is", "to", "or", "in", "of", "for", "so", "we", "i"]

    private static let linkBefore: Set<String> = ["at", "visit", "open", "to", "www", "on"]

    /// What stands before the name of a file.
    private static let fileBefore: Set<String> = [
        "called", "named", "file", "open", "edit", "run", "delete", "attach", "rename", "in", "to", "from",
    ]

    private static let statusCodes: Set<String> = [
        "400", "401", "402", "403", "404", "405", "409", "410", "418", "422", "429", "500", "501", "502", "503", "504",
    ]

    /// Words near a number that is a status code and no price.
    private static let codeWords: Set<String> = [
        "error", "errors", "status", "response", "responses", "code", "http", "api", "endpoint", "returns", "server",
    ]

    /// The word at `index`, or nothing where no rule may look.
    private static func word(_ items: [WrittenForms.Piece], _ index: Int) -> String {
        items.indices.contains(index) && !items[index].locked ? items[index].word : ""
    }

    /// Whether the piece has no more than the mark a short pause leaves.
    private static func hasPauseMark(_ piece: WrittenForms.Piece) -> Bool {
        ["", ".", ","].contains(piece.tail)
    }

    private static func isNamePart(_ text: String) -> Bool {
        text.utf8.contains(where: isLetterOrDigit)
            && text.utf8.allSatisfy { isLetterOrDigit($0) || nameMarks.contains($0) }
    }

    private static let nameMarks = Set("-_.".utf8)

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        isDigit(byte) || (0x61...0x7A).contains(byte | 0x20)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte)
    }

    private static func startsWithDigit(_ text: String) -> Bool {
        text.utf8.first.map(isDigit) == true
    }

    /// Replace the pieces from `start` to `end` with `text`.
    private static func replace(_ items: inout [WrittenForms.Piece], _ start: Int, _ end: Int, with text: String) {
        items[start].text = text
        items.removeSubrange((start + 1)...end)
    }

    /// "gmail. Dot com", "main dot py".
    private static func joinDots(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 1
        while index + 1 < items.count {
            if isDotInAName(items, at: index) {
                let ending = items[index + 1].word
                let joined = items[index - 1].core + "." + (soundsLike[ending] ?? ending) + items[index + 1].tail
                replace(&items, index - 1, index + 1, with: joined)
                changed = true
                // "News dot ycombinator dot com": the word before may belong to it.
                index = max(1, index - 2)
            } else {
                index += 1
            }
        }
        return changed
    }

    /// Whether the word at `index` is the dot between a name and its ending.
    private static func isDotInAName(_ items: [WrittenForms.Piece], at index: Int) -> Bool {
        guard word(items, index) == "dot", hasPauseMark(items[index]), hasPauseMark(items[index - 1]),
              isNamePart(items[index - 1].core), !noNames.contains(word(items, index - 1)) else { return false }
        let ending = word(items, index + 1)
        if plainEndings.contains(ending) || soundsLike[ending] != nil || WrittenForms.isDomain(ending) { return true }
        let hasMark = !items[index - 1].tail.isEmpty || !items[index].tail.isEmpty
        let inALink = index >= 2 && linkBefore.contains(word(items, index - 2)) || word(items, index + 2) == "slash"
        return wordEndings.contains(ending) && (hasMark || inALink)
    }

    /// "Main dot pie" sounds like "main dot py".
    private static let soundsLike = ["pie": "py", "jason": "json"]

    /// "company.co. uk" after a pause.
    private static func joinCountryEndings(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 0
        while index + 1 < items.count {
            let name = word(items, index), country = word(items, index + 1)
            if items[index].tail == ".",
               name.hasSuffix(".co") && afterCo.contains(country) || name.hasSuffix(".com") && afterCom.contains(country) {
                replace(&items, index, index + 1, with: items[index].text + country + items[index + 1].tail)
                changed = true
            }
            index += 1
        }
        return changed
    }

    private static let afterCo: Set<String> = ["uk", "jp", "nz", "za", "in", "kr", "il"]
    private static let afterCom: Set<String> = ["au", "br", "tr", "mx", "sg"]

    /// "called final dash report.pdf".
    private static func joinDashesOfAFile(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 2
        while index < items.count {
            let name = word(items, index)
            if let dot = name.lastIndex(of: "."), case let ending = String(name[name.index(after: dot)...]),
               ending != "js", plainEndings.contains(ending), !WrittenForms.isDomain(name),
               let start = WrittenForms.startOfDashed(items, end: index, before: fileBefore) {
                let parts = stride(from: start, to: index, by: 2).map { items[$0].core }
                replace(&items, start, index, with: parts.joined(separator: "-") + "-" + items[index].text)
                changed = true
                index = start
            }
            index += 1
        }
        return changed
    }

    /// "en.wikipedia.org, slash wiki, slash coffee": the commas of the pauses
    /// go.
    private static func joinPaths(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        for index in items.indices {
            let host = word(items, index)
            guard host == "localhost" || WrittenForms.isDomain(host) else { continue }
            var at = index
            while word(items, at + 1) == "slash", hasPauseMark(items[at]), ["", ","].contains(items[at + 1].tail),
                  !word(items, at + 2).isEmpty {
                for part in at...(at + 1) where !items[part].tail.isEmpty {
                    items[part].text = items[part].core
                    changed = true
                }
                at += 2
            }
        }
        return changed
    }

    /// "plus 49-3023125-012", "plus one 212-555-0178", "plus 49 30 23125 194".
    private static func joinPlus(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 0
        while index + 1 < items.count {
            if word(items, index) == "plus", items[index].tail.isEmpty {
                let isOne = ["one", "1"].contains(word(items, index + 1)) && items[index + 1].tail.isEmpty
                if phoneDigits(items, index + 1) >= 8 {
                    replace(&items, index, index + 1, with: "+" + items[index + 1].text)
                    changed = true
                } else if isOne, phoneDigits(items, index + 2) == 10 {
                    replace(&items, index, index + 2, with: "+1 " + items[index + 2].text)
                    changed = true
                } else if let (end, number) = saidWithPauses(items, from: index + 1) {
                    replace(&items, index, end, with: "+" + number + items[end].tail)
                    changed = true
                }
            }
            index += 1
        }
        return changed
    }

    /// "49 30 23125 194": where a phone number in groups ends, and its digits.
    private static func saidWithPauses(_ items: [WrittenForms.Piece], from start: Int) -> (end: Int, number: String)? {
        var groups: [String] = []
        var end = start
        while case let group = word(items, end), !group.isEmpty, group.utf8.allSatisfy(isDigit) {
            groups.append(group)
            end += 1
            if !items[end - 1].tail.isEmpty { break }
        }
        let all = groups.joined()
        guard groups.count >= 2, groups[0].utf8.count <= 3, (10...15).contains(all.utf8.count) else { return nil }
        // America's own way: "+1 617-555-0173".
        guard all.utf8.count == 11, all.hasPrefix("1") else { return (end - 1, groups.joined(separator: " ")) }
        return (end - 1, "1 \(all.dropFirst().prefix(3))-\(all.dropFirst(4).prefix(3))-\(all.suffix(4))")
    }

    /// How many digits "212-555-0178" has; nothing without a hyphen.
    private static func phoneDigits(_ items: [WrittenForms.Piece], _ index: Int) -> Int {
        guard items.indices.contains(index) else { return 0 }
        let core = items[index].core
        guard startsWithDigit(core), core.utf8.contains(UInt8(ascii: "-")),
              core.utf8.allSatisfy({ isDigit($0) || $0 == UInt8(ascii: "-") }) else { return 0 }
        return core.utf8.count(where: isDigit)
    }

    /// "https. Colon slash, slash example.com" and "local host, colon 3000":
    /// the pauses go, and `WrittenForms` makes the link.
    private static func joinSchemes(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 0
        while index < items.count {
            defer { index += 1 }
            // "http s. colon slash slash"
            if word(items, index) == "http", items[index].tail.isEmpty, word(items, index + 1) == "s",
               word(items, index + 2) == "colon" {
                replace(&items, index, index + 1, with: "https")
                changed = true
            }
            let first = word(items, index)
            let said: [String]
            switch first {
            case "http", "https": said = ["colon", "slash", "slash"]
            // "Local host" in two words counts only with a port after it.
            case "local" where word(items, index + 1) == "host": said = ["host", "colon"]
            case "localhost": said = ["colon"]
            default: continue
            }
            let last = index + said.count
            guard last + 1 < items.count, !items[last + 1].locked,
                  said.indices.allSatisfy({ word(items, index + 1 + $0) == said[$0] }),
                  (index...last).allSatisfy({ hasPauseMark(items[$0]) }),
                  first.hasPrefix("http") || startsWithDigit(items[last + 1].core)
            else { continue }
            for (at, plain) in said.enumerated() where items[index + 1 + at].text != plain {
                items[index + 1 + at].text = plain
                changed = true
            }
            let host = first == "local" ? "localhost" : first
            if items[index].text != host {
                items[index].text = host
                changed = true
            }
            if first == "local" { items.remove(at: index + 1) }
        }
        return changed
    }

    /// The part of a name that begins at `start`, and where it ends. A number
    /// in it is written in digits: "budget underscore twenty twenty six.xlsx".
    /// One that can't be read gives nothing.
    static func numberInAName(_ items: [WrittenForms.Piece], from start: Int) -> (end: Int, text: String)? {
        var words: [String] = []
        var end = start
        var ending = ""
        while end < items.count, !items[end].locked, ending.isEmpty {
            let core = items[end].word
            let name = String(core.prefix { $0 != "." })
            guard EnglishNumbers.small(name) != nil || (!words.isEmpty && ["hundred", "thousand"].contains(name))
            else { break }
            words.append(name)
            ending = String(core.dropFirst(name.count))
            end += 1
            if !items[end - 1].tail.isEmpty { break }
        }
        if words.isEmpty { return (start, items[start].core) }
        let values = words.map { EnglishNumbers.small($0) ?? 100 }
        let digits: String
        // "slash four five one two"
        if words.count == 1 || values.allSatisfy({ $0 < 10 }) {
            digits = values.map(String.init).joined()
        } else {
            digits = EnglishNumbers.write("in " + words.joined(separator: " ")).dropFirst(3)
                .replacingOccurrences(of: ",", with: "")
        }
        return digits.utf8.allSatisfy(isDigit) ? (end - 1, digits + ending) : nil
    }

    /// "user underscore id".
    private static func joinUnderscores(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 1
        while index + 1 < items.count {
            if word(items, index) == "underscore", items[index].tail.isEmpty, items[index - 1].tail.isEmpty,
               isNamePart(items[index - 1].core), isNamePart(items[index + 1].core),
               !noNames.contains(word(items, index - 1)), !noEndings.contains(word(items, index + 1)) {
                guard let (end, ending) = numberInAName(items, from: index + 1) else {
                    index += 1
                    continue
                }
                replace(&items, index - 1, end, with: items[index - 1].core + "_" + ending + items[end].tail)
                changed = true
            } else {
                index += 1
            }
        }
        return changed
    }

    /// "git commit dash m", "dash dash dry dash run" and "dash dash dry run".
    private static func joinOptions(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 0
        while index + 1 < items.count {
            defer { index += 1 }
            guard word(items, index) == "dash", items[index].tail.isEmpty else { continue }
            let isLong = word(items, index + 1) == "dash" && items[index + 1].tail.isEmpty
            var end = isLong ? index + 2 : index + 1
            let name = word(items, end)
            guard !name.isEmpty, items[end].core.utf8.allSatisfy(isLetterOrDigit) else { continue }
            if isLong {
                var option = "--" + name
                let known = longOptions.first { words in
                    words.indices.allSatisfy { at in
                        word(items, end + at) == words[at]
                            && (at + 1 == words.count || items[end + at].tail.isEmpty)
                    }
                }
                if let known {
                    option = "--" + known.joined(separator: "-")
                    end += known.count - 1
                }
                while items[end].tail.isEmpty, word(items, end + 1) == "dash", items[end + 1].tail.isEmpty,
                      !["", "dash"].contains(word(items, end + 2)) {
                    option += "-" + word(items, end + 2)
                    end += 2
                }
                replace(&items, index, end, with: option + items[end].tail)
                changed = true
            } else if name.utf8.count <= 3, !noOptions.contains(name), followsACommand(items, at: index) {
                // "-m", but "-C" keeps the capital it was given.
                replace(&items, index, end, with: "-" + items[end].text)
                changed = true
            }
        }
        return changed
    }

    /// Whether a program was named a few words before, in the same sentence.
    private static func followsACommand(_ items: [WrittenForms.Piece], at index: Int) -> Bool {
        for at in (max(0, index - 6)..<index).reversed() {
            if items[at].tail.contains(where: { ".!?,:;".contains($0) }) { return false }
            if commands.contains(word(items, at)) { return true }
        }
        return false
    }

    /// "a $4.29 error", "returns a $5.03".
    private static func writeStatusCodes(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        for index in items.indices where items[index].text.utf8.first == UInt8(ascii: "$") && !items[index].locked {
            let price = Array(items[index].core.utf8.dropFirst())
            guard price.count == 4, price[1] == UInt8(ascii: ".") else { continue }
            let code = String(decoding: [price[0], price[2], price[3]], as: UTF8.self)
            guard statusCodes.contains(code) else { continue }
            let near = max(0, index - 3)..<min(index + 3, items.count)
            if near.contains(where: { codeWords.contains(word(items, $0)) }) {
                items[index].text = code + items[index].tail
                changed = true
            }
        }
        return changed
    }
}
