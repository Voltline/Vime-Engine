#if os(iOS) || os(macOS)
@testable import VimeCore
import XCTest

final class CoreMLCompileCacheTests: XCTestCase {
    private var caches: URL!
    private var defaults: UserDefaults!
    private let suite = "CoreMLCompileCacheTests"

    override func setUpWithError() throws {
        caches = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: caches)
        defaults.removePersistentDomain(forName: suite)
    }

    /// Lays out Core ML's cache as on the device:
    /// Caches/<bundle id>/com.apple.e5rt.e5bundlecache/<os build>/<hash>/<hash>[.tmp.<pid>_<n>].bundle
    @discardableResult
    private func bundle(_ name: String, age: TimeInterval) throws -> URL {
        let url = caches.appendingPathComponent("com.Voltline.Vime.Keyboard/\(CoreMLCompileCache.folderName)/24C69/ABC/\(name)/H17.bundle",
                                                isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(count: 16).write(to: url.appendingPathComponent("program"))
        let top = url.deletingLastPathComponent()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: top.path)
        return top
    }

    private var root: URL {
        caches.appendingPathComponent("com.Voltline.Vime.Keyboard/\(CoreMLCompileCache.folderName)")
    }

    func testNewInstallRemovesTheWholeCacheOnce() throws {
        try bundle("DEF.bundle", age: 3600)
        defaults.set("old-install|Version 27.3 (Build 24C69)", forKey: CoreMLCompileCache.markerKey)
        let removed = CoreMLCompileCache.prune(caches: caches, owner: "new-install|Version 27.3 (Build 24C69)", defaults: defaults)
        // Directory enumeration can resolve /var to /private/var on macOS.
        // Compare from the unique test directory through the cache name.
        XCTAssertEqual(removed.map { $0.pathComponents.suffix(3) }, [root.pathComponents.suffix(3)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        // The model compiles again; the same install keeps it.
        let fresh = try bundle("DEF.bundle", age: 3600)
        XCTAssertTrue(CoreMLCompileCache.prune(caches: caches, owner: "new-install|Version 27.3 (Build 24C69)", defaults: defaults).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testFirstRunWithoutMarkerClearsLeftovers() throws {
        try bundle("DEF.bundle", age: 3600)
        XCTAssertFalse(CoreMLCompileCache.prune(caches: caches, owner: "a|b", defaults: defaults).isEmpty)
        XCTAssertEqual(defaults.string(forKey: CoreMLCompileCache.markerKey), "a|b")
    }

    func testSystemUpdateCountsAsNewOwner() throws {
        try bundle("DEF.bundle", age: 60)
        defaults.set("install|Version 27.3 (Build 24C69)", forKey: CoreMLCompileCache.markerKey)
        CoreMLCompileCache.prune(caches: caches, owner: "install|Version 27.4 (Build 24D10)", defaults: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testSameInstallRemovesOnlyAbandonedCompiles() throws {
        let finished = try bundle("DEF.bundle", age: 3 * 86400)
        let abandoned = try bundle("DEF.tmp.4284_4822436736.bundle", age: 3600)
        let running = try bundle("DEF.tmp.5120_1.bundle", age: 30)
        defaults.set("install|os", forKey: CoreMLCompileCache.markerKey)
        let removed = CoreMLCompileCache.prune(caches: caches, owner: "install|os", defaults: defaults)
        XCTAssertEqual(removed.map(\.lastPathComponent), [abandoned.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: running.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
    }

    func testCompilesBeyondOneSetAreCleared() throws {
        defaults.set("install|os", forKey: CoreMLCompileCache.markerKey)
        for i in 0..<CoreMLCompileCache.maximumCompiledBundles { try bundle("F\(i).bundle", age: 3600) }
        XCTAssertTrue(CoreMLCompileCache.prune(caches: caches, owner: "install|os", defaults: defaults).isEmpty)
        try bundle("Extra.bundle", age: 3600)
        XCTAssertFalse(CoreMLCompileCache.prune(caches: caches, owner: "install|os", defaults: defaults).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testOwnerKeepsTheInstallWithoutKeptCopies() {
        let a = CoreMLCompileCache.owner(system: "s", models: ["m"], install: "/A/Vime.app")
        XCTAssertNotEqual(a, CoreMLCompileCache.owner(system: "s", models: ["m"], install: "/B/Vime.app"))
        XCTAssertNotEqual(a, CoreMLCompileCache.owner(system: "s", models: ["m"]))
    }

    func testUnwritableRootKeepsNoCopies() throws {
        XCTAssertNil(CoreMLCompileCache.writableRoot(nil))
        let file = caches.appendingPathComponent("file")
        try Data([1]).write(to: file)
        XCTAssertNil(CoreMLCompileCache.writableRoot(file.appendingPathComponent("models")))
        let models = caches.appendingPathComponent("models/com.Voltline.Vime.Keyboard")
        XCTAssertEqual(CoreMLCompileCache.writableRoot(models), models)
    }

    func testNothingToDoWithoutCache() {
        XCTAssertTrue(CoreMLCompileCache.prune(caches: caches, owner: "a|b", defaults: defaults).isEmpty)
    }
    // MARK: Kept model copies

    private func fakeModel(in folder: String) throws -> URL {
        let url = caches.appendingPathComponent("\(folder)/Model.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("weights"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 64).write(to: url.appendingPathComponent("weights/weight.bin"))
        return url
    }

    private func inode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.appendingPathComponent("weights/weight.bin").path)[.systemFileNumber] as? Int)
    }

    func testKeptCopyOutlivesInstalls() throws {
        let models = caches.appendingPathComponent(CoreMLCompileCache.modelsFolderName)
        let first = try fakeModel(in: "Install-A/Vime.app")
        let second = try fakeModel(in: "Install-B/Vime.app")
        let kept = CoreMLCompileCache.stableModelURL(bundled: first, digest: "abc", root: models)
        XCTAssertNotEqual(kept, first)
        XCTAssertEqual(try Data(contentsOf: kept.appendingPathComponent("weights/weight.bin")), Data(repeating: 7, count: 64))
        let file = try inode(kept)
        // The next install's bundle is elsewhere; the same copy, never remade, stays.
        XCTAssertEqual(CoreMLCompileCache.stableModelURL(bundled: second, digest: "abc", root: models), kept)
        XCTAssertEqual(try inode(kept), file)
        // Nothing half made is left beside it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: models.path), ["abc"])
        // A new model gets its own copy.
        XCTAssertNotEqual(CoreMLCompileCache.stableModelURL(bundled: second, digest: "def", root: models), kept)
    }

    func testNoRootOrFailedCopyLoadsFromBundle() throws {
        let bundled = try fakeModel(in: "Install-A/Vime.app")
        XCTAssertEqual(CoreMLCompileCache.stableModelURL(bundled: bundled, digest: "abc", root: nil), bundled)
        let missing = caches.appendingPathComponent("Gone.mlmodelc")
        let models = caches.appendingPathComponent(CoreMLCompileCache.modelsFolderName)
        XCTAssertEqual(CoreMLCompileCache.stableModelURL(bundled: missing, digest: "abc", root: models), missing)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? [], [])
    }

    func testModelChangeRemovesKeptCopiesAndInstallKeepsThem() throws {
        let models = caches.appendingPathComponent(CoreMLCompileCache.modelsFolderName)
        let kept = CoreMLCompileCache.stableModelURL(bundled: try fakeModel(in: "Install-A/Vime.app"), digest: "abc", root: models)
        try bundle("DEF.bundle", age: 3600)
        let owner = CoreMLCompileCache.owner(system: "Version 27.3 (Build 24C69)", models: ["abc", "zh"])
        defaults.set(owner, forKey: CoreMLCompileCache.markerKey)
        // Another install of the same models and system keeps both.
        XCTAssertTrue(CoreMLCompileCache.prune(caches: caches, models: models, owner: owner, defaults: defaults).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
        // A changed model removes both.
        let next = CoreMLCompileCache.owner(system: "Version 27.3 (Build 24C69)", models: ["zh", "abd"])
        CoreMLCompileCache.prune(caches: caches, models: models, owner: next, defaults: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: models.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testOwnerIgnoresModelOrderAndBundlePath() {
        XCTAssertEqual(CoreMLCompileCache.owner(system: "s", models: ["b", "a"]), CoreMLCompileCache.owner(system: "s", models: ["a", "b"]))
        XCTAssertNotEqual(CoreMLCompileCache.owner(system: "s", models: ["a"]), CoreMLCompileCache.owner(system: "t", models: ["a"]))
    }

    func testSameOwnerRemovesOnlyAbandonedPartialCopies() throws {
        let models = caches.appendingPathComponent(CoreMLCompileCache.modelsFolderName)
        let old = models.appendingPathComponent(CoreMLCompileCache.partialPrefix + "old")
        let fresh = models.appendingPathComponent(CoreMLCompileCache.partialPrefix + "fresh")
        for url in [old, fresh] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: old.path)
        defaults.set("o", forKey: CoreMLCompileCache.markerKey)
        let removed = CoreMLCompileCache.prune(caches: caches, models: models, owner: "o", defaults: defaults)
        XCTAssertEqual(removed.map(\.lastPathComponent), [old.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    /// Measures what Core ML writes when the Japanese model loads after one
    /// install and again after the next, loading from each install's bundle
    /// and from the kept copy. Writes about 640 MB of compiles into this
    /// process's Caches, so it runs only with VIME_MEASURE_COMPILE_WRITES=1
    /// and M4_MODEL_BUNDLE set to the app's resource folder.
    func testMeasureCompileWritesAcrossInstalls() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["VIME_MEASURE_COMPILE_WRITES"] == "1", let resources = environment["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Set VIME_MEASURE_COMPILE_WRITES=1 and M4_MODEL_BUNDLE")
        }
        let variant = VimeKVBatchLanguageModel.Variant.jaV7
        let source = URL(fileURLWithPath: resources)
        let manifest = variant.manifestResource + ".json", model = "TinyJapaneseV7M8D384S1KVBatchV5FP32KVINT8.mlmodelc"
        func install(_ name: String) throws -> Bundle {
            let folder = caches.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in [manifest, model] {
                try FileManager.default.copyItem(at: source.appendingPathComponent(file), to: folder.appendingPathComponent(file))
            }
            return try XCTUnwrap(Bundle(path: folder.path))
        }
        func writtenMB(_ bundle: Bundle) throws -> Double {
            let before = logicalWrites()
            let batch = try VimeKVBatchLanguageModel(bundle: bundle, variant: variant)
            try batch.preload(.score)
            try batch.preload(.prefix)
            return Double(logicalWrites() - before) / 1_000_000
        }
        let previous = CoreMLCompileCache.modelsRoot
        defer { CoreMLCompileCache.modelsRoot = previous }
        CoreMLCompileCache.modelsRoot = nil
        let bundled = try [writtenMB(install("Bundled-1")), writtenMB(install("Bundled-2"))]
        CoreMLCompileCache.modelsRoot = caches.appendingPathComponent(CoreMLCompileCache.modelsFolderName)
        let kept = try [writtenMB(install("Kept-1")), writtenMB(install("Kept-2"))]
        print(String(format: "compile writes MB, from the bundle: %.1f then %.1f; from the kept copy: %.1f then %.1f",
                     bundled[0], bundled[1], kept[0], kept[1]))
        XCTAssertGreaterThan(bundled[1], 50)
        XCTAssertLessThan(kept[1], 5)
    }

    private func logicalWrites() -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        XCTAssertEqual(result, 0)
        return info.ri_logical_writes
    }
}

extension CoreMLCompileCacheTests {
    func testDamagedKeptCopiesAreReplacedWithoutChangingBundledWeights() throws {
        let fm = FileManager.default
        let source = try fakeModel(in: "Install")
        let models = caches.appendingPathComponent("models")
        for i in 0..<4 {
            func load() -> URL {
                CoreMLCompileCache.stableModelURL(bundled: source, digest: "model-\(i)", root: models)
            }
            let kept = load()
            XCTAssertNotEqual(kept, source)
            guard kept != source else { return }
            let weights = kept.appendingPathComponent("weights/weight.bin")
            switch i {
            case 0: try fm.removeItem(at: weights)
            case 1: try Data([9]).write(to: weights)
            case 2:
                try fm.removeItem(at: kept)
                try Data([1]).write(to: kept)
            default:
                try fm.removeItem(at: weights)
                try fm.createDirectory(at: weights, withIntermediateDirectories: false)
            }
            XCTAssertEqual(load(), kept)
            XCTAssertEqual(try Data(contentsOf: weights), Data(repeating: 7, count: 64))
            XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("weights/weight.bin")), Data(repeating: 7, count: 64))
        }
    }

    func testExcessCountWaitsForFreshCompile() throws {
        defaults.set("same", forKey: CoreMLCompileCache.markerKey)
        for i in 0...CoreMLCompileCache.maximumCompiledBundles { try bundle("F\(i).bundle", age: 3600) }
        let active = try bundle("F.tmp.1.bundle", age: 1)
        CoreMLCompileCache.prune(caches: caches, owner: "same", defaults: defaults)
        XCTAssertTrue(FileManager.default.fileExists(atPath: active.path))
        CoreMLCompileCache.prune(caches: caches, owner: "same", defaults: defaults,
                                 now: Date().addingTimeInterval(CoreMLCompileCache.abandonedAge + 30))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
#endif
