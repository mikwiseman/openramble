// Shared Apple Vision face/mouth finder and cropper for:
//   - Job 2 (LIPS.md): 18x14 grey mouth picture + normalized opening and width (matching faces.py + own.py)
//   - Job C (CAMERA.md): 96x96 upright grey lip and face cuts (matching crops.py for FLARE)
//   - Live Mac app (ANSWERS.md): single CVPixelBuffer processing (upright, unmirrored, largest face)
//     plus 25 Hz clock-time grid alignment where missing pictures are marked unseen.
//
// Pure value types, no global state, Swift 6 Sendable-clean.
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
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

    /// Reorients a greyscale image to upright, non-mirrored coordinates matching `CGImagePropertyOrientation`
    /// as interpreted by `VNImageRequestHandler(..., orientation:)`.
    public func oriented(_ orientation: CGImagePropertyOrientation) -> GrayImage {
        switch orientation {
        case .up:
            return self
        case .upMirrored:
            var out = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                let row = y * width
                for x in 0..<width {
                    out[row + x] = pixels[row + (width - 1 - x)]
                }
            }
            return GrayImage(width: width, height: height, pixels: out)
        case .down:
            var out = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                let dstRow = y * width
                let srcRow = (height - 1 - y) * width
                for x in 0..<width {
                    out[dstRow + x] = pixels[srcRow + (width - 1 - x)]
                }
            }
            return GrayImage(width: width, height: height, pixels: out)
        case .downMirrored:
            var out = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                let dstRow = y * width
                let srcRow = (height - 1 - y) * width
                for x in 0..<width {
                    out[dstRow + x] = pixels[srcRow + x]
                }
            }
            return GrayImage(width: width, height: height, pixels: out)
        case .right:
            let newW = height, newH = width
            var out = [UInt8](repeating: 0, count: newW * newH)
            for y in 0..<newH {
                for x in 0..<newW {
                    out[y * newW + x] = pixels[(height - 1 - x) * width + y]
                }
            }
            return GrayImage(width: newW, height: newH, pixels: out)
        case .rightMirrored:
            let newW = height, newH = width
            var out = [UInt8](repeating: 0, count: newW * newH)
            for y in 0..<newH {
                for x in 0..<newW {
                    out[y * newW + x] = pixels[(height - 1 - x) * width + (width - 1 - y)]
                }
            }
            return GrayImage(width: newW, height: newH, pixels: out)
        case .left:
            let newW = height, newH = width
            var out = [UInt8](repeating: 0, count: newW * newH)
            for y in 0..<newH {
                for x in 0..<newW {
                    out[y * newW + x] = pixels[x * width + (width - 1 - y)]
                }
            }
            return GrayImage(width: newW, height: newH, pixels: out)
        case .leftMirrored:
            let newW = height, newH = width
            var out = [UInt8](repeating: 0, count: newW * newH)
            for y in 0..<newH {
                for x in 0..<newW {
                    out[y * newW + x] = pixels[x * width + y]
                }
            }
            return GrayImage(width: newW, height: newH, pixels: out)
        }
    }

    /// Converts interleaved 4-byte RGBX (ffmpeg `-pix_fmt rgb0` / CoreGraphics `noneSkipLast`)
    /// to BT.601 greyscale matching OpenCV `cv2.cvtColor(..., cv2.COLOR_RGB2GRAY)`.
    public static func fromRGBX(width: Int, height: Int, bytesPerRow: Int, buffer: UnsafeRawBufferPointer) -> GrayImage {
        precondition(width > 0 && height > 0)
        precondition(bytesPerRow >= width * 4)
        precondition(buffer.count >= height * bytesPerRow)
        var out = [UInt8](repeating: 0, count: width * height)
        out.withUnsafeMutableBufferPointer { dst in
            for y in 0..<height {
                let rowOff = y * bytesPerRow
                let dstOff = y * width
                for x in 0..<width {
                    let p = rowOff + x * 4
                    let r = Int(buffer[p])
                    let g = Int(buffer[p + 1])
                    let b = Int(buffer[p + 2])
                    dst[dstOff + x] = UInt8((r * 4899 + g * 9617 + b * 1868 + 8192) >> 14)
                }
            }
        }
        return GrayImage(width: width, height: height, pixels: out)
    }

    public static func fromCGImage(_ image: CGImage, orientation: CGImagePropertyOrientation = .up) -> GrayImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        let rendered = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        let rawGray = rgba.withUnsafeBytes { raw in
            GrayImage.fromRGBX(width: width, height: height, bytesPerRow: bytesPerRow, buffer: raw)
        }
        return rawGray.oriented(orientation)
    }

    /// Converts a live camera `CVPixelBuffer` (BGRA, ARGB, RGBA, NV12 bi-planar YUV, or 8-bit grey)
    /// into an upright, non-mirrored `GrayImage` matching `orientation`.
    public static func fromPixelBuffer(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up) -> GrayImage? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        let baseGray: GrayImage?
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let src = yBase.assumingMemoryBound(to: UInt8.self)
            var out = [UInt8](repeating: 0, count: width * height)
            let isVideoRange = (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let sRow = y * stride
                    let dRow = y * width
                    if isVideoRange {
                        for x in 0..<width {
                            let v = (Int(src[sRow + x]) - 16) * 298 + 128
                            dst[dRow + x] = UInt8(min(max(v >> 8, 0), 255))
                        }
                    } else {
                        for x in 0..<width {
                            dst[dRow + x] = src[sRow + x]
                        }
                    }
                }
            }
            baseGray = GrayImage(width: width, height: height, pixels: out)

        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let src = base.assumingMemoryBound(to: UInt8.self)
            var out = [UInt8](repeating: 0, count: width * height)
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let sRow = y * stride
                    let dRow = y * width
                    for x in 0..<width {
                        let p = sRow + x * 4
                        let b = Int(src[p])
                        let g = Int(src[p + 1])
                        let r = Int(src[p + 2])
                        dst[dRow + x] = UInt8((r * 4899 + g * 9617 + b * 1868 + 8192) >> 14)
                    }
                }
            }
            baseGray = GrayImage(width: width, height: height, pixels: out)

        case kCVPixelFormatType_32ARGB:
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let src = base.assumingMemoryBound(to: UInt8.self)
            var out = [UInt8](repeating: 0, count: width * height)
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let sRow = y * stride
                    let dRow = y * width
                    for x in 0..<width {
                        let p = sRow + x * 4
                        let r = Int(src[p + 1])
                        let g = Int(src[p + 2])
                        let b = Int(src[p + 3])
                        dst[dRow + x] = UInt8((r * 4899 + g * 9617 + b * 1868 + 8192) >> 14)
                    }
                }
            }
            baseGray = GrayImage(width: width, height: height, pixels: out)

        case kCVPixelFormatType_32RGBA:
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let buf = UnsafeRawBufferPointer(start: base, count: height * stride)
            baseGray = GrayImage.fromRGBX(width: width, height: height, bytesPerRow: stride, buffer: buf)

        case kCVPixelFormatType_OneComponent8:
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let src = base.assumingMemoryBound(to: UInt8.self)
            var out = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                let sRow = y * stride
                let dRow = y * width
                for x in 0..<width {
                    out[dRow + x] = src[sRow + x]
                }
            }
            baseGray = GrayImage(width: width, height: height, pixels: out)

        default:
            baseGray = nil
        }

        return baseGray?.oriented(orientation)
    }
}

