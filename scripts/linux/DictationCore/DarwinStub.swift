// What DictationCore takes from Darwin and Linux has under another name.
@_exported import Glibc
import Foundation

public func pthread_main_np() -> Int32 { Thread.isMainThread ? 1 : 0 }
public func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }

/// Only as LocalASR uses it: a file gets a name that nobody has yet.
public let RENAME_EXCL: Int32 = 4
public func renamex_np(_ from: String, _ to: String, _: UInt32) -> Int32 {
    link(from, to) == 0 ? unlink(from) : -1
}

// Sockets, for the test server that speaks to this machine only.
public func socket(_ family: Int32, _ kind: __socket_type, _ way: Int32) -> Int32 { socket(family, Int32(kind.rawValue), way) }
@discardableResult public func shutdown(_ one: Int32, _ how: Int) -> Int32 { shutdown(one, Int32(how)) }
extension sockaddr_in { public var sin_len: UInt8 { get { 0 } set {} } }
/// Linux decides this for the whole program, not for one socket.
public let SO_NOSIGPIPE: Int32 = { signal(SIGPIPE, SIG_IGN); return SO_KEEPALIVE }()

// What Linux counts or marks in another way. Tests that need the answer are named in KNOWN.
public func removexattr(_: String, _: String, _: Int32) -> Int32 { 0 }
public typealias rusage_info_t = OpaquePointer
public struct rusage_info_v4 { public var ri_phys_footprint: UInt64 = 0; public init() {} }
public let RUSAGE_INFO_V4: Int32 = 4
public func proc_pid_rusage(_: pid_t, _: Int32, _: UnsafeMutablePointer<rusage_info_t?>) -> Int32 { 0 }
