import Foundation
import IOKit

/// Which Mac this is, by the name Apple gave it: "MacBook Pro (14-inch, Nov 2024)".
///
/// Nothing else tells it without a trace. A Mac mini has the part that watches a battery, too,
/// with no battery behind it. And the microphones of a MacBook say that they are one until
/// somebody records with all three.
enum ThisMac {
    /// Only a MacBook has the three microphones that can be aimed at a person.
    static let isMacBook = isMacBook(name: name)

    static func isMacBook(name: String?) -> Bool { name?.hasPrefix("MacBook") == true }

    /// Nil on an Intel Mac, which keeps it elsewhere. Nothing is aimed there.
    static var name: String? {
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard product != 0 else { return nil }
        defer { IOObjectRelease(product) }
        let name = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, kCFAllocatorDefault, 0)
        guard let letters = name?.takeRetainedValue() as? Data else { return nil }
        return String(decoding: letters.prefix { $0 != 0 }, as: UTF8.self)
    }
}
