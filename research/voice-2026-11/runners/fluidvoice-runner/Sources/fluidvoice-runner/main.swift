// fluidvoice-runner --model pro|mini|pico|v3 --models <folder> [--pro-preprocessor <mlpackage>]
//                   [--lead-in on|off] <manifest.jsonl> <out.jsonl>
//
// Recognizes every row of a manifest with one of FluidVoice's speech models on
// FluidVoice's pinned FluidAudio fork, the way FluidVoice 1.6.13 does it when a
// dictation ends (its `FluidAudioProvider.transcribeFinal`):
//
//   - one `AsrManager` with `ASRConfig.default`;
//   - a take that fits one 15 s window with 0.25 s to spare gets 4,000 zero
//     samples in front (`finalLeadInSamples`), which `--lead-in off` leaves out;
//   - a longer take goes to `transcribe` whole, which is the app's path when its
//     incremental session is not there, and FluidAudio cuts it into windows;
//   - Fluid Speech Pro 1.0.0 gets the replacement audio preprocessor that the
//     app carries in its bundle, on the CPU, as `LocalParakeetModelLoader` does.
//
// Models are read from a local folder and never downloaded. The first output
// row is {"id": "__load__", "load_seconds": ...}. Each later row is
// {"id", "text", "audio_seconds", "wall_seconds"}, where wall_seconds covers
// recognition of samples already in memory.

import CoreML
import FluidAudio
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("fluidvoice-runner: \(message)\n".utf8))
    exit(2)
}

func jsonLine(_ object: [String: Any]) -> Data {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
        fail("cannot encode \(object)")
    }
    return data + Data("\n".utf8)
}

var model = "pro"
var modelsFolder: String?
var proPreprocessor: String?
var leadIn = true
var positional: [String] = []
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--model", "--models", "--pro-preprocessor", "--lead-in":
        guard let value = arguments.next() else { fail("\(argument) needs a value") }
        switch argument {
        case "--model": model = value
        case "--models": modelsFolder = value
        case "--pro-preprocessor": proPreprocessor = value
        default: leadIn = value == "on"
        }
    default: positional.append(argument)
    }
}
guard positional.count == 2, let modelsFolder else {
    fail(
        "usage: fluidvoice-runner --model pro|mini|pico|v3 --models <folder> "
            + "[--pro-preprocessor <mlpackage>] [--lead-in on|off] <manifest.jsonl> <out.jsonl>")
}

let version: AsrModelVersion
switch model {
case "pro": version = .fluidParakeetPro
case "mini": version = .fluidParakeetMini
case "pico": version = .fluidParakeetPico
case "v3": version = .v3
default: fail("unknown model \(model)")
}

guard let manifestText = try? String(contentsOfFile: positional[0], encoding: .utf8) else {
    fail("cannot read manifest")
}
let rows: [(id: String, path: String)] = manifestText.split(separator: "\n").compactMap {
    line -> (id: String, path: String)? in
    guard
        let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        let id = object["id"].map({ "\($0)" }),
        let path = object["path"] as? String
    else { return nil }
    return (id, path)
}
FileManager.default.createFile(atPath: positional[1], contents: nil)
guard let out = FileHandle(forWritingAtPath: positional[1]) else { fail("cannot write \(positional[1])") }

// FluidVoice's constants, from FluidAudioProvider.swift at 1.6.13.
let finalLeadInSamples = 4_000
let windowSamples = 240_000

let loadStart = Date()
var models: AsrModels
do {
    models = try await AsrModels.loadLocalOnly(from: URL(fileURLWithPath: modelsFolder), version: version)
    if version == .fluidParakeetPro {
        guard let proPreprocessor else { fail("--pro-preprocessor is required for pro") }
        let compiled = try await MLModel.compileModel(at: URL(fileURLWithPath: proPreprocessor))
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let preprocessor = try await MLModel.load(contentsOf: compiled, configuration: configuration)
        models = AsrModels(
            encoder: models.encoder,
            preprocessor: preprocessor,
            decoder: models.decoder,
            joint: models.joint,
            configuration: models.configuration,
            vocabulary: models.vocabulary,
            version: models.version,
            splitEncoder: models.splitEncoder
        )
    }
} catch {
    fail("load failed: \(error)")
}
let manager = AsrManager(config: ASRConfig.default)
do {
    try await manager.initialize(models: models)
} catch {
    fail("initialize failed: \(error)")
}
let loadSeconds = Date().timeIntervalSince(loadStart)
FileHandle.standardError.write(Data("load_seconds \(String(format: "%.3f", loadSeconds))\n".utf8))
out.write(
    jsonLine([
        "id": "__load__", "load_seconds": loadSeconds,
        "runner": "FluidAudio fork 386f7195 as FluidVoice 1.6.13 calls it",
        "model": model, "lead_in": leadIn,
    ]))

let converter = AudioConverter()
for row in rows {
    let recorded: [Float]
    do {
        recorded = try converter.resampleAudioFile(URL(fileURLWithPath: row.path))
    } catch {
        fail("cannot read \(row.path): \(error)")
    }
    let usesLeadIn = leadIn && recorded.count + finalLeadInSamples <= windowSamples
    let samples = usesLeadIn ? [Float](repeating: 0, count: finalLeadInSamples) + recorded : recorded
    let start = Date()
    var text = ""
    var failure: String?
    do {
        text = try await manager.transcribe(samples, source: AudioSource.microphone).text
    } catch {
        failure = "\(error)"
    }
    let wall = Date().timeIntervalSince(start)
    var line: [String: Any] = [
        "id": row.id, "text": text, "audio_seconds": Double(recorded.count) / 16_000,
        "wall_seconds": wall,
    ]
    if let failure { line["error"] = failure }
    out.write(jsonLine(line))
}
try? out.close()
