import Foundation

/// A damaged list of dictations that was set aside, on the Mac and the iPhone.
///
/// It stays because it may hold words that nothing else has. Deleting a
/// dictation means its words there too.
public enum ListSetAside {
    /// Takes one dictation out of every such list in `folder`: by its id, or
    /// by its sound, which a mended list may know under another id.
    ///
    /// Where a list is only half there, nobody can say where the words of one
    /// dictation end. All that is whole in it was taken over when it was set
    /// aside, so it goes as a whole.
    public static func forget(id: UUID, audio: String?, in folder: URL, prefix: String) {
        let files = FileManager.default
        let marks = ([id.uuidString] + [audio].compactMap { $0 }).map { $0.lowercased() }
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) {
            let file = folder.appending(path: name, directoryHint: .notDirectory)
            guard let data = files.contents(atPath: file.path) else { continue }
            let names = { (data: Data) in
                let text = String(decoding: data, as: UTF8.self).lowercased()
                return marks.contains { text.contains($0) }
            }
            guard names(data) else { continue }
            let rest = ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]])?.filter { entry in
                !["id", "audioFileName"].contains { key in
                    (entry[key] as? String).map { marks.contains($0.lowercased()) } ?? false
                }
            }
            guard let rest, let kept = try? JSONSerialization.data(withJSONObject: rest), !names(kept) else {
                try? files.removeItem(at: file)
                continue
            }
            let written = try? files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            do {
                try kept.write(to: file, options: .atomic)
                // Its age counts from the day it was set aside.
                if let written { try? files.setAttributes([.modificationDate: written], ofItemAtPath: file.path) }
            } catch {
                try? files.removeItem(at: file)
            }
        }
    }
}
