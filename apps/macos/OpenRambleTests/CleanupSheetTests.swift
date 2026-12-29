#if RAMBLE_CLEANUP_TRIAL
import AppKit
import SwiftUI
import XCTest

/// The real sheet, drawn offscreen. Only the synthetic examples below can reach a picture.
@MainActor
final class CleanupSheetTests: XCTestCase {
    func testTheSourceAndOfferFitTheSmallestWindow() throws {
        let directory = ProcessInfo.processInfo.environment["RAMBLE_CLEANUP_PICTURES"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let files = directory {
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        }
        for (key, text, translated, offers) in [
            ("amount", "I give you permission to raise the cap by another €26, sorry, not dollars, euros, only if genuinely needed.", false, false),
            ("amount-ru", "Можешь поднять бюджет ещё на 62 доллара, ещё на 62 доллара, извини, не евро, доллара, но только если правда необходимо.", true, false),
            ("restart", "I was about to, I need to check the schedule.", false, false),
            ("day-en", "Move the call to Tuesday, sorry, Friday.", false, true),
            ("day-ru", "Перенеси встречу на пятницу, точнее, на понедельник.", true, true),
            ("no-change", "Do not send the file unless both reviewers agree.", false, false),
            ("long", String(repeating: "Пожалуйста, сохрани все слова. ", count: 30), true, false),
            ("long-restart", "I was about to, I need to review " +
                String(repeating: "the floor plan of the new apartment near the river ", count: 16) + "today.", false, false),
        ] {
            let entry = HistoryEntry(date: .distantPast, text: text, audioFileName: nil, appCategory: .notes)
            let review = try XCTUnwrap(CleanupReview(entry, covered: false, shaped: false))
            XCTAssertEqual(review.draft != nil, offers, key)
            let words = CleanupWords(language: translated ? .russian : .english)
            for scheme in [ColorScheme.light, .dark] {
                let view = CleanupSheet(review: review, words: words, copy: {
                    XCTFail("Rendering called Copy draft")
                    return false
                }).background(Bauspiel.Palette.sheet).environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(host.bounds.height, 140, key)
                XCTAssertLessThanOrEqual(host.bounds.height, 540, key)
                XCTAssertEqual(host.bounds.width, 520, accuracy: 1, key)
                guard let files = directory else { continue }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let name = key + (scheme == .light ? "-light.png" : "-dark.png")
                try png.write(to: files.appending(path: name))
            }
        }
    }
}
#endif
