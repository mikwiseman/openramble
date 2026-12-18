import Foundation

/// The device kind shown in interface copy ("iPhone" or "iPad"), chosen at run time.
public enum DeviceName {
    public static var current: String {
        #if targetEnvironment(simulator)
        let id = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        #else
        var systemInfo = utsname()
        uname(&systemInfo)
        let id = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        #endif
        return id.hasPrefix("iPad") ? "iPad" : "iPhone"
    }
}
