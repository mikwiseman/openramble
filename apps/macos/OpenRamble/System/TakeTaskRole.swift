import Darwin

/// While a take runs, OpenRamble tells the kernel it is the foreground
/// application, and gives the role back when the take ends.
///
/// A menu bar app is never the app in front, so LaunchServices gives it the
/// default role (or the background role once it has been in front). After the
/// pause that is a take, the engine's CPU decode then wakes on efficiency
/// cores and waits for a core, even at user-interactive QoS and with the
/// take's `ProcessInfo` activity held. The foreground role keeps it on
/// performance cores. Measured on an M4 Pro, 10 Dec 2026, the same engine call
/// after five seconds of a busy "listening" pause: see the pull request that
/// added this type.
///
/// An app already in front is left alone, and one that came to the front
/// during the take keeps the foreground role: in both cases that is the role
/// LaunchServices itself gives.
struct TakeTaskRole {
    private var saved: task_role_t?

    mutating func begin() {
        guard saved == nil, let role = Self.current, role != TASK_FOREGROUND_APPLICATION else { return }
        if Self.set(TASK_FOREGROUND_APPLICATION) { saved = role }
    }

    mutating func end(appIsActive: Bool) {
        guard let role = saved else { return }
        saved = nil
        if !appIsActive { Self.set(role) }
    }

    /// This task's role as the kernel holds it.
    static var current: task_role_t? {
        var policy = task_category_policy_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_category_policy_data_t>.size / MemoryLayout<integer_t>.size)
        var getDefault: boolean_t = 0
        let status = withUnsafeMutablePointer(to: &policy) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_policy_get(mach_task_self_, task_policy_flavor_t(TASK_CATEGORY_POLICY), $0, &count, &getDefault)
            }
        }
        return status == KERN_SUCCESS ? policy.role : nil
    }

    @discardableResult
    static func set(_ role: task_role_t) -> Bool {
        var policy = task_category_policy_data_t(role: role)
        let count = mach_msg_type_number_t(MemoryLayout<task_category_policy_data_t>.size / MemoryLayout<integer_t>.size)
        return withUnsafeMutablePointer(to: &policy) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_policy_set(mach_task_self_, task_policy_flavor_t(TASK_CATEGORY_POLICY), $0, count)
            }
        } == KERN_SUCCESS
    }
}
