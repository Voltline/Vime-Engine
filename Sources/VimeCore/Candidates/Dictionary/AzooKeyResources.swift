import Foundation
import KanaKanjiConverterModule

/// azooKey's default dictionary ships once, inside the keyboard extension:
/// only VimeKeyboard links KanaKanjiConverterModuleWithDefaultDictionary, whose
/// resource bundle the app (and the tests it hosts) read through Bundle.keyboardResources.
nonisolated enum AzooKeyResources {
    /// SwiftPM names the bundle after the package that holds the target: the
    /// engine since azooKey is vendored (Dependencies/AzooKey). The older
    /// name is what Android's asset sync and replay copies still lay out.
    static let bundleName = "VimeEngine_KanaKanjiConverterModuleWithDefaultDictionary"
    static let legacyBundleName = "AzooKeyKanaKanjiConverter_KanaKanjiConverterModuleWithDefaultDictionary"
    private static let bundleRoot = [bundleName, legacyBundleName].lazy
        .compactMap { Bundle.keyboardResources.url(forResource: $0, withExtension: "bundle") }.first
        ?? Bundle.main.bundleURL.appendingPathComponent("\(bundleName).bundle", isDirectory: true)

    #if os(macOS)
    // SwiftPM puts macOS resources inside Contents/Resources. Keep support
    // for replay tools that stage a flat copy of the mobile bundle.
    private final class BundleToken {}
    static let bundleURL: URL = {
        let products = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        let siblings = [bundleName, legacyBundleName].map { products.appendingPathComponent("\($0).bundle", isDirectory: true) }
        for root in [bundleRoot] + siblings {
            for path in [root.appendingPathComponent("Contents/Resources"), root]
                where FileManager.default.fileExists(atPath: path.appendingPathComponent("Dictionary/louds/charID.chid").path) {
                return path
            }
        }
        return bundleRoot
    }()
    #else
    static let bundleURL = bundleRoot
    #endif

    static func dictionary() -> DicdataStore {
        DicdataStore(dictionaryURL: bundleURL.appendingPathComponent("Dictionary", isDirectory: true))
    }

    static func emojiReplacer() -> TextReplacer {
        TextReplacer {
            // Same file withDefaultEmojiDictionary picks on iOS 18.
            let name = if #available(iOS 18.4, *) { "emoji_all_E16.0.txt" } else { "emoji_all_E15.1.txt" }
            return bundleURL.appendingPathComponent("EmojiDictionary", isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
        }
    }
}
