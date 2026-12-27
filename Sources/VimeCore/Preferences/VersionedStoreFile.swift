import CryptoKit
import Darwin
import Foundation

/// Different processes and workers can each hold a different snapshot.
/// Keep no second copy of the file. Only compare contents when saving.
nonisolated struct VersionedStoreFile {
    private enum Version {
        case unread, invalid, loaded([UInt8]?)
    }

    private struct Conflict: LocalizedError {
        var errorDescription: String? {
            String(localized: "数据已更改，请重新读取后再试。")
        }
    }

    private var version = Version.unread

    private func contents(_ url: URL, limit: Int) throws -> Data? {
        let file: FileHandle
        do { file = try FileHandle(forReadingFrom: url) }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return nil }
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        return data
    }

    private func digest(_ data: Data) -> [UInt8] { Array(SHA256.hash(data: data)) }

    mutating func read<Value>(_ url: URL, limit: Int, decode: (Data) throws -> Value) throws -> Value? {
        version = .invalid
        let data = try contents(url, limit: limit)
        let value = try data.map(decode)
        version = .loaded(data.map(digest))
        return value
    }

    private static func withLock(at url: URL, _ operation: () throws -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Atomic replacement changes the JSON inode. Coordinate on a stable
        // sidecar, without blocking the UI if another process is suspended.
        let descriptor = Darwin.open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(descriptor) }
        var result: Int32
        repeat { result = flock(descriptor, LOCK_EX | LOCK_NB) } while result != 0 && errno == EINTR
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = flock(descriptor, LOCK_UN) }

        try operation()
    }

    mutating func removeForReset(_ url: URL) throws {
        try Self.withLock(at: url) {
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile { }
            version = .loaded(nil)
        }
    }

    var requiresReload: Bool {
        if case .invalid = version { return true }
        return false
    }

    mutating func save(_ data: Data, to url: URL, limit: Int) throws {
        guard data.count <= limit else { throw CocoaError(.fileWriteUnknown) }
        guard !requiresReload else { throw Conflict() }
        try Self.withLock(at: url) {
            // Explicit replacement without a preceding read remains supported.
            if case .loaded(let expected) = version,
               try contents(url, limit: limit).map(digest) != expected {
                version = .invalid
                throw Conflict()
            }
            try data.write(to: url, options: .atomic)
            version = .loaded(digest(data))
        }
    }
}
