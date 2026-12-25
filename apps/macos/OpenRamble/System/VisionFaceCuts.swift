// The mouth in one picture of the camera: how far it is open, how wide it is,
// and an 18x14 grey cut of it. Apple's Vision finds the face.
//
// The measures are the ones the matcher's weights were taught with, so a change
// here needs weights taught again.
import CoreGraphics
import CoreVideo
import Foundation
import Vision

// MARK: - Basic Geometry & Image Types

public struct Point2D: Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ cgPoint: CGPoint) {
        self.x = Double(cgPoint.x)
        self.y = Double(cgPoint.y)
    }

    public func distance(to other: Point2D) -> Double {
        hypot(other.x - x, other.y - y)
    }

    public static func + (lhs: Point2D, rhs: Point2D) -> Point2D {
        Point2D(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: Point2D, rhs: Point2D) -> Point2D {
        Point2D(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func * (lhs: Point2D, rhs: Double) -> Point2D {
        Point2D(x: lhs.x * rhs, y: lhs.y * rhs)
    }
}

public struct Rect2D: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var area: Double { max(width, 0) * max(height, 0) }
}

public struct GrayImage: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width > 0 && height > 0, "GrayImage dimensions must be positive")
        precondition(pixels.count == width * height, "GrayImage pixel count mismatch")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public subscript(x: Int, y: Int) -> UInt8 {
        pixels[y * width + x]
    }

    /// A BGRA picture in the greys of OpenCV's `COLOR_BGR2GRAY`, nil in any other format.
    public static func fromPixelBuffer(_ pixelBuffer: CVPixelBuffer) -> GrayImage? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let src = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: width * height)
        out.withUnsafeMutableBufferPointer { (dst: inout UnsafeMutableBufferPointer<UInt8>) in
            for y in 0..<height {
                let sRow = y * stride
                let dRow = y * width
                for x in 0..<width {
                    let p = sRow + x * 4
                    let b = Int(src[p])
                    let g = Int(src[p + 1])
                    let r = Int(src[p + 2])
                    let grey: Int = r * 4899 + g * 9617 + b * 1868
                    dst[dRow + x] = UInt8((grey + 8192) >> 14)
                }
            }
        }
        return GrayImage(width: width, height: height, pixels: out)
    }
}

// MARK: - Face Landmarks & Detection Result

/// Raw landmark points in top-left upright, non-mirrored image pixel coordinates.
public struct RawFaceLandmarks: Sendable, Equatable {
    public let boundingBox: Rect2D
    public let confidence: Float
    public let leftEye: [Point2D]
    public let rightEye: [Point2D]
    public let outerLips: [Point2D]
    public let innerLips: [Point2D]
    public let faceContour: [Point2D]

    public init(
        boundingBox: Rect2D,
        confidence: Float = 1,
        leftEye: [Point2D],
        rightEye: [Point2D],
        outerLips: [Point2D],
        innerLips: [Point2D],
        faceContour: [Point2D] = []
    ) {
        self.boundingBox = boundingBox
        self.confidence = confidence
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.outerLips = outerLips
        self.innerLips = innerLips
        self.faceContour = faceContour
    }
}

/// Structured face/mouth geometry derived from Vision (or synthetic) landmarks,
/// in top-left upright, non-mirrored image pixel coordinates.
public struct FaceDetection: Sendable, Equatable {
    public let boundingBox: Rect2D
    public let confidence: Float

    public let mouthLeft: Point2D
    public let mouthRight: Point2D
    /// Midpoint of mouth corners matching `faces.py` (`(L[61] + L[291]) / 2`).
    public let mouthCenter: Point2D
    public let innerTop: Point2D
    public let innerBottom: Point2D

    /// Rotation-invariant cheek-to-cheek face width (from faceContour along eye axis, fallback to boundingBox.width).
    public let faceWidth: Double
    /// Rotation-invariant forehead-to-chin face height (1.6 * eyeMid->chin from faceContour, fallback to boundingBox.height).
    public let faceHeight: Double

    /// Perpendicular inner mouth opening in the mouth's own frame (immune to horizontal skew between top/bottom points).
    public var mouthOpeningPixels: Double {
        let span = max(mouthLeft.distance(to: mouthRight), 1.0)
        let ux = (mouthRight.x - mouthLeft.x) / span
        let uy = (mouthRight.y - mouthLeft.y) / span
        let dx = innerBottom.x - innerTop.x
        let dy = innerBottom.y - innerTop.y
        return max(0.0, -dx * uy + dy * ux)
    }

    public var mouthWidthPixels: Double { mouthLeft.distance(to: mouthRight) }