// MARK: - Face Landmarks & Detection Result

/// Raw landmark points in top-left upright, non-mirrored image pixel coordinates.
public struct RawFaceLandmarks: Sendable, Equatable {
    public let boundingBox: Rect2D
    public let roll: Double
    public let yaw: Double
    public let pitch: Double?
    public let confidence: Float
    public let leftEye: [Point2D]
    public let rightEye: [Point2D]
    public let nose: [Point2D]
    public let noseCrest: [Point2D]
    public let outerLips: [Point2D]
    public let innerLips: [Point2D]
    public let faceContour: [Point2D]

    public init(
        boundingBox: Rect2D,
        roll: Double = 0,
        yaw: Double = 0,
        pitch: Double? = nil,
        confidence: Float = 1,
        leftEye: [Point2D],
        rightEye: [Point2D],
        nose: [Point2D] = [],
        noseCrest: [Point2D] = [],
        outerLips: [Point2D],
        innerLips: [Point2D],
        faceContour: [Point2D] = []
    ) {
        self.boundingBox = boundingBox
        self.roll = roll
        self.yaw = yaw
        self.pitch = pitch
        self.confidence = confidence
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.nose = nose
        self.noseCrest = noseCrest
        self.outerLips = outerLips
        self.innerLips = innerLips
        self.faceContour = faceContour
    }
}

/// Structured face/mouth geometry derived from Vision (or synthetic) landmarks,
/// in top-left upright, non-mirrored image pixel coordinates.
public struct FaceDetection: Sendable, Equatable {
    public let boundingBox: Rect2D
    public let roll: Double
    public let yaw: Double
    public let pitch: Double?
    public let confidence: Float

    public let leftEye: Point2D
    public let rightEye: Point2D
    public let noseTip: Point2D
    /// Lower nose base centroid matching `flanchors.py` `NOSE_BASE` ([97, 98, 2, 326, 327]).
    public let noseBase: Point2D
    public let mouthLeft: Point2D
    public let mouthRight: Point2D
    /// Midpoint of mouth corners matching `faces.py` (`(L[61] + L[291]) / 2`).
    public let mouthCenter: Point2D
    /// Centroid of all lip landmarks matching `flanchors.py` `p[LIPS].mean(0)`.
    public let lipsCentroid: Point2D
    public let innerTop: Point2D
    public let innerBottom: Point2D
    public let outerTop: Point2D
    public let outerBottom: Point2D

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

    /// Matches `faces.py` `geo[:, 3]`: projection of nose tip offset from eye midpoint onto eye vector.
    public var headTurnProxy: Double {
        let eyeMid = (leftEye + rightEye) * 0.5
        let eyeVec = rightEye - leftEye
        let denom = eyeVec.x * eyeVec.x + eyeVec.y * eyeVec.y
        guard denom > 1e-6 else { return 0 }
        let d = noseTip - eyeMid
        return (d.x * eyeVec.x + d.y * eyeVec.y) / denom
    }

    /// Four canonical anchors in `speechless/flanchors.py` + `crops.py` REF order:
    /// [viewer-left eye (subject right eye), viewer-right eye (subject left eye), nose base, lips centroid].
    public var readerAnchors: [Point2D] {
        [leftEye, rightEye, noseBase, lipsCentroid]
    }

    /// 22-float row compatible with original `vision_lips.swift` `.f32` files:
    /// [0..3]: box (x, y, w, h)
    /// [4..6]: roll, yaw, pitch (0 when nil)
    /// [7..10]: mouthLeft (x, y), mouthRight (x, y)
    /// [11..14]: innerTop (x, y), innerBottom (x, y)
    /// [15..16]: outerTop.y, outerBottom.y  (preserved for 22-float backward compatibility)
    /// [17..20]: leftEye (x, y), rightEye (x, y)
    /// [21]: confidence
    public var legacy22Floats: [Float] {
        [
            Float(boundingBox.x), Float(boundingBox.y), Float(boundingBox.width), Float(boundingBox.height),
            Float(roll), Float(yaw), Float(pitch ?? 0),
            Float(mouthLeft.x), Float(mouthLeft.y), Float(mouthRight.x), Float(mouthRight.y),
            Float(innerTop.x), Float(innerTop.y), Float(innerBottom.x), Float(innerBottom.y),
            Float(outerTop.y), Float(outerBottom.y),
            Float(leftEye.x), Float(leftEye.y), Float(rightEye.x), Float(rightEye.y),
            confidence,
        ]
    }

    public static let zero22Floats: [Float] = [Float](repeating: 0, count: 22)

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
        let (outerTop, outerBottom) = verticalEdges(raw.outerLips)

        // Nose tip: in Vision 76-point constellation noseCrest[3] is pronasion (tip);
        // noseBase: mean of lower nose contour points nose[2...6] matching `flanchors.py` NOSE_BASE.
        let noseTip: Point2D
        if raw.noseCrest.count >= 4 {
            noseTip = raw.noseCrest[3]
        } else if !raw.nose.isEmpty {
            noseTip = centroid(of: raw.nose)
        } else {
            noseTip = eyeMid + (mouthCenter - eyeMid) * 0.65
        }
        let noseBase: Point2D
        if raw.nose.count >= 7 {
            noseBase = centroid(of: Array(raw.nose[2...6]))
        } else if !raw.nose.isEmpty {
            noseBase = centroid(of: raw.nose)
        } else {
            noseBase = noseTip
        }
        let lipsCentroid = centroid(of: raw.outerLips + raw.innerLips)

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
            roll: raw.roll,
            yaw: raw.yaw,
            pitch: raw.pitch,
            confidence: raw.confidence,
            leftEye: leftEye,
            rightEye: rightEye,
            noseTip: noseTip,
            noseBase: noseBase,
            mouthLeft: mouthLeft,
            mouthRight: mouthRight,
            mouthCenter: mouthCenter,
            lipsCentroid: lipsCentroid,
            innerTop: innerTop,
            innerBottom: innerBottom,
            outerTop: outerTop,
            outerBottom: outerBottom,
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

// MARK: - Live Single-Picture Result & 25 Hz Clock Grid (ANSWERS.md)

/// Result of running the face/mouth finder on one live camera frame (`CVPixelBuffer`).
public struct LiveFrameResult: Sendable, Equatable {
    public let timestampSeconds: Double
    /// Upright, non-mirrored primary (largest) face, or `nil` when unseen.
    public let detection: FaceDetection?
    /// Job 2 single-frame 18x14 grey mouth picture + opening/width, or `nil` when unseen.
    public let mouth18x14: MouthMatcherFrame?
    /// Job C single-frame 96x96 upright grey lip and face cuts, or `nil` when unseen.
    public let readerCuts: LipReaderFrame?

