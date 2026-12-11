import Foundation
#if canImport(Android)
import Android
#endif

/// os.Logger's interface over stderr. Interpolated values are written in full:
/// privacy redaction only matters for the system log, which this is not.
public struct Logger: Sendable {
    let label: String
    public init(subsystem: String, category: String) { label = category }
    public func debug(_ message: OSLogMessage) {}
    public func info(_ message: OSLogMessage) { write("I", message) }
    public func notice(_ message: OSLogMessage) { write("N", message) }
    public func warning(_ message: OSLogMessage) { write("W", message) }
    public func error(_ message: OSLogMessage) { write("E", message) }
    public func fault(_ message: OSLogMessage) { write("F", message) }
    public func log(_ message: OSLogMessage) { write("I", message) }
    private func write(_ level: String, _ message: OSLogMessage) {
        FileHandle.standardError.write(Data("\(level) Vime.\(label): \(message.text)\n".utf8))
    }
}

public struct OSLogPrivacy: Sendable {
    public static let `public` = OSLogPrivacy()
    public static let `private` = OSLogPrivacy()
    public static let sensitive = OSLogPrivacy()
    public static let auto = OSLogPrivacy()
    public static func `private`(mask: OSLogPrivacy.Mask) -> OSLogPrivacy { OSLogPrivacy() }
    public enum Mask: Sendable { case hash, none }
}

public struct OSLogMessage: ExpressibleByStringInterpolation, ExpressibleByStringLiteral {
    public var text: String
    public init(stringLiteral value: String) { text = value }
    public init(stringInterpolation: Interpolation) { text = stringInterpolation.text }
    public struct Interpolation: StringInterpolationProtocol {
        var text = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { text += literal }
        public mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, privacy: OSLogPrivacy = .auto) {
            text += String(describing: value())
        }
        public mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, format: Any, privacy: OSLogPrivacy = .auto) {
            text += String(describing: value())
        }
    }
}
