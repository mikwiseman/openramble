import Foundation
import OpenRambleKit
import UIKit
import UniformTypeIdentifiers

/// Receives audio and video files from the iOS Share Sheet (Voice Memos,
/// Files, Messages, Telegram, WhatsApp, Photos) and stages them directly to
/// disk in the shared App Group container without loading large recordings
/// into memory. Then opens OpenRamble to transcribe them.
@MainActor
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let messageLabel = UILabel()
    private let doneButton = UIButton(configuration: .tinted())
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.text = "Opening in OpenRamble…"
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.adjustsFontForContentSizeCategory = true

        doneButton.configuration?.title = "Done"
        doneButton.isHidden = true
        doneButton.addAction(UIAction { [weak self] _ in
            self?.finish()
        }, for: .primaryActionTriggered)

        let stack = UIStackView(arrangedSubviews: [spinner, messageLabel, doneButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32),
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
            showFailure(lastError.map(Self.describe) ?? "No audio or video file found.")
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
        spinner.stopAnimating()
        spinner.isHidden = true
        messageLabel.text = message
        messageLabel.textColor = .label
        doneButton.isHidden = false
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
            return "There isn’t enough free space on this phone."
        }
        return "That file could not be opened in OpenRamble."
    }
}