    public var seen: Bool { detection != nil }
}

/// One timestamped upright, non-mirrored frame captured from a live camera.
public struct TimedCameraFrame: Sendable {
    public let timestampSeconds: Double
    public let image: GrayImage
    public let detection: FaceDetection?

    public init(timestampSeconds: Double, image: GrayImage, detection: FaceDetection?) {
        self.timestampSeconds = timestampSeconds
        self.image = image
        self.detection = detection
    }
}

/// Places timestamped camera pictures onto a 25 Hz clock-time grid (`ANSWERS.md`).
/// Grid slot `k` at `t_k = startTime + k / fps` owns the non-overlapping half-open clock bin
/// `[t_k - 0.5/fps, t_k + 0.5/fps)` so no camera picture is ever duplicated across two slots,
/// and any slot without a picture in its bin is strictly marked unseen (`nil`).
public enum ClockGrid25Hz {
    public struct AlignedGrid: Sendable {
        public let timestamps: [Double]
        public let images: [GrayImage?]
        public let detections: [FaceDetection?]
        public let seen: [Bool]
    }

    public struct AlignedLiveGrid: Sendable {
        public let timestamps: [Double]
        public let frames: [LiveFrameResult?]
        public let seen: [Bool]
    }

    public static func align(
        _ samples: [TimedCameraFrame],
        startTime: Double,
        frameCount: Int,
        fps: Double = 25.0
    ) -> AlignedGrid {
        precondition(frameCount >= 0 && fps > 0)
        let halfPeriod = 0.5 / fps
        var timestamps = [Double](repeating: 0, count: frameCount)
        var images = [GrayImage?](repeating: nil, count: frameCount)
        var detections = [FaceDetection?](repeating: nil, count: frameCount)
        var bestDist = [Double](repeating: Double.greatestFiniteMagnitude, count: frameCount)
        for k in 0..<frameCount {
            timestamps[k] = startTime + Double(k) / fps
        }
        for s in samples {
            let rel = (s.timestampSeconds - startTime) * fps
            let k = Int(floor(rel + 0.5))
            guard k >= 0 && k < frameCount else { continue }
            let d = abs(s.timestampSeconds - timestamps[k])
            if d < halfPeriod + 1e-12 && d < bestDist[k] {
                bestDist[k] = d
                images[k] = s.image
                detections[k] = s.detection
            }
        }
        let seen = (0..<frameCount).map { images[$0] != nil && detections[$0] != nil }
        return AlignedGrid(timestamps: timestamps, images: images, detections: detections, seen: seen)
    }

    /// Places eagerly processed `LiveFrameResult` items onto the 25 Hz clock-time grid (`ANSWERS.md`:
    /// "Work on pictures as they come. What isn't ready when the key is released counts as unseen.").
    public static func alignLive(
        _ results: [LiveFrameResult],
        startTime: Double,
        frameCount: Int,
        fps: Double = 25.0
    ) -> AlignedLiveGrid {
        precondition(frameCount >= 0 && fps > 0)
        let halfPeriod = 0.5 / fps
        var timestamps = [Double](repeating: 0, count: frameCount)
        var frames = [LiveFrameResult?](repeating: nil, count: frameCount)
        var bestDist = [Double](repeating: Double.greatestFiniteMagnitude, count: frameCount)
        for k in 0..<frameCount {
            timestamps[k] = startTime + Double(k) / fps
        }
        for r in results {
            let rel = (r.timestampSeconds - startTime) * fps
            let k = Int(floor(rel + 0.5))
            guard k >= 0 && k < frameCount else { continue }
            let d = abs(r.timestampSeconds - timestamps[k])
            if d < halfPeriod + 1e-12 && d < bestDist[k] {
                bestDist[k] = d
                frames[k] = r
            }
        }
        let seen = frames.map { $0?.seen ?? false }
        return AlignedLiveGrid(timestamps: timestamps, frames: frames, seen: seen)
    }
}

// MARK: - Apple Vision Wrapper (Stateless — Films & Live CVPixelBuffer)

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

    private static func orientedDimensions(width: Int, height: Int, orientation: CGImagePropertyOrientation) -> (width: Int, height: Int) {
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            return (height, width)
        default:
            return (width, height)
        }
    }

    private func decodeObservations(_ results: [VNFaceObservation], orientedWidth: Int, orientedHeight: Int) -> [FaceDetection] {
        let w = Double(orientedWidth)
        let h = Double(orientedHeight)
        let size = CGSize(width: orientedWidth, height: orientedHeight)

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
                roll: face.roll?.doubleValue ?? 0,
                yaw: face.yaw?.doubleValue ?? 0,
                pitch: face.pitch?.doubleValue,
                confidence: face.confidence,
                leftEye: topLeftPoints(marks.leftEye),
                rightEye: topLeftPoints(marks.rightEye),
                nose: topLeftPoints(marks.nose),
                noseCrest: topLeftPoints(marks.noseCrest),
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

    public func detectAll(in image: CGImage, orientation: CGImagePropertyOrientation = .up) throws -> [FaceDetection] {
        let request = VNDetectFaceLandmarksRequest()
        request.constellation = constellation
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation)
        try handler.perform([request])
        guard let results = request.results, !results.isEmpty else { return [] }
        let dims = Self.orientedDimensions(width: image.width, height: image.height, orientation: orientation)
        return decodeObservations(results, orientedWidth: dims.width, orientedHeight: dims.height)
    }

    public func detectPrimary(in image: CGImage, orientation: CGImagePropertyOrientation = .up) throws -> FaceDetection? {
        Self.selectPrimaryFace(from: try detectAll(in: image, orientation: orientation))
    }

    public func detectAll(in pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up) throws -> [FaceDetection] {
        try faces(in: pixelBuffer, orientation: orientation).detections
    }

    /// How large the largest other face is, measured like `face.faceWidth`.
    /// - Parameter widths: of the boxes around all of them, this one's, too.
    static func nextSize(beside face: FaceDetection, widths: [Double]) -> Double? {
        var others = widths
        if let own = others.firstIndex(of: face.boundingBox.width) { others.remove(at: own) }
        return others.max().map { $0 * face.faceWidth / max(face.boundingBox.width, 1) }
    }

    /// The widths of all of them, also of one with no usable landmarks.
    func faces(in pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) throws -> (widths: [Double], detections: [FaceDetection]) {
        let request = VNDetectFaceLandmarksRequest()
        request.constellation = constellation
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation)
        try handler.perform([request])
        guard let results = request.results, !results.isEmpty else { return ([], []) }
        let dims = Self.orientedDimensions(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer),
            orientation: orientation
        )
        return (
            results.map { Double($0.boundingBox.width) * Double(dims.width) },
            decodeObservations(results, orientedWidth: dims.width, orientedHeight: dims.height)
        )
    }

    public func detectPrimary(in pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up) throws -> FaceDetection? {
        Self.selectPrimaryFace(from: try detectAll(in: pixelBuffer, orientation: orientation))
    }

    /// Live single-picture entry point for the Mac app (`CVPixelBuffer`).
    /// Guarantees upright, non-mirrored coordinates matching `orientation` (use `.up` for already upright
    /// unmirrored camera frames, `.upMirrored` to unmirror a selfie-mirrored buffer), picks the largest face,
    /// and computes both Job 2 (`mouth18x14` + opening/width) and optional Job C (`96x96` upright lip & face cuts).
    public func processPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up,
        timestampSeconds: Double = 0,
        includeReaderCuts: Bool = true,
        mouthCutter: MouthMatcherCutter = MouthMatcherCutter(),
        readerCutter: LipReaderCutter = LipReaderCutter()
    ) throws -> LiveFrameResult {
        guard let detection = try detectPrimary(in: pixelBuffer, orientation: orientation),
              let gray = GrayImage.fromPixelBuffer(pixelBuffer, orientation: orientation) else {
            return LiveFrameResult(timestampSeconds: timestampSeconds, detection: nil, mouth18x14: nil, readerCuts: nil)
        }
        let mouthFrame = mouthCutter.cutSingleFrame(frame: gray, detection: detection)
        let readerFrame = includeReaderCuts ? readerCutter.cutSingleFrame(frame: gray, detection: detection) : nil
        return LiveFrameResult(
            timestampSeconds: timestampSeconds,
            detection: detection,
            mouth18x14: mouthFrame,
            readerCuts: readerFrame
        )
    }
}

