import Foundation

public enum LessonError: Error, Equatable {
    /// A file is missing, or not what it should be. The text is a short code for the technical log.
    case broken(String)
}

/// The model file that recognizes speech (GGUF), opened to be read: where every
/// table of numbers lies, and what the file says about itself. The file stays
/// on the disk; only what is asked for comes into memory.
public final class SpeechModelFile: @unchecked Sendable {
    public struct Table: Equatable, Sendable {
        /// The fastest size first, as the file has them.
        public let sizes: [Int]
        public let kind: Int
        /// Where its first byte lies in the file.
        public let place: Int

        public var count: Int { sizes.reduce(1, *) }
    }

    public enum Setting: Equatable, Sendable {
        case number(Double), flag(Bool), text(String), list([Setting])
    }

    public static let floats = 0, halves = 1, eightBits = 8

    public let tables: [String: Table]
    public let settings: [String: Setting]
    public let bytes: UnsafeRawBufferPointer
    private let mapped: Mapped

    public init(_ url: URL) throws {
        let mapped = try Mapped(url)
        var reader = Reader(bytes: mapped.bytes)
        let (tables, settings) = try reader.head()
        for table in tables.values where table.place + Self.length(table) > mapped.bytes.count {
            throw LessonError.broken("model-short")
        }
        (self.tables, self.settings, self.mapped, bytes) = (tables, settings, mapped, mapped.bytes)
    }

    /// The file's bytes in memory. They are given back in one place only, here:
    /// a second `munmap` would take away whatever lies there by then.
    private final class Mapped {
        let bytes: UnsafeRawBufferPointer

        init(_ url: URL) throws {
            guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd(), size > 64,
                  let start = mmap(nil, Int(size), PROT_READ, MAP_PRIVATE, handle.fileDescriptor, 0), start != MAP_FAILED
            else { throw LessonError.broken("model-open") }
            bytes = UnsafeRawBufferPointer(start: start, count: Int(size))
        }

        deinit { munmap(UnsafeMutableRawPointer(mutating: bytes.baseAddress), bytes.count) }
    }

    static func length(_ table: Table) -> Int {
        switch table.kind {
        case floats: table.count * 4
        case halves: table.count * 2
        case eightBits: table.count / 32 * 34
        default: 0
        }
    }

    public func number(_ name: String) throws -> Double {
        guard case let .number(x)? = settings[name] else { throw LessonError.broken("model-setting") }
        return x
    }

    public func integer(_ name: String) throws -> Int { Int(try number(name)) }

    /// A table as plain floats, in the order of the file.
    public func values(_ name: String) throws -> [Float] {
        try values(name, from: 0, count: tables[name]?.count ?? 0)
    }

