import Foundation

/// Which file lies at a place now. A file that is still the same one holds what
/// was read from it before; every write of ours puts another in its place.
struct FileStamp: Equatable, Sendable {
    let number: UInt64
    let bytes: UInt64
    let written: Date

    init?(_ url: URL) {
        guard let facts = try? FileManager.default.attributesOfItem(atPath: url.path) as NSDictionary,
              let written = facts.fileModificationDate()
        else { return nil }
        number = UInt64(facts.fileSystemFileNumber())
        bytes = facts.fileSize()
        self.written = written
    }
}