// MARK: - Temporal Helpers & Image Warping

public struct SimilarityTransform2D: Sendable, Equatable {
    /// Forward map `src -> dst`:
    ///   u = a * x - b * y + tx
    ///   v = b * x + a * y + ty
    public let a: Double
    public let b: Double
    public let tx: Double
    public let ty: Double

    public init(a: Double, b: Double, tx: Double, ty: Double) {
        self.a = a
        self.b = b
        self.tx = tx
        self.ty = ty
    }

    public var scale: Double { hypot(a, b) }
    public var angleRadians: Double { atan2(b, a) }

    public func apply(_ p: Point2D) -> Point2D {
        Point2D(x: a * p.x - b * p.y + tx, y: b * p.x + a * p.y + ty)
    }

    public func applyInverse(_ q: Point2D) -> Point2D {
        let denom = a * a + b * b
        guard denom > 1e-12 else { return Point2D(x: 0, y: 0) }
        let dx = q.x - tx
        let dy = q.y - ty
        return Point2D(
            x: (a * dx + b * dy) / denom,
            y: (-b * dx + a * dy) / denom
        )
    }

    /// Closed-form 2D Umeyama / Procrustes similarity transform (scale + rotation + translation, no reflection).
    public static func fit(from src: [Point2D], to dst: [Point2D]) -> SimilarityTransform2D? {
        guard src.count == dst.count, src.count >= 2 else { return nil }
        let n = Double(src.count)
        let meanS = Point2D(
            x: src.reduce(0) { $0 + $1.x } / n,
            y: src.reduce(0) { $0 + $1.y } / n
        )
        let meanD = Point2D(
            x: dst.reduce(0) { $0 + $1.x } / n,
            y: dst.reduce(0) { $0 + $1.y } / n
        )

        var varS = 0.0
        var sumA = 0.0
        var sumB = 0.0
        for i in 0..<src.count {
            let sx = src[i].x - meanS.x
            let sy = src[i].y - meanS.y
            let dx = dst[i].x - meanD.x
            let dy = dst[i].y - meanD.y
            varS += sx * sx + sy * sy
            sumA += sx * dx + sy * dy
            sumB += sx * dy - sy * dx
        }
        guard varS > 1e-9 else { return nil }
        let a = sumA / varS
        let b = sumB / varS
        guard a * a + b * b > 1e-12 else { return nil }
        let tx = meanD.x - (a * meanS.x - b * meanS.y)
        let ty = meanD.y - (b * meanS.x + a * meanS.y)
        return SimilarityTransform2D(a: a, b: b, tx: tx, ty: ty)
    }

    /// Exact LMeDS 2D similarity fit matching `cv2.estimateAffinePartial2D(src, dst, method=cv2.LMEDS)`
    /// in `speechless/flcrops.py` (enumerates all pairs for small N, rejects outliers via OpenCV's
    /// LMeDS threshold `2.5 * 1.4826 * (1 + 5/(n-2)) * sqrt(med)`, refits Umeyama on inliers,
    /// with fallback to least-squares and translation-only centering).
    public static func fitLMEDS(from src: [Point2D], to dst: [Point2D]) -> SimilarityTransform2D {
        let n = src.count
        if n == dst.count && n >= 3 {
            var bestMed = Double.greatestFiniteMagnitude
            var bestTF: SimilarityTransform2D? = nil
            var bestErrs: [Double] = []
            for i in 0..<n {
                for j in (i + 1)..<n {
                    guard let tf = fit(from: [src[i], src[j]], to: [dst[i], dst[j]]) else { continue }
                    var errs = [Double](repeating: 0, count: n)
                    for k in 0..<n {
                        let p = tf.apply(src[k])
                        let dx = p.x - dst[k].x
                        let dy = p.y - dst[k].y
                        errs[k] = dx * dx + dy * dy
                    }
                    let sortedErrs = errs.sorted()
                    let med = sortedErrs[n / 2]
                    if med < bestMed {
                        bestMed = med
                        bestTF = tf
                        bestErrs = errs
                    }
                }
            }
            if let bestTF {
                let sigma = 1.4826 * (1.0 + 5.0 / Double(n - 2)) * sqrt(bestMed)
                let thresh = (2.5 * sigma) * (2.5 * sigma)
                var inSrc: [Point2D] = []
                var inDst: [Point2D] = []
                for k in 0..<n {
                    if thresh <= 0 || bestErrs[k] <= thresh {
                        inSrc.append(src[k])
                        inDst.append(dst[k])
                    }
                }
                if inSrc.count >= 2, let refit = fit(from: inSrc, to: inDst) {
                    return refit
                }
                return bestTF
            }
        }
        if let ls = fit(from: src, to: dst) {
            return ls
        }
        // Degenerate anchors fallback matching flcrops.py: translate centroid to reference centroid.
        let meanS = Point2D(
            x: src.reduce(0) { $0 + $1.x } / Double(max(n, 1)),
            y: src.reduce(0) { $0 + $1.y } / Double(max(n, 1))
        )
        let meanD = Point2D(
            x: dst.reduce(0) { $0 + $1.x } / Double(max(dst.count, 1)),
            y: dst.reduce(0) { $0 + $1.y } / Double(max(dst.count, 1))
        )
        return SimilarityTransform2D(a: 1, b: 0, tx: meanD.x - meanS.x, ty: meanD.y - meanS.y)
    }
}

