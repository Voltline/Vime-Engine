import Foundation
import CVimeHost

public struct NativeFrame: Decodable, Sendable {
    public struct Edit: Decodable, Sendable {
        public let insert: String?
        public let delete: Int?
        public let `return`: Bool?
        public let move: Int?
    }

    public struct Candidate: Decodable, Sendable {
        public let text: String
        public let reading: String
        public let consumed: Int
        public let flags: UInt32
        public let selected: Bool?
    }

    public let status: Int32
    public let edits: [Edit]
    public let language: String
    public let composing: Bool
    public let preedit: String
    public let caret: Int
    public let revision: UInt64
    public let candidates: [Candidate]
    public let syllables: [String]
    public let syllable: String?
    public let range: String?
    public let characters: [String]?
    public let reading: String?
    public let results: [String]?
    public let completions: [String]?
    public let emoji: [String]?
    public let contraction: String?
    public let learningRevision: UInt64?
    public let forget: String?
    public let reconvert: String?
    public var selectedRange: NSRange { NSRange(location: caret, length: 0) }
}

/// Keep a session on one serial executor. All returned values own their text.
/// Apply edits in order, then replace the marked text and its selected range.
public final class NativeSession {
    public enum Failure: Error { case dictionary, request, invalidText, stale, engine(Int32) }
    private let host: OpaquePointer

    public init(dictionary: URL, privateCache: URL? = nil, personalStore: URL? = nil) throws {
        guard dictionary.isFileURL, privateCache?.isFileURL != false, personalStore?.isFileURL != false,
              let handle = vime_host_open_with_store(dictionary.path, privateCache?.path, personalStore?.path) else {
            throw Failure.dictionary
        }
        host = handle
    }

    deinit { vime_host_close(host) }

    public func send(_ command: String, value: Int32 = 0, extra: Int32 = 0,
                     text: String = "", revision: UInt64 = 0) throws -> NativeFrame {
        guard !command.utf8.contains(0), !text.utf8.contains(0) else { throw Failure.invalidText }
        guard let json = vime_host_send(host, command, value, extra, text, revision) else {
            throw Failure.request
        }
        let frame = try JSONDecoder().decode(NativeFrame.self, from: Data(bytes: json, count: strlen(json)))
        if frame.status == 5 { throw Failure.stale }
        guard frame.status == 0 else { throw Failure.engine(frame.status) }
        return frame
    }

    /// Each field starts private. Opt in only after examining its input traits.
    public func startInput(allowLearning: Bool = false) throws -> NativeFrame {
        let frame = try send("startInput")
        return allowLearning ? try send("privateInput", value: 0) : frame
    }

    /// Acknowledge an applied selection once, with a persistent unique event ID.
    public func acknowledge(_ frame: NativeFrame, eventID: UInt64) throws -> NativeFrame {
        guard let revision = frame.learningRevision else { throw Failure.stale }
        return try send("acknowledge", text: String(eventID), revision: revision)
    }

    public func select(_ index: Int, in frame: NativeFrame) throws -> NativeFrame {
        guard frame.candidates.indices.contains(index), frame.revision != 0 else { throw Failure.stale }
        return try send("select", value: Int32(index), revision: frame.revision)
    }

    public func moveCaret(toPreeditOffset offset: Int) throws -> NativeFrame {
        try send("moveCaret", value: Int32(clamping: offset))
    }
}
