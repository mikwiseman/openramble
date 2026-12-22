import DictationCore
import Foundation
import RambleDevices
import SystemConfiguration

/// The dictionary and the numbers of this Mac, as the person's other devices
/// share them. Whom to talk to and what to say is decided by `Devices`.
extension AppState: SharedBook {
    public var sharedWords: [DictionaryReplacement]? { dictionaryProblem == nil ? replacements : nil }
    public var sharedSnippets: [VoiceSnippet]? { snippetsProblem == nil ? snippets : nil }
    public var sharedNumbers: RambleStatsSnapshot { rambleStats }

    /// What was dictated on all of the person's devices.
    var allNumbers: RambleStatsSnapshot {
        guard let devices else { return rambleStats }
        return rambleStats + devices.others
    }

    /// Looks for the devices that were added. Without one, nothing opens.
    func startDevices(fileURL: URL) -> Devices {
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String?
        let devices = Devices(fileURL: fileURL, name: name ?? "Mac", kind: "mac", book: self) { try Nearby(tell: $0) }
        devices.tell(.start)
        return devices
    }
}
