import Foundation

/// The smallest lip file that counts as whole: every table where the engine
/// looks for it, and only zeros in them.
enum LipFile {
    static func write(to url: URL, mark: Float = 0) throws {
        let (c, k, d) = ([16, 16, 32], 3, 16)
        var tables = ""
        var end = 0
        func add(_ name: String, _ shape: [Int]) {
            tables += tables.isEmpty ? "" : ","
            tables += "{\"n\":\"\(name)\",\"s\":[\(shape.map(String.init).joined(separator: ","))],\"o\":\(end)}"
            end += (shape.reduce(1, *) * 4 + 63) & ~63
        }
        func layer(_ name: String, _ shape: [Int], out: Int) {
            add("\(name).w", shape)
            add("\(name).b", [out])
        }
        func block(_ name: String, _ look: [Int], _ width: Int) {
            layer("\(name).dw", look + [width], out: width)
            layer("\(name).up", [3 * width, width], out: 3 * width)
            layer("\(name).dn", [width, 3 * width], out: width)
        }
        layer("stem", [c[0], 80], out: c[0])
        layer("down1", [c[1], 4 * c[0]], out: c[1])
        layer("down2", [c[2], 9 * c[1]], out: c[2])
        for (stage, width) in c.enumerated() { block("s\(stage).0", [k, k], width) }
        layer("look", [5, 5, c[2]], out: c[2])
        layer("proj", [d, c[2]], out: d)
        layer("half", [d, 2 * d], out: d)
        block("t.0", [9], d)

        let head = Data("{\"C\":[16,16,32],\"N\":[1,1,1],\"K\":[3,3,3],\"D\":\(d),\"TB\":1,\"t\":[\(tables)]}".utf8)
        var data = Data("EYES0001".utf8)
        withUnsafeBytes(of: UInt32(head.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(head)
        let start = (data.count + 63) & ~63
        data.append(Data(count: start + end - data.count))
        withUnsafeBytes(of: mark) { data.replaceSubrange(start..<start + 4, with: $0) }
        try data.write(to: url)
    }
}
