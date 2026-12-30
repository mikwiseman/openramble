import XCTest
@testable import DictationCore

/// Checks on the real output of the model.
///
/// The texts below are not fiction: this is how Parakeet recognized the phrase
/// “You need to make a pull request and run deploy through Sentry”,
/// dictated in Russian. The model writes English words in Cyrillic, and the dictionary
/// exists precisely to return them to their normal appearance.
final class StarterDictionaryTests: XCTestCase {
}

final class ShortRecordingPolicyTests: XCTestCase {
}

/// The sign “do not boost with acoustics” lives in the workpiece data.
final class StarterDictionaryBoostFlagTests: XCTestCase {
}
