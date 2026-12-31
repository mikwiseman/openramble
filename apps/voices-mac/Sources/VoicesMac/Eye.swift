import Foundation

/// What the camera shows now: a small JPEG, and whether a face is in it.
public struct Sight: Equatable, Sendable {
    public var picture: Data
    public var isFaceThere: Bool

    public init(picture: Data, isFaceThere: Bool) {
        (self.picture, self.isFaceThere) = (picture, isFaceThere)
    }
}

/// A film that is ready: an MP4 without sound.
public struct Film: Equatable, Sendable {
    public var file: URL
    /// When its first picture was taken, by the clock of the ear.
    public var began: Double
    public var seconds: Double
    public var pictures: Int
    public var width: Int
    public var height: Int
    /// The share of the pictures looked at in which a face was, 0...1.
    public var faces: Double

    public init(file: URL, began: Double, seconds: Double, pictures: Int, width: Int, height: Int, faces: Double) {
        (self.file, self.began, self.seconds, self.pictures) = (file, began, seconds, pictures)
        (self.width, self.height, self.faces) = (width, height, faces)
    }
}

public enum EyeTrouble: String, Error {
    case notAllowed = "CameraNotAllowedError"
    case notFound = "CameraNotFoundError"
    case broken = "CameraNotReadableError"
}

/// Only the whisper round has one: the game for teaching never sees anybody.
@MainActor
public protocol Eye: AnyObject {
    /// `lost` is called once when the camera goes away by itself.
    func open(lost: @escaping @MainActor () -> Void) async throws
    /// Also ends a film that nobody has asked for yet, and deletes it.
    func close()
    /// Nil before the first picture.
    var sight: Sight? { get }
    /// From now on the pictures are kept, in `file`.
    func film(into file: URL) throws
    func cut() async throws -> Film
}
