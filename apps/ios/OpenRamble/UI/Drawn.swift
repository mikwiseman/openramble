/// Counts how often a part of the screen was worked out anew, so that a test
/// can say when one changed letter draws a whole page. Nothing in a release.
@MainActor
enum Drawn {
    #if DEBUG
    private(set) static var counts: [String: Int] = [:]
    static func startOver() { counts = [:] }
    static func count(_ part: String) { counts[part, default: 0] += 1 }
    #else
    @inline(__always) static func count(_ part: @autoclosure () -> String) {}
    #endif
}
