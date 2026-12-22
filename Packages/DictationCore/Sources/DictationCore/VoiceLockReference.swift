import Foundation

/// The known voice a take is compared with, on whatever microphone.
///
/// A person teaches their voice once. Of 189 people heard over four
/// microphones, a voice taught on one kept 80 to 85 % of their words on every
/// other, and 85 % on its own: nothing is worth learning again on a new
/// microphone, and what is not learned cannot be learned wrong. So a take never
/// changes a voice that is known. Only teaching does.
public enum VoiceLockReference {
    /// The voice taught on this microphone (earlier versions kept one for
    /// each), or else the one taught last. `nil` before any voice is known.
    /// - Parameter key: The microphone, as `VoiceLockProfileStore.deviceKey` names it.
    public static func choose(
        from profiles: [String: VoiceLockProfile],
        key: String,
        requiredSeconds: Double = VoiceLockGate.defaultRequiredEnrolledSeconds
    ) -> VoiceLockProfile? {
        if let own = profiles[key], own.isReady(requiredSeconds: requiredSeconds) { return own }
        return profiles.values
            .filter { $0.isReady(requiredSeconds: requiredSeconds) }
            .max { $0.updatedAt < $1.updatedAt }
    }
}