public enum TemporalFilter {
    /// Linear interpolation across missing entries with constant edge clamping (`np.interp`).
    public static func interpolate(_ values: [Double?]) -> [Double]? {
        let n = values.count
        var okIndices: [Int] = []
        okIndices.reserveCapacity(n)
        for i in 0..<n where values[i] != nil {
            okIndices.append(i)
        }
        guard !okIndices.isEmpty else { return nil }
        var out = [Double](repeating: 0, count: n)
        let firstIdx = okIndices[0]
        let lastIdx = okIndices[okIndices.count - 1]
        for i in 0..<firstIdx { out[i] = values[firstIdx]! }
        for i in lastIdx..<n { out[i] = values[lastIdx]! }
        for k in 0..<(okIndices.count - 1) {
            let i0 = okIndices[k]
            let i1 = okIndices[k + 1]
            let v0 = values[i0]!
            let v1 = values[i1]!
            out[i0] = v0
            let span = Double(i1 - i0)
            if i1 > i0 + 1 {
                for i in (i0 + 1)..<i1 {
                    let alpha = Double(i - i0) / span
                    out[i] = v0 + (v1 - v0) * alpha
                }
            }
        }
        return out
    }

    public static func median(_ values: [Double]) -> Double {
        precondition(!values.isEmpty)
        let s = values.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : 0.5 * (s[m - 1] + s[m])
    }

    /// Odd-window median filter with edge clamping (matches `faces.py` smooth k=13 in interior and constant signals).
    public static func medianFilter(_ values: [Double], maxWindow: Int = 13) -> [Double] {
        let n = values.count
        let k = min(maxWindow, n - 1 + (n % 2))
        guard k >= 3 else { return values }
        let half = k / 2
        var out = [Double](repeating: 0, count: n)
        var win = [Double](repeating: 0, count: k)
        for i in 0..<n {
            for j in 0..<k {
                let idx = min(max(i + j - half, 0), n - 1)
                win[j] = values[idx]
            }
            win.sort()
            out[i] = win[half]
        }
        return out
    }

    /// Centered moving average with edge clamping (`k=3` matches `faces.py` mx/my smoothing; `k=12` for `crops.py`).
    public static func movingAverage(_ values: [Double], window: Int) -> [Double] {
        let n = values.count
        guard n > 0, window > 1 else { return values }
        let k = min(window, n)
        let left = k / 2
        let right = k - 1 - left
        var out = [Double](repeating: 0, count: n)
        let inv = 1.0 / Double(k)
        for i in 0..<n {
            var sum = 0.0
            for d in (-left)...right {
                let idx = min(max(i + d, 0), n - 1)
                sum += values[idx]
            }
            out[i] = sum * inv
        }
        return out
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

    /// Warps `img` onto a square canvas `(side, side)` using exact OpenCV `cv2.warpAffine(..., INTER_LINEAR, BORDER_CONSTANT)`
    /// grid coordinates (integer destination coordinates `u, v in 0..<side` mapped via `transform.applyInverse`).
    public static func warpAffineLinear(
        _ img: GrayImage,
        transform: SimilarityTransform2D,
        outWidth: Int,
        outHeight: Int,
        borderValue: UInt8 = 0
    ) -> GrayImage {
        let pad = Double(borderValue)
        var out = [UInt8](repeating: borderValue, count: outWidth * outHeight)
        let denom = transform.a * transform.a + transform.b * transform.b
        guard denom > 1e-12 else { return GrayImage(width: outWidth, height: outHeight, pixels: out) }
        let ia = transform.a / denom
        let ib = transform.b / denom
        let tx = transform.tx
        let ty = transform.ty
        for v in 0..<outHeight {
            let dy = Double(v) - ty
            let rowBase = v * outWidth
            for u in 0..<outWidth {
                let dx = Double(u) - tx
                let sx = ia * dx + ib * dy
                let sy = -ib * dx + ia * dy
                let val = bilinearPixel(img, x: sx, y: sy, borderValue: pad)
                out[rowBase + u] = UInt8(min(max(Int(val.rounded()), 0), 255))
            }
        }
        return GrayImage(width: outWidth, height: outHeight, pixels: out)
    }

    /// Exact box-area downsample matching `cv2.resize(img, (outWidth, outHeight), interpolation=cv2.INTER_AREA)`.
    public static func resizeArea(_ img: GrayImage, outWidth: Int, outHeight: Int) -> GrayImage {
        cropAxisAligned(
            img,
            left: 0,
            top: 0,
            right: Double(img.width),
            bottom: Double(img.height),
            outWidth: outWidth,
            outHeight: outHeight,
            borderValue: 0
        )
    }

    /// Crops an axis-aligned integer rectangle `[x..<x+width] x [y..<y+height]` out of `img`.
    public static func slice(_ img: GrayImage, x: Int, y: Int, width: Int, height: Int, borderValue: UInt8 = 0) -> GrayImage {
        var out = [UInt8](repeating: borderValue, count: width * height)
        for v in 0..<height {
            let sy = y + v
            if sy < 0 || sy >= img.height { continue }
            let srcRow = sy * img.width
            let dstRow = v * width
            for u in 0..<width {
                let sx = x + u
                if sx >= 0 && sx < img.width {
                    out[dstRow + u] = img.pixels[srcRow + sx]
                }
            }
        }
        return GrayImage(width: width, height: height, pixels: out)
    }

    /// Samples a rotated/scaled rectangle on a canonical canvas mapped through `inverseTransform` (`canvas -> src`).
    public static func warpCanvasRect(
        _ img: GrayImage,
        canvasRect: Rect2D,
        transform: SimilarityTransform2D,
        outWidth: Int,
        outHeight: Int,
        borderValue: UInt8 = 0
    ) -> GrayImage {
        let stepU = canvasRect.width / Double(outWidth)
        let stepV = canvasRect.height / Double(outHeight)
        let srcStep = max(stepU, stepV) / max(transform.scale, 1e-9)
        let sub = srcStep > 1.5 ? min(max(Int(ceil(srcStep)), 2), 4) : 1
        let pad = Double(borderValue)
        var out = [UInt8](repeating: borderValue, count: outWidth * outHeight)

        if sub == 1 {
            for v in 0..<outHeight {
                let cv = canvasRect.y + (Double(v) + 0.5) * stepV
                for u in 0..<outWidth {
                    let cu = canvasRect.x + (Double(u) + 0.5) * stepU
                    let srcPt = transform.applyInverse(Point2D(x: cu, y: cv))
                    let val = bilinearPixel(img, x: srcPt.x, y: srcPt.y, borderValue: pad)
                    out[v * outWidth + u] = UInt8(min(max(Int(val.rounded()), 0), 255))
                }
            }
        } else {
            let subInv = 1.0 / Double(sub)
            let countInv = 1.0 / Double(sub * sub)
            for v in 0..<outHeight {
                let baseV = canvasRect.y + Double(v) * stepV
                for u in 0..<outWidth {
                    let baseU = canvasRect.x + Double(u) * stepU
                    var sum = 0.0
                    for sv in 0..<sub {
                        let cv = baseV + (Double(sv) + 0.5) * subInv * stepV
                        for su in 0..<sub {
                            let cu = baseU + (Double(su) + 0.5) * subInv * stepU
                            let srcPt = transform.applyInverse(Point2D(x: cu, y: cv))
                            sum += bilinearPixel(img, x: srcPt.x, y: srcPt.y, borderValue: pad)
                        }
                    }
                    out[v * outWidth + u] = UInt8(min(max(Int((sum * countInv).rounded()), 0), 255))
                }
            }
        }
        return GrayImage(width: outWidth, height: outHeight, pixels: out)
    }
}

// MARK: - Cut 1: Job 2 Mouth Matcher Sequence (faces.py + own.py)

public struct MouthMatcherFrame: Sendable, Equatable {
    /// Normalized inner mouth opening (`mouthOpeningPixels / faceHeight`).
    public let opening: Float
    /// Normalized mouth width (`mouthWidthPixels / faceWidth`).
    public let width: Float
    /// 18x14 greyscale mouth image matching `cv2.resize(mouth96[24:80, 12:84], (18, 14), INTER_AREA)`.
    public let mouth18x14: GrayImage
    /// The exact pixel box `[left, top, right, bottom]` sampled for the 18x14 crop.
    public let sourceBox: Rect2D
}

public struct MouthMatcherResult: Sendable, Equatable {
    public let seen: [Bool]
    /// Empty when fewer than `minSeenFrames` (default 3, matching `faces.py`) had a face.
    public let frames: [MouthMatcherFrame]
    public let mouthScaleRatio: Double?
}

public struct MouthMatcherCutter: Sendable {
    public let minSeenFrames: Int
    public let faceWidthMedianWindow: Int
    public let mouthCenterSmoothWindow: Int
    public let ratioScale: Double
    public let minRatio: Double
    public let maxRatio: Double
    public let borderValue: UInt8