    /// Matches `own.py`: `geo[:, 0] / geo[:, 2]` (inner mouth opening / face height).
    public var normalizedOpening: Double { mouthOpeningPixels / max(faceHeight, 1e-6) }
    /// Matches `own.py`: `geo[:, 1] / geo[:, 4]` (mouth width / face width).
    public var normalizedWidth: Double { mouthWidthPixels / max(faceWidth, 1e-6) }

    /// Pure geometry extraction from raw landmark points (used by both Vision and unit tests).
    public static func from(raw: RawFaceLandmarks) -> FaceDetection? {
        guard !raw.leftEye.isEmpty, !raw.rightEye.isEmpty,
              raw.outerLips.count > 3, raw.innerLips.count > 3 else {
            return nil
        }

        // Left and right in the picture, whichever eye the finder calls the left one:
        // the wrong way round, the chin would lie above the eyes.
        let eyes = [centroid(of: raw.leftEye), centroid(of: raw.rightEye)].sorted { $0.x < $1.x }
        let (leftEye, rightEye) = (eyes[0], eyes[1])
        let eyeMid = (leftEye + rightEye) * 0.5

        // Face-local horizontal axis (viewer left -> viewer right) and downward axis (forehead -> chin).
        let rawEyeVec = rightEye - leftEye
        let eyeLen = hypot(rawEyeVec.x, rawEyeVec.y)
        let (ex, ey): (Double, Double) = eyeLen > 1e-3 ? (rawEyeVec.x / eyeLen, rawEyeVec.y / eyeLen) : (1.0, 0.0)
        let (fx, fy) = (-ey, ex)

        // Pick mouth corners along the face's own eye axis so tilted heads stay consistent.
        guard let mouthLeft = raw.outerLips.min(by: { ($0.x * ex + $0.y * ey) < ($1.x * ex + $1.y * ey) }),
              let mouthRight = raw.outerLips.max(by: { ($0.x * ex + $0.y * ey) < ($1.x * ex + $1.y * ey) }) else {
            return nil
        }
        let mouthCenter = (mouthLeft + mouthRight) * 0.5

        // Above and below in the mouth's own frame so opening is invariant to head tilt.
        let mouthSpan = max(mouthLeft.distance(to: mouthRight), 1.0)
        let ux = (mouthRight.x - mouthLeft.x) / mouthSpan
        let uy = (mouthRight.y - mouthLeft.y) / mouthSpan

        func verticalEdges(_ list: [Point2D]) -> (Point2D, Point2D) {
            let projected = list.map { p -> (Point2D, Double, Double) in
                let dx = p.x - mouthLeft.x
                let dy = p.y - mouthLeft.y
                let along = dx * ux + dy * uy
                let down = -dx * uy + dy * ux
                return (p, along, down)
            }
            let central = projected.filter { $0.1 > mouthSpan * 0.3 && $0.1 < mouthSpan * 0.7 }
            let use = central.count >= 2 ? central : projected
            let top = use.min(by: {
                if abs($0.2 - $1.2) > 1e-9 { return $0.2 < $1.2 }
                return abs($0.1 - mouthSpan * 0.5) < abs($1.1 - mouthSpan * 0.5)
            })!.0
            let bottom = use.max(by: {
                if abs($0.2 - $1.2) > 1e-9 { return $0.2 < $1.2 }
                return abs($0.1 - mouthSpan * 0.5) > abs($1.1 - mouthSpan * 0.5)
            })!.0
            return (top, bottom)
        }

        let (innerTop, innerBottom) = verticalEdges(raw.innerLips)

        // Rotation-invariant face width & height from faceContour (fallback to boundingBox).
        var faceWidth = max(raw.boundingBox.width, 1.0)
        var faceHeight = max(raw.boundingBox.height, 1.0)
        if raw.faceContour.count >= 3 {
            var minU = Double.greatestFiniteMagnitude
            var maxU = -Double.greatestFiniteMagnitude
            var maxDown = -Double.greatestFiniteMagnitude
            for p in raw.faceContour {
                let u = p.x * ex + p.y * ey
                if u < minU { minU = u }
                if u > maxU { maxU = u }
                let down = (p.x - eyeMid.x) * fx + (p.y - eyeMid.y) * fy
                if down > maxDown { maxDown = down }
            }
            if maxU - minU > 1.0 { faceWidth = maxU - minU }
            if maxDown > 1.0 { faceHeight = maxDown * 1.6 }
        }

        return FaceDetection(
            boundingBox: raw.boundingBox,
            confidence: raw.confidence,
            mouthLeft: mouthLeft,
            mouthRight: mouthRight,
            mouthCenter: mouthCenter,
            innerTop: innerTop,
            innerBottom: innerBottom,
            faceWidth: faceWidth,
            faceHeight: faceHeight
        )
    }

    private static func centroid(of points: [Point2D]) -> Point2D {
        let inv = 1.0 / Double(points.count)
        var sx = 0.0
        var sy = 0.0
        for p in points {
            sx += p.x
            sy += p.y
        }
        return Point2D(x: sx * inv, y: sy * inv)
    }
}

