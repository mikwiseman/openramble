// The two speech models that macOS offers to apps, on saved sounds: no microphone and no window.
//   swiftc -O read_apple.swift -o apple
//   ./apple locales                       what Apple's two readers can read on this Mac
//   ./apple LOCALE LIST.tsv OUT.jsonl     LIST: id <tab> path of a sound, one line each
// Every sound is read by both of Apple's readers:
//   apple-dictation  DictationTranscriber, preset .longDictation (for apps; the microphone key may use another, see results/apple-macos-27.md)
//   apple-speech     SpeechTranscriber, preset .transcription (the newer one, for apps)
// A sound that gives an error is written with an empty text and the error, never left out.
import AVFoundation
import Foundation
import Speech

func say(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func install(_ modules: [any SpeechModule]) async throws {
    if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
        say("downloading Apple's model"); try await request.downloadAndInstall(); say("downloaded")
    }
}

func text(of file: URL, dictation: Bool, locale: Locale) async throws -> String {
    let audio = try AVAudioFile(forReading: file)
    let analyzer: SpeechAnalyzer
    let reading: Task<String, Error>
    if dictation {
        let module = DictationTranscriber(locale: locale, preset: .longDictation)
        reading = Task { var all = ""; for try await r in module.results where r.isFinal { all += String(r.text.characters) }; return all }
        analyzer = SpeechAnalyzer(modules: [module])
    } else {
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        reading = Task { var all = ""; for try await r in module.results where r.isFinal { all += String(r.text.characters) }; return all }
        analyzer = SpeechAnalyzer(modules: [module])
    }
    if let end = try await analyzer.analyzeSequence(from: audio) { try await analyzer.finalizeAndFinish(through: end) }
    else { await analyzer.cancelAndFinishNow() }
    return try await reading.value.trimmingCharacters(in: .whitespacesAndNewlines)
}

let a = CommandLine.arguments
if a.count == 2, a[1] == "locales" {
    print("apple-dictation", await DictationTranscriber.supportedLocales.map(\.identifier).sorted().joined(separator: " "))
    print("apple-speech", await SpeechTranscriber.supportedLocales.map(\.identifier).sorted().joined(separator: " "))
    exit(0)
}
guard a.count == 4 else { print("apple locales | apple LOCALE LIST.tsv OUT.jsonl"); exit(2) }
let locale = Locale(identifier: a[1])
var readers: [Bool] = []
if await DictationTranscriber.supportedLocale(equivalentTo: locale) != nil { readers.append(true) } else { say("apple-dictation can't read \(a[1])") }
if await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil { readers.append(false) } else { say("apple-speech can't read \(a[1])") }
for d in readers {
    if d { try await install([DictationTranscriber(locale: locale, preset: .longDictation)]) }
    else { try await install([SpeechTranscriber(locale: locale, preset: .transcription)]) }
}
FileManager.default.createFile(atPath: a[3], contents: nil)
let out = try FileHandle(forWritingTo: URL(fileURLWithPath: a[3]))
var sounds = 0, failed = 0
for line in try String(contentsOfFile: a[2], encoding: .utf8).split(separator: "\n") {
    let f = line.split(separator: "\t", maxSplits: 1).map(String.init); sounds += 1
    for d in readers {
        let begin = Date()
        var row: [String: Any] = ["id": f[0], "app": d ? "apple-dictation" : "apple-speech", "locale": a[1]]
        do { row["text"] = try await text(of: URL(fileURLWithPath: f[1]), dictation: d, locale: locale) }
        catch { row["text"] = ""; row["error"] = "\(error)"; failed += 1 }
        row["s"] = (Date().timeIntervalSince(begin) * 100).rounded() / 100
        out.write(try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)); out.write(Data("\n".utf8))
    }
}
print("\(sounds) sounds, \(readers.count) readers, \(failed) errors")
