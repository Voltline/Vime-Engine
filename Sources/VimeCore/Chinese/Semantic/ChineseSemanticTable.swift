import Foundation

/// A read-only table of 64-dimensional word directions for the interest
/// suggestion (按兴趣推荐简拼词). Built offline by the app's
/// `Scripts/Semantic/build_table.py` from VimeML's next-token distributions:
/// centred on a fixed public word set, projected by PCA, unit length, and
/// quantized per row to signed 8-bit integers with a float scale.
///
/// Layout, little-endian:
/// - 64-byte header: "VSEM", format 1, word count (u32), dimensions (u16),
///   quantization (u8, 2 = int8), reserved (u8), the 16-byte fingerprint of
///   the model files it was built from, then the offsets of the hash array
///   and of the rows, and the total length (u64 each).
/// - `count` FNV-1a 64-bit hashes of the words' UTF-8, ascending.
/// - `count` rows in the same order: a Float32 scale, then `dimensions` Int8.
///
/// The file is mapped, never read whole; a lookup is a binary search and one
/// row. A table built for another model (fingerprint mismatch), or a damaged
/// one, does not load, and the trial then nominates nothing.
nonisolated final class ChineseSemanticTable: @unchecked Sendable {
    static let resource = "VimeSemanticZh"
    static let dimensions = 64
    private static let headerSize = 64
    private static let magic: [UInt8] = Array("VSEM".utf8)

    let count: Int
    let fingerprint: Data
    private let data: Data
    private let hashOffset: Int
    private let rowOffset: Int
    private var rowSize: Int { 4 + Self.dimensions }

    /// Loads `url` if its header is whole and its fingerprint is `expected`.
    init?(url: URL, expected: Data) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= Self.headerSize,
              Array(data.prefix(4)) == Self.magic else { return nil }
        func u32(_ at: Int) -> Int { Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }.littleEndian) }
        func u64(_ at: Int) -> Int? { Int(exactly: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) }.littleEndian) }
        let dims = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt16.self) }.littleEndian)
        let count = u32(8)
        let fingerprint = data.subdata(in: 16..<32)
        guard let hashOffset = u64(32), let rowOffset = u64(40), let total = u64(48),
              u32(4) == 1, dims == Self.dimensions, data[14] == 2, total == data.count, fingerprint == expected,
              count > 0, hashOffset == Self.headerSize, rowOffset == hashOffset + 8 * count,
              rowOffset + count * (4 + dims) == total else { return nil }
        self.data = data
        self.count = count
        self.fingerprint = fingerprint
        self.hashOffset = hashOffset
        self.rowOffset = rowOffset
    }

    static func hash(_ word: String) -> UInt64 {
        word.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    /// The word's unit direction, or nil when the table does not hold it.
    func vector(_ word: String) -> [Float]? {
        let key = Self.hash(word)
        return data.withUnsafeBytes { bytes -> [Float]? in
            var low = 0, high = count
            while low < high {
                let mid = (low + high) / 2
                if UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: hashOffset + mid * 8, as: UInt64.self)) < key {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            guard low < count,
                  UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: hashOffset + low * 8, as: UInt64.self)) == key
            else { return nil }
            let row = rowOffset + low * rowSize
            let scale = Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: row, as: UInt32.self)))
            guard scale.isFinite, scale > 0, scale <= Float.greatestFiniteMagnitude / 128 else { return nil }
            return (0..<Self.dimensions).map { Float(Int8(bitPattern: bytes[row + 4 + $0])) * scale }
        }
    }

    /// The fingerprint a table must carry to be used with the model in
    /// `bundle`: FNV-1a 64 of the Chinese model manifest, then of the
    /// tokenizer. Nil when either file is missing.
    static func modelFingerprint(bundle: Bundle) -> Data? {
        guard let manifest = bundle.url(forResource: ChineseLanguageModel.defaultVersion.variant.manifestResource, withExtension: "json"),
              let tokenizer = bundle.url(forResource: ChineseLanguageModel.tokenizerResource, withExtension: "model"),
              let a = try? Data(contentsOf: manifest), let b = try? Data(contentsOf: tokenizer) else { return nil }
        func fnv(_ d: Data) -> UInt64 {
            d.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        }
        var out = Data()
        for value in [fnv(a), fnv(b)] { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        return out
    }

    /// The bundled table, checked against the bundled model; loaded once.
    static func bundled(_ bundle: Bundle = .keyboardResources) -> ChineseSemanticTable? {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[bundle.bundleURL] { return cached }
        let table = bundle.url(forResource: resource, withExtension: "bin").flatMap { url in
            modelFingerprint(bundle: bundle).flatMap { ChineseSemanticTable(url: url, expected: $0) }
        }
        cache[bundle.bundleURL] = table
        return table
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [URL: ChineseSemanticTable?] = [:]
}