// MARK: - Finding the Face

public struct VisionFaceFinder: Sendable {
    public let constellation: VNRequestFaceLandmarksConstellation

    public init(constellation: VNRequestFaceLandmarksConstellation = .constellation76Points) {
        self.constellation = constellation
    }

    /// Deterministic primary face selector: largest bounding-box area, then highest confidence, then leftmost x.
    public static func selectPrimaryFace(from candidates: [FaceDetection]) -> FaceDetection? {
        candidates.max { a, b in
            let areaA = a.boundingBox.area
            let areaB = b.boundingBox.area
            if abs(areaA - areaB) > 1e-6 { return areaA < areaB }
            if a.confidence != b.confidence { return a.confidence < b.confidence }
            return a.boundingBox.x > b.boundingBox.x
        }
    }

    private func decodeObservations(_ results: [VNFaceObservation], width: Int, height: Int) -> [FaceDetection] {
        let w = Double(width)
        let h = Double(height)
        let size = CGSize(width: width, height: height)

        func topLeftPoints(_ region: VNFaceLandmarkRegion2D?) -> [Point2D] {
            guard let region, region.pointCount > 0 else { return [] }
            return region.pointsInImage(imageSize: size).map { p in
                Point2D(x: Double(p.x), y: h - Double(p.y))
            }
        }

        var detections: [FaceDetection] = []
        detections.reserveCapacity(results.count)
        for face in results {
            guard let marks = face.landmarks else { continue }
            let b = face.boundingBox
            let box = Rect2D(
                x: Double(b.minX) * w,
                y: (1.0 - Double(b.maxY)) * h,
                width: Double(b.width) * w,
                height: Double(b.height) * h
            )
            let raw = RawFaceLandmarks(
                boundingBox: box,
                confidence: face.confidence,
                leftEye: topLeftPoints(marks.leftEye),
                rightEye: topLeftPoints(marks.rightEye),
                outerLips: topLeftPoints(marks.outerLips),
                innerLips: topLeftPoints(marks.innerLips),
                faceContour: topLeftPoints(marks.faceContour)
            )
            if let det = FaceDetection.from(raw: raw) {
                detections.append(det)
            }
        }
        return detections
    }

    /// The largest face in an upright picture that isn't mirrored.
    public func detectPrimary(in pixelBuffer: CVPixelBuffer) throws -> FaceDetection? {
        let request = VNDetectFaceLandmarksRequest()
        request.constellation = constellation
        try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up).perform([request])
        return Self.selectPrimaryFace(from: decodeObservations(
            request.results ?? [],
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        ))
    }
}

// MARK: - Cutting Out the Mouth

public enum TemporalFilter {
    public static func median(_ values: [Double]) -> Double {
        precondition(!values.isEmpty)
        let s = values.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : 0.5 * (s[m - 1] + s[m])
    }
}

public enum ImageSampler {
    @inline(__always)
    private static func bilinearPixel(_ img: GrayImage, x: Double, y: Double, borderValue: Double) -> Double {
        let x0 = Int(floor(x))
        let y0 = Int(floor(y))
        let fx = x - Double(x0)
        let fy = y - Double(y0)
        let x1 = x0 + 1
        let y1 = y0 + 1

        @inline(__always)
        func at(_ ix: Int, _ iy: Int) -> Double {
            if ix < 0 || ix >= img.width || iy < 0 || iy >= img.height { return borderValue }
            return Double(img.pixels[iy * img.width + ix])
        }

        let top = at(x0, y0) * (1.0 - fx) + at(x1, y0) * fx
        let bot = at(x0, y1) * (1.0 - fx) + at(x1, y1) * fx
        return top * (1.0 - fy) + bot * fy
    }

