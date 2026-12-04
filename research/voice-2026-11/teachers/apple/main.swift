// Apple's on-device recognition (SpeechAnalyzer with SpeechTranscriber, macOS 26 or later)
// over a list of WAV files, one JSON line per file.
//
//   swiftc -O -parse-as-library main.swift -o apple-transcribe
//   ./apple-transcribe status en-US ru-RU he-IL
//   ./apple-transcribe run <locale> <file.list>
//
// `status` only reads what is installed. `run` refuses a locale whose assets are not
// installed and never asks for a download (no AssetInventory request is made).
// SpeechTranscriber runs on the device; it has no server mode.
import AVFoundation
import Foundation
import Speech

@main
struct AppleTranscribe {
    static func emit(_ object: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    static func status(_ identifiers: [String]) async {
        let supported = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
        let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
        for identifier in identifiers {
            let locale = Locale(identifier: identifier)
            let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
            var inventory = "none"
            if let equivalent {
                let module = SpeechTranscriber(locale: equivalent, preset: .transcription)
                inventory = "\(await AssetInventory.status(forModules: [module]))"
            }
            emit(["locale": identifier, "supported_equivalent": equivalent?.identifier(.bcp47) ?? "",
                  "asset_status": inventory])
        }
        emit(["available": SpeechTranscriber.isAvailable, "supported": supported, "installed": installed])
    }

    static func transcribe(_ url: URL, locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let collected = Task {
            var pieces: [String] = []
            for try await result in transcriber.results where result.isFinal {
                pieces.append(String(result.text.characters))
            }
            return pieces
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        if let end = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let pieces = try await collected.value
        return pieces.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func run(_ identifier: String, list: String) async -> Int32 {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)) else {
            emit(["error": "locale \(identifier) is not supported"])
            return 3
        }
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        let state = await AssetInventory.status(forModules: [module])
        let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
        // On this Mac AssetInventory answers `supported` for en-US while installedLocales lists it
        // and its asset is on disk; either one counts as installed.
        guard state == .installed || installed.contains(locale.identifier(.bcp47)) else {
            emit(["error": "assets for \(identifier) are \(state), not installed; no download was requested"])
            return 3
        }
        let paths = (try? String(contentsOfFile: list, encoding: .utf8))?
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty } ?? []
        let started = Date()
        emit(["type": "batch_header", "load_ms": 0.0, "locale": locale.identifier(.bcp47), "asset_status": "\(state)"])
        for path in paths {
            let begin = Date()
            do {
                let text = try await transcribe(URL(fileURLWithPath: path), locale: locale)
                emit(["file": path, "text": text, "total_ms": Date().timeIntervalSince(begin) * 1000])
            } catch {
                emit(["file": path, "text": "", "error": "\(error)", "total_ms": Date().timeIntervalSince(begin) * 1000])
            }
        }
        FileHandle.standardError.write(Data("done in \(Date().timeIntervalSince(started)) s\n".utf8))
        return 0
    }

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        switch args.first {
        case "status":
            await status(Array(args.dropFirst()))
        case "run" where args.count == 3:
            exit(await run(args[1], list: args[2]))
        default:
            FileHandle.standardError.write(Data("usage: apple-transcribe status <locale>... | run <locale> <file.list>\n".utf8))
            exit(2)
        }
    }
}
