import Foundation

/// The pictures of a take as the lip reader may have them: only those that show the person.
///
/// Whoever sits at a MacBook is near its camera, and somebody behind them is clearly smaller.
/// So a second face is no reason to throw the film away, and neither is one picture in which
/// the finder took a poster for a face: such a picture counts as one without a face. Where two
/// are about as near, or another one takes the place of the first, nobody can tell whose words
/// the lips say, and none are read.
struct LipFilm: Sendable {
    /// How much larger than every other face the person's has to be. A head at one and a half
    /// times the distance looks that much smaller.
    static let nearer = 1.5
    /// How many of all the pictures with a face have to show the person's, and how many may show
    /// one that is about as near: a mistake of the finder, and nobody who sits beside them.
    static let isOne = 0.8, isMistake = 0.05
    /// How much of what was said the mouth has to be seen for.
    static let isEnough = 0.5

    /// The whole take, others left out.
    let snapshot: LipCutTakeSnapshot
    /// Why nothing in it may be read: no picture came, or no face, or not always the same one.
    let problem: LipsReport.Outcome?

    init(_ take: LipCutTakeSnapshot) {
        var people: [Person] = [], unclear: [Int] = [], beside = 0
        for (index, cut) in take.cuts.enumerated() {
            guard let face = cut.faceObservation, face.faceCount > 0 else { continue }
            guard cut.faceSeen, face.isNearest(by: Self.nearer) else {
                unclear.append(index)
                if face.faceCount > 1 { beside += 1 }
                continue
            }
            let same = people.indices.filter { people[$0].last.isFollowed(by: face) }
                .min { people[$0].last.distance(to: face) < people[$1].last.distance(to: face) }
            if same == nil { people.append(Person(last: face)) }
            people[same ?? people.count - 1].add(face, at: index)
        }
        // A cutter that measures no faces has none of them here, and is taken at its word.
        let measured = Double(people.reduce(unclear.count) { $0 + $1.pictures.count })
        let most = people.indices.max { people[$0].pictures.count < people[$1].pictures.count }
        let person = most.map { people.remove(at: $0) }
        if let person {
            beside += people.reduce(0) { $0 + ($1.size * Self.nearer > person.size ? $1.pictures.count : 0) }
        }
        let isSure = person.map {
            Double($0.pictures.count) >= Self.isOne * measured && Double(beside) <= max(1, Self.isMistake * measured)
        } ?? (measured == 0)
        guard isSure, take.seenCount > 0 else {
            snapshot = take
            let hasCompany = take.cuts.contains { ($0.faceObservation?.faceCount ?? 0) > 1 }
            problem = take.cuts.isEmpty ? .noPictures : hasCompany ? .severalFaces : people.isEmpty ? .noFace : .faceJumped
            return
        }
        let others = Set(unclear + people.flatMap(\.pictures))
        snapshot = others.isEmpty ? take : LipCutTakeSnapshot(
            cameraUID: take.cameraUID, audioStartTimestamp: take.audioStartTimestamp,
            audioEndTimestamp: take.audioEndTimestamp,
            cuts: take.cuts.enumerated().map { others.contains($0) ? .unseen(at: $1.timestampSeconds) : $1 }
        )
        problem = nil
    }

    /// Everything from the first picture of the face on. The reader began with that one while
    /// the key was held, and goes on from there only where it finds the same ones here.
    /// - Parameters:
    ///   - start: where the sound starts, on the clock of the pictures.
    ///   - seconds: how long it lasts.
    ///   - enough: how much of that the mouth has to be seen for.
    ///   - fromOpening: whether that is asked only from the camera's first picture on. It can take two seconds to open,
    ///     and nobody looked away then.
    func crops(
        ofSoundFrom start: Double, lasting seconds: Double, enough: Double = isEnough, fromOpening: Bool = false
    ) -> Result<LipCropSequence, LipsReport.Outcome> {
        if let problem { return .failure(problem) }
        let first = snapshot.cuts.lazy.filter { $0.faceSeen && $0.hasReaderCrops }.map(\.timestampSeconds).min()
        guard let first, let crops = LipCropAligner.align(
            cuts: snapshot.cuts, windowStart: first, windowEnd: start + seconds, gridStart: snapshot.audioStartTimestamp
        ) else { return .failure(.noFace) }
        let before = Int(((start - crops.firstFrameTimestamp) * LipCropSequence.targetFPS).rounded())
        let seen = crops.faceSeen.dropFirst(max(0, before)).count { $0 }
        let opened = snapshot.cuts.lazy.map(\.timestampSeconds).min() ?? first
        let counted = fromOpening ? max(enough * (seconds - max(0, opened - start)), Self.least(of: seconds)) : enough * seconds
        return Double(seen) >= counted * LipCropSequence.targetFPS ? .success(crops) : .failure(.noFace)
    }

    /// So much of a take has to be seen however late the camera opened, in seconds. What the lips say to a late film is as
    /// right as ever, only the beginning is missing. But from less than a second they hardly ever read a sentence, and
    /// less than a third of a long one isn't what the person said.
    static func least(of seconds: Double) -> Double { max(min(1, seconds / 2), seconds / 3) }

    /// The longest time of that sound without the mouth: before the camera was awake, or while the person looked away.
    static func gap(in crops: LipCropSequence, from start: Double, lasting seconds: Double) -> Double {
        let before = Int(((start - crops.firstFrameTimestamp) * LipCropSequence.targetFPS).rounded())
        var longest = 0, now = 0
        for index in 0..<max(0, Int(seconds * LipCropSequence.targetFPS)) {
            let picture = index + before
            now = crops.faceSeen.indices.contains(picture) && crops.faceSeen[picture] ? 0 : now + 1
            longest = max(longest, now)
        }
        return Double(longest) / LipCropSequence.targetFPS
    }

    /// One face, followed from picture to picture.
    private struct Person {
        var last: EyesFaceObservation
        private(set) var pictures: [Int] = []
        private var sizes = 0.0

        init(last: EyesFaceObservation) { self.last = last }

        var size: Double { sizes / Double(max(pictures.count, 1)) }

        mutating func add(_ face: EyesFaceObservation, at index: Int) {
            last = face
            pictures.append(index)
            sizes += face.size
        }
    }
}

private extension EyesFaceObservation {
    /// Whether no other face in the picture is about as large. Not known counts as no.
    func isNearest(by factor: Double) -> Bool {
        guard size > 0, faceCount > 1 else { return size > 0 }
        return nextSize.map { size >= factor * $0 } == true
    }

    func distance(to other: EyesFaceObservation) -> Double {
        hypot(other.centerX - centerX, other.centerY - centerY)
    }

    /// Whether the face of a later picture can be the same one.
    func isFollowed(by next: EyesFaceObservation) -> Bool {
        let limits = EyesSteadyFaceGuard.Parameters.asCounted
        return distance(to: next) <= limits.maxJumpFraction * max(min(size, next.size), 1)
            && max(size / next.size, next.size / size) <= limits.maxSizeChangeRatio
    }
}
