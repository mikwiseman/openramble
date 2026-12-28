#if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(ImageIO) && canImport(Vision)
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import ORE
import Vision

/// Summary of one detected face in upright top-left image pixel coordinates.
public struct OreDetectedFaceSummary: Sendable, Equatable {
    public let index: Int
    public let boundingBox: CGRect
    public let area: Double
    public let areaFraction: Double
    public let confidence: Float
    public let isLargest: Bool

    public init(
        index: Int,
        boundingBox: CGRect,
        area: Double,
        areaFraction: Double,
        confidence: Float,
        isLargest: Bool
    ) {
        self.index = index
        self.boundingBox = boundingBox
        self.area = area
        self.areaFraction = areaFraction
        self.confidence = confidence
        self.isLargest = isLargest
    }
}

/// Complete output of one processed frame from `OreMouthFinder`.
public struct OreMouthFrameOutput: @unchecked Sendable {
    public let timestampSeconds: Double
    public let slotIndex25Hz: Int?
    public let hasFace: Bool
    public let usedVision: Bool

    /// Canonical 4-DOF pose `(cx, cy, scale, angle)` in upright source pixel coordinates.
    public let pose: ore_mouth_pose

    /// Steady 88x88 greyscale cut (7,744 bytes, row-major) when `hasFace == true`, else zeroed.
    public let cut88x88: [UInt8]

    public let isMouthMoving: Bool
    public let motionScore: Float
    public let isTurnedAway: Bool
    public let turnedScore: Float
    public let hasMultipleFaces: Bool
    public let faceCount: Int
    public let largestFaceIndex: Int
    public let primaryFaceBox: CGRect
    public let faces: [OreDetectedFaceSummary]
    public let confidence: Float
    public let trackerCorrelation: Float
    /// Normalized inner lip opening (`openingPx / faceHeight`) from the latest Vision keyframe.
    public let mouthOpeningNormalized: Float
    /// Normalized outer mouth width (`widthPx / faceWidth`) from the latest Vision keyframe.
    public let mouthWidthNormalized: Float
    /// Mouth corner-to-corner width projected into the canonical 88x88 cut (pixels).
    public let mouthWidthCutPx: Float
    /// Mouth center `(x, y)` projected into the canonical 88x88 cut (nominal center 43.5, 43.5).
    public let mouthCenterCutX: Float
    public let mouthCenterCutY: Float
    /// Residual mouth-line tilt in the leveled 88x88 cut (degrees; 0 = perfectly horizontal).
    public let residualTiltDeg: Float
    /// Source head roll angle before leveling (degrees).
    public let sourceRollDeg: Float
}

/// Configuration for `OreMouthFinder`.
public struct OreMouthFinderConfig: @unchecked Sendable {
    public var trackerKind: ore_mouth_tracker_kind
    public var maxVisionInterval: Int
    public var unseenProbeInterval: Int
    public var useAdaptiveRefresh: Bool
    public var useKalmanFusion: Bool
    public var targetFPS: Double
    public var movingThresholdOn: Float
    public var movingThresholdOff: Float
    public var turnedHeadProxyThreshold: Float

    public init(
        trackerKind: ore_mouth_tracker_kind = ORE_MOUTH_TRACKER_ANCHOR_KLT,
        maxVisionInterval: Int = 25,
        unseenProbeInterval: Int = 12,
        useAdaptiveRefresh: Bool = true,
        useKalmanFusion: Bool = true,
        targetFPS: Double = 25.0,
        movingThresholdOn: Float = 0.045,
        movingThresholdOff: Float = 0.025,
        turnedHeadProxyThreshold: Float = 0.48
    ) {
        self.trackerKind = trackerKind
        self.maxVisionInterval = maxVisionInterval
        self.unseenProbeInterval = unseenProbeInterval
        self.useAdaptiveRefresh = useAdaptiveRefresh
        self.useKalmanFusion = useKalmanFusion
        self.targetFPS = targetFPS
        self.movingThresholdOn = movingThresholdOn
        self.movingThresholdOff = movingThresholdOff
        self.turnedHeadProxyThreshold = turnedHeadProxyThreshold
    }
}