    public init(
        minSeenFrames: Int = 3,
        faceWidthMedianWindow: Int = 13,
        mouthCenterSmoothWindow: Int = 3,
        ratioScale: Double = 2.13,
        minRatio: Double = 0.45,
        maxRatio: Double = 1.10,
        borderValue: UInt8 = 0
    ) {
        self.minSeenFrames = minSeenFrames
        self.faceWidthMedianWindow = faceWidthMedianWindow
        self.mouthCenterSmoothWindow = mouthCenterSmoothWindow
        self.ratioScale = ratioScale
        self.minRatio = minRatio
        self.maxRatio = maxRatio
        self.borderValue = borderValue
    }

    /// Cuts one upright greyscale frame using a single `FaceDetection` (for live camera frames).
    public func cutSingleFrame(frame: GrayImage, detection d: FaceDetection, overrideRatio: Double? = nil) -> MouthMatcherFrame {
        let r = overrideRatio ?? min(max(ratioScale * d.mouthWidthPixels / max(d.faceWidth, 1e-6), minRatio), maxRatio)
        let h = max(d.faceWidth * r * 0.5, 1.0)
        let xLeft = d.mouthCenter.x - 0.75 * h
        let xRight = d.mouthCenter.x + 0.75 * h
        let yTop = d.mouthCenter.y - 0.50 * h
        let yBottom = d.mouthCenter.y + (2.0 / 3.0) * h
        let sub72x56 = ImageSampler.cropAxisAligned(
            frame,
            left: xLeft,
            top: yTop,
            right: xRight,
            bottom: yBottom,
            outWidth: 72,
            outHeight: 56,
            borderValue: borderValue
        )
        let mouth18x14 = ImageSampler.downsample4x4(sub72x56)
        return MouthMatcherFrame(
            opening: Float(d.normalizedOpening),
            width: Float(d.normalizedWidth),
            mouth18x14: mouth18x14,
            sourceBox: Rect2D(x: xLeft, y: yTop, width: xRight - xLeft, height: yBottom - yTop)
        )
    }

    public func cut(frames: [GrayImage], detections: [FaceDetection?]) -> MouthMatcherResult {
        cut(optionalFrames: frames.map { Optional($0) }, detections: detections)
    }

