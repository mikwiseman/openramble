// fluidaudio-v3-runner --model-dir DIR [--units ane|gpu|cpu] [--idle-ms MS] MANIFEST.jsonl OUT.jsonl
@preconcurrency import CoreML
import FluidAudio
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("fluidaudio-v3-runner: \(message)\n".utf8))
    exit(2)
}

func jsonLine(_ object: [String: Any]) -> Data {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
        fail("cannot encode \(object)")
    }
    return data + Data("\n".utf8)
}

var modelDir = ""
var units = "ane"
var idleMs = 0
var positional: [String] = []
var args = CommandLine.arguments.dropFirst().makeIterator()
while let arg = args.next() {
    switch arg {
    case "--model-dir":
        guard let v = args.next() else { fail("--model-dir needs a value") }
        modelDir = v
    case "--units":
        guard let v = args.next() else { fail("--units needs a value") }
        units = v
    case "--idle-ms":
        guard let v = args.next(), let n = Int(v) else { fail("--idle-ms needs an int") }
        idleMs = n
    default:
        positional.append(arg)
    }
}
guard !modelDir.isEmpty, positional.count == 2 else {
    fail("usage: fluidaudio-v3-runner --model-dir DIR [--units ane|gpu|cpu] [--idle-ms MS] MANIFEST OUT")
}

let config = MLModelConfiguration()
switch units {
case "ane": config.computeUnits = .cpuAndNeuralEngine
case "gpu": config.computeUnits = .cpuAndGPU
case "cpu": config.computeUnits = .cpuOnly
default: fail("unknown units \(units)")
}

guard let manifestText = try? String(contentsOfFile: positional[0], encoding: .utf8) else {
    fail("cannot read manifest")
}
let rows: [(id: String, path: String)] = manifestText.split(separator: "\n").compactMap { line in
    guard
        let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        let id = obj["id"].map({ "\($0)" }),
        let path = obj["path"] as? String
    else { return nil }
    return (id, path)
}

FileManager.default.createFile(atPath: positional[1], contents: nil)
guard let out = FileHandle(forWritingAtPath: positional[1]) else { fail("cannot open output") }

let loadStart = Date()
let models: AsrModels
do {
    models = try await AsrModels.loadLocalOnly(
        from: URL(fileURLWithPath: modelDir), version: .v3, configuration: config
    )
} catch {
    fail("load failed: \(error)")
}
let asr = AsrManager(config: .default)
do {
    try await asr.initialize(models: models)
} catch {
    fail("init failed: \(error)")
}
let loadSeconds = Date().timeIntervalSince(loadStart)
FileHandle.standardError.write(Data("load_seconds \(String(format: "%.3f", loadSeconds))\n".utf8))
out.write(jsonLine([
    "id": "__load__", "load_seconds": loadSeconds, "runner": "FluidAudio CoreML", "units": units,
]))

let converter = AudioConverter()
for (idx, row) in rows.enumerated() {
    let samples: [Float]
    do {
        samples = try converter.resampleAudioFile(URL(fileURLWithPath: row.path))
    } catch {
        fail("cannot read \(row.path): \(error)")
    }
    if idx > 0 && idleMs > 0 {
        try? await Task.sleep(nanoseconds: UInt64(idleMs) * 1_000_000)
    }
    let start = Date()
    let result: ASRResult
    do {
        result = try await asr.transcribe(samples)
    } catch {
        fail("\(row.id): \(error)")
    }
    let wall = Date().timeIntervalSince(start)
    out.write(jsonLine([
        "id": row.id, "text": result.text.trimmingCharacters(in: .whitespacesAndNewlines),
        "audio_seconds": Double(samples.count) / 16_000.0, "wall_seconds": wall,
    ]))
}
try? out.close()