/// Zero-copy 25 Hz hybrid Apple Vision + `ORE` C/NEON mouth finder.
///
/// Lives in `LocalASR` (the existing Swift package that imports `ORE`) so no
/// new module needs to import the recognition engine. Reads locked
/// `CVPixelBuffer` planes (BGRA, NV12 video/full, Gray8) directly with zero
/// full-frame copies, invokes Apple Vision (`VNDetectFaceLandmarksRequest`,
/// 76-point constellation) only on keyframes or confidence drops, tracks in
/// C/NEON between keyframes, and produces the canonical `88 x 88` mouth cut.
///
/// Single-threaded / serial-queue ownership (just like an `ore_session`).
public final class OreMouthFinder: @unchecked Sendable {
    public let config: OreMouthFinderConfig

    private let tracker: OpaquePointer
    private let visionRequest: VNDetectFaceLandmarksRequest
    private var cutBuffer: [UInt8]
    private var prevCutBuffer: [UInt8]
    private var hasPrevCut = false

    private var hasFace = false
    private var framesSinceVision = 9999
    private var secondsSinceVision: Double = 9999
    private var lastFrameTimestamp: Double?
    private var consecutiveMisses = 0
    private var lastPose = ore_mouth_pose(cx: 0, cy: 0, scale: 1, angle: 0)
    private var lastFaceWidth: Float = 100
    private var lastBoxOffsetX: Float = 0
    private var lastBoxOffsetY: Float = 0
    private var lastBoxW: Float = 0
    private var lastBoxH: Float = 0
    private var lastVisionConf: Float = 0
    private var lastTurnedScore: Float = 0
    private var lastIsTurnedAway = false
    private var lastFaces: [OreDetectedFaceSummary] = []
    private var lastFaceCount = 0
    private var lastMouthOpeningNorm: Float = 0
    private var lastMouthWidthNorm: Float = 0.25
    private var lastMouthWidthCutPx: Float = 0
    private var lastMouthCenterCutX: Float = Float(ORE_MOUTH_CUT_CENTER)
    private var lastMouthCenterCutY: Float = Float(ORE_MOUTH_CUT_CENTER)
    private var lastResidualTiltDeg: Float = 0
    private var lastSourceRollDeg: Float = 0
    private var motionEMA: Float = 0
    private var isMovingState = false

    private var cadenceStartTime: Double?
    private var lastEmittedSlot = -1

    public private(set) var totalFramesProcessed = 0
    public private(set) var totalVisionCalls = 0

    public var trackerStateBytes: Int {
        Int(ore_mouth_tracker_state_bytes(tracker))
    }

    public init(config: OreMouthFinderConfig = OreMouthFinderConfig()) {
        self.config = config
        guard let trk = ore_mouth_tracker_create(config.trackerKind) else {
            fatalError("ore_mouth_tracker_create failed")
        }
        self.tracker = trk
        self.visionRequest = VNDetectFaceLandmarksRequest()
        self.visionRequest.constellation = .constellation76Points
        self.cutBuffer = [UInt8](repeating: 0, count: Int(ORE_MOUTH_CUT_PIXELS))
        self.prevCutBuffer = [UInt8](repeating: 0, count: Int(ORE_MOUTH_CUT_PIXELS))
    }

    deinit {
        ore_mouth_tracker_destroy(tracker)
    }

    public func reset() {
        hasFace = false
        hasPrevCut = false
        framesSinceVision = 9999
        secondsSinceVision = 9999
        lastFrameTimestamp = nil
        consecutiveMisses = 0
        lastFaces = []
        lastFaceCount = 0
        lastTurnedScore = 0
        lastIsTurnedAway = false
        motionEMA = 0
        isMovingState = false
        cadenceStartTime = nil
        lastEmittedSlot = -1
        totalFramesProcessed = 0
        totalVisionCalls = 0
    }

    /// 25 Hz cadence gate for 30/60 fps camera callbacks. Returns `nil` with
    /// zero work if `timestampSeconds` maps to an already-emitted 25 Hz slot.
    public func processAtCadence(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double,
        orientation: CGImagePropertyOrientation = .up
    ) -> OreMouthFrameOutput? {
        if cadenceStartTime == nil {
            cadenceStartTime = timestampSeconds
        }
        let slot = Int(floor((timestampSeconds - cadenceStartTime!) * config.targetFPS + 0.5))
        if slot <= lastEmittedSlot {
            return nil
        }
        lastEmittedSlot = slot
        return process(
            pixelBuffer: pixelBuffer,
            timestampSeconds: timestampSeconds,
            slotIndex25Hz: slot,
            orientation: orientation
        )
    }

