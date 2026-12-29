import Foundation

/// Writes a small file of tables (GGUF), as `SpeechModelFile` and the engine read it: every table in whole floats.
public enum NumbersFile {
    public struct Table {
        public let name: String
        /// The fastest size first.
        public let sizes: [Int]
        public let values: [Float]

        public init(_ name: String, _ sizes: [Int], _ values: [Float]) {
            (self.name, self.sizes, self.values) = (name, sizes, values)
        }
    }

    public enum Setting {
        case text(String), number(UInt32), texts([String]), floats([Float]), numbers([UInt32])
    }

    static let step = 64

    public static func data(kind: String, settings: [(String, Setting)] = [], tables: [Table]) -> Data {
        var out = Data("GGUF".utf8)
        func put<T: FixedWidthInteger>(_ x: T) { withUnsafeBytes(of: x.littleEndian) { out.append(contentsOf: $0) } }
        func put(_ text: String) {
            put(UInt64(text.utf8.count))
            out.append(contentsOf: text.utf8)
        }
        func put(list kind: UInt32, _ count: Int) {
            put(UInt32(9))
            put(kind)
            put(UInt64(count))
        }
        func room(_ bytes: Int) -> Int { (bytes + step - 1) / step * step }
        put(UInt32(3))
        put(UInt64(tables.count))
        put(UInt64(settings.count + 2))
        for (name, setting) in [("general.architecture", .text(kind)), ("general.alignment", .number(UInt32(step)))] + settings {
            put(name)
            switch setting {
            case let .text(text):
                put(UInt32(8))
                put(text)
            case let .number(number):
                put(UInt32(4))
                put(number)
            case let .texts(texts):
                put(list: 8, texts.count)
                texts.forEach { put($0) }
            case let .floats(floats):
                put(list: 6, floats.count)
                floats.forEach { put($0.bitPattern) }
            case let .numbers(numbers):
                put(list: 4, numbers.count)
                numbers.forEach { put($0) }
            }
        }
        var place = 0
        for table in tables {
            precondition(table.sizes.reduce(1, *) == table.values.count)
            put(table.name)
            put(UInt32(table.sizes.count))
            for size in table.sizes { put(UInt64(size)) }
            put(UInt32(SpeechModelFile.floats))
            put(UInt64(place))
            place += room(4 * table.values.count)
        }
        out.append(Data(count: room(out.count) - out.count))
        for table in tables {
            table.values.withUnsafeBytes { out.append(contentsOf: $0) }
            out.append(Data(count: room(4 * table.values.count) - 4 * table.values.count))
        }
        return out
    }
}