    /// Sequence cut accepting optional frames (missing 25 Hz clock-grid pictures are treated as unseen).
    public func cut(optionalFrames frames: [GrayImage?], detections: [FaceDetection?]) -> MouthMatcherResult {
        precondition(frames.count == detections.count, "frames and detections count mismatch")
        let n = frames.count
        let effectiveDetections: [FaceDetection?] = (0..<n).map { i in
            frames[i] != nil ? detections[i] : nil
        }
        let seen = effectiveDetections.map { $0 != nil }
        let okIndices = (0..<n).filter { effectiveDetections[$0] != nil }
        guard okIndices.count >= minSeenFrames else {
            return MouthMatcherResult(seen: seen, frames: [], mouthScaleRatio: nil)
        }

        let openPx = TemporalFilter.interpolate(effectiveDetections.map { $0?.mouthOpeningPixels })!
        let mWidthPx = TemporalFilter.interpolate(effectiveDetections.map { $0?.mouthWidthPixels })!
        let fHeight = TemporalFilter.interpolate(effectiveDetections.map { $0?.faceHeight })!
        let fWidth = TemporalFilter.interpolate(effectiveDetections.map { $0?.faceWidth })!
        let mxRaw = TemporalFilter.interpolate(effectiveDetections.map { $0?.mouthCenter.x })!
        let myRaw = TemporalFilter.interpolate(effectiveDetections.map { $0?.mouthCenter.y })!

        let smoothW = TemporalFilter.medianFilter(fWidth, maxWindow: faceWidthMedianWindow)
        let ratios = okIndices.map { i -> Double in
            let d = effectiveDetections[i]!
            return ratioScale * d.mouthWidthPixels / max(d.faceWidth, 1e-6)
        }
        let r = min(max(TemporalFilter.median(ratios), minRatio), maxRatio)
        let mx = TemporalFilter.movingAverage(mxRaw, window: mouthCenterSmoothWindow)
        let my = TemporalFilter.movingAverage(myRaw, window: mouthCenterSmoothWindow)

        var out: [MouthMatcherFrame] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let h = max(smoothW[i] * r * 0.5, 1.0)
            let xLeft = mx[i] - 0.75 * h
            let xRight = mx[i] + 0.75 * h
            let yTop = my[i] - 0.50 * h
            let yBottom = my[i] + (2.0 / 3.0) * h
            let mouth18x14: GrayImage
            if let img = frames[i] {
                let sub72x56 = ImageSampler.cropAxisAligned(
                    img,
                    left: xLeft,
                    top: yTop,
                    right: xRight,
                    bottom: yBottom,
                    outWidth: 72,
                    outHeight: 56,
                    borderValue: borderValue
                )
                mouth18x14 = ImageSampler.downsample4x4(sub72x56)
            } else {
                mouth18x14 = GrayImage(width: 18, height: 14, pixels: [UInt8](repeating: borderValue, count: 18 * 14))
            }
            let normOpen = Float(openPx[i] / max(fHeight[i], 1e-6))
            let normWidth = Float(mWidthPx[i] / max(fWidth[i], 1e-6))
            out.append(MouthMatcherFrame(
                opening: normOpen,
                width: normWidth,
                mouth18x14: mouth18x14,
                sourceBox: Rect2D(x: xLeft, y: yTop, width: xRight - xLeft, height: yBottom - yTop)
            ))
        }
        return MouthMatcherResult(seen: seen, frames: out, mouthScaleRatio: r)
    }
}

// MARK: - Cut 2: Job C Lip Reader Face & Mouth Cuts (crops.py)

public struct LipReaderCropParams: Sendable, Equatable {
    public let size: Int
    public let referenceCanvas: Int
    public let faceCanvas: Int
    public let lipReference: [Point2D]
    public let faceReference: [Point2D]
    public let smoothingWindow: Int
    public let borderValue: UInt8

    /// Reference 4-point canonical face from `camera/crops.py` and `camera/macbook/face.py`:
    /// [viewer-left eye (subject right eye), viewer-right eye (subject left eye), nose base, lips centroid] on 256x256.
    public static let defaultReference: [Point2D] = [
        Point2D(x: 102.074, y: 94.272),
        Point2D(x: 156.361, y: 93.578),
        Point2D(x: 129.004, y: 135.903),
        Point2D(x: 129.313, y: 157.823),
    ]

    public static let `default` = LipReaderCropParams()

    public init(
        size: Int = 96,
        referenceCanvas: Int = 256,
        faceCanvas: Int = 256,
        lipReference: [Point2D] = LipReaderCropParams.defaultReference,
        faceReference: [Point2D] = LipReaderCropParams.defaultReference,
        smoothingWindow: Int = 12,
        borderValue: UInt8 = 0
    ) {
        precondition(lipReference.count == 4 && faceReference.count == 4)
        self.size = size
        self.referenceCanvas = referenceCanvas
        self.faceCanvas = faceCanvas
        self.lipReference = lipReference
        self.faceReference = faceReference
        self.smoothingWindow = smoothingWindow
        self.borderValue = borderValue
    }
}

public struct LipReaderFrame: Sendable, Equatable {
    public let lip: GrayImage
    public let face: GrayImage
    public let lipTransform: SimilarityTransform2D
    public let faceTransform: SimilarityTransform2D
}

public struct LipReaderResult: Sendable, Equatable {
    public let seen: [Bool]
    /// Empty when no frame had a face (matching `face.py` returning `None`).
    public let frames: [LipReaderFrame]
}

public struct LipReaderCutter: Sendable {
    public let params: LipReaderCropParams

    public init(params: LipReaderCropParams = .default) {
        self.params = params
    }

    /// Exact translation-preserving temporal anchor smoother matching `speechless/flcrops.py::_smoothed`.
    public static func smoothedAnchors(_ anchors: [[Point2D]], at i: Int, window: Int) -> [Point2D] {
        let n = anchors.count
        let m = min(window / 2, min(i, n - 1 - i))
        let count = Double(2 * m + 1)
        var sm = [Point2D](repeating: Point2D(x: 0, y: 0), count: 4)
        for j in (i - m)...(i + m) {
            for k in 0..<4 {
                sm[k] = sm[k] + anchors[j][k]
            }
        }
        for k in 0..<4 {
            sm[k] = sm[k] * (1.0 / count)
        }
        let curMean = anchors[i].reduce(Point2D(x: 0, y: 0), +) * 0.25
        let smMean = sm.reduce(Point2D(x: 0, y: 0), +) * 0.25
        let shift = curMean - smMean
        return sm.map { $0 + shift }
    }

    private func cutFromSmoothedAnchors(frame: GrayImage?, sm: [Point2D]) -> LipReaderFrame {
        let lipT = SimilarityTransform2D.fitLMEDS(from: sm, to: params.lipReference)
        let faceScale = Double(params.faceCanvas) / Double(params.referenceCanvas)
        let faceRef = params.faceReference.map { $0 * faceScale }
        let faceT = SimilarityTransform2D.fitLMEDS(from: sm, to: faceRef)
        guard let img = frame else {
            let blank = GrayImage(width: params.size, height: params.size, pixels: [UInt8](repeating: params.borderValue, count: params.size * params.size))
            return LipReaderFrame(lip: blank, face: blank, lipTransform: lipT, faceTransform: faceT)
        }
        // Exact two-step `flcrops.py::lip_crops`: warp to (referenceCanvas, referenceCanvas) with INTER_LINEAR,
        // then clip & round-half-to-even mouth center and slice [cy-half : cy+half, cx-half : cx+half].
        let canvas = params.referenceCanvas
        let half = params.size / 2
        let lipWarped = ImageSampler.warpAffineLinear(img, transform: lipT, outWidth: canvas, outHeight: canvas, borderValue: params.borderValue)
        let mouth = lipT.apply(sm[3])
        let cx = Int(min(max(mouth.x, Double(half)), Double(canvas - half)).rounded(.toNearestOrEven))
        let cy = Int(min(max(mouth.y, Double(half)), Double(canvas - half)).rounded(.toNearestOrEven))
        let lipCrop = ImageSampler.slice(lipWarped, x: cx - half, y: cy - half, width: params.size, height: params.size, borderValue: params.borderValue)

        // Exact two-step `flcrops.py::face_crops`: warp to (faceCanvas, faceCanvas) with INTER_LINEAR,
        // then INTER_AREA resize to (size, size). Reuse `lipWarped` when transforms & canvas match!
        let faceWarped: GrayImage
        if params.faceCanvas == params.referenceCanvas && params.faceReference == params.lipReference {
            faceWarped = lipWarped
        } else {
            faceWarped = ImageSampler.warpAffineLinear(img, transform: faceT, outWidth: params.faceCanvas, outHeight: params.faceCanvas, borderValue: params.borderValue)
        }
        let faceCrop = ImageSampler.resizeArea(faceWarped, outWidth: params.size, outHeight: params.size)
        return LipReaderFrame(lip: lipCrop, face: faceCrop, lipTransform: lipT, faceTransform: faceT)
    }

