#if os(iOS) || os(macOS)
import Foundation
import CryptoKit
import os

/// Core ML compiles each function of a model for the device into
/// Library/Caches (`com.apple.e5rt.e5bundlecache`): about 80 MB per function,
/// so about 320 MB per model with its four functions. The compile is keyed by
/// the model's file, not its contents: a model at a new path, or a fresh copy
/// at the same path, compiles again. Every install, including an update, puts
/// the app bundle at a new path, so loading the models from the bundle wrote
/// the whole compile again after each install (about 640 MB for both
/// languages), which counts against the system's disk-write limit for the
/// keyboard. An iOS update changes the build, and the old compiles stay
/// beside the new ones. A keyboard ended by the system in the middle of a
/// compile also leaves its unfinished `.tmp` bundle.
///
/// So the models load from a copy kept in Caches under a folder named by the
/// model's manifest digest (`stableModelURL`), made once and kept across
/// installs. A clone on the same volume, the copy writes almost nothing.
///
/// Once per process, before the first model loads: when the system or the
/// bundled models changed, the whole compile cache and the kept copies go
/// (everything in them is for the old system or the old models); otherwise
/// only unfinished bundles older than a compile could take.
nonisolated enum CoreMLCompileCache {
    static let folderName = "com.apple.e5rt.e5bundlecache"
    /// Kept copies of the bundled models, one folder per manifest digest.
    static let modelsFolderName = "VimeCompiledModels"
    /// A compile or copy in progress is much younger; an older one was abandoned.
    static let abandonedAge: TimeInterval = 10 * 60
    static let markerKey = "vime.coreMLCompileCacheOwner"
    /// Prefix of a copy being made; renamed to its digest once complete.
    static let partialPrefix = ".partial-"

    /// Where kept copies go: Caches on iOS, so the system can purge them
    /// together with the compiles they key. Off (nil) on macOS unless a test
    /// sets it; the Mac loads models from where they are.
    nonisolated(unsafe) static var modelsRoot: URL? = {
        #if os(iOS)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(modelsFolderName, isDirectory: true)
        #else
        nil
        #endif
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var pruned = false

    static func pruneOnce(bundle: Bundle = .main) {
        lock.lock(); defer { lock.unlock() }
        guard !pruned else { return }
        pruned = true
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let removed = prune(caches: caches, models: modelsRoot, owner: currentOwner(bundle: bundle), defaults: .standard)
        if !removed.isEmpty {
            Logger(subsystem: "com.Voltline.Vime", category: "LanguageModel")
                .info("Removed \(removed.count, privacy: .public) stale Core ML compile cache item(s)")
        }
    }

    /// The system and the bundled models the cache was compiled for. An
    /// install that changes neither keeps the cache.
    static func currentOwner(bundle: Bundle = .main) -> String {
        let digests = VimeKVBatchLanguageModel.Variant.allCases.compactMap { variant -> String? in
            guard let url = bundle.url(forResource: variant.manifestResource, withExtension: "json"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return digest(data)
        }
        return owner(system: ProcessInfo.processInfo.operatingSystemVersionString, models: digests)
    }

    static func owner(system: String, models: [String]) -> String {
        (["2", system] + models.sorted()).joined(separator: "|")
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Removes stale compile caches under `caches`, directly or one folder
    /// down (Core ML nests them under the bundle identifier), and with them
    /// the kept copies under `models`. Returns what was removed.
    @discardableResult
    static func prune(caches: URL, models: URL? = nil, owner: String, defaults: UserDefaults, now: Date = Date(),
                      fileManager: FileManager = .default) -> [URL] {
        var roots = [caches.appendingPathComponent(folderName, isDirectory: true)]
        if let children = try? fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
            roots += children.map { $0.appendingPathComponent(folderName, isDirectory: true) }
        }
        roots = roots.filter { fileManager.fileExists(atPath: $0.path) }
        var removed: [URL] = []
        if defaults.string(forKey: markerKey) != owner {
            // The copies go too: a compile left behind for one of them would be
            // gone, and a kept copy for an old model is never used again.
            if let models, fileManager.fileExists(atPath: models.path) { roots.append(models) }
            for root in roots where (try? fileManager.removeItem(at: root)) != nil { removed.append(root) }
            defaults.set(owner, forKey: markerKey)
            return removed
        }
        func abandoned(_ url: URL) -> Bool {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified else { return false }
            return now.timeIntervalSince(modified) > abandonedAge
        }
        for root in roots {
            guard let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker where url.lastPathComponent.contains(".tmp.") {
                walker.skipDescendants()
                if abandoned(url), (try? fileManager.removeItem(at: url)) != nil { removed.append(url) }
            }
        }
        if let models, let children = try? fileManager.contentsOfDirectory(at: models, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in children where url.lastPathComponent.hasPrefix(partialPrefix) && abandoned(url) {
                if (try? fileManager.removeItem(at: url)) != nil { removed.append(url) }
            }
        }
        return removed
    }

    /// The kept copy of `bundled` for the model with manifest `digest`,
    /// made now if missing, or `bundled` when there is no kept copy (no
    /// `root`, or the copy failed). A copy is never remade over one that
    /// exists: Core ML would compile a new copy again even at the same path.
    static func stableModelURL(bundled: URL, digest: String, root: URL? = modelsRoot,
                               fileManager: FileManager = .default) -> URL {
        guard let root else { return bundled }
        let folder = root.appendingPathComponent(String(digest.prefix(32)), isDirectory: true)
        let kept = folder.appendingPathComponent(bundled.lastPathComponent, isDirectory: true)
        if fileManager.fileExists(atPath: kept.path) { return kept }
        let partial = root.appendingPathComponent(partialPrefix + UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
            // On APFS a copy within the volume is a clone.
            try fileManager.copyItem(at: bundled, to: partial.appendingPathComponent(bundled.lastPathComponent, isDirectory: true))
            if fileManager.fileExists(atPath: folder.path) {
                // Another process kept its copy first, or an older folder lacks this model.
                if fileManager.fileExists(atPath: kept.path) {
                    try? fileManager.removeItem(at: partial)
                    return kept
                }
                try fileManager.moveItem(at: partial.appendingPathComponent(bundled.lastPathComponent), to: kept)
                try? fileManager.removeItem(at: partial)
            } else {
                try fileManager.moveItem(at: partial, to: folder)
            }
            return kept
        } catch {
            try? fileManager.removeItem(at: partial)
            if fileManager.fileExists(atPath: kept.path) { return kept }
            Logger(subsystem: "com.Voltline.Vime", category: "LanguageModel")
                .error("Keeping a model copy failed (\(String(describing: error), privacy: .public)); loading from the bundle")
            return bundled
        }
    }
}
#endif
