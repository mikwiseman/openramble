import AppKit
import CoreGraphics
import CoreText
import DictationCore
import RambleCore
import SwiftUI
import XCTest

/// Drawings of Reed aloud: guests, cue face, layered field, twelve small reeds,
/// and the 1080 x 1350 card to keep. None of these open a window or microphone.
@MainActor
final class GameDrawingTests: XCTestCase {
    private let black = CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1)
    private let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    private let grey = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    private let red = CGColor(srgbRed: 0.9, green: 0.2, blue: 0.15, alpha: 1)

    /// Renders into an RGBA top-left-origin bitmap, optionally filled with `fill`.
    private func render(
        width: Int, height: Int, fill: CGColor? = nil, _ draw: (CGContext) -> Void
    ) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            if let fill {
                context.setFillColor(fill)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
            draw(context)
        }
        return bytes
    }

    private func darkPixels(in rgba: [UInt8], rect: CGRect, width: Int) -> Int {
        let x0 = max(0, Int(rect.minX)), x1 = min(width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(rgba.count / (width * 4), Int(rect.maxY))
        guard x0 < x1, y0 < y1 else { return 0 }
        var count = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * width + x) * 4
                if rgba[i + 3] > 100 && rgba[i] < 60 && rgba[i + 1] < 60 && rgba[i + 2] < 60 { count += 1 }
            }
        }
        return count
    }

    private func inkedPixels(in rgba: [UInt8], rect: CGRect, width: Int) -> Int {
        let x0 = max(0, Int(rect.minX)), x1 = min(width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(rgba.count / (width * 4), Int(rect.maxY))
        guard x0 < x1, y0 < y1 else { return 0 }
        var count = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * width + x) * 4
                if rgba[i + 3] > 20 && rgba[i] < 245 { count += 1 }
            }
        }
        return count
    }

    private func brightPixels(in rgba: [UInt8]) -> Int {
        stride(from: 0, to: rgba.count, by: 4).filter {
            rgba[$0 + 3] > 200 && rgba[$0] > 235 && rgba[$0 + 1] > 235 && rgba[$0 + 2] > 235
        }.count
    }

    private func coloredPixels(
        in rgba: [UInt8], rect: CGRect, width: Int, matching predicate: (UInt8, UInt8, UInt8, UInt8) -> Bool
    ) -> Int {
        let x0 = max(0, Int(rect.minX)), x1 = min(width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(rgba.count / (width * 4), Int(rect.maxY))
        guard x0 < x1, y0 < y1 else { return 0 }
        var count = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * width + x) * 4
                if predicate(rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]) { count += 1 }
            }
        }
        return count
    }

    private func renderImage(_ image: NSImage) throws -> [UInt8] {
        let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        let cgImage = try XCTUnwrap(rep.cgImage)
        return try render(width: rep.pixelsWide, height: rep.pixelsHigh) { context in
            // Flip back once so CGContext.draw places the CGImage upright in our buffer.
            context.translateBy(x: 0, y: CGFloat(rep.pixelsHigh))
            context.scaleBy(x: 1, y: -1)
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        }
    }

    private func redPixels(in rgba: [UInt8]) -> Int {
        stride(from: 0, to: rgba.count, by: 4).filter {
            rgba[$0 + 3] > 100 && rgba[$0] > 180 && rgba[$0 + 1] < 90 && rgba[$0 + 2] < 90
        }.count
    }

    private func line(_ verdict: FfiVerdict, height: Double) -> FfiGameLine {
        FfiGameLine(verdict: verdict, height: height, guests: [], understood: nil)
    }

    // MARK: - GameFolk

    func testGuestSpecsAndDrawOrderMatchFolk() {
        XCTAssertEqual(GameFolk.drawOrder, [.goose, .radio, .cafe, .neighbours, .band])
        XCTAssertEqual(GameFolk.lineWidth, 4.5)
        XCTAssertEqual(GameFolk.spec(for: .radio).at, 0.13)
        XCTAssertEqual(GameFolk.spec(for: .cafe).at, 0.31)
        XCTAssertEqual(GameFolk.spec(for: .goose).at, 0.5)
        XCTAssertEqual(GameFolk.spec(for: .neighbours).at, 0.7)
        XCTAssertEqual(GameFolk.spec(for: .band).at, 0.885)
    }

    func testEveryGuestDrawsInkAndOpaquePaperFill() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 200)
        for guest in GameFolk.drawOrder {
            let pixels = try render(width: 200, height: 200, fill: grey) { context in
                GameFolk.drawGuest(guest, pose: .card, isAsleep: false, in: context, rect: rect, ink: black, page: white)
            }
            XCTAssertGreaterThan(darkPixels(in: pixels, rect: rect, width: 200), 200, "\(guest) ink")
            XCTAssertGreaterThan(brightPixels(in: pixels), 500, "\(guest) opaque page fill")
        }
    }

    func testAwakeAndAsleepEyesDifferForEveryGuest() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 200)
        for guest in GameFolk.drawOrder {
            let awake = try render(width: 200, height: 200, fill: white) { context in
                GameFolk.drawGuest(guest, pose: .live(loud: 0, time: 0), isAsleep: false, in: context, rect: rect, ink: black, page: white)
            }
            let asleep = try render(width: 200, height: 200, fill: white) { context in
                GameFolk.drawGuest(guest, pose: .live(loud: 0, time: 0), isAsleep: true, in: context, rect: rect, ink: black, page: white)
            }
            XCTAssertNotEqual(awake, asleep, "\(guest) eyes should change when asleep")
        }
    }

    func testEveryGuestMovesWithLoudnessAndNeighboursTakeTurns() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 200)
        for guest in GameFolk.drawOrder {
            let quiet = try render(width: 200, height: 200, fill: white) { context in
                GameFolk.drawGuest(guest, pose: .live(loud: 0, time: 0), isAsleep: false, in: context, rect: rect, ink: black, page: white)
            }
            let loud = try render(width: 200, height: 200, fill: white) { context in
                GameFolk.drawGuest(guest, pose: .live(loud: 0.9, time: 0.5), isAsleep: false, in: context, rect: rect, ink: black, page: white)
            }
            XCTAssertNotEqual(quiet, loud, "\(guest) should move with loudness")
        }

        let leftTurn = try render(width: 200, height: 200, fill: white) { context in
            GameFolk.drawGuest(.neighbours, pose: .live(loud: 0.9, time: 0.5), isAsleep: false, in: context, rect: rect, ink: black, page: white)
        }
        let rightTurn = try render(width: 200, height: 200, fill: white) { context in
            GameFolk.drawGuest(.neighbours, pose: .live(loud: 0.9, time: 2.0), isAsleep: false, in: context, rect: rect, ink: black, page: white)
        }
        XCTAssertNotEqual(leftTurn, rightTurn)
    }

    func testAllFourFacesDifferAndTalksOpensWithLoudnessUnlessReducedMotion() throws {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 120)
        func draw(_ face: GameFace, loud: Double = 0.8, still: Bool = false) throws -> [UInt8] {
            try render(width: 120, height: 120, fill: white) { context in
                GameFolk.drawFace(face, loud: loud, isStill: still, in: context, rect: rect, ink: black, page: white)
            }
        }

        let faces: [GameFace] = [.talks, .smiles, .sighs, .hushes]
        let pictures = try faces.map { try draw($0) }
        for one in pictures.indices {
            for two in (one + 1)..<pictures.count {
                XCTAssertNotEqual(pictures[one], pictures[two], "\(faces[one]) vs \(faces[two])")
            }
        }

        let quietMouth = try draw(.talks, loud: 0, still: false)
        let loudMouth = try draw(.talks, loud: 1, still: false)
        let mouthBox = CGRect(x: 35, y: 68, width: 50, height: 40)
        XCTAssertGreaterThan(
            darkPixels(in: loudMouth, rect: mouthBox, width: 120),
            darkPixels(in: quietMouth, rect: mouthBox, width: 120)
        )

        let stillQuiet = try draw(.talks, loud: 0, still: true)
        let stillLoud = try draw(.talks, loud: 1, still: true)
        XCTAssertEqual(stillQuiet, stillLoud)
    }

    // MARK: - GameField & GameStage

    func testGuestsRiseAndGoDownInPointSevenSeconds() throws {
        let stage = GameStage()
        stage.configure(
            guests: [.radio], playing: [.radio], peeks: [:], isLive: true,
            wind: { 0 }, loud: { _ in 0.5 }, sheet: white
        )

        var time = 10.0
        _ = stage.snapshot(width: 800, height: 240, at: time, still: false)
        for _ in 0..<21 {
            time += 1.0 / 60.0
            _ = stage.snapshot(width: 800, height: 240, at: time, still: false)
        }
        XCTAssertEqual(try XCTUnwrap(stage.guests[.radio]).here, 0.5, accuracy: 0.05)

        for _ in 0..<25 {
            time += 1.0 / 60.0
            _ = stage.snapshot(width: 800, height: 240, at: time, still: false)
        }
        XCTAssertEqual(try XCTUnwrap(stage.guests[.radio]).here, 1.0, accuracy: 0.001)

        // Leaving takes 0.7 s again.
        stage.configure(
            guests: [], playing: [], peeks: [:], isLive: true,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        for _ in 0..<45 {
            time += 1.0 / 60.0
            _ = stage.snapshot(width: 800, height: 240, at: time, still: false)
        }
        let gone = try XCTUnwrap(stage.snapshot(width: 800, height: 240, at: time + 1.0 / 60.0, still: false))
        XCTAssertEqual(stage.guests[.radio]?.here, 0)
        XCTAssertTrue(gone.guests.isEmpty)
    }

    func testGuestSleepFollowsPlayingAndPeeks() {
        let stage = GameStage()
        // Front page: the goose peeks and stays awake.
        stage.configure(
            guests: [.goose], playing: [], peeks: [.goose: 0.94], isLive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        XCTAssertEqual(stage.guests[.goose]?.isAsleep, false)

        // End page: beaten guests stand silently asleep.
        stage.configure(
            guests: [.radio, .goose], playing: [], peeks: [:], isLive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        XCTAssertEqual(stage.guests[.radio]?.isAsleep, true)
        XCTAssertEqual(stage.guests[.goose]?.isAsleep, true)

        // Active page: playing guests are awake.
        stage.configure(
            guests: [.radio, .goose], playing: [.radio], peeks: [:], isLive: true,
            wind: { 0 }, loud: { _ in 0.6 }, sheet: white
        )
        XCTAssertEqual(stage.guests[.radio]?.isAsleep, false)
        XCTAssertEqual(stage.guests[.goose]?.isAsleep, true)
    }

    func testRedSunAppearsOnlyWhileLive() throws {
        let stage = GameStage()
        let paint = ReedField.Paint(ink: black, sun: red, sunHigh: red)
        func redCount(_ snapshot: StageSnapshot) throws -> Int {
            let pixels = try render(width: 400, height: 220, fill: white) { context in
                snapshot.draw(in: context, paint: paint)
            }
            return redPixels(in: pixels)
        }

        // Front page: no sun.
        stage.configure(
            guests: [.goose], playing: [], peeks: [.goose: 0.94], isLive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        var time = 1.0
        var snap = try XCTUnwrap(stage.snapshot(width: 400, height: 220, at: time, still: false))
        for _ in 0..<40 {
            time += 1.0 / 60.0
            snap = try XCTUnwrap(stage.snapshot(width: 400, height: 220, at: time, still: false))
        }
        XCTAssertFalse(snap.showsSun)
        XCTAssertEqual(try redCount(snap), 0)

        // Live: the sun rises.
        stage.configure(
            guests: [], playing: [], peeks: [:], isLive: true,
            wind: { 0.3 }, loud: { _ in 0 }, sheet: white
        )
        for _ in 0..<45 {
            time += 1.0 / 60.0
            snap = try XCTUnwrap(stage.snapshot(width: 400, height: 220, at: time, still: false))
        }
        XCTAssertTrue(snap.showsSun)
        XCTAssertGreaterThan(try redCount(snap), 100)

        // Paused or over: the sun disappears on the very first stopped frame.
        stage.configure(
            guests: [.radio], playing: [], peeks: [:], isLive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        time += 1.0 / 60.0
        snap = try XCTUnwrap(stage.snapshot(width: 400, height: 220, at: time, still: false))
        XCTAssertEqual(stage.sun, .none)
        XCTAssertFalse(snap.showsSun)
        XCTAssertEqual(try redCount(snap), 0, "the recording light must be gone on the first stopped frame")
    }

    func testGuestsStandBetweenFarAndNearReedsAndTreadReedsDown() throws {
        let stage = GameStage()
        let paint = ReedField.Paint(ink: black, sun: red, sunHigh: red)

        stage.configure(
            guests: [], playing: [], peeks: [:], isLive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        let empty = try XCTUnwrap(stage.snapshot(width: 600, height: 240, at: 1, still: true))

        stage.configure(
            guests: [.goose], playing: [], peeks: [.goose: 1], isLive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        let withGoose = try XCTUnwrap(stage.snapshot(width: 600, height: 240, at: 2, still: true))
        let farOnly = try render(width: 600, height: 240, fill: white) { context in
            empty.field.draw(in: context, paint: ReedField.Paint(ink: black), layer: .far)
        }
        let troddenFar = try render(width: 600, height: 240, fill: white) { context in
            withGoose.field.draw(in: context, paint: ReedField.Paint(ink: black), layer: .far)
        }
        // In the middle upper zone where the goose stands, reeds are trodden shorter.
        let centerUpper = CGRect(x: 260, y: 110, width: 80, height: 60)
        XCTAssertLessThan(
            inkedPixels(in: troddenFar, rect: centerUpper, width: 600),
            inkedPixels(in: farOnly, rect: centerUpper, width: 600)
        )

        // Compare against an independently composed far -> guest -> near reference,
        // and confirm that dropping either the guest or the near reeds changes the picture.
        let drawnGoose = try XCTUnwrap(withGoose.guests.first { $0.guest == .goose })
        let reference = try render(width: 600, height: 240, fill: white) { context in
            withGoose.field.draw(in: context, paint: ReedField.Paint(ink: black), layer: .far)
            context.saveGState()
            context.clip(to: CGRect(
                x: 0, y: -withGoose.field.height * ReedField.sky,
                width: withGoose.field.width, height: withGoose.field.height * (1 + ReedField.sky)
            ))
            GameFolk.drawGuest(
                .goose, pose: .live(loud: drawnGoose.loud, time: drawnGoose.time),
                isAsleep: drawnGoose.isAsleep, in: context, rect: drawnGoose.rect, ink: black, page: white
            )
            context.restoreGState()
            withGoose.field.draw(in: context, paint: ReedField.Paint(ink: black), layer: .near)
        }
        let farAndNearWithoutGuest = try render(width: 600, height: 240, fill: white) { context in
            withGoose.field.draw(in: context, paint: ReedField.Paint(ink: black), layer: .far)
            withGoose.field.draw(in: context, paint: ReedField.Paint(ink: black), layer: .near)
        }
        let farAndGuestWithoutNear = try render(width: 600, height: 240, fill: white) { context in
            withGoose.field.draw(in: context, paint: ReedField.Paint(ink: black), layer: .far)
            context.saveGState()
            context.clip(to: CGRect(
                x: 0, y: -withGoose.field.height * ReedField.sky,
                width: withGoose.field.width, height: withGoose.field.height * (1 + ReedField.sky)
            ))
            GameFolk.drawGuest(
                .goose, pose: .live(loud: drawnGoose.loud, time: drawnGoose.time),
                isAsleep: drawnGoose.isAsleep, in: context, rect: drawnGoose.rect, ink: black, page: white
            )
            context.restoreGState()
        }
        let composed = try render(width: 600, height: 240, fill: white) { context in
            withGoose.draw(in: context, paint: paint)
        }
        XCTAssertEqual(composed, reference)
        XCTAssertNotEqual(composed, farAndNearWithoutGuest, "dropping the guest must change the frame")
        XCTAssertNotEqual(composed, farAndGuestWithoutNear, "dropping the near reeds must change the frame")
    }

    func testLoudGuestShakesNearbyReeds() throws {
        let stage = GameStage()
        stage.configure(
            guests: [.goose], playing: [.goose], peeks: [:], isLive: true,
            wind: { 0 }, loud: { $0 == .goose ? 0.9 : 0 }, sheet: white
        )
        var time = 10.0
        var snap = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: time, still: false))
        for _ in 0..<60 {
            time += 1.0 / 60.0
            snap = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: time, still: false))
        }
        let maxSpeed = snap.field.reeds.map { abs($0.speed) }.max() ?? 0
        XCTAssertGreaterThan(maxSpeed, 0.2)
    }

    func testSilentLevelReturnsGuestToQuietPose() throws {
        let stage = GameStage()
        let level = Loudness(0.9)
        stage.configure(
            guests: [.goose], playing: [.goose], peeks: [:], isLive: true,
            wind: { 0 }, loud: { _ in level.value }, sheet: white
        )
        var time = 1.0
        for _ in 0..<50 {
            time += 1.0 / 60.0
            _ = stage.snapshot(width: 600, height: 220, at: time, still: false)
        }
        XCTAssertGreaterThan(try XCTUnwrap(stage.guests[.goose]).loud, 0.8)

        // When output reports silence (0), the guest settles back to its quiet drawing.
        level.value = 0
        var settled = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: time + 1.0 / 60.0, still: false))
        for _ in 0..<60 {
            time += 1.0 / 60.0
            settled = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: time, still: false))
        }
        let goose = try XCTUnwrap(settled.guests.first { $0.guest == .goose })
        XCTAssertEqual(goose.loud, 0, accuracy: 1e-4)

        let rect = CGRect(x: 0, y: 0, width: 200, height: 200)
        let drawnNow = try render(width: 200, height: 200, fill: white) { context in
            GameFolk.drawGuest(.goose, pose: .live(loud: goose.loud, time: goose.time), isAsleep: false, in: context, rect: rect, ink: black, page: white)
        }
        let drawnQuiet = try render(width: 200, height: 200, fill: white) { context in
            GameFolk.drawGuest(.goose, pose: .live(loud: 0, time: 0), isAsleep: false, in: context, rect: rect, ink: black, page: white)
        }
        XCTAssertEqual(drawnNow, drawnQuiet)
    }

    func testReduceMotionAppearsWithoutMovingAndStandsReedsStill() throws {
        let stage = GameStage()
        stage.configure(
            guests: [.radio, .goose], playing: [], peeks: [:], isLive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        let snap = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: 1, still: true))
        XCTAssertEqual(stage.guests[.radio]?.here, 1)
        XCTAssertEqual(stage.guests[.goose]?.here, 1)
        XCTAssertEqual(snap.guests.count, 2)
        XCTAssertTrue(snap.field.reeds.allSatisfy { $0.lean == 0 })
        XCTAssertFalse(snap.showsSun)
        XCTAssertEqual(stage.picturesPerSecond(still: true), 0)

        // Alternating a playing guest's loudness under Reduce Motion must keep
        // its rendered pose completely fixed.
        let gooseLoud = Loudness(0)
        stage.configure(
            guests: [.radio, .goose], playing: [.radio, .goose], peeks: [:], isLive: true,
            wind: { 0.6 }, loud: { _ in gooseLoud.value }, sheet: white
        )
        let quietSnap = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: 2, still: true))
        let quietPixels = try render(width: 600, height: 220, fill: white) { context in
            quietSnap.draw(in: context, paint: ReedField.Paint(ink: black, sun: red, sunHigh: red))
        }
        gooseLoud.value = 1.0
        let loudSnap = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: 3, still: true))
        let loudPixels = try render(width: 600, height: 220, fill: white) { context in
            loudSnap.draw(in: context, paint: ReedField.Paint(ink: black, sun: red, sunHigh: red))
        }

        XCTAssertTrue(loudSnap.showsSun)
        XCTAssertTrue(loudSnap.field.reeds.allSatisfy { $0.lean == 0 })
        let quietGoose = try XCTUnwrap(quietSnap.guests.first { $0.guest == .goose })
        let loudGoose = try XCTUnwrap(loudSnap.guests.first { $0.guest == .goose })
        XCTAssertEqual(quietGoose.loud, 0)
        XCTAssertEqual(loudGoose.loud, 0)
        XCTAssertEqual(loudGoose.time, 0)
        XCTAssertEqual(quietPixels, loudPixels, "Reduce Motion must not move a guest when loudness alternates")
    }

    func testUnfocusedFrontShowsTheGooseOnItsOneFrame() throws {
        let stage = GameStage()
        stage.configure(
            guests: [.goose], playing: [], peeks: [.goose: 0.94],
            isLive: false, isActive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        XCTAssertEqual(stage.picturesPerSecond(still: false), 0)
        let frame = try XCTUnwrap(stage.snapshot(width: 600, height: 220, at: 1, still: false))
        XCTAssertEqual(frame.guests.map(\.guest), [.goose])
        XCTAssertEqual(frame.field.grown, 1)
        XCTAssertFalse(frame.showsSun)
    }

    func testUnfocusedWindowRestsWhenNotLiveAndKeepsRunningWhenLive() {
        let stage = GameStage()
        stage.configure(
            guests: [.goose], playing: [], peeks: [.goose: 0.94],
            isLive: false, isActive: true,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        _ = stage.snapshot(width: 600, height: 220, at: 1, still: false)
        XCTAssertGreaterThan(stage.picturesPerSecond(still: false), 0)

        // Switching focus away on front, paused, or end screens rests the display clock.
        stage.configure(
            guests: [.goose], playing: [], peeks: [.goose: 0.94],
            isLive: false, isActive: false,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        XCTAssertEqual(stage.picturesPerSecond(still: false), 0)
        XCTAssertEqual(stage.picturesPerSecond(still: true), 0)

        // While the microphone is live, the field keeps drawing even if another window is active.
        stage.configure(
            guests: [.radio], playing: [.radio], peeks: [:],
            isLive: true, isActive: false,
            wind: { 0.4 }, loud: { _ in 0.5 }, sheet: white
        )
        XCTAssertGreaterThan(stage.picturesPerSecond(still: false), 0)
        XCTAssertGreaterThan(stage.picturesPerSecond(still: true), 0)

        // Returning focus resumes the breeze on non-live screens.
        stage.configure(
            guests: [.goose], playing: [], peeks: [.goose: 0.94],
            isLive: false, isActive: true,
            wind: { 0 }, loud: { _ in 0 }, sheet: white
        )
        XCTAssertGreaterThan(stage.picturesPerSecond(still: false), 0)
    }

    // MARK: - StoryReeds

    func testStoryReedsShowsStandingThroughLyingLostAndWaitingMarks() throws {
        let lines = [line(.through, height: 0.9), line(.lost, height: 0.2)]
        let width = 134, height = 28
        let nextColor = CGColor(srgbRed: 0.1, green: 0.65, blue: 0.2, alpha: 1)
        let edgeColor = CGColor(srgbRed: 0.15, green: 0.35, blue: 0.9, alpha: 1)
        let pixels = try render(width: width, height: height, fill: white) { context in
            StoryReeds.draw(
                lines: lines, of: 12, in: context, rect: CGRect(x: 0, y: 0, width: width, height: height),
                ink: black, secondary: nextColor, edge: edgeColor
            )
        }
        // Page 0 (through, tall): dark ink reaches high above y = 14.
        XCTAssertGreaterThan(darkPixels(in: pixels, rect: CGRect(x: 0, y: 0, width: 13, height: 14), width: width), 5)
        // Page 1 (lost, lying down): nothing in the upper half, edge-coloured bar near the bottom.
        XCTAssertEqual(inkedPixels(in: pixels, rect: CGRect(x: 11, y: 0, width: 12, height: 18), width: width), 0)
        let lostBlue = coloredPixels(in: pixels, rect: CGRect(x: 11, y: 22, width: 12, height: 6), width: width) {
            r, g, b, a in a > 100 && b > 180 && r < 100 && g < 150
        }
        XCTAssertGreaterThan(lostBlue, 8)

        // Page 2 (next waiting page): short upright mark in `secondary` (green).
        let nextSlot = CGRect(x: 24, y: 20, width: 7, height: 8)
        let nextGreen = coloredPixels(in: pixels, rect: nextSlot, width: width) { r, g, b, a in
            a > 100 && g > 130 && r < 90 && b < 110
        }
        XCTAssertGreaterThan(nextGreen, 4, "page 2 should be drawn in secondary colour")
        XCTAssertEqual(inkedPixels(in: pixels, rect: CGRect(x: 24, y: 0, width: 7, height: 18), width: width), 0)

        // Pages 3...11 (remaining waiting pages): short upright marks in `edge` (blue).
        for at in 3..<12 {
            let x = 5 + at * 11
            let slot = CGRect(x: x - 3, y: 20, width: 7, height: 8)
            let waitingBlue = coloredPixels(in: pixels, rect: slot, width: width) { r, g, b, a in
                a > 100 && b > 180 && r < 100 && g < 150
            }
            XCTAssertGreaterThan(waitingBlue, 4, "waiting mark \(at) should be drawn in edge colour")
            XCTAssertEqual(inkedPixels(in: pixels, rect: CGRect(x: x - 3, y: 0, width: 7, height: 18), width: width), 0)
        }
    }

    // MARK: - GameCard

    func testGameCardRenders1080x1350InLightColours() throws {
        let lines = (0..<12).map { index in
            line(index == 5 ? .lost : .through, height: 0.3 + Double(index % 4) * 0.2)
        }
        let image = try XCTUnwrap(GameCard.picture(
            lines: lines,
            beaten: [.radio, .cafe, .neighbours, .band, .goose],
            title: "The goose in the lift",
            head: "The goose respects me now.",
            text: "176 of 186 words, over a goose.",
            game: "Reed aloud"
        ))
        XCTAssertEqual(image.size, NSSize(width: 1080, height: 1350))
        let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(rep.pixelsWide, 1080)
        XCTAssertEqual(rep.pixelsHigh, 1350)

        let rgba = try renderImage(image)
        // Top-left corner is light paper.
        XCTAssertGreaterThan(rgba[0], 245)
        XCTAssertGreaterThan(rgba[1], 245)
        XCTAssertGreaterThan(rgba[2], 245)
        XCTAssertEqual(rgba[3], 255)
        // Heading, page reeds, and field + guests each carry ink.
        XCTAssertGreaterThan(darkPixels(in: rgba, rect: CGRect(x: 80, y: 70, width: 920, height: 220), width: 1080), 500)
        XCTAssertGreaterThan(darkPixels(in: rgba, rect: CGRect(x: 80, y: 360, width: 920, height: 260), width: 1080), 500)
        XCTAssertGreaterThan(darkPixels(in: rgba, rect: CGRect(x: 0, y: 730, width: 1080, height: 620), width: 1080), 5_000)
        // No red recording sun on the kept card.
        XCTAssertEqual(redPixels(in: rgba), 0)
    }

    func testGameCardDrawsOnlyTheBeatenGuests() throws {
        let lines = (0..<12).map { _ in line(.through, height: 0.7) }
        func card(beaten: [FfiGuest]) throws -> [UInt8] {
            let image = try XCTUnwrap(GameCard.picture(
                lines: lines,
                beaten: beaten,
                title: "The goose in the lift",
                head: "I read to the end.",
                text: "120 of 180 words, over a goose.",
                game: "Reed aloud"
            ))
            return try renderImage(image)
        }

        let none = try card(beaten: [])
        let onlyRadio = try card(beaten: [.radio])
        let onlyGoose = try card(beaten: [.goose])
        let all = try card(beaten: [.radio, .cafe, .neighbours, .band, .goose])

        XCTAssertNotEqual(none, onlyRadio)
        XCTAssertNotEqual(none, onlyGoose)
        XCTAssertNotEqual(onlyRadio, onlyGoose)
        XCTAssertNotEqual(onlyRadio, all)
        XCTAssertNotEqual(onlyGoose, all)

        // Radio stands at x = 0.13 * 1080 ≈ 140; goose stands at x = 0.5 * 1080 = 540.
        // On a card with only the radio, the far right band zone (x ≈ 956) matches the empty card.
        let bandZone = CGRect(x: 880, y: 900, width: 180, height: 420)
        func slice(_ rgba: [UInt8], in rect: CGRect) -> [UInt8] {
            var out: [UInt8] = []
            for y in Int(rect.minY)..<Int(rect.maxY) {
                let start = (y * 1080 + Int(rect.minX)) * 4
                let end = (y * 1080 + Int(rect.maxX)) * 4
                out.append(contentsOf: rgba[start..<end])
            }
            return out
        }
        XCTAssertEqual(slice(onlyRadio, in: bandZone), slice(none, in: bandZone))
        XCTAssertNotEqual(slice(all, in: bandZone), slice(none, in: bandZone))
    }

    func testGameCardHandlesRussianAndEmptyProgress() throws {
        let image = try XCTUnwrap(GameCard.picture(
            lines: [],
            beaten: [],
            title: "Гусь в лифте",
            head: "Дочитано до конца.",
            text: "",
            game: "Тише не будет"
        ))
        XCTAssertEqual(image.size, NSSize(width: 1080, height: 1350))
        let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        XCTAssertNotNil(rep.representation(using: .png, properties: [:]))
    }

    func testGameCardWrapSplitsLongHeadings() {
        let font = OnestCascade.ctFont(Bauspiel.Typography.textFace, size: 84)
        XCTAssertEqual(GameCard.wrap("Short", maxWidth: 904, font: font), ["Short"])
        let wrapped = GameCard.wrap("The goose respects me now and forever more in this building.", maxWidth: 904, font: font)
        XCTAssertGreaterThan(wrapped.count, 1)
        XCTAssertEqual(wrapped.joined(separator: " "), "The goose respects me now and forever more in this building.")
    }

    // MARK: - Light and dark mode rendering

    func testDrawingsShowVisibleContrastInLightAndDarkAppearances() throws {
        let lines = [line(.through, height: 0.8), line(.lost, height: 0.2)]

        func resolve(_ color: NSColor, appearance: NSAppearance.Name) -> CGColor {
            var resolved = color.cgColor
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                resolved = color.cgColor
            }
            return resolved
        }

        func contrastingPixels(in rgba: [UInt8], against background: (UInt8, UInt8, UInt8)) -> Int {
            var count = 0
            for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] > 200 {
                let red = abs(Int(rgba[i]) - Int(background.0))
                let green = abs(Int(rgba[i + 1]) - Int(background.1))
                let blue = abs(Int(rgba[i + 2]) - Int(background.2))
                if red + green + blue > 120 { count += 1 }
            }
            return count
        }

        for (scheme, appearanceName, isDark) in [
            (ColorScheme.light, NSAppearance.Name.aqua, false),
            (ColorScheme.dark, NSAppearance.Name.darkAqua, true),
        ] {
            let ink = resolve(Bauspiel.NSPalette.ink, appearance: appearanceName)
            let sheet = resolve(Bauspiel.NSPalette.sheet, appearance: appearanceName)
            let secondary = resolve(Bauspiel.NSPalette.secondary, appearance: appearanceName)
            let edge = resolve(Bauspiel.NSPalette.edge, appearance: appearanceName)
            let live = resolve(Bauspiel.NSPalette.live, appearance: appearanceName)

            // Check the guest, reeds, face, and progress reeds directly in this appearance's palette.
            let stage = GameStage()
            stage.configure(
                guests: [.goose], playing: [], peeks: [.goose: 0.94],
                isLive: false, isActive: true,
                wind: { 0 }, loud: { _ in 0 }, sheet: sheet
            )
            let settled = try XCTUnwrap(stage.snapshot(width: 400, height: 180, at: 1, still: true))
            let fieldPixels = try render(width: 400, height: 180, fill: sheet) { context in
                settled.draw(in: context, paint: ReedField.Paint(ink: ink, sun: live, sunHigh: live))
            }
            let bg = (fieldPixels[0], fieldPixels[1], fieldPixels[2])
            if isDark {
                XCTAssertLessThan(bg.0, 50, "dark sheet should be dark")
            } else {
                XCTAssertGreaterThan(bg.0, 240, "light sheet should be bright")
            }
            XCTAssertGreaterThan(contrastingPixels(in: fieldPixels, against: bg), 1_500, "\(scheme) field + goose")

            let gooseOnly = try render(width: 200, height: 240, fill: sheet) { context in
                GameFolk.drawGuest(
                    .goose, pose: .live(loud: 0, time: 0), isAsleep: false,
                    in: context, rect: CGRect(x: 0, y: 0, width: 200, height: 240), ink: ink, page: sheet
                )
            }
            XCTAssertGreaterThan(contrastingPixels(in: gooseOnly, against: bg), 400, "\(scheme) goose")

            let facePixels = try render(width: 56, height: 56, fill: sheet) { context in
                GameFolk.drawFace(.talks, loud: 0.5, isStill: false, in: context, rect: CGRect(x: 0, y: 0, width: 56, height: 56), ink: ink, page: sheet)
            }
            XCTAssertGreaterThan(contrastingPixels(in: facePixels, against: bg), 150, "\(scheme) face")

            let reedsPixels = try render(width: 134, height: 28, fill: sheet) { context in
                StoryReeds.draw(
                    lines: lines, of: 12, in: context, rect: CGRect(x: 0, y: 0, width: 134, height: 28),
                    ink: ink, secondary: secondary, edge: edge
                )
            }
            XCTAssertGreaterThan(contrastingPixels(in: reedsPixels, against: bg), 80, "\(scheme) story reeds")

            // Hosting the SwiftUI views together on `Bauspiel.Palette.sheet` also produces
            // contrasting foreground pixels in both appearances (not a blank bitmap).
            // `StoryReeds` and `FaceView` render synchronously through SwiftUI Canvas, while
            // `GameField` is checked directly through its settled `StageSnapshot` above because
            // `FieldLayer` starts from bare ground until its display clock advances.
            let stack = VStack(spacing: 12) {
                StoryReeds(lines: lines, of: 12)
                FaceView(.talks) { 0.5 }
                GameField(
                    guests: [.goose], playing: [], peeks: [.goose: 0.94],
                    isLive: false, wind: { 0 }, loud: { _ in 0 }
                )
                .frame(width: 400, height: 180)
            }
            .frame(width: 420, height: 280)
            .background(Bauspiel.Palette.sheet)
            .environment(\.colorScheme, scheme)

            let host = NSHostingView(rootView: stack)
            host.appearance = NSAppearance(named: appearanceName)
            host.frame = NSRect(x: 0, y: 0, width: 420, height: 280)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let cgImage = try XCTUnwrap(bitmap.cgImage)
            let hosted = try render(width: bitmap.pixelsWide, height: bitmap.pixelsHigh) { context in
                context.translateBy(x: 0, y: CGFloat(bitmap.pixelsHigh))
                context.scaleBy(x: 1, y: -1)
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
            }
            let hostedBg = (hosted[0], hosted[1], hosted[2])
            if isDark {
                XCTAssertLessThan(hostedBg.0, 50, "hosted dark sheet")
            } else {
                XCTAssertGreaterThan(hostedBg.0, 240, "hosted light sheet")
            }
            let scaleY = Double(bitmap.pixelsHigh) / 280.0
            let scaleX = Double(bitmap.pixelsWide) / 420.0
            func bandContrast(y: Double, height: Double) -> Int {
                coloredPixels(
                    in: hosted,
                    rect: CGRect(x: 0, y: y * scaleY, width: 420 * scaleX, height: height * scaleY),
                    width: bitmap.pixelsWide
                ) { r, g, b, a in
                    a > 200 && (
                        abs(Int(r) - Int(hostedBg.0))
                        + abs(Int(g) - Int(hostedBg.1))
                        + abs(Int(b) - Int(hostedBg.2))
                    ) > 120
                }
            }
            XCTAssertGreaterThan(bandContrast(y: 0, height: 34), 40, "\(scheme) hosted StoryReeds")
            XCTAssertGreaterThan(bandContrast(y: 34, height: 64), 100, "\(scheme) hosted FaceView")
        }
    }
}

/// A loudness that a test changes while the stage reads it, always on the main thread.
private final class Loudness: @unchecked Sendable {
    var value: Double
    init(_ value: Double) { self.value = value }
}
