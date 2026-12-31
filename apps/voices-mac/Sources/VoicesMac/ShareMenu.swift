import AppKit

/// The Mac's share menu, with "Save the file" in it for whoever sends another way.
@MainActor
public final class ShareMenu: NSObject, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    private var answer: CheckedContinuation<String?, Never>?
    private var saveWords = ""
    private var picker: NSSharingServicePicker?

    public override init() { super.init() }

    public func give(_ file: URL, saveWords: String, in view: NSView) async -> String? {
        finish(nil)
        self.saveWords = saveWords
        return await withCheckedContinuation { answer in
            self.answer = answer
            let picker = NSSharingServicePicker(items: [file])
            picker.delegate = self
            self.picker = picker
            // Where the button is that was just pressed.
            let press = view.window.map { view.convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? .zero
            let place = view.bounds.contains(press) ? press : NSPoint(x: view.bounds.midX, y: view.isFlipped ? view.bounds.maxY - 80 : 80)
            picker.show(relativeTo: NSRect(origin: place, size: .zero).insetBy(dx: -1, dy: -1), of: view, preferredEdge: .minY)
        }
    }

    private func finish(_ how: String?) {
        answer?.resume(returning: how)
        answer = nil
    }

    public func sharingServicePicker(_ picker: NSSharingServicePicker, sharingServicesForItems items: [Any], proposedSharingServices proposed: [NSSharingService]) -> [NSSharingService] {
        guard let file = items.first as? URL else { return proposed }
        let picture = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil) ?? NSImage()
        let save = NSSharingService(title: saveWords, image: picture, alternateImage: nil) { [weak self] in
            MainActor.assumeIsolated { self?.finish(Self.save(file) ? "save" : "failed") }
        }
        return [save] + proposed
    }

    public func sharingServicePicker(_ picker: NSSharingServicePicker, delegateFor service: NSSharingService) -> (any NSSharingServiceDelegate)? { self }

    public func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        // The menu was closed. Whatever was chosen says itself how it went.
        if service == nil { finish(nil) }
    }

    public func sharingService(_ service: NSSharingService, didShareItems items: [Any]) { finish("share") }

    public func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        // Whoever closes the window of a messenger chose nothing, and that is no fault.
        finish((error as? CocoaError)?.code == .userCancelled ? nil : "failed")
    }

    /// Into Downloads, under a name that is free there.
    static func save(_ file: URL, into folder: URL = .downloadsDirectory, shows: Bool = true) -> Bool {
        let (name, ending) = (file.deletingPathExtension().lastPathComponent, file.pathExtension)
        for turn in 1 ... 99 {
            let place = folder.appending(path: turn == 1 ? "\(name).\(ending)" : "\(name) (\(turn)).\(ending)")
            if FileManager.default.fileExists(atPath: place.path) { continue }
            guard (try? FileManager.default.copyItem(at: file, to: place)) != nil else { return false }
            if shows { NSWorkspace.shared.activateFileViewerSelecting([place]) }
            return true
        }
        return false
    }
}
