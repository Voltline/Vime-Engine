import CryptoKit
import Foundation

/// Four slots per hash bucket bound insertion work even after months of use.
/// Each record stores 64 bits of SHA-256, 31 bits of minutes and a prefix bit.
/// A bucket collision can forget a first hit. Promotion requires a full tag match.
nonisolated struct ChineseCollocationHistory {
    private static let capacity = 16_384
    private var tags = [UInt64](repeating: 0, count: capacity)
    private var stamps = [UInt32](repeating: 0, count: capacity)
    private(set) var count = 0

    static let recordBytes = 12

    mutating func observe(_ key: String, weight: Double, at time: TimeInterval) -> (weight: Double, at: TimeInterval)? {
        let tag = SHA256.hash(data: Data(key.utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let minute = UInt32(min(2_147_483_646, max(0, time / 60))) + 1
        let stamp = (minute << 1) | (weight == 0.5 ? 1 : 0)
        let i = slot(tag)
        if stamps[i] != 0, tags[i] == tag {
            let previous = stamps[i]
            stamps[i] = 0
            count -= 1
            return (previous & 1 == 1 ? 0.5 : 1, Double((previous >> 1) - 1) * 60)
        }
        put(tag, stamp, at: i)
        return nil
    }

    private func slot(_ tag: UInt64) -> Int {
        let start = Int(tag & 4095) * 4
        // A promotion can leave an empty slot before a still-live match.
        var oldest = start
        for i in start..<(start + 4) {
            if stamps[i] != 0 && tags[i] == tag { return i }
            if stamps[i] < stamps[oldest] { oldest = i }
        }
        return oldest
    }

    private mutating func put(_ tag: UInt64, _ stamp: UInt32, at i: Int) {
        if stamps[i] == 0 { count += 1 }
        tags[i] = tag
        stamps[i] = stamp
    }

    /// Adds another history's records, keeping the newer of two that compete.
    mutating func merge(_ data: Data) {
        var other = Self()
        other.load(data)
        for i in other.stamps.indices where other.stamps[i] != 0 {
            let at = slot(other.tags[i])
            if stamps[at] < other.stamps[i] { put(other.tags[i], other.stamps[i], at: at) }
        }
    }

    func packed() -> Data {
        var data = Data(capacity: count * Self.recordBytes)
        for i in stamps.indices.filter({ stamps[$0] != 0 }).sorted(by: { stamps[$0] > stamps[$1] }) {
            withUnsafeBytes(of: tags[i].littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: stamps[i].littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    mutating func load(_ data: Data) {
        guard data.count <= Self.capacity * Self.recordBytes, data.count % Self.recordBytes == 0 else { return }
        data.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: data.count, by: Self.recordBytes) {
                let tag = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                let stamp = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self))
                if stamp > 1 { put(tag, stamp, at: slot(tag)) }
            }
        }
    }
}
