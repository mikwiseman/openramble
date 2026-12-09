import Foundation
import OpenRambleKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Receives audio and video files from the iOS Share Sheet (Voice Memos,
/// Files, Messages, Telegram, WhatsApp, Photos) and stages them directly to
/// disk in the shared App Group container without loading large recordings
/// into memory. Then opens OpenRamble to transcribe them.
@MainActor
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let status = ShareStatus()
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Bauspiel.UIPalette.page

        let host = UIHostingController(rootView: ShareStatusView(status: status) { [weak self] in
            self?.finish()
        })
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task { await handleSharedItems() }
    }

    private func handleSharedItems() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        var stagedCount = 0
        var lastError: Error?

        for provider in providers {
            do {
                if try await stageAttachment(from: provider) {
                    stagedCount += 1
                }
            } catch {
                lastError = error
            }
        }

        guard stagedCount > 0 else {
            showFailure(lastError.map(Self.describe) ?? String(localized: "No audio or video file found."))
            return
        }

        openContainingApp()
    }

    private func stageAttachment(from provider: NSItemProvider) async throws -> Bool {
        if let match = Self.preferredMediaType(for: provider) {
            return try await stageFileRepresentation(provider: provider, typeIdentifier: match.identifier, suggestedExtension: match.ext)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            return try await stageFileURL(provider: provider)
        }
        return false
    }

    private func stageFileRepresentation(
        provider: NSItemProvider,
        typeIdentifier: String,
        suggestedExtension: String?
    ) async throws -> Bool {
        let nameExtension = provider.suggestedName.flatMap { URL(fileURLWithPath: $0).pathExtension }
        let preferredExt = (nameExtension?.isEmpty == false) ? nameExtension : suggestedExtension
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try SharedImports.stage(from: url, suggestedExtension: preferredExt)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func stageFileURL(provider: NSItemProvider) async throws -> Bool {
        let nameExtension = provider.suggestedName.flatMap { URL(fileURLWithPath: $0).pathExtension }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let fileURL: URL?
                if let url = item as? URL {
                    fileURL = url
                } else if let data = item as? Data {
                    fileURL = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    fileURL = nil
                }
                guard let fileURL, fileURL.isFileURL else {
                    continuation.resume(returning: false)
                    return
                }
                let scoped = fileURL.startAccessingSecurityScopedResource()
                defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
                do {
                    try SharedImports.stage(from: fileURL, suggestedExtension: nameExtension)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func openContainingApp() {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(SharedImports.importURL, options: [:]) { [weak self] _ in
                    self?.finish()
                }
                return
            }
            responder = current.next
        }
        finish()
    }

    private func showFailure(_ message: String) {
        status.failure = message
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    private static func preferredMediaType(for provider: NSItemProvider) -> (identifier: String, ext: String?)? {
        var genericMatch: String?
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier),
                  type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
            else { continue }
            if let ext = type.preferredFilenameExtension, !ext.isEmpty {
                return (identifier, ext)
            }
            if genericMatch == nil {
                genericMatch = identifier
            }
        }
        if let genericMatch {
            return (genericMatch, nil)
        }
        for fallback in [UTType.audio, UTType.movie, UTType.audiovisualContent] {
            if provider.hasItemConformingToTypeIdentifier(fallback.identifier) {
                return (fallback.identifier, fallback.preferredFilenameExtension)
            }
        }
        return nil
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) {
            return String(localized: "There isn’t enough free space on this phone.")
        }
        return String(localized: "That file could not be opened in OpenRamble.")
    }
}

@MainActor
@Observable
private final class ShareStatus {
    /// Set when nothing could be handed to OpenRamble.
    var failure: String?
}

/// The writing dots and "opening in OpenRamble" while the file is handed
/// over; the needs-you sign, one sentence and "done" when it cannot be.
private struct ShareStatusView: View {
    let status: ShareStatus
    let done: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            if let failure = status.failure {
                SignView(sign: .needsYou, size: 32)
                Text(failure)
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: done) {
                    Text("done")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.onInk)
                        .padding(.horizontal, Bauspiel.Size.buttonPadding)
                        .frame(minWidth: Bauspiel.Size.buttonMinWidth, minHeight: Bauspiel.Size.control)
                        .background(
                            Bauspiel.Palette.ink,
                            in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            } else {
                WritingDots(dot: 6)
                Text("opening in OpenRamble")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Bauspiel.Palette.page)
    }
}