    /// Samples an axis-aligned box `[left, right] x [top, bottom]` into `(outWidth, outHeight)`.
    /// Uses exact area-box averaging when downscaling (`step > 1.5`, matching `faces.py` `INTER_AREA`)
    /// and bilinear sampling otherwise (`INTER_LINEAR`), zero-padded with `borderValue` outside bounds.
    public static func cropAxisAligned(
        _ img: GrayImage,
        left: Double,
        top: Double,
        right: Double,
        bottom: Double,
        outWidth: Int,
        outHeight: Int,
        borderValue: UInt8 = 0
    ) -> GrayImage {
        let stepX = (right - left) / Double(outWidth)
        let stepY = (bottom - top) / Double(outHeight)
        let useArea = stepX > 1.5 || stepY > 1.5
        let pad = Double(borderValue)
        var out = [UInt8](repeating: borderValue, count: outWidth * outHeight)

        if useArea {
            let areaInv = 1.0 / max(stepX * stepY, 1e-12)
            for v in 0..<outHeight {
                let sy0 = top + Double(v) * stepY
                let sy1 = sy0 + stepY
                let iyStart = Int(floor(sy0))
                let iyEnd = Int(ceil(sy1))
                for u in 0..<outWidth {
                    let sx0 = left + Double(u) * stepX
                    let sx1 = sx0 + stepX
                    let ixStart = Int(floor(sx0))
                    let ixEnd = Int(ceil(sx1))
                    var sum = 0.0
                    for iy in iyStart..<iyEnd {
                        let wy = min(Double(iy + 1), sy1) - max(Double(iy), sy0)
                        if wy <= 0 { continue }
                        let rowIn = iy >= 0 && iy < img.height
                        let rowBase = iy * img.width
                        for ix in ixStart..<ixEnd {
                            let wx = min(Double(ix + 1), sx1) - max(Double(ix), sx0)
                            if wx <= 0 { continue }
                            let val = (rowIn && ix >= 0 && ix < img.width) ? Double(img.pixels[rowBase + ix]) : pad
                            sum += val * wx * wy
                        }
                    }
                    let clamped = min(max(Int((sum * areaInv).rounded()), 0), 255)
                    out[v * outWidth + u] = UInt8(clamped)
                }
            }
        } else {
            for v in 0..<outHeight {
                let sy = top + Double(v) * stepY
                for u in 0..<outWidth {
                    let sx = left + Double(u) * stepX
                    let val = bilinearPixel(img, x: sx, y: sy, borderValue: pad)
                    out[v * outWidth + u] = UInt8(min(max(Int(val.rounded()), 0), 255))
                }
            }
        }
        return GrayImage(width: outWidth, height: outHeight, pixels: out)
    }

    /// Exact 4x4 block area average (matches `cv2.resize(q[24:80, 12:84], (18, 14), INTER_AREA)`).
    public static func downsample4x4(_ img: GrayImage) -> GrayImage {
        precondition(img.width % 4 == 0 && img.height % 4 == 0)
        let outW = img.width / 4
        let outH = img.height / 4
        var out = [UInt8](repeating: 0, count: outW * outH)
        for r in 0..<outH {
            for c in 0..<outW {
                var sum = 0
                for dy in 0..<4 {
                    let rowBase = (r * 4 + dy) * img.width + c * 4
                    sum += Int(img.pixels[rowBase])
                        + Int(img.pixels[rowBase + 1])
                        + Int(img.pixels[rowBase + 2])
                        + Int(img.pixels[rowBase + 3])
                }
                out[r * outW + c] = UInt8((sum + 8) >> 4)
            }
        }
        return GrayImage(width: outW, height: outH, pixels: out)
    }
}

public struct MouthMatcherFrame: Sendable, Equatable {
    /// How far the lips are apart, in face heights.
    public let opening: Float
    /// From corner to corner of the mouth, in face widths.
    public let width: Float
    /// 18x14 greys of the mouth.
    public let mouth18x14: GrayImage
    /// The part of the picture they were made from.
    public let sourceBox: Rect2D
}

public struct MouthMatcherCutter: Sendable {
    /// The cut's half height for a face one wide is half of `ratioScale` times the mouth's width.
    static let ratioScale = 2.13
    static let ratios = 0.45...1.10

    public init() {}

    static func ratio(_ d: FaceDetection) -> Double {
        ratioScale * d.mouthWidthPixels / max(d.faceWidth, 1e-6)
    }

    /// Cuts the mouth out of one picture. What is known from the pictures before
    /// (`faceWidth`, `center`, `ratio`) steadies the cut; the measures are always this picture's.
    public func cutSingleFrame(
        frame: GrayImage,
        detection d: FaceDetection,
        faceWidth: Double? = nil,
        center: Point2D? = nil,
        ratio: Double? = nil
    ) -> MouthMatcherFrame {
        let c = center ?? d.mouthCenter
        let r = min(max(ratio ?? Self.ratio(d), Self.ratios.lowerBound), Self.ratios.upperBound)
        let h = max((faceWidth ?? d.faceWidth) * r * 0.5, 1.0)
        let box = Rect2D(x: c.x - 0.75 * h, y: c.y - 0.50 * h, width: 1.5 * h, height: (0.50 + 2.0 / 3.0) * h)
        let cut = ImageSampler.cropAxisAligned(
            frame,
            left: box.x,
            top: box.y,
            right: box.x + box.width,
            bottom: box.y + box.height,
            outWidth: 72,
            outHeight: 56
        )
        return MouthMatcherFrame(
            opening: Float(d.normalizedOpening),
            width: Float(d.normalizedWidth),
            mouth18x14: ImageSampler.downsample4x4(cut),
            sourceBox: box
        )
    }
}