    public func process(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double = 0,
        slotIndex25Hz: Int? = nil,
        orientation: CGImagePropertyOrientation = .up
    ) -> OreMouthFrameOutput {
        let meta = processIntoInternalBuffer(
            pixelBuffer: pixelBuffer,
            timestampSeconds: timestampSeconds,
            orientation: orientation
        )
        return OreMouthFrameOutput(
            timestampSeconds: timestampSeconds,
            slotIndex25Hz: slotIndex25Hz,
            hasFace: meta.hasFace,
            usedVision: meta.usedVision,
            pose: meta.pose,
            cut88x88: cutBuffer,
            isMouthMoving: isMovingState,
            motionScore: motionEMA,
            isTurnedAway: lastIsTurnedAway,
            turnedScore: lastTurnedScore,
            hasMultipleFaces: lastFaceCount > 1,
            faceCount: lastFaceCount,
            largestFaceIndex: lastFaces.isEmpty ? -1 : 0,
            primaryFaceBox: currentPrimaryBox(),
            faces: lastFaces,
            confidence: meta.confidence,
            trackerCorrelation: meta.correlation,
            mouthOpeningNormalized: hasFace ? lastMouthOpeningNorm : 0,
            mouthWidthNormalized: hasFace ? lastMouthWidthNorm : 0,
            mouthWidthCutPx: hasFace ? lastMouthWidthCutPx : 0,
            mouthCenterCutX: hasFace ? lastMouthCenterCutX : 0,
            mouthCenterCutY: hasFace ? lastMouthCenterCutY : 0,
            residualTiltDeg: hasFace ? lastResidualTiltDeg : 0,
            sourceRollDeg: hasFace ? lastSourceRollDeg : 0
        )
    }

    /// Zero-allocation hot path writing the `88 x 88` cut directly into `outCut`.
    @discardableResult
    public func processZeroAlloc(
        pixelBuffer: CVPixelBuffer,
        outCut: UnsafeMutablePointer<UInt8>,
        timestampSeconds: Double = 0,
        orientation: CGImagePropertyOrientation = .up
    ) -> (hasFace: Bool, usedVision: Bool, pose: ore_mouth_pose, confidence: Float, isMoving: Bool, isTurnedAway: Bool, faceCount: Int) {
        let meta = processIntoInternalBuffer(
            pixelBuffer: pixelBuffer,
            timestampSeconds: timestampSeconds,
            orientation: orientation
        )
        memcpy(outCut, &cutBuffer, Int(ORE_MOUTH_CUT_PIXELS))
        return (meta.hasFace, meta.usedVision, meta.pose, meta.confidence, isMovingState, lastIsTurnedAway, lastFaceCount)
    }

    private struct StepMeta {
        var hasFace: Bool
        var usedVision: Bool
        var pose: ore_mouth_pose
        var confidence: Float
        var correlation: Float
    }

