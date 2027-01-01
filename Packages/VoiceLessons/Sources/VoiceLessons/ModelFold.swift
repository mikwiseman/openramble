import Foundation

/// What a lesson taught goes into a copy of the model file. The engine that
/// recognizes speech stays as it is and needs no other file.
///
/// A lesson learns, for each block of the encoder, a scale s and a shift t for
/// the 1,024 values that enter it: x * (1 + s) + t. The layer in front of a
/// block ends in a weight and a bias, so the same can be written as
/// weight * (1 + s) and bias * (1 + s) + t. The same as
/// `research/daily-teach/fold.py`, which a test compares byte by byte.
public enum ModelFold {
    /// - Parameter numbers: for each block its scales, then its shifts.
    public static func write(_ numbers: [Float], from model: URL, to: URL) throws {
        let file = try SpeechModelFile(model)
        if case .flag(true)? = file.settings["stt.parakeet.encoder.xscaling"] { throw LessonError.broken("fold-kind") }
        let blocks = try file.integer("stt.parakeet.encoder.n_layers"), width = try file.integer("stt.parakeet.encoder.d_model")
        guard numbers.count == 2 * blocks * width else { throw LessonError.broken("fold-count") }
        for (i, x) in numbers.enumerated() where !(abs(x) < (i / width % 2 == 0 ? 1 : 100)) {        // also if it is no number
            throw LessonError.broken("fold-size")
        }

        let out = try copy(model, to: to)
        defer { try? out.close() }
        func put(_ table: SpeechModelFile.Table, _ data: Data) throws {
            try out.seek(toOffset: UInt64(table.place))
            try out.write(contentsOf: data)
        }

        for block in 0..<blocks {
            let name = block == 0 ? "enc.pre_encode.out" : "enc.blocks.\(block - 1).norm_out"
            guard let weight = file.tables[name + ".weight"], let bias = file.tables[name + ".bias"], bias.kind == SpeechModelFile.floats
            else { throw LessonError.broken("fold-table") }
            let scales = numbers[2 * block * width..<(2 * block + 1) * width], shifts = numbers[(2 * block + 1) * width..<(2 * block + 2) * width]
            if block > 0 {
                guard weight.kind == SpeechModelFile.floats, weight.count == width else { throw LessonError.broken("fold-table") }
                let new = zip(try file.values(name + ".weight"), scales).map { Float(Double($0) * (1 + Double($1))) }
                try put(weight, new.withUnsafeBytes { Data($0) })
            } else {
                // 8-bit weights: a row of 32-value groups for each value, and each group has a step of its own.
                guard weight.kind == SpeechModelFile.eightBits, weight.sizes.count == 2, weight.sizes[1] == width else { throw LessonError.broken("fold-table") }
                let groups = weight.sizes[0] / 32
                var data = Data(file.bytes[weight.place..<weight.place + 34 * groups * width])
                data.withUnsafeMutableBytes { bytes in
                    for (row, scale) in scales.enumerated() {
                        for group in row * groups..<(row + 1) * groups {
                            let step = Half.float(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 34 * group, as: UInt16.self)))
                            bytes.storeBytes(of: Half.half(Float(Double(step) * (1 + Double(scale)))).littleEndian, toByteOffset: 34 * group, as: UInt16.self)
                        }
                    }
                }
                try put(weight, data)
            }
            let new = zip(try file.values(name + ".bias"), zip(scales, shifts)).map { Float(Double($0) * (1 + Double($1.0)) + Double($1.1)) }
            try put(bias, new.withUnsafeBytes { Data($0) })
        }
    }

    /// The same copy with whole tables of 8 bits written anew.
    /// - Parameter new: gets the name of a table and its numbers as the file has them, and gives those it shall have.
    public static func write(tables: [String], from model: URL, to: URL, new: (String, [Float]) throws -> [Float]) throws {
        let file = try SpeechModelFile(model), out = try copy(model, to: to)
        defer { try? out.close() }
        for name in tables {
            guard let table = file.tables[name], table.kind == SpeechModelFile.eightBits else { throw LessonError.broken("fold-table") }
            let numbers = try new(name, try file.values(name))
            guard numbers.count == table.count else { throw LessonError.broken("fold-count") }
            try out.seek(toOffset: UInt64(table.place))
            try out.write(contentsOf: try eightBits(numbers))
        }
    }

    /// Groups of 32 numbers, each with a step of its own: the largest of them is 127 steps.
    static func eightBits(_ numbers: [Float]) throws -> Data {
        guard numbers.allSatisfy({ abs($0) < 65504 }) else { throw LessonError.broken("fold-size") }        // also if one is no number
        var out = Data(count: numbers.count / 32 * 34)
        out.withUnsafeMutableBytes { bytes in
            numbers.withUnsafeBufferPointer { numbers in
                for group in 0..<numbers.count / 32 {
                    var most: Float = 0
                    for i in 0..<32 { most = max(most, abs(numbers[32 * group + i])) }
                    let step = most / 127
                    bytes.storeBytes(of: Half.half(step).littleEndian, toByteOffset: 34 * group, as: UInt16.self)
                    for i in 0..<32 {
                        let value = step > 0 ? (numbers[32 * group + i] / step).rounded(.toNearestOrAwayFromZero) : 0
                        bytes.storeBytes(of: Int8(value), toByteOffset: 34 * group + 2 + i, as: Int8.self)
                    }
                }
            }
        }
        return out
    }

    private static func copy(_ model: URL, to: URL) throws -> FileHandle {
        // On the Mac's own disk format the copy shares what is the same in both.
        // Mark the destination directory and copied file 0600/0700 and excluded
        // from backups before writing the first adapted weight byte.
        let parent = to.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: parent)
        }
        try FileManager.default.copyItem(at: model, to: to)
        _ = try PersonalFilePrivacy.hardenPrivateFile(at: to)
        return try FileHandle(forUpdating: to)
    }
}
