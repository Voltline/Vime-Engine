import Foundation

/// Preferences that keep learning state in a file of their own. Android's
/// Foundation never writes UserDefaults to disk, so habits, the interest
/// direction and clear requests ended with the process. Settings stay in
/// memory: the Android app owns them and sends them at every start.
nonisolated final class LearningStateDefaults: UserDefaults, @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private let writes = DispatchQueue(label: "vime.learning-state", qos: .utility)
    private var values: [String: Any] = [:]
    private var keepsFile = false

    init?(suiteName: String, file: URL) {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            if let data = try? Data(contentsOf: file) {
                if let saved = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
                    values = saved
                } else {
                    // Set a damaged file aside instead of writing over it.
                    let aside = file.appendingPathExtension("damaged")
                    try? FileManager.default.removeItem(at: aside)
                    keepsFile = (try? FileManager.default.moveItem(at: file, to: aside)) == nil
                }
            } else {
                keepsFile = true
            }
        }
        super.init(suiteName: suiteName)
    }

    static func persists(_ key: String) -> Bool {
        key == KeyboardLearningResetRequests.japaneseForgetsKey
            || ["m8.", "vime.learningReset.", "vime.chineseLearningReset.", "vime.japaneseLearningReset."]
                .contains { key.hasPrefix($0) }
    }

    override func object(forKey key: String) -> Any? {
        guard Self.persists(key) else { return super.object(forKey: key) }
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    override func string(forKey key: String) -> String? {
        Self.persists(key) ? object(forKey: key) as? String : super.string(forKey: key)
    }

    override func data(forKey key: String) -> Data? {
        Self.persists(key) ? object(forKey: key) as? Data : super.data(forKey: key)
    }

    override func array(forKey key: String) -> [Any]? {
        Self.persists(key) ? object(forKey: key) as? [Any] : super.array(forKey: key)
    }

    override func set(_ value: Any?, forKey key: String) {
        guard Self.persists(key) else { return super.set(value, forKey: key) }
        store(value, key)
    }

    override func removeObject(forKey key: String) {
        guard Self.persists(key) else { return super.removeObject(forKey: key) }
        store(nil, key)
    }

    private func store(_ value: Any?, _ key: String) {
        lock.lock()
        values[key] = value
        let writable = !keepsFile
        lock.unlock()
        if writable { writes.async { self.write() } }
    }

    private func write() {
        lock.lock()
        let current = values
        lock.unlock()
        guard let data = try? PropertyListSerialization.data(fromPropertyList: current, format: .binary, options: 0) else { return }
        try? data.write(to: file, options: .atomic)
    }

    func drainForTesting() { writes.sync {} }
}