    /// Cuts one upright greyscale frame using a single `FaceDetection` (for live camera frames).
    public func cutSingleFrame(frame: GrayImage, detection d: FaceDetection) -> LipReaderFrame {
        cutFromSmoothedAnchors(frame: frame, sm: d.readerAnchors)
    }

    public func cut(frames: [GrayImage], detections: [FaceDetection?]) -> LipReaderResult {
        cut(optionalFrames: frames.map { Optional($0) }, detections: detections)
    }

    /// Sequence cut accepting raw 4-point anchors directly (matches `flanchors.interpolate` + `flcrops.py`).
    public func cut(optionalFrames frames: [GrayImage?], anchors rawAnchors: [[Point2D]?]) -> LipReaderResult {
        precondition(frames.count == rawAnchors.count, "frames and anchors count mismatch")
        let n = frames.count
        let effective: [[Point2D]?] = (0..<n).map { i in
            (frames[i] != nil && rawAnchors[i]?.count == 4) ? rawAnchors[i] : nil
        }
        let seen = effective.map { $0 != nil }
        guard effective.contains(where: { $0 != nil }) else {
            return LipReaderResult(seen: seen, frames: [])
        }
        var interpX = [[Double]]()
        var interpY = [[Double]]()
        for k in 0..<4 {
            interpX.append(TemporalFilter.interpolate(effective.map { $0?[k].x })!)
            interpY.append(TemporalFilter.interpolate(effective.map { $0?[k].y })!)
        }
        let filled: [[Point2D]] = (0..<n).map { i in
            (0..<4).map { k in Point2D(x: interpX[k][i], y: interpY[k][i]) }
        }
        var out: [LipReaderFrame] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let sm = Self.smoothedAnchors(filled, at: i, window: params.smoothingWindow)
            out.append(cutFromSmoothedAnchors(frame: frames[i], sm: sm))
        }
        return LipReaderResult(seen: seen, frames: out)
    }

    /// Sequence cut accepting optional frames (missing 25 Hz clock-grid pictures are treated as unseen).
    public func cut(optionalFrames frames: [GrayImage?], detections: [FaceDetection?]) -> LipReaderResult {
        cut(optionalFrames: frames, anchors: detections.map { $0?.readerAnchors })
    }
}

// MARK: - Combined Per-Clip Extraction & Binary Serialization

public struct ClipExtractionResult: Sendable {
    public let detections: [FaceDetection?]
    public let mouthMatcher: MouthMatcherResult
    public let lipReader: LipReaderResult?
    public let visionSeconds: Double
}

public struct VisionClipExtractor: Sendable {
    public let finder: VisionFaceFinder
    public let mouthCutter: MouthMatcherCutter
    public let readerCutter: LipReaderCutter?

    public init(
        finder: VisionFaceFinder = VisionFaceFinder(),
        mouthCutter: MouthMatcherCutter = MouthMatcherCutter(),
        readerCutter: LipReaderCutter? = nil
    ) {
        self.finder = finder
        self.mouthCutter = mouthCutter
        self.readerCutter = readerCutter
    }

    public func extract(images: [CGImage], orientation: CGImagePropertyOrientation = .up) -> ClipExtractionResult {
        var detections: [FaceDetection?] = []
        var grays: [GrayImage] = []
        detections.reserveCapacity(images.count)
        grays.reserveCapacity(images.count)

        let t0 = CFAbsoluteTimeGetCurrent()
        for cgImage in images {
            let det = try? finder.detectPrimary(in: cgImage, orientation: orientation)
            detections.append(det)
            if let g = GrayImage.fromCGImage(cgImage, orientation: orientation) {
                grays.append(g)
            } else {
                grays.append(GrayImage(
                    width: max(cgImage.width, 1),
                    height: max(cgImage.height, 1),
                    pixels: [UInt8](repeating: 0, count: max(cgImage.width, 1) * max(cgImage.height, 1))
                ))
            }
        }
        let mouthRes = mouthCutter.cut(frames: grays, detections: detections)
        let readerRes = readerCutter?.cut(frames: grays, detections: detections)
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        return ClipExtractionResult(
            detections: detections,
            mouthMatcher: mouthRes,
            lipReader: readerRes,
            visionSeconds: elapsed
        )
    }

    /// Encodes a compact, self-describing little-endian binary record (`VCUT` v1) for Python/C consumers.
    public static func encodeBinary(_ result: ClipExtractionResult) -> Data {
        let n = result.detections.count
        let hasMouth = !result.mouthMatcher.frames.isEmpty
        let hasReader = (result.lipReader?.frames.isEmpty == false)
        let readerSize = hasReader ? result.lipReader!.frames[0].lip.width : 0

        var data = Data()
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendF32(_ v: Float) {
            appendU32(v.bitPattern)
        }

        data.append(contentsOf: [0x56, 0x43, 0x55, 0x54]) // "VCUT"
        appendU32(1)
        appendU32(UInt32(n))
        appendU32(hasMouth ? 1 : 0)
        appendU32(hasReader ? 1 : 0)
        appendU32(UInt32(readerSize))
        appendU32(18)
        appendU32(14)

        for d in result.detections {
            data.append(d != nil ? 1 : 0)
        }
        for d in result.detections {
            let row = d?.legacy22Floats ?? FaceDetection.zero22Floats
            for v in row { appendF32(v) }
        }
        if hasMouth {
            for f in result.mouthMatcher.frames {
                appendF32(f.opening)
                appendF32(f.width)
            }
            for f in result.mouthMatcher.frames {
                data.append(contentsOf: f.mouth18x14.pixels)
            }
        }
        if hasReader, let reader = result.lipReader {
            for f in reader.frames {
                data.append(contentsOf: f.lip.pixels)
            }
            for f in reader.frames {
                data.append(contentsOf: f.face.pixels)
            }
        }
        return data
    }

    public static func encodeLegacyF32(_ detections: [FaceDetection?]) -> Data {
        var floats: [Float] = []
        floats.reserveCapacity(detections.count * 22)
        for d in detections {
            floats.append(contentsOf: d?.legacy22Floats ?? FaceDetection.zero22Floats)
        }
        return floats.withUnsafeBytes { Data($0) }
    }
}
