// What DictationCore takes from Darwin and Linux has under another name.
@_exported import Glibc
import Foundation

public func pthread_main_np() -> Int32 { Thread.isMainThread ? 1 : 0 }
public func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }
