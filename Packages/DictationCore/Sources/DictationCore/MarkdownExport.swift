import Foundation

/// Dictations as a Markdown file: the way everything a person said leaves the
/// app in one piece, for any other app to read.
///
/// The file is dates, times and the person's own words. It has no headings of
/// ours, so it is never in a language they did not speak.
public enum MarkdownExport {
    public struct Entry: Sendable, Equatable {
        public let date: Date
        public let text: String
        public let shaped: String?
        public let flags: [MomentFlag]

        public init(date: Date, text: String, shaped: String? = nil, flags: [MomentFlag] = []) {
            self.date = date
            self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.shaped = shaped?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.flags = flags
        }
    }

    /// The days in order, and each day's dictations in the order they were said.
    public static func file(_ entries: [Entry], timeZone: TimeZone = .current) -> String {
        let day = formatter("yyyy-MM-dd", timeZone)
        let time = formatter("HH:mm", timeZone)
        var parts: [String] = []
        var lastDay = ""
        for entry in entries.sorted(by: { $0.date < $1.date }) where !entry.text.isEmpty {
            let today = day.string(from: entry.date)
            if today != lastDay {
                parts.append("# \(today)")
                lastDay = today
            }
            parts.append("## \(time.string(from: entry.date))")
            if let shaped = entry.shaped, !shaped.isEmpty {
                parts.append(shaped)
                parts.append(quoted(entry.text))
            } else {
                parts.append(entry.text)
            }
            if !entry.flags.isEmpty {
                parts.append(entry.flags.sorted { $0.offsetSeconds < $1.offsetSeconds }
                    .map { "- " + [$0.formattedTimestamp, $0.label].compactMap(\.self).joined(separator: " ") }
                    .joined(separator: "\n"))
            }
        }
        return parts.isEmpty ? "" : parts.joined(separator: "\n\n") + "\n"
    }

    public static func fileName(for entry: Entry, timeZone: TimeZone = .current) -> String {
        let words = entry.text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .prefix(7).joined(separator: "-")
        let name = String(words.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return [formatter("yyyy-MM-dd_HHmmss", timeZone).string(from: entry.date), name]
            .filter { !$0.isEmpty }.joined(separator: "_") + ".md"
    }

    public static func fileNameForAll(on date: Date = Date(), timeZone: TimeZone = .current) -> String {
        "Ramble \(formatter("yyyy-MM-dd", timeZone).string(from: date)).md"
    }

    private static func quoted(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}
