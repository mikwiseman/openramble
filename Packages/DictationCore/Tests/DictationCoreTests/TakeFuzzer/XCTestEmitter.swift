import Foundation
@testable import DictationCore

/// Formats a shrunk finding as a self-contained, ready-to-paste XCTest method using the real `DictationController`.
public enum XCTestEmitter {
    public static func render(_ finding: TakeShrinker.ShrunkFinding, testName: String? = nil) -> String {
        let spec = finding.spec
        let res = finding.result
        let cause = finding.cause
        let name = testName ?? makeTestName(causeID: cause.id, seed: finding.originalSeed)

        var lines: [String] = []
        lines.append("// Seed: \(finding.originalSeed) | Law: \(finding.violation.law.rawValue) | Cause: \(cause.id) (\(cause.location))")
        lines.append("// Failure: \(finding.violation.detail)")
        lines.append("// Observed paste: \(quoted(res.pastedText)) | History: \(quoted(res.historyText))")
        lines.append("@MainActor")
        lines.append("func \(name)() async throws {")

        let truth = spec.truth
        let script = spec.script
        let sampleCount = truth.totalSamples

        if truth.isStreamed && !truth.segments.isEmpty {
            // Emit complete standalone streamed capture + controller XCTest!
            let seg0Len = truth.segments[0].sampleRange.count
            let seg1Len = truth.segments.count > 1 ? truth.segments[1].sampleRange.count : 0
            let tailLen = max(0, sampleCount - seg0Len - seg1Len)
            lines.append("    actor StreamCapture: AudioCapturing {")
            lines.append("        let url = URL(fileURLWithPath: \"/tmp/fuzz-\(finding.originalSeed).wav\")")
            lines.append("        let s0 = [Float](repeating: \(fmt(Double(truth.segments[0].tagValue))), count: \(seg0Len))")
            if seg1Len > 0 {
                lines.append("        let s1 = [Float](repeating: \(fmt(Double(truth.segments[1].tagValue))), count: \(seg1Len))")
            }
            lines.append("        let tail = [Float](repeating: 0.12, count: \(tailLen))")
            lines.append("        private var sink: (@Sendable ([Float]) -> Void)?")
            lines.append("        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }")
            if seg1Len > 0 {
                lines.append("        func startRecording() async throws -> URL { sink?(s0); sink?(s1); return url }")
                lines.append("        func freezeRecording() async throws -> CapturedRecording { CapturedRecording(url: url, duration: \(fmt(truth.durationSeconds)), samples: s0 + s1 + tail, consumedSampleCount: s0.count + s1.count) }")
            } else {
                lines.append("        func startRecording() async throws -> URL { sink?(s0); return url }")
                lines.append("        func freezeRecording() async throws -> CapturedRecording { CapturedRecording(url: url, duration: \(fmt(truth.durationSeconds)), samples: s0 + tail, consumedSampleCount: s0.count) }")
            }
            lines.append("        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, \(fmt(truth.durationSeconds))) }")
            lines.append("        func abortRecording() async {}")
            lines.append("    }")
            lines.append("    let paste = FakeInserter()")
            let seg0Reply = script.voice51Segments.first ?? script.voice51Whole
            let seg1Reply = script.voice51Segments.count > 1 ? script.voice51Segments[1] : ASRReplyScript(text: "", words: [], usedSpeakerConditioning: true)
            let tailReply = script.voice51Tail ?? ASRReplyScript(text: "", words: [], usedSpeakerConditioning: true)
            lines.append("    let seg0Words: [ASRResult.Word] = \(renderWordArray(seg0Reply.words))")
            if seg1Len > 0 {
                lines.append("    let seg1Words: [ASRResult.Word] = \(renderWordArray(seg1Reply.words))")
            }
            lines.append("    let controller = DictationController(")
            lines.append("        capture: StreamCapture(), transcribe: { _ in throw CancellationError() },")
            lines.append("        transcribeSamples: { chunk in")
            if seg1Len > 0 {
                lines.append("            if chunk.count == \(seg0Len) && chunk.first == \(fmt(Double(truth.segments[0].tagValue))) {")
                lines.append("                return ASRResult(text: \(quoted(seg0Reply.text)), words: seg0Words, audioDuration: \(fmt(Double(seg0Len) / 16_000)), processingDuration: 0, usedSpeakerConditioning: true)")
                lines.append("            }")
                lines.append("            if chunk.count == \(seg1Len) && chunk.first == \(fmt(Double(truth.segments[1].tagValue))) {")
                lines.append("                return ASRResult(text: \(quoted(seg1Reply.text)), words: seg1Words, audioDuration: \(fmt(Double(seg1Len) / 16_000)), processingDuration: 0, usedSpeakerConditioning: true)")
                lines.append("            }")
            } else {
                lines.append("            if chunk.count == \(seg0Len) { return ASRResult(text: \(quoted(seg0Reply.text)), words: seg0Words, audioDuration: \(fmt(Double(seg0Len) / 16_000)), processingDuration: 0, usedSpeakerConditioning: \(seg0Reply.usedSpeakerConditioning)) }")
            }
            lines.append("            return ASRResult(text: \(quoted(tailReply.text)), words: \(renderWordArray(tailReply.words)), audioDuration: Double(chunk.count) / 16_000, processingDuration: 0, usedSpeakerConditioning: \(tailReply.usedSpeakerConditioning))")
            lines.append("        },")
            lines.append("        inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()")
            lines.append("    )")
            if script.voiceLockFilter == .suppressRefusedSegment || script.voiceLockFilter == .suppressAll {
                lines.append("    controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0) }")
            }
            if let cl = script.cleaner, let fin = cl.finishResult {
                lines.append("    final class StubCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {")
                lines.append("        func hear(_: [Float]) {}; func cancel() {}")
                lines.append("        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {")
                lines.append("            let r = ASRResult(text: \(quoted(fin.text)), words: \(renderWordArray(fin.words)), audioDuration: \(fmt(truth.durationSeconds)), processingDuration: 0, usedSpeakerConditioning: true)")
                lines.append("            return CleanedTakeReading(result: r, cleanedSamples: plainSamples)")
                lines.append("        }")
                lines.append("    }")
                lines.append("    controller.voiceCleaner = { VoiceCleanerSource { StubCleaner() } }")
            }
            if let wh = script.whisper {
                let refusedOnly = !truth.refusedSampleRanges.isEmpty && wh.steps.contains(where: { $0.whisperedLong > 0.5 }) && wh.steps.contains(where: { $0.whisperedLong < 0.05 })
                let spokenHigh = wh.steps.map(\.spokenLong).max() ?? 0.02
                let whispHigh = wh.steps.map(\.whisperedLong).max() ?? 0.62
                let wholeSim = wh.spokenWholeSimilarity.map { fmt(Double($0)) } ?? "0.02"
                lines.append("    let whisperVoiceFn: LeadingEarSource.Listener = { samples in")
                if refusedOnly {
                    lines.append("        let rows = (0..<((samples.count + 1279) / 1280)).map { i -> WhisperMode.Step in")
                    lines.append("            let r = samples[i * 1280] == 0.42")
                    lines.append("            return .init(spokenLong: r ? \(fmt(Double(spokenHigh))) : 0.02, whisperedLong: r ? \(fmt(Double(whispHigh))) : 0.02, loudness: r ? 1 : 0, isVoiced: true)")
                    lines.append("        }")
                    lines.append("        return .init(mark: [1], lock: [], whisperSteps: rows, spokenWholeSimilarity: \(wholeSim))")
                } else {
                    lines.append("        let rows = (0..<80).map { i in WhisperMode.Step(spokenLong: 0.35, whisperedLong: 0.65, loudness: Float(i) / 80, isVoiced: true) }")
                    lines.append("        return .init(mark: [1], lock: [], whisperSteps: rows, spokenWholeSimilarity: \(wholeSim))")
                }
                lines.append("    }")
                if wh.onControllerDirectly {
                    lines.append("    controller.whisperVoice = whisperVoiceFn")
                }
                if let ord = wh.ordinaryRetry {
                    lines.append("    let ordWords: [ASRResult.Word] = \(renderWordArray(ord.words, indent: "        "))")
                    lines.append("    controller.transcribeOrdinarySamples = { _ in")
                    lines.append("        ASRResult(text: \(quoted(ord.text)), words: ordWords, audioDuration: \(fmt(truth.durationSeconds)), processingDuration: 0, usedSpeakerConditioning: true)")
                    lines.append("    }")
                }
                if !wh.onControllerDirectly, let ep = script.englishPlain {
                    lines.append("    controller.secondEar = {")
                    lines.append("        var source = SecondEarSource(taught: [], readers: [.english: { s, _ in s.first == 0.21 ? \(optQuoted(ep.prefixText)) : nil }], isEnglish: { _ in true })")
                    lines.append("        source.whisperVoice = whisperVoiceFn")
                    lines.append("        return source")
                    lines.append("    }")
                }
            }
            appendDriverAndAssertions(lines: &lines, finding: finding)
            lines.append("}")
            return lines.joined(separator: "\n")
        }

        // Standard self-contained DictationController XCTest (same style as Review144PasteTests!)
        lines.append("    let capture = FakeCapture(), paste = FakeInserter()")
        lines.append("    await capture.setBufferedSamples([Float](repeating: \(fmt(Double(script.audioAmplitude))), count: \(sampleCount)))")

        let v51Words = renderWordArray(script.voice51Whole.words)
        lines.append("    let firstWords: [ASRResult.Word] = \(v51Words)")
        lines.append("    let controller = DictationController(")
        lines.append("        capture: capture, transcribe: { _ in throw CancellationError() },")
        lines.append("        transcribeSamples: { _ in")
        lines.append("            ASRResult(text: \(quoted(script.voice51Whole.text)), words: firstWords, audioDuration: \(fmt(truth.durationSeconds)), processingDuration: 0.001, usedSpeakerConditioning: \(script.voice51Whole.usedSpeakerConditioning))")
        lines.append("        },")
        lines.append("        inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()")
        lines.append("    )")

        // Configure voice lock filters/gates/pipeline if still present after shrinking
        if script.voiceLockFilter == .suppressAll {
            lines.append("    controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0) }")
        } else if case let .keepIndices(kept) = script.voiceLockFilter {
            lines.append("    controller.filterVoiceLockWords = { _, _ in .keepSubset(keptIndices: \(kept)) }")
        }
        if script.voiceLockGate == .suppressStranger {
            lines.append("    controller.evaluateVoiceLock = { _ in .suppressStranger(score: 0) }")
        }

        // Configure secondEar if used
        if script.englishWriter != nil || script.russianLeading != nil || script.englishPlain != nil || script.russianPlain != nil || script.whisper != nil || script.camera != nil {
            lines.append("    controller.secondEar = {")
            var readerPairs: [String] = []
            if let ep = script.englishPlain {
                readerPairs.append(".english: { _, _ in \(optQuoted(ep.text)) }")
            } else if script.englishWriter != nil || script.camera != nil {
                readerPairs.append(".english: { _, _ in nil }")
            }
            if let rp = script.russianPlain {
                readerPairs.append(".russian: { _, _ in \(optQuoted(rp.text)) }")
            } else if script.russianLeading != nil {
                readerPairs.append(".russian: { _, _ in nil }")
            }
            lines.append("        var source = SecondEarSource(taught: [], readers: [\(readerPairs.joined(separator: ", "))], isEnglish: { _ in true })")
            if let limitMs = script.secondEarLimitMs {
                lines.append("        source.limit = { _ in .milliseconds(\(limitMs)) }")
            }
            if let cam = script.camera {
                let lockExpr = summarizeLockRows(cam.lockRows)
                lines.append("        let lockRows: [Float] = \(lockExpr)")
                lines.append("        var leadingEnglish = LeadingEnglishSource(voice: { _ in .init(mark: [1], lock: lockRows) }, hearAhead: { _, _ in }) { _, _, person in person == nil ? \(optQuoted(cam.everybodyText)) : \(optQuoted(cam.hisText)) }")
                lines.append("        leadingEnglish.patience = .seconds(5)")
                lines.append("        source.leadingEnglish = leadingEnglish")
            } else if let ew = script.englishWriter {
                if ew.isTaught {
                    let lockExpr = summarizeLockRows(ew.lockRows)
                    lines.append("        let lockRows: [Float] = \(lockExpr)")
                    lines.append("        var leadingEnglish = LeadingEnglishSource(voice: { _ in .init(mark: [1], lock: lockRows) }, hearAhead: { _, _ in }) { _, _, person in person == nil ? \(optQuoted(ew.pieceReplies.first ?? nil)) : \(optQuoted(ew.taughtReply)) }")
                } else if ew.pieceReplies.count == 1 {
                    lines.append("        var leadingEnglish = LeadingEnglishSource { _, _ in \(optQuoted(ew.pieceReplies[0])) }")
                } else {
                    let arr = ew.pieceReplies.map { optQuoted($0) }.joined(separator: ", ")
                    lines.append("        let replies: [String?] = [\(arr)]")
                    lines.append("        let idx = MeasurementBox<Int>()")
                    lines.append("        var leadingEnglish = LeadingEnglishSource { _, _ in")
                    lines.append("            let n = idx.get() ?? 0; idx.set(n + 1)")
                    lines.append("            return n < replies.count ? replies[n] : replies.last ?? nil")
                    lines.append("        }")
                }
                lines.append("        leadingEnglish.patience = \(ew.isLate ? ".zero" : ".seconds(5)")")
                lines.append("        source.leadingEnglish = leadingEnglish")
            }
            if let rl = script.russianLeading {
                let secWords = renderWordArray(rl.words)
                let lockSummary = summarizeLockRows(rl.lockRows)
                lines.append("        let secondWords: [ASRResult.Word] = \(secWords)")
                lines.append("        let lockRows: [Float] = \(lockSummary)")
                lines.append("        source.leading = LeadingEarSource(")
                lines.append("            voice: { _ in \(rl.voiceReturnsNil ? "nil" : ".init(mark: [1], lock: lockRows)") },")
                lines.append("            read: { _, pieces, _ in \(rl.returnsNil ? "nil" : "pieces.map { piece in secondWords.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) } }") }")
                lines.append("        )")
            }
            lines.append("        return source")
            lines.append("    }")
        }

        appendDriverAndAssertions(lines: &lines, finding: finding)
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    private static func appendDriverAndAssertions(lines: inout [String], finding: TakeShrinker.ShrunkFinding) {
        let spec = finding.spec
        let res = finding.result
        let truth = spec.truth
        let script = spec.script
        lines.append("    var saved: [String] = []")
        lines.append("    controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }")
        lines.append("    controller.begin(handsFree: false, isEnabled: true, isModelReady: true)")
        lines.append("    for _ in 0..<30_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }")
        lines.append("    controller.stop()")
        lines.append("    for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }")
        lines.append("    let pasted = await paste.insertedTexts")
        if !res.pastedText.isEmpty {
            lines.append("    XCTAssertEqual(saved, pasted)")
        } else {
            lines.append("    XCTAssertEqual(saved.joined(), pasted.joined())")
        }

        switch finding.violation.law {
        case .refusedStrangerNeverLeaks:
            if let bad = truth.refusedStrangerWords.first(where: {
                res.pastedText.lowercased().contains($0.text.lowercased())
                    || res.historyText.lowercased().contains($0.text.lowercased())
            }) {
                lines.append("    XCTAssertFalse(pasted.joined().lowercased().contains(\(quoted(bad.text.lowercased()))), \"refused stranger leaked: \\(pasted)\")")
                lines.append("    XCTAssertFalse(saved.joined().lowercased().contains(\(quoted(bad.text.lowercased()))), \"refused stranger leaked to History: \\(saved)\")")
            } else {
                lines.append("    XCTAssertEqual(pasted.joined(), \"\", \"refused stranger take must stay empty: \\(pasted)\")")
            }
        case .agreedWordAppearsOnce:
            if finding.violation.tag == "agreed_word_duplicated", let tok = extractQuotedToken(finding.violation.detail) {
                lines.append("    let tokens = pasted.joined().lowercased().split { !$0.isLetter && !$0.isNumber && $0 != \"+\" && $0 != \"-\" }.map(String.init)")
                lines.append("    XCTAssertLessThanOrEqual(tokens.filter { $0 == \(quoted(tok)) }.count, 1, \"duplicated token '\(tok)': \\(pasted)\")")
            } else if let tok = extractQuotedToken(finding.violation.detail) {
                lines.append("    let tokens = pasted.joined().lowercased().split { !$0.isLetter && !$0.isNumber && $0 != \"+\" && $0 != \"-\" }.map(String.init)")
                lines.append("    XCTAssertTrue(tokens.contains(\(quoted(tok))), \"missing agreed word '\(tok)': \\(pasted)\")")
            }
        case .criticalTokensPreservedAndOrdered:
            if finding.violation.tag == "phone_plus_lost" {
                lines.append("    XCTAssertTrue(pasted.joined().contains(\"+\"), \"lost '+' prefix: \\(pasted)\")")
            } else if let tok = extractQuotedToken(finding.violation.detail) {
                if finding.violation.tag == "critical_token_reordered" {
                    lines.append("    XCTAssertEqual(pasted.joined().lowercased(), \(quoted(truth.ownerWords.map(\.text).joined(separator: " ").lowercased())), \"order changed: \\(pasted)\")")
                } else {
                    lines.append("    let tokens = pasted.joined().lowercased().split { !$0.isLetter && !$0.isNumber && $0 != \"+\" && $0 != \"-\" }.map(String.init)")
                    lines.append("    XCTAssertTrue(tokens.contains(\(quoted(tok))), \"lost critical token '\(tok)': \\(pasted)\")")
                }
            }
        case .noSpuriousDuplication:
            if let tok = extractQuotedToken(finding.violation.detail) {
                if tok.contains(" ") {
                    lines.append("    XCTAssertFalse(pasted.joined().lowercased().contains(\(quoted(tok))), \"spurious duplication: \\(pasted)\")")
                } else {
                    lines.append("    let tokens = pasted.joined().lowercased().split { !$0.isLetter && !$0.isNumber && $0 != \"+\" && $0 != \"-\" }.map(String.init)")
                    lines.append("    XCTAssertLessThanOrEqual(tokens.filter { $0 == \(quoted(tok)) }.count, 1, \"spurious duplication of '\(tok)': \\(pasted)\")")
                }
            }
        case .wordOrderMatchesTimes:
            if finding.violation.tag == "timestamp_inversion" {
                lines.append("    let outWords = controller.lastTakeWords")
                lines.append("    for i in 1..<outWords.count {")
                lines.append("        XCTAssertLessThanOrEqual(outWords[i - 1].start, outWords[i].start + 0.05, \"output word times went backwards: \\(outWords[i - 1].text)@\\(outWords[i - 1].start)s before \\(outWords[i].text)@\\(outWords[i].start)s\")")
                lines.append("    }")
            } else if finding.violation.tag == "word_order_inversion" {
                let quotedToks = extractAllQuotedTokens(finding.violation.detail)
                if quotedToks.count >= 2 {
                    let a = quotedToks[0].lowercased()
                    let b = quotedToks[1].lowercased()
                    lines.append("    let tokens = pasted.joined().lowercased().split { !$0.isLetter && !$0.isNumber && $0 != \"+\" && $0 != \"-\" }.map(String.init)")
                    lines.append("    if let posA = tokens.firstIndex(of: \(quoted(a))), let posB = tokens.firstIndex(of: \(quoted(b))) {")
                    lines.append("        XCTAssertLessThan(posA, posB, \"word '\(a)' appeared after '\(b)': \\(pasted)\")")
                    lines.append("    } else {")
                    lines.append("        XCTFail(\"expected '\(a)' before '\(b)' in \\(pasted)\")")
                    lines.append("    }")
                } else {
                    lines.append("    XCTFail(\(quoted("Observed: paste=\(res.pastedText) | \(finding.violation.detail)")))")
                }
            } else {
                lines.append("    XCTFail(\(quoted("Observed: paste=\(res.pastedText) | \(finding.violation.detail)")))")
            }
        case .allReadersRightProducesRightText:
            let expected = TextPipeline(mode: script.pipelineMode).run(truth.ownerWords.map(\.text).joined(separator: " ")).output.text
            lines.append("    XCTAssertEqual(pasted.joined().lowercased(), \(quoted(expected.lowercased())))")
        case .silentHelpersMatchVoice51:
            let expected = TextPipeline(mode: script.pipelineMode).run(script.voice51Whole.text).output.text
            lines.append("    XCTAssertEqual(pasted.joined().lowercased(), \(quoted(expected.lowercased())))")
        default:
            lines.append("    XCTFail(\(quoted("Observed: paste=\(res.pastedText) | \(finding.violation.detail)")))")
        }
    }

    private static func extractQuotedToken(_ detail: String) -> String? {
        extractAllQuotedTokens(detail).first
    }

    private static func extractAllQuotedTokens(_ detail: String) -> [String] {
        var out: [String] = []
        var idx = detail.startIndex
        while let first = detail[idx...].firstIndex(of: "\"") {
            let after = detail.index(after: first)
            guard after < detail.endIndex, let second = detail[after...].firstIndex(of: "\"") else { break }
            out.append(String(detail[after..<second]))
            idx = detail.index(after: second)
        }
        return out
    }

    private static func makeTestName(causeID: String, seed: UInt64) -> String {
        let parts = causeID.split(separator: "_").map { part -> String in
            let lower = part.lowercased()
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }
        return "testFuzz\(parts.joined())Seed\(seed)"
    }

    private static func renderWordArray(_ words: [ScriptWord], indent: String = "        ") -> String {
        if words.isEmpty { return "[]" }
        let items = words.map { w in
            "\(indent).init(text: \(quoted(w.text)), start: \(fmt(w.start)), end: \(fmt(w.end)), confidence: \(w.confidence.map { fmt($0) } ?? "nil"))"
        }
        return "[\n\(items.joined(separator: ",\n"))\n    ]"
    }

    private static func summarizeLockRows(_ lock: [Float]) -> String {
        let count = lock.count / 4
        if count == 0 { return "[]" }
        var runs: [(count: Int, vals: [Float])] = []
        for i in 0..<count {
            let row = [
                (lock[4 * i] * 100).rounded() / 100,
                (lock[4 * i + 1] * 100).rounded() / 100,
                (lock[4 * i + 2] * 10).rounded() / 10,
                lock[4 * i + 3],
            ]
            if let last = runs.last, last.vals == row {
                runs[runs.count - 1].count += 1
            } else {
                runs.append((1, row))
            }
        }
        if runs.count <= 4 {
            let items = runs.map { r in
                "(\(r.count), [\(r.vals[0]), \(r.vals[1]), \(r.vals[2]), \(r.vals[3])])"
            }.joined(separator: ", ")
            return "([\(items)] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }"
        }
        // Preserve low-likeness stretches faithfully by compressing into 2-level runs (strong vs weak), wrapped cleanly.
        var bins: [(count: Int, strong: Bool, voiced: Bool, level: Float)] = []
        for i in 0..<count {
            let strong = lock[4 * i] >= 0.4
            let voiced = lock[4 * i + 3] > 0.5
            let level: Float = voiced ? 0.2 : (lock[4 * i + 2] < -1.5 ? -2.4 : -0.5)
            if let last = bins.last, last.strong == strong && last.voiced == voiced && last.level == level {
                bins[bins.count - 1].count += 1
            } else {
                bins.append((1, strong, voiced, level))
            }
        }
        let pairs = bins.map { b -> String in
            let s: Float = b.strong ? 0.7 : 0.02
            let v: Float = b.voiced ? 1 : 0
            return "(\(b.count), [\(s), \(s), \(b.level), \(v)])"
        }.joined(separator: ", ")
        return "([\(pairs)] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }"
    }

    private static func quoted(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    private static func optQuoted(_ s: String?) -> String {
        s.map(quoted) ?? "nil"
    }

    private static func fmt(_ d: Double) -> String {
        String(format: "%.2f", d)
    }
}
