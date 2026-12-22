import Foundation

/// The known voice a take is compared with.
///
/// Each microphone hears a person a little differently, so Voice Lock learns
/// each one. Until this one is learned, the voice known from another microphone
/// stands in for it: a new headset must neither lose the person's words nor let
/// everyone else's through. Both apps and every place that asks "do we know the
/// voice here?" go through this one rule.
public struct VoiceLockReference: Sendable, Equatable {
    /// How alike a take on a new microphone must be to teach it. Well above the
    /// gate's own threshold: words let through by mistake are one line, a wrong
    /// voice learned by mistake stays. Of 189 people heard over four
    /// microphones, 40 % of their own takes reach it and 0.5 % of others'.
    public static let teachingLikeness: Float = 0.50

    public let profile: VoiceLockProfile
    public let isFromAnotherMicrophone: Bool

    public init(profile: VoiceLockProfile, isFromAnotherMicrophone: Bool) {
        self.profile = profile
        self.isFromAnotherMicrophone = isFromAnotherMicrophone
    }

    /// The voice taught on this microphone, or else the one learned last on
    /// another. `nil` before any voice is known.
    /// - Parameter key: The microphone, as `VoiceLockProfileStore.deviceKey` names it.
    public static func choose(
        from profiles: [String: VoiceLockProfile],
        key: String,
        requiredSeconds: Double = VoiceLockGate.defaultRequiredEnrolledSeconds
    ) -> VoiceLockReference? {
        if let own = profiles[key], own.isReady(requiredSeconds: requiredSeconds) {
            return VoiceLockReference(profile: own, isFromAnotherMicrophone: false)
        }
        return profiles.values
            .filter { $0.isReady(requiredSeconds: requiredSeconds) }
            .max { $0.updatedAt < $1.updatedAt }
            .map { VoiceLockReference(profile: $0, isFromAnotherMicrophone: true) }
    }

    /// Whether a take teaches the microphone it was spoken into. All of it has
    /// to be the known voice, clearly so, in clean sound, on a named microphone.
    public func teaches(
        _ deviceUID: String?,
        _ result: VoiceLockWordFilterResult,
        likeness: Float?,
        stats: VoiceLockAudioStats,
        gate: VoiceLockGate
    ) -> Bool {
        guard isFromAnotherMicrophone, deviceUID != nil, result == .passThrough(.speakerMatched),
              let likeness, likeness >= Self.teachingLikeness else { return false }
        return gate.isCleanEnrollmentCandidate(stats: stats)
    }
}
