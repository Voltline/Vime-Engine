import CryptoKit
import Darwin
import Foundation

/// The app, Shortcuts and backup restoration can each hold a different snapshot.
/// Keep no second copy of the dictionary. Only compare contents when saving.
nonisolated struct UserDictionaryFile {
    private enum Version {
        case unread, invalid, loaded([UInt8]?)
    }

    private struct Conflict: LocalizedError {
        var errorDescription: String? {
            String(localized: "词典已更改，请重新读取词典后再试。")
        }
    }

    private var version = Version.unread

    private func contents(_ url: URL, limit: Int) throws -> Data? {
        let file: FileHandle
        do { file = try FileHandle(forReadingFrom: url) }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return nil }
        defer { try? file.close() }
        return try file.read(upToCount: limit + 1) ?? Data()
    }

    private func digest(_ data: Data) -> [UInt8] { Array(SHA256.hash(data: data)) }

    mutating func read<Entry>(_ url: URL, limit: Int, decode: (Data) throws -> [Entry]) throws -> [Entry] {
        version = .invalid
        let data = try contents(url, limit: limit)
        let entries = try data.map(decode) ?? []
        version = .loaded(data.map(digest))
        return entries
    }

    mutating func save(_ data: Data, to url: URL, limit: Int) throws {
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

        switch version {
        case .unread: break // Explicit replacement without a preceding read.
        case .invalid: throw Conflict()
        case .loaded(let expected):
            guard try contents(url, limit: limit).map(digest) == expected else {
                version = .invalid
                throw Conflict()
            }
        }
        try data.write(to: url, options: .atomic)
        version = .loaded(digest(data))
    }
}
