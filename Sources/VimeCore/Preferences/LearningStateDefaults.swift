import Foundation

/// Preferences that keep learning state in a file of their own. Android's
/// Foundation never writes UserDefaults to disk, so habits, the interest
/// direction and clear requests ended with the process. Settings stay in
/// memory: the Android app owns them and sends them at every start.
nonisolated final class LearningStateDefaults: UserDefaults {
    private let state: LearningStateFile

    init?(suiteName: String, file: URL) {
        state = LearningStateFile(file: file)
        super.init(suiteName: suiteName)
    }

    static func persists(_ key: String) -> Bool {
        key == KeyboardLearningResetRequests.japaneseForgetsKey
            || ["m8.", "vime.learningReset.", "vime.chineseLearningReset.", "vime.japaneseLearningReset."]
                .contains { key.hasPrefix($0) }
    }

    override func object(forKey key: String) -> Any? {
        guard Self.persists(key) else { return super.object(forKey: key) }
        return state.value(for: key)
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
        state.store(value, key)
    }

    override func removeObject(forKey key: String) {
        guard Self.persists(key) else { return super.removeObject(forKey: key) }
        state.store(nil, key)
    }

    @discardableResult override func synchronize() -> Bool {
        let saved = state.flush()
        return super.synchronize() && saved
    }

    func drainForTesting() { state.drainForTesting() }
}

/// Only detached property-list values cross to the serial writer. The
/// UserDefaults subclass itself stays off that queue.
private nonisolated final class LearningStateFile: @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private let writes = DispatchQueue(label: "vime.learning-state", qos: .utility)
    private var values: [String: Any] = [:]
    private var keepsFile = false
    private var dirty = false

    init(file: URL) {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            if let data = try? Data(contentsOf: file) {
                if let saved = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
                    values = saved
                } else {
                    // Set a damaged file aside instead of writing over it.
                    var aside = file.appendingPathExtension("damaged")
                    if FileManager.default.fileExists(atPath: aside.path) {
                        aside = aside.appendingPathExtension(UUID().uuidString)
                    }
                    keepsFile = (try? FileManager.default.moveItem(at: file, to: aside)) == nil
                }
            } else {
                keepsFile = true
            }
        }
    }

    func value(for key: String) -> Any? {
        lock.withLock { values[key] }
    }

    func store(_ value: Any?, _ key: String) {
        // Detach mutable Foundation containers before handing them to the
        // writer. An invalid value must not block all subsequent saves.
        let copy: Any?
        if let value {
            if let data = value as? Data { copy = Data(data) }
            else if let string = value as? String { copy = string }
            else {
                guard let encoded = try? PropertyListSerialization.data(fromPropertyList: [value], format: .binary, options: 0),
                      let array = try? PropertyListSerialization.propertyList(from: encoded, format: nil) as? [Any],
                      let item = array.first else { return }
                copy = item
            }
        } else { copy = nil }

        lock.lock()
        values[key] = copy
        let schedule = !keepsFile
        dirty = true
        lock.unlock()
        if schedule { writes.async { _ = self.write() } }
    }

    func flush() -> Bool { writes.sync { write() } }

    private func write() -> Bool {
        lock.lock()
        guard dirty else { lock.unlock(); return true }
        guard !keepsFile else { lock.unlock(); return false }
        let current = values
        dirty = false
        lock.unlock()
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: current, format: .binary, options: 0)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            lock.withLock { dirty = true }
            return false
        }
    }

    func drainForTesting() { writes.sync {} }
}
