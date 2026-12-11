import Foundation

// CoreML's interface as far as Vime's model code uses it. No model ever loads:
// MLModel(contentsOf:) throws, so callers take their "model unavailable" path.

public struct MLModelError: Error, CustomStringConvertible {
    public var description: String { "Core ML is not available on this platform" }
}

public enum MLComputeUnits: Int, Sendable { case cpuOnly, cpuAndGPU, all, cpuAndNeuralEngine }
public enum MLMultiArrayDataType: Int, Sendable { case double, float64, float32, float16, float, int32, int8 }

public struct MLOptimizationHints: Sendable {
    public enum ReshapeFrequency: Sendable { case frequent, infrequent }
    public enum SpecializationStrategy: Sendable { case `default`, fastPrediction }
    public var reshapeFrequency: ReshapeFrequency = .frequent
    public var specializationStrategy: SpecializationStrategy = .default
    public init() {}
}

public final class MLModelConfiguration: @unchecked Sendable {
    public var computeUnits: MLComputeUnits = .all
    public var optimizationHints = MLOptimizationHints()
    public var functionName: String?
    public var allowLowPrecisionAccumulationOnGPU = false
    public init() {}
}

public final class MLPredictionOptions: @unchecked Sendable {
    public var outputBackings: [String: Any] = [:]
    public init() {}
}

public protocol MLFeatureProvider {
    var featureNames: Set<String> { get }
    func featureValue(for featureName: String) -> MLFeatureValue?
}

public final class MLFeatureValue: @unchecked Sendable {
    public let multiArrayValue: MLMultiArray?
    public init(multiArray: MLMultiArray) { multiArrayValue = multiArray }
}

public final class MLDictionaryFeatureProvider: MLFeatureProvider, @unchecked Sendable {
    let values: [String: Any]
    public init(dictionary: [String: Any]) throws { values = dictionary }
    public var featureNames: Set<String> { Set(values.keys) }
    public func featureValue(for featureName: String) -> MLFeatureValue? {
        (values[featureName] as? MLMultiArray).map(MLFeatureValue.init(multiArray:))
    }
}

public final class MLModel: @unchecked Sendable {
    public init(contentsOf url: URL, configuration: MLModelConfiguration = MLModelConfiguration()) throws {
        throw MLModelError()
    }
    public func prediction(from input: MLFeatureProvider) throws -> MLFeatureProvider { throw MLModelError() }
    public func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        throw MLModelError()
    }
}

public final class MLMultiArray: @unchecked Sendable {
    public let dataPointer: UnsafeMutableRawPointer
    public let shape: [NSNumber]
    public let strides: [NSNumber]
    public let dataType: MLMultiArrayDataType
    public let count: Int
    private let owned: Bool

    private static func size(_ type: MLMultiArrayDataType) -> Int {
        switch type {
        case .double, .float64: 8
        case .float32, .float, .int32: 4
        case .float16: 2
        case .int8: 1
        }
    }
    private static func strides(for shape: [NSNumber]) -> [NSNumber] {
        var result = [Int](repeating: 1, count: shape.count)
        var step = 1
        for i in shape.indices.reversed() { result[i] = step; step *= shape[i].intValue }
        return result.map { NSNumber(value: $0) }
    }

    public init(shape: [NSNumber], dataType: MLMultiArrayDataType) throws {
        self.shape = shape
        self.dataType = dataType
        strides = Self.strides(for: shape)
        count = shape.reduce(1) { $0 * $1.intValue }
        dataPointer = .allocate(byteCount: max(1, count * Self.size(dataType)), alignment: 16)
        dataPointer.initializeMemory(as: UInt8.self, repeating: 0, count: max(1, count * Self.size(dataType)))
        owned = true
    }

    public init(dataPointer: UnsafeMutableRawPointer, shape: [NSNumber], dataType: MLMultiArrayDataType,
                strides: [NSNumber], deallocator: ((UnsafeMutableRawPointer) -> Void)? = nil) throws {
        self.dataPointer = dataPointer
        self.shape = shape
        self.dataType = dataType
        self.strides = strides
        count = shape.reduce(1) { $0 * $1.intValue }
        owned = false
    }

    deinit { if owned { dataPointer.deallocate() } }

    public func withUnsafeBufferPointer<T, R>(ofType type: T.Type, _ body: (UnsafeBufferPointer<T>) throws -> R) rethrows -> R {
        try body(UnsafeBufferPointer(start: dataPointer.assumingMemoryBound(to: T.self), count: count))
    }
    public func withUnsafeMutableBufferPointer<T, R>(ofType type: T.Type,
                                                     _ body: (UnsafeMutableBufferPointer<T>, [Int]) throws -> R) rethrows -> R {
        try body(UnsafeMutableBufferPointer(start: dataPointer.assumingMemoryBound(to: T.self), count: count),
                 strides.map(\.intValue))
    }
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(start: dataPointer, count: count * Self.size(dataType)))
    }
    public subscript(index: Int) -> NSNumber {
        get {
            switch dataType {
            case .int32: NSNumber(value: dataPointer.assumingMemoryBound(to: Int32.self)[index])
            case .double, .float64: NSNumber(value: dataPointer.assumingMemoryBound(to: Double.self)[index])
            default: NSNumber(value: dataPointer.assumingMemoryBound(to: Float.self)[index])
            }
        }
        set {
            switch dataType {
            case .int32: dataPointer.assumingMemoryBound(to: Int32.self)[index] = newValue.int32Value
            case .double, .float64: dataPointer.assumingMemoryBound(to: Double.self)[index] = newValue.doubleValue
            default: dataPointer.assumingMemoryBound(to: Float.self)[index] = newValue.floatValue
            }
        }
    }
}