    /// Some of a table's numbers. In a table of 8 bits both ends must be at a multiple of 32.
    public func values(_ name: String, from first: Int, count: Int) throws -> [Float] {
        guard let table = tables[name], first >= 0, first + count <= table.count else { throw LessonError.broken("model-table") }
        let from = bytes.baseAddress! + table.place
        switch table.kind {
        case Self.floats:
            return [Float](unsafeUninitializedCapacity: count) { out, filled in
                memcpy(out.baseAddress!, from + 4 * first, count * 4)
                filled = count
            }
        case Self.halves:
            return (first..<first + count).map {
                Half.float(UInt16(littleEndian: from.loadUnaligned(fromByteOffset: 2 * $0, as: UInt16.self)))
            }
        case Self.eightBits:
            // Groups of 32 values: a half float that says how much one step is, and 32 steps.
            guard first % 32 == 0, count % 32 == 0 else { throw LessonError.broken("model-table") }
            return [Float](unsafeUninitializedCapacity: count) { out, filled in
                for group in 0..<count / 32 {
                    let at = from + 34 * (first / 32 + group)
                    let step = Half.float(UInt16(littleEndian: at.loadUnaligned(as: UInt16.self)))
                    for i in 0..<32 {
                        out[32 * group + i] = Float(at.load(fromByteOffset: 2 + i, as: Int8.self)) * step
                    }
                }
                filled = count
            }
        default:
            throw LessonError.broken("model-kind")
        }
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var at = 0

        mutating func take<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard at + size <= bytes.count else { throw LessonError.broken("model-head") }
            defer { at += size }
            return T(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: T.self))
        }

        mutating func text() throws -> String {
            let length = Int(clamping: try take(UInt64.self))
            guard length <= bytes.count - at else { throw LessonError.broken("model-head") }
            defer { at += length }
            return String(decoding: bytes[at..<at + length], as: UTF8.self)
        }

        mutating func value(_ kind: UInt32) throws -> Setting {
            switch kind {
            case 0: .number(Double(try take(UInt8.self)))
            case 1: .number(Double(try take(Int8.self)))
            case 2: .number(Double(try take(UInt16.self)))
            case 3: .number(Double(try take(Int16.self)))
            case 4: .number(Double(try take(UInt32.self)))
            case 5: .number(Double(try take(Int32.self)))
            case 6: .number(Double(Float(bitPattern: try take(UInt32.self))))
            case 7: .flag(try take(UInt8.self) != 0)
            case 8: .text(try text())
            case 9: try list()
            case 10: .number(Double(try take(UInt64.self)))
            case 11: .number(Double(try take(Int64.self)))
            case 12: .number(Double(bitPattern: try take(UInt64.self)))
            default: throw LessonError.broken("model-head")
            }
        }

        mutating func list() throws -> Setting {
            let kind = try take(UInt32.self), count = Int(clamping: try take(UInt64.self))
            guard count <= bytes.count else { throw LessonError.broken("model-head") }
            var out: [Setting] = []
            out.reserveCapacity(count)
            for _ in 0..<count { out.append(try value(kind)) }
            return .list(out)
        }

        mutating func head() throws -> ([String: Table], [String: Setting]) {
            guard try take(UInt32.self) == 0x4655_4747 else { throw LessonError.broken("model-head") }        // "GGUF"
            _ = try take(UInt32.self)
            let tables = try take(UInt64.self), count = try take(UInt64.self)
            guard tables < 100_000, count < 100_000 else { throw LessonError.broken("model-head") }
            var settings: [String: Setting] = [:]
            for _ in 0..<count {
                let name = try text()
                settings[name] = try value(try take(UInt32.self))
            }
            var found: [(String, [Int], Int, Int)] = []
            for _ in 0..<tables {
                let name = try text()
                var sizes: [Int] = []
                for _ in 0..<min(8, try take(UInt32.self)) { sizes.append(Int(clamping: try take(UInt64.self))) }
                found.append((name, sizes, Int(try take(UInt32.self)), Int(clamping: try take(UInt64.self))))
            }
            var step = 32
            if case let .number(x)? = settings["general.alignment"], x >= 1 { step = Int(x) }
            let start = (at + step - 1) / step * step
            var out: [String: Table] = [:]
            for (name, sizes, kind, place) in found {
                guard place < bytes.count, sizes.allSatisfy({ $0 > 0 && $0 < 1 << 32 }) else { throw LessonError.broken("model-head") }
                out[name] = Table(sizes: sizes, kind: kind, place: start + place)
            }
            return (out, settings)
        }
    }
}

/// Half floats by hand, because Swift has none on Intel Macs, where the app runs too.
public enum Half {
    public static func float(_ half: UInt16) -> Float {
        let sign = UInt32(half & 0x8000) << 16, power = UInt32(half >> 10 & 0x1F), rest = UInt32(half & 0x3FF)
        switch power {
        case 0: return (sign == 0 ? 1 : -1) * Float(rest) * 0x1p-24
        case 31: return Float(bitPattern: sign | 0x7F80_0000 | rest << 13)
        default: return Float(bitPattern: sign | (power + 112) << 23 | rest << 13)
        }
    }

    /// The nearest half float; of two that are equally near, the even one.
    public static func half(_ x: Float) -> UInt16 {
        let sign: UInt16 = x.sign == .minus ? 0x8000 : 0, size = abs(x)
        if x.isNaN { return 0x7E00 }
        if size >= 65520 { return sign | 0x7C00 }
        if size < 0x1p-14 { return sign | UInt16((size * 0x1p24).rounded(.toNearestOrEven)) }
        let bits = size.bitPattern - (112 << 23)
        let up = bits >> 13, rest = bits & 0x1FFF
        return sign | UInt16(up + (rest > 0x1000 || rest == 0x1000 && up & 1 == 1 ? 1 : 0))
    }
}
