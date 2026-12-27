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
/// The keyboard's own data container moves to a new path with each install
/// too (PluginKitPlugin/<new UUID>), so a copy kept there compiles again
/// just the same. The models load instead from a copy kept in the App
/// Group's Library/Caches, whose path stays across installs, under a folder
/// named by the model's manifest digest (`stableModelURL`), made once and
/// never remade. On the same volume the copy is a clone and writes almost
/// nothing. Without the App Group (a keyboard without full access cannot
/// write there) the models load from the bundle as before.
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

    /// Where kept copies go: the App Group's Library/Caches on iOS, in a
    /// folder of each program's own (the app's eval runner loads models too,
    /// and its cleanup must not remove the keyboard's copies). Off (nil) on
    /// macOS unless a test sets it; the Mac loads models from where they are.
    nonisolated(unsafe) static var modelsRoot: URL? = {
        #if os(iOS)
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)?
            .appendingPathComponent("Library/Caches/\(modelsFolderName)", isDirectory: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app", isDirectory: true)
        #else
        nil
        #endif
    }()

    /// `modelsRoot` when it can be written, found once per process by
    /// `pruneOnce`. A keyboard without full access cannot write to the App
    /// Group: its models then load from the bundle, and the cache is tied to
    /// the install again, so a new install still clears it.
    nonisolated(unsafe) private(set) static var keptRoot: URL?

    /// One set of compiles: four functions for each of the two models. More
    /// means compiles for an old path stayed behind; they are cleared.
    static let maximumCompiledBundles = 8

    static func writableRoot(_ root: URL?, fileManager: FileManager = .default) -> URL? {
        guard let root, (try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)) != nil,
              fileManager.isWritableFile(atPath: root.path) else { return nil }
        return root
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var pruned = false

    static func pruneOnce(bundle: Bundle = .main) {
        lock.lock(); defer { lock.unlock() }
        guard !pruned else { return }
        pruned = true
        keptRoot = writableRoot(modelsRoot)
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let removed = prune(caches: caches, models: modelsRoot,
                            owner: currentOwner(bundle: bundle, keepsCopies: keptRoot != nil), defaults: .standard)
        if !removed.isEmpty {
            Logger(subsystem: "com.Voltline.Vime", category: "LanguageModel")
                .info("Removed \(removed.count, privacy: .public) stale Core ML compile cache item(s)")
        }
    }

    /// The system and the bundled models the cache was compiled for. An
    /// install that changes neither keeps the cache, as long as the models
    /// load from kept copies; otherwise the install path is part of it.
    static func currentOwner(bundle: Bundle = .main, keepsCopies: Bool) -> String {
        let digests = VimeKVBatchLanguageModel.Variant.allCases.compactMap { variant -> String? in
            guard let url = bundle.url(forResource: variant.manifestResource, withExtension: "json"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return digest(data)
        }
        return owner(system: ProcessInfo.processInfo.operatingSystemVersionString, models: digests,
                     install: keepsCopies ? nil : bundle.bundlePath)
    }

    static func owner(system: String, models: [String], install: String? = nil) -> String {
        (["4", system] + models.sorted() + (install.map { ["install:" + $0] } ?? [])).joined(separator: "|")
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
            // Test builds kept their copies in the extension's own Caches; none are used now.
            let unused = caches.appendingPathComponent(modelsFolderName, isDirectory: true)
            for folder in [models, unused].compactMap({ $0 }) where fileManager.fileExists(atPath: folder.path) {
                if !roots.contains(folder) { roots.append(folder) }
            }
            for root in roots where (try? fileManager.removeItem(at: root)) != nil { removed.append(root) }
            defaults.set(owner, forKey: markerKey)
            return removed
        }
        func abandoned(_ url: URL) -> Bool {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified else { return false }
            return now.timeIntervalSince(modified) > abandonedAge
        }
        var compiling = false
        for root in roots {
            guard let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker where url.lastPathComponent.contains(".tmp.") {
                walker.skipDescendants()
                if abandoned(url), (try? fileManager.removeItem(at: url)) != nil { removed.append(url) }
                else { compiling = true }
            }
        }
        // Should compiles for an old path pile up anyway (a kept copy that
        // moved after all), clear them: at worst one compile per install,
        // as before the copies.
        var compiled = 0
        for root in roots {
            guard let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker where url.pathExtension == "bundle" {
                walker.skipDescendants()
                if !url.lastPathComponent.contains(".tmp.") { compiled += 1 }
            }
        }
        // Whole-root cleanup must not discard a fresh compile. Retry on
        // the next launch once the temporary bundles have settled.
        if !compiling, compiled > maximumCompiledBundles {
            for root in roots where (try? fileManager.removeItem(at: root)) != nil { removed.append(root) }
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
    /// `root`, or the copy failed). A whole copy is never remade: Core ML
    /// would compile a new copy again even at the same path. A damaged one
    /// is replaced, or every later launch would load from the bundle.
    static func stableModelURL(bundled: URL, digest: String, root: URL? = keptRoot,
                               fileManager: FileManager = .default) -> URL {
        guard let root else { return bundled }
        let folder = root.appendingPathComponent(String(digest.prefix(32)), isDirectory: true)
        let kept = folder.appendingPathComponent(bundled.lastPathComponent, isDirectory: true)
        if fileManager.fileExists(atPath: kept.path) {
            if usableCopy() == kept { return kept }
            try? fileManager.removeItem(at: kept)
        }
        // Cache eviction can leave a directory with only some of its files.
        // Compare metadata only, without paging the weights into memory.
        func usableCopy() -> URL {
            guard let paths = try? fileManager.subpathsOfDirectory(atPath: bundled.path), !paths.isEmpty else {
                return bundled
            }
            for path in paths {
                guard let source = try? fileManager.attributesOfItem(atPath: bundled.appendingPathComponent(path).path),
                      let copy = try? fileManager.attributesOfItem(atPath: kept.appendingPathComponent(path).path),
                      let kind = source[.type] as? FileAttributeType, copy[.type] as? FileAttributeType == kind,
                      kind == .typeDirectory || (kind == .typeRegular && source[.size] as? NSNumber == copy[.size] as? NSNumber)
                else { return bundled }
            }
            return kept
        }

        let partial = root.appendingPathComponent(partialPrefix + UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
            // On APFS a copy within the volume is a clone.
            try fileManager.copyItem(at: bundled, to: partial.appendingPathComponent(bundled.lastPathComponent, isDirectory: true))
            if fileManager.fileExists(atPath: folder.path) {
                // Another process kept its copy first, or an older folder lacks this model.
                if fileManager.fileExists(atPath: kept.path) {
                    try? fileManager.removeItem(at: partial)
                    return usableCopy()
                }
                try fileManager.moveItem(at: partial.appendingPathComponent(bundled.lastPathComponent), to: kept)
                try? fileManager.removeItem(at: partial)
            } else {
                try fileManager.moveItem(at: partial, to: folder)
            }
            return kept
        } catch {
            try? fileManager.removeItem(at: partial)
            if fileManager.fileExists(atPath: kept.path) { return usableCopy() }
            Logger(subsystem: "com.Voltline.Vime", category: "LanguageModel")
                .error("Keeping a model copy failed (\(String(describing: error), privacy: .public)); loading from the bundle")
            return bundled
        }
    }
}
#endif
