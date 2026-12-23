import Foundation
import MLX
import Testing

@testable import LessonTeacher

/// The numbers come from mlx-whisper 0.4.3.
struct MelTests {
    @Test func filtersAreLibrosas() {
        let filters = Mel.filters(tones: 128)
        #expect(filters.count == 128 * 201)
        #expect(filters[1] == 0.012373986653983593)
        #expect(filters[5 * 201 + 4] == 0.006729394197463989)
        #expect(filters[40 * 201 + 30] == 0)
        #expect(filters.max() == 0.04168175)
        #expect(abs(filters.reduce(0, +) - 3.1909857) < 1e-5)
    }

    @Test func pictureOfTwoTones() {
        let sound = (0..<16_000).map { index -> Float in
            let time = Double(index) / 16_000
            return Float(0.3 * sin(2 * .pi * 440 * time) + 0.1 * sin(2 * .pi * 3000 * time))
        }
        let picture = Mel.picture(sound, tones: 128)
        // A second of sound, then the silence behind it.
        #expect(picture.shape == [3100, 128])
        for (row, tone, value) in [
            (0, 0, 0.8056325), (0, 20, 1.2175357), (50, 20, 1.1764687), (50, 27, -0.6255703),
            (100, 20, 1.1236750), (3000, 5, -0.6255703),
        ] as [(Int, Int, Float)] {
            #expect(abs(picture[row, tone].item(Float.self) - value) < 1e-3, "row \(row), tone \(tone)")
        }
    }
}
