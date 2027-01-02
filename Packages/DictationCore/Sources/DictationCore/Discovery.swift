import Foundation

/// The same lesson can be reached on first start, after an update or from Help.
public enum Discovery {
    public enum Third: Equatable, Sendable { case offer, cafe }

    public static func third(ready: Bool, canTeach: Bool, knowsVoice: Bool, canVisitCafe: Bool) -> Third? {
        guard ready else { return nil }
        if knowsVoice { return canVisitCafe ? .cafe : nil }
        return canTeach ? .offer : nil
    }

    public static func showsGuide(after dictations: Int) -> Bool { dictations >= 10 }
}

/// Only releases with something to try belong here. The order is also the order on Home.
public enum ReleaseTry: String, CaseIterable, Sendable {
    case screen, lips, whisper, onlyMe

    public static let latest = ReleaseTry.screen.version

    private var version: String {
        switch self {
        case .screen: "0.82" // Screen setup beside Record
        case .lips: "0.81"   // English whispers with the camera
        case .whisper: "0.76"
        case .onlyMe: "0.70" // Café comparison
        }
    }

    public static func isOlder(_ seen: String?, than current: String = latest) -> Bool {
        guard let seen else { return true }
        let left = seen.split(separator: ".").compactMap { Int($0) }
        let right = current.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(left.count, right.count) {
            let a = i < left.count ? left[i] : 0
            let b = i < right.count ? right[i] : 0
            if a != b { return a < b }
        }
        return false
    }

    public static func queue(from seen: String?, returning: Bool, pending: [Self] = []) -> [Self] {
        guard returning else { return [] }
        if let seen, isOlder(latest, than: seen) { return [] }
        return allCases.filter { pending.contains($0) || isOlder(seen, than: $0.version) }
    }

    public func applies(canTeach: Bool, hasWhispered: Bool, canOfferLips: Bool, hasUsedScreen: Bool) -> Bool {
        switch self {
        case .screen: !hasUsedScreen
        case .lips: canOfferLips
        case .whisper: !hasWhispered
        case .onlyMe: canTeach
        }
    }
}
