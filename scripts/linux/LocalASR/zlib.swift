// The one sum that LocalASR's tests take from zlib. For tests on Linux only.
public typealias uInt = UInt32

public func crc32(_ before: UInt, _ bytes: UnsafePointer<UInt8>?, _ count: uInt) -> UInt {
    var sum = ~UInt32(truncatingIfNeeded: before)
    for byte in UnsafeBufferPointer(start: bytes, count: Int(count)) {
        sum ^= UInt32(byte)
        for _ in 0..<8 { sum = sum & 1 == 1 ? sum >> 1 ^ 0xedb8_8320 : sum >> 1 }
    }
    return UInt(~sum)
}
