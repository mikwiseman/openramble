// Core ML without its models: none opens. LocalASR says then what it says on a Mac
// that hasn't got the model. For tests on Linux only.
import Foundation

public final class MLModelConfiguration {
    public enum ComputeUnits { case all, cpuAndNeuralEngine, cpuAndGPU, cpuOnly }
    public var computeUnits = ComputeUnits.all
    public init() {}
}

public final class MLMultiArray {
    public enum Kind { case float32 }
    public let dataPointer: UnsafeMutableRawPointer

    public init(shape: [NSNumber], dataType: Kind) throws {
        let bytes = shape.reduce(MemoryLayout<Float>.stride) { $0 * $1.intValue }
        dataPointer = .allocate(byteCount: bytes, alignment: 16)
        dataPointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    }

    deinit { dataPointer.deallocate() }
}

public struct MLFeatureValue {
    public let multiArrayValue: MLMultiArray?
    public init(multiArray: MLMultiArray) { multiArrayValue = multiArray }
}

public struct MLDictionaryFeatureProvider {
    let values: [String: MLFeatureValue]
    public init(dictionary: [String: MLFeatureValue]) throws { values = dictionary }
    public func featureValue(for name: String) -> MLFeatureValue? { values[name] }
}

public final class MLModel {
    public struct NotOnLinux: Error {}
    public init(contentsOf _: URL, configuration _: MLModelConfiguration) throws { throw NotOnLinux() }
    public func prediction(from _: MLDictionaryFeatureProvider) throws -> MLDictionaryFeatureProvider { throw NotOnLinux() }
}