    private func makeImageView(lockedPixelBuffer pb: CVPixelBuffer) -> ore_mouth_image_view? {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let w = Int32(CVPixelBufferGetWidth(pb))
        let h = Int32(CVPixelBufferGetHeight(pb))
        guard w > 0, h > 0 else { return nil }

        switch fmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
            let stride = Int32(CVPixelBufferGetBytesPerRowOfPlane(pb, 0))
            return ore_mouth_image_view(
                data: base.assumingMemoryBound(to: UInt8.self),
                width: w, height: h, stride: stride, format: ORE_MOUTH_FMT_NV12_VIDEO
            )

        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
            let stride = Int32(CVPixelBufferGetBytesPerRowOfPlane(pb, 0))
            return ore_mouth_image_view(
                data: base.assumingMemoryBound(to: UInt8.self),
                width: w, height: h, stride: stride, format: ORE_MOUTH_FMT_NV12_FULL
            )

        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
            let stride = Int32(CVPixelBufferGetBytesPerRow(pb))
            return ore_mouth_image_view(
                data: base.assumingMemoryBound(to: UInt8.self),
                width: w, height: h, stride: stride, format: ORE_MOUTH_FMT_BGRA
            )

        case kCVPixelFormatType_OneComponent8:
            guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
            let stride = Int32(CVPixelBufferGetBytesPerRow(pb))
            return ore_mouth_image_view(
                data: base.assumingMemoryBound(to: UInt8.self),
                width: w, height: h, stride: stride, format: ORE_MOUTH_FMT_GRAY8
            )

        default:
            return nil
        }
    }

    private func fusePose(
        tracked: ore_mouth_pose,
        corr: Float,
        vision: ore_mouth_pose,
        faceWidth: Float
    ) -> ore_mouth_pose {
        if corr < 0.78 { return vision }
        let innovPct = hypotf(vision.cx - tracked.cx, vision.cy - tracked.cy) / max(faceWidth, 1.0) * 100.0
        var k: Float = 0.50
        if innovPct > 4.0 {
            let t = min(1.0, (innovPct - 4.0) / 5.0)
            k = 0.50 + 0.50 * t
        }
        return ore_mouth_pose(
            cx: tracked.cx + k * (vision.cx - tracked.cx),
            cy: tracked.cy + k * (vision.cy - tracked.cy),
            scale: tracked.scale + 0.50 * (vision.scale - tracked.scale),
            angle: tracked.angle + 0.50 * (vision.angle - tracked.angle)
        )
    }

    private func processIntoInternalBuffer(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double,
        orientation: CGImagePropertyOrientation
    ) -> StepMeta {
        totalFramesProcessed += 1
        let nominalDT = 1.0 / max(config.targetFPS, 1.0)
        let dt: Double
        if timestampSeconds.isFinite, let prevT = lastFrameTimestamp, timestampSeconds > prevT,
           timestampSeconds - prevT < 5.0 {
            dt = timestampSeconds - prevT
        } else {
            dt = nominalDT
        }
        if timestampSeconds.isFinite && (timestampSeconds > 0 || lastFrameTimestamp != nil) {
            lastFrameTimestamp = timestampSeconds
        }
        let maxVisionSeconds = Double(max(1, config.maxVisionInterval)) * nominalDT
        let unseenProbeSeconds = Double(max(1, config.unseenProbeInterval)) * nominalDT

        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            memset(&cutBuffer, 0, Int(ORE_MOUTH_CUT_PIXELS))
            return StepMeta(hasFace: false, usedVision: false, pose: lastPose, confidence: 0, correlation: 0)
        }
        var isLocked = true
        defer {
            if isLocked { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        }

        guard var view = makeImageView(lockedPixelBuffer: pixelBuffer) else {
            memset(&cutBuffer, 0, Int(ORE_MOUTH_CUT_PIXELS))
            return StepMeta(hasFace: false, usedVision: false, pose: lastPose, confidence: 0, correlation: 0)
        }

        var callVision = false
        var hadTrack = false
        var trkPose = lastPose
        var trkCorr: Float = 0
        var trkConf: Float = 0

        if !hasFace {
            let probeIntervalSec: Double
            if consecutiveMisses <= 1 { probeIntervalSec = 3.0 * nominalDT }
            else if consecutiveMisses == 2 { probeIntervalSec = 6.0 * nominalDT }
            else if consecutiveMisses == 3 { probeIntervalSec = unseenProbeSeconds }
            else { probeIntervalSec = maxVisionSeconds }

            if secondsSinceVision + 1e-6 >= probeIntervalSec {
                callVision = true
            } else {
                framesSinceVision += 1
                secondsSinceVision += dt
            }
        } else {
            if secondsSinceVision + 1e-6 < maxVisionSeconds || config.useKalmanFusion {
                let step = ore_mouth_tracker_step(tracker, &view)
                trkPose = step.pose
                trkCorr = step.correlation
                trkConf = step.confidence
                hadTrack = (step.valid != 0)
                if secondsSinceVision + 1e-6 >= maxVisionSeconds || step.valid == 0 ||
                   (config.useAdaptiveRefresh && step.needs_vision != 0) {
                    callVision = true
                } else {
                    lastPose = step.pose
                    framesSinceVision += 1
                    secondsSinceVision += dt
                }
            } else {
                callVision = true
            }
        }

        var usedVision = false
        var outConf: Float = 0

        if callVision {
            usedVision = true
            totalVisionCalls += 1
            framesSinceVision = 1
            secondsSinceVision = dt
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
            isLocked = false
            let visionRes = runVision(on: pixelBuffer, orientation: orientation)
            guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess,
                  let v2 = makeImageView(lockedPixelBuffer: pixelBuffer) else {
                memset(&cutBuffer, 0, Int(ORE_MOUTH_CUT_PIXELS))
                return StepMeta(hasFace: false, usedVision: true, pose: lastPose, confidence: 0, correlation: 0)
            }
            isLocked = true
            view = v2

            let mirrorX = (orientation == .upMirrored)
            let rawWf = Float(view.width - 1)

            lastFaceCount = visionRes.summaries.count
            lastFaces = visionRes.summaries

            if var anchor = visionRes.primaryAnchor {
                if mirrorX {
                    let leX = anchor.left_eye_x, leY = anchor.left_eye_y
                    let reX = anchor.right_eye_x, reY = anchor.right_eye_y
                    anchor.left_eye_x = rawWf - reX; anchor.left_eye_y = reY
                    anchor.right_eye_x = rawWf - leX; anchor.right_eye_y = leY
                    let mlX = anchor.mouth_l_x, mlY = anchor.mouth_l_y
                    let mrX = anchor.mouth_r_x, mrY = anchor.mouth_r_y
                    anchor.mouth_l_x = rawWf - mrX; anchor.mouth_l_y = mrY
                    anchor.mouth_r_x = rawWf - mlX; anchor.mouth_r_y = mlY
                    anchor.nose_base_x = rawWf - anchor.nose_base_x
                    anchor.nose_tip_x = rawWf - anchor.nose_tip_x
                    anchor.lips_x = rawWf - anchor.lips_x
                    anchor.box_x = rawWf - (anchor.box_x + anchor.box_w)
                }
                var vp = ore_mouth_pose(cx: 0, cy: 0, scale: 1, angle: 0)
                if ore_mouth_pose_from_anchors(&anchor, &vp) != 0 {
                    let finalPose: ore_mouth_pose
                    if config.useKalmanFusion && hadTrack {
                        finalPose = fusePose(tracked: trkPose, corr: trkCorr, vision: vp, faceWidth: anchor.face_width)
                    } else {
                        finalPose = vp
                    }
                    var fp = finalPose
                    ore_mouth_tracker_reset_anchor(tracker, &view, &fp, &anchor)
                    lastPose = finalPose
                    lastFaceWidth = max(anchor.face_width, 1.0)
                    lastBoxOffsetX = anchor.box_x - anchor.lips_x
                    lastBoxOffsetY = anchor.box_y - anchor.lips_y
                    lastBoxW = anchor.box_w
                    lastBoxH = anchor.box_h
                    lastVisionConf = anchor.vision_conf
                    lastTurnedScore = visionRes.turnedScore
                    lastIsTurnedAway = visionRes.isTurnedAway
                    lastMouthOpeningNorm = visionRes.mouthOpeningNorm
                    lastMouthWidthNorm = visionRes.mouthWidthNorm
                    // Project mouth corners into canonical 88x88 cut coordinates under finalPose.
                    let invScale = finalPose.scale > 1e-6 ? (1.0 / finalPose.scale) : 0.0
                    let ca = cosf(finalPose.angle)
                    let sa = sinf(finalPose.angle)
                    let dxL = anchor.mouth_l_x - finalPose.cx
                    let dyL = anchor.mouth_l_y - finalPose.cy
                    let dxR = anchor.mouth_r_x - finalPose.cx
                    let dyR = anchor.mouth_r_y - finalPose.cy
                    let uL = Float(ORE_MOUTH_CUT_CENTER) + (dxL * ca + dyL * sa) * invScale
                    let vL = Float(ORE_MOUTH_CUT_CENTER) + (-dxL * sa + dyL * ca) * invScale
                    let uR = Float(ORE_MOUTH_CUT_CENTER) + (dxR * ca + dyR * sa) * invScale
                    let vR = Float(ORE_MOUTH_CUT_CENTER) + (-dxR * sa + dyR * ca) * invScale
                    lastMouthWidthCutPx = hypotf(uR - uL, vR - vL)
                    lastMouthCenterCutX = 0.5 * (uL + uR)
                    lastMouthCenterCutY = 0.5 * (vL + vR)
                    lastResidualTiltDeg = atan2f(vR - vL, uR - uL) * (180.0 / Float.pi)
                    lastSourceRollDeg = finalPose.angle * (180.0 / Float.pi)
                    hasFace = true
                    consecutiveMisses = 0
                    outConf = anchor.vision_conf * (lastIsTurnedAway ? 0.65 : 1.0)
                    trkCorr = 1.0
                } else {
                    hasFace = false
                    hasPrevCut = false
                    consecutiveMisses += 1
                }
            } else {
                hasFace = false
                hasPrevCut = false
                consecutiveMisses += 1
                lastTurnedScore = 0
                lastIsTurnedAway = false
                motionEMA = 0
                isMovingState = false
            }
        } else if hasFace {
            // Rate-independent confidence decay: 0.20/s (matches 0.008/frame at 25 fps).
            let ageDecay = max(0.75, 1.0 - Float(secondsSinceVision) * 0.20)
            outConf = min(1.0, max(0.0, trkConf * lastVisionConf * ageDecay * (lastIsTurnedAway ? 0.70 : 1.0)))
        }

        if hasFace {
            var p = lastPose
            ore_mouth_cut_88x88(&view, &p, &cutBuffer)
            if orientation == .upMirrored {
                let sz = Int(ORE_MOUTH_CUT_SIZE)
                for r in 0..<sz {
                    let base = r * sz
                    for c in 0..<(sz / 2) {
                        cutBuffer.swapAt(base + c, base + sz - 1 - c)
                    }
                }
            }
            if hasPrevCut {
                let rawMotion = ore_mouth_compute_motion_score(&prevCutBuffer, &cutBuffer)
                // Time-based exponential smoothing matching 0.45 at 25 fps (tau ~ 0.067 s).
                let alpha = Float(1.0 - exp(-max(0.001, dt) / 0.0669))
                motionEMA = (1.0 - alpha) * motionEMA + alpha * rawMotion
                if isMovingState {
                    if motionEMA < config.movingThresholdOff { isMovingState = false }
                } else {
                    if motionEMA > config.movingThresholdOn { isMovingState = true }
                }
            } else {
                motionEMA = 0
                isMovingState = false
            }
            memcpy(&prevCutBuffer, &cutBuffer, Int(ORE_MOUTH_CUT_PIXELS))
            hasPrevCut = true
        } else {
            memset(&cutBuffer, 0, Int(ORE_MOUTH_CUT_PIXELS))
        }

        return StepMeta(hasFace: hasFace, usedVision: usedVision, pose: lastPose, confidence: outConf, correlation: trkCorr)
    }

    private func currentPrimaryBox() -> CGRect {
        guard hasFace else { return .zero }
        return CGRect(
            x: Double(lastPose.cx + lastBoxOffsetX),
            y: Double(lastPose.cy + lastBoxOffsetY),
            width: Double(lastBoxW),
            height: Double(lastBoxH)
        )
    }

    private struct Pt {
        var x: Double
        var y: Double
    }

    private struct DecodedFace {
        var box: CGRect
        var area: Double
        var roll: Double
        var yaw: Double
        var confidence: Float
        var leftEye: Pt
        var rightEye: Pt
        var noseTip: Pt
        var noseBase: Pt
        var mouthLeft: Pt
        var mouthRight: Pt
        var mouthOpeningPx: Double
        var lipsCentroid: Pt
        var faceWidth: Double
        var faceHeight: Double
        var headTurnProxy: Double
    }

    private struct VisionScanResult {
        var primaryAnchor: ore_mouth_vision_anchor?
        var summaries: [OreDetectedFaceSummary]
        var turnedScore: Float
        var isTurnedAway: Bool
        var mouthOpeningNorm: Float
        var mouthWidthNorm: Float
    }

    private static func centroid(of pts: [Pt]) -> Pt {
        var sx = 0.0
        var sy = 0.0
        for p in pts { sx += p.x; sy += p.y }
        let inv = 1.0 / Double(pts.count)
        return Pt(x: sx * inv, y: sy * inv)
    }

    private func runVision(
        on pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation
    ) -> VisionScanResult {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation)
        do {
            try handler.perform([visionRequest])
        } catch {
            return VisionScanResult(primaryAnchor: nil, summaries: [], turnedScore: 0, isTurnedAway: false, mouthOpeningNorm: 0, mouthWidthNorm: 0.25)
        }
        guard let obsList = visionRequest.results, !obsList.isEmpty else {
            return VisionScanResult(primaryAnchor: nil, summaries: [], turnedScore: 0, isTurnedAway: false, mouthOpeningNorm: 0, mouthWidthNorm: 0.25)
        }

        let rawW = CVPixelBufferGetWidth(pixelBuffer)
        let rawH = CVPixelBufferGetHeight(pixelBuffer)
        let (W, H): (Double, Double)
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            (W, H) = (Double(rawH), Double(rawW))
        default:
            (W, H) = (Double(rawW), Double(rawH))
        }
        let imgArea = max(W * H, 1.0)
        let imgSize = CGSize(width: W, height: H)

        func topLeft(_ region: VNFaceLandmarkRegion2D?) -> [Pt] {
            guard let region, region.pointCount > 0 else { return [] }
            return region.pointsInImage(imageSize: imgSize).map { Pt(x: Double($0.x), y: H - Double($0.y)) }
        }

        var decoded: [(det: DecodedFace, origIdx: Int)] = []
        decoded.reserveCapacity(obsList.count)

        for (idx, face) in obsList.enumerated() {
            guard let marks = face.landmarks else { continue }
            let leftEyePts = topLeft(marks.leftEye)
            let rightEyePts = topLeft(marks.rightEye)
            let outerLips = topLeft(marks.outerLips)
            let innerLips = topLeft(marks.innerLips)
            guard !leftEyePts.isEmpty, !rightEyePts.isEmpty,
                  outerLips.count > 3, innerLips.count > 3 else { continue }

            let b = face.boundingBox
            let box = CGRect(
                x: Double(b.minX) * W,
                y: (1.0 - Double(b.maxY)) * H,
                width: Double(b.width) * W,
                height: Double(b.height) * H
            )
            // Left and right in the picture, whichever eye the finder calls the left one:
            // the wrong way round, the chin would lie above the eyes.
            let eyes = [Self.centroid(of: leftEyePts), Self.centroid(of: rightEyePts)].sorted { $0.x < $1.x }
            let (leftEye, rightEye) = (eyes[0], eyes[1])
            let eyeMid = Pt(x: 0.5 * (leftEye.x + rightEye.x), y: 0.5 * (leftEye.y + rightEye.y))

            let eyeVecX = rightEye.x - leftEye.x
            let eyeVecY = rightEye.y - leftEye.y
            let eyeLen = hypot(eyeVecX, eyeVecY)
            let (ex, ey): (Double, Double) = eyeLen > 1e-3 ? (eyeVecX / eyeLen, eyeVecY / eyeLen) : (1.0, 0.0)
            let (fx, fy) = (-ey, ex)

            guard let mouthLeft = outerLips.min(by: { ($0.x * ex + $0.y * ey) < ($1.x * ex + $1.y * ey) }),
                  let mouthRight = outerLips.max(by: { ($0.x * ex + $0.y * ey) < ($1.x * ex + $1.y * ey) }) else {
                continue
            }
            let mouthCenter = Pt(x: 0.5 * (mouthLeft.x + mouthRight.x), y: 0.5 * (mouthLeft.y + mouthRight.y))
            let mouthSpan = max(hypot(mouthRight.x - mouthLeft.x, mouthRight.y - mouthLeft.y), 1.0)
            let mux = (mouthRight.x - mouthLeft.x) / mouthSpan
            let muy = (mouthRight.y - mouthLeft.y) / mouthSpan
            var minDown = Double.greatestFiniteMagnitude
            var maxDown = -Double.greatestFiniteMagnitude
            for lp in innerLips {
                let dx = lp.x - mouthLeft.x
                let dy = lp.y - mouthLeft.y
                let along = dx * mux + dy * muy
                if along > mouthSpan * 0.25 && along < mouthSpan * 0.75 {
                    let down = -dx * muy + dy * mux
                    if down < minDown { minDown = down }
                    if down > maxDown { maxDown = down }
                }
            }
            if minDown > maxDown {
                for lp in innerLips {
                    let down = -(lp.x - mouthLeft.x) * muy + (lp.y - mouthLeft.y) * mux
                    if down < minDown { minDown = down }
                    if down > maxDown { maxDown = down }
                }
            }
            let mouthOpeningPx = max(0.0, maxDown - minDown)

            let nose = topLeft(marks.nose)
            let noseCrest = topLeft(marks.noseCrest)
            let noseTip: Pt
            if noseCrest.count >= 4 {
                noseTip = noseCrest[3]
            } else if !nose.isEmpty {
                noseTip = Self.centroid(of: nose)
            } else {
                noseTip = Pt(
                    x: eyeMid.x + (mouthCenter.x - eyeMid.x) * 0.65,
                    y: eyeMid.y + (mouthCenter.y - eyeMid.y) * 0.65
                )
            }

            let noseBase: Pt
            if nose.count >= 7 {
                noseBase = Self.centroid(of: Array(nose[2...6]))
            } else if !nose.isEmpty {
                noseBase = Self.centroid(of: nose)
            } else {
                noseBase = noseTip
            }
            let lipsCentroid = Self.centroid(of: outerLips + innerLips)

            var faceWidth = max(Double(box.width), 1.0)
            var faceHeight = max(Double(box.height), 1.0)
            let faceContour = topLeft(marks.faceContour)
            if faceContour.count >= 3 {
                var minU = Double.greatestFiniteMagnitude
                var maxU = -Double.greatestFiniteMagnitude
                var maxDown = -Double.greatestFiniteMagnitude
                for pt in faceContour {
                    let u = pt.x * ex + pt.y * ey
                    if u < minU { minU = u }
                    if u > maxU { maxU = u }
                    let down = (pt.x - eyeMid.x) * fx + (pt.y - eyeMid.y) * fy
                    if down > maxDown { maxDown = down }
                }
                if maxU - minU > 1.0 { faceWidth = maxU - minU }
                if maxDown > 1.0 { faceHeight = maxDown * 1.6 }
            }

            let eyeDenom = eyeVecX * eyeVecX + eyeVecY * eyeVecY
            let headTurnProxy: Double
            if eyeDenom > 1e-6 {
                let dx = noseTip.x - eyeMid.x
                let dy = noseTip.y - eyeMid.y
                headTurnProxy = (dx * eyeVecX + dy * eyeVecY) / eyeDenom
            } else {
                headTurnProxy = 0.0
            }

            let det = DecodedFace(
                box: box,
                area: Double(box.width * box.height),
                roll: face.roll?.doubleValue ?? 0,
                yaw: face.yaw?.doubleValue ?? 0,
                confidence: face.confidence,
                leftEye: leftEye,
                rightEye: rightEye,
                noseTip: noseTip,
                noseBase: noseBase,
                mouthLeft: mouthLeft,
                mouthRight: mouthRight,
                mouthOpeningPx: mouthOpeningPx,
                lipsCentroid: lipsCentroid,
                faceWidth: faceWidth,
                faceHeight: faceHeight,
                headTurnProxy: headTurnProxy
            )
            decoded.append((det, idx))
        }

        guard !decoded.isEmpty else {
            return VisionScanResult(primaryAnchor: nil, summaries: [], turnedScore: 0, isTurnedAway: false, mouthOpeningNorm: 0, mouthWidthNorm: 0.25)
        }

        decoded.sort { a, b in
            if abs(a.det.area - b.det.area) > 1e-6 { return a.det.area > b.det.area }
            if a.det.confidence != b.det.confidence { return a.det.confidence > b.det.confidence }
            return a.det.box.minX < b.det.box.minX
        }

        let summaries: [OreDetectedFaceSummary] = decoded.enumerated().map { rank, item in
            OreDetectedFaceSummary(
                index: item.origIdx,
                boundingBox: item.det.box,
                area: item.det.area,
                areaFraction: item.det.area / imgArea,
                confidence: item.det.confidence,
                isLargest: rank == 0
            )
        }

        let p = decoded[0].det
        let absHT = Float(abs(p.headTurnProxy))
        let absYaw = Float(abs(p.yaw))
        let turnedScore = min(1.0, max(absHT / 0.55, absYaw / 1.40))
        let isTurnedAway = (absHT > config.turnedHeadProxyThreshold || absYaw >= 1.20)

        let anchor = ore_mouth_vision_anchor(
            left_eye_x: Float(p.leftEye.x),
            left_eye_y: Float(p.leftEye.y),
            right_eye_x: Float(p.rightEye.x),
            right_eye_y: Float(p.rightEye.y),
            nose_base_x: Float(p.noseBase.x),
            nose_base_y: Float(p.noseBase.y),
            lips_x: Float(p.lipsCentroid.x),
            lips_y: Float(p.lipsCentroid.y),
            mouth_l_x: Float(p.mouthLeft.x),
            mouth_l_y: Float(p.mouthLeft.y),
            mouth_r_x: Float(p.mouthRight.x),
            mouth_r_y: Float(p.mouthRight.y),
            nose_tip_x: Float(p.noseTip.x),
            nose_tip_y: Float(p.noseTip.y),
            face_width: Float(p.faceWidth),
            face_height: Float(p.faceHeight),
            box_x: Float(p.box.minX),
            box_y: Float(p.box.minY),
            box_w: Float(p.box.width),
            box_h: Float(p.box.height),
            vision_yaw: Float(p.yaw),
            vision_roll: Float(p.roll),
            vision_conf: p.confidence,
            face_count: Int32(decoded.count)
        )

        let mwPx = hypot(p.mouthRight.x - p.mouthLeft.x, p.mouthRight.y - p.mouthLeft.y)
        return VisionScanResult(
            primaryAnchor: anchor,
            summaries: summaries,
            turnedScore: turnedScore,
            isTurnedAway: isTurnedAway,
            mouthOpeningNorm: Float(p.mouthOpeningPx / max(p.faceHeight, 1.0)),
            mouthWidthNorm: Float(mwPx / max(p.faceWidth, 1.0))
        )
    }
}
#endif
