// swift-tools-version: 6.0
import PackageDescription

// Remote SwiftPM dependencies cannot reference nested packages by path.
// Keep the standalone manifests for vendor tooling and isolated tests.
let vendor = "vendor"
let plainShims = ["CoreGraphics", "Darwin", "CryptoKit", "Accelerate"]
let androidShims = plainShims + ["os", "CoreML"]
let androidTargets: [Target] = [
        .target(
            name: "VimeMLRuntime",
            path: "AndroidSupport/Sources/VimeMLRuntime",
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-O3"])]
        ),
        .target(
            name: "os",
            path: "AndroidSupport/Sources/AndroidShims/os",
            linkerSettings: [.linkedLibrary("log", .when(platforms: [.android]))]
        ),
        .target(
            name: "CoreML",
            dependencies: ["VimeMLRuntime"],
            path: "AndroidSupport/Sources/AndroidShims/CoreML"
        ),
    ] + plainShims.map { .target(name: $0, path: "AndroidSupport/Sources/AndroidShims/\($0)") }

// azooKey's converter, vendored from AzooKeyKanaKanjiConverter (MIT) at the
// revision in .github/upstream/Upstream.lock; see Docs/Upstream/AzooKey.md.
// Its default dictionaries are git submodules at the revisions upstream pins.
// Zenzai (llama.cpp, SwiftyMarisa) stays off: its code is behind #if Zenzai.
let azooKey = "Dependencies/AzooKey/Sources"
let azooKeySettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("InternalImportsByDefault"),
]
let azooKeyTargets: [Target] = [
    .target(name: "SwiftUtils", dependencies: [.product(name: "Algorithms", package: "swift-algorithms")],
            path: "\(azooKey)/SwiftUtils", swiftSettings: azooKeySettings),
    .target(name: "EfficientNGram", dependencies: [.product(name: "Transformers", package: "swift-tokenizers")],
            path: "\(azooKey)/EfficientNGram", resources: [.copy("tokenizer")], swiftSettings: azooKeySettings),
    .target(name: "KanaKanjiConverterModule",
            dependencies: ["SwiftUtils", "EfficientNGram", .product(name: "Collections", package: "swift-collections")],
            path: "\(azooKey)/KanaKanjiConverterModule", swiftSettings: azooKeySettings),
    .target(name: "KanaKanjiConverterModuleWithDefaultDictionary", dependencies: ["KanaKanjiConverterModule"],
            path: "\(azooKey)/KanaKanjiConverterModuleWithDefaultDictionary",
            exclude: [
                "azooKey_dictionary_storage/README.md",
                "azooKey_dictionary_storage/LICENSE",
                "azooKey_emoji_dictionary_storage/data",
                "azooKey_emoji_dictionary_storage/scripts",
                "azooKey_emoji_dictionary_storage/requirements.txt",
                "azooKey_emoji_dictionary_storage/README.md",
            ],
            resources: [
                .copy("azooKey_dictionary_storage/Dictionary"),
                .copy("azooKey_emoji_dictionary_storage/EmojiDictionary"),
            ],
            swiftSettings: azooKeySettings),
]

let package = Package(
    name: "VimeEngine",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "VimeCore", targets: ["VimeCore"]),
        .library(name: "VimeABI", targets: ["VimeCore", "CVimeABI"]),
        // Only the iOS keyboard extension embeds the default dictionary.
        .library(name: "VimeDictionary", targets: ["VimeDictionary"]),
    ],
    dependencies: [
        // azooKey's own dependencies, with its version ranges.
        .package(url: "https://github.com/apple/swift-algorithms", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-collections", from: "1.0.0"),
        .package(url: "https://github.com/ensan-hcl/swift-tokenizers", from: "0.0.1"),
    ],
    targets: [
        .target(
            name: "CRime",
            path: "Dependencies/VimeRime/Sources/CRime",
            exclude: ["\(vendor)/opencc/opencc/opencc_config_schema.inc"],
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-w"])],
            cxxSettings: [
                .headerSearchPath("\(vendor)/boost"),
                .headerSearchPath("\(vendor)/librime/src"),
                .headerSearchPath("\(vendor)/librime/include"),
                .headerSearchPath("\(vendor)/yaml-cpp/include"),
                .headerSearchPath("\(vendor)/leveldb"),
                .headerSearchPath("\(vendor)/leveldb/include"),
                .headerSearchPath("\(vendor)/marisa/include"),
                .headerSearchPath("\(vendor)/marisa/lib"),
                .headerSearchPath("\(vendor)/opencc"),
                .headerSearchPath("\(vendor)/opencc/opencc"),
                .headerSearchPath("\(vendor)/opencc/deps/rapidjson-1.1.0"),
                .define("BOOST_DLL_USE_STD_FS"),
                // Use the vendored uint128 implementation on both simulator architectures.
                .define("BOOST_UUID_NO_SIMD", .when(platforms: [.iOS])),
                .define("RIME_EXTRA_MODULES", to: ""),
                .define("RIME_VERSION", to: "\"vime\""),
                .define("YAML_CPP_STATIC_DEFINE"),
                .define("LEVELDB_PLATFORM_POSIX"),
                .define("Opencc_BUILT_AS_STATIC"),
                .define("OPENCC_VERSION", to: "\"vime\""),
                .define("PKGDATADIR", to: "\"\""),
                .define("LOCALEDIR", to: "\"\""),
                .define("PACKAGE_NAME", to: "\"opencc\""),
                .define("OPENCC_SEGMENTATION_PLUGIN_DIR", to: "\"\""),
                .define("NDEBUG"),
                .unsafeFlags(["-w"]),
            ]),
        .target(name: "CSentencePiece", path: "Dependencies/VimeSentencePiece/Sources/CSentencePiece", sources: [
            "Bridge.cc",
            "vendor/third_party/protobuf-lite/arena.cc",
            "vendor/third_party/protobuf-lite/arenastring.cc",
            "vendor/third_party/protobuf-lite/bytestream.cc",
            "vendor/third_party/protobuf-lite/coded_stream.cc",
            "vendor/third_party/protobuf-lite/common.cc",
            "vendor/third_party/protobuf-lite/extension_set.cc",
            "vendor/third_party/protobuf-lite/generated_enum_util.cc",
            "vendor/third_party/protobuf-lite/generated_message_table_driven_lite.cc",
            "vendor/third_party/protobuf-lite/generated_message_util.cc",
            "vendor/third_party/protobuf-lite/implicit_weak_message.cc",
            "vendor/third_party/protobuf-lite/int128.cc",
            "vendor/third_party/protobuf-lite/io_win32.cc",
            "vendor/third_party/protobuf-lite/message_lite.cc",
            "vendor/third_party/protobuf-lite/parse_context.cc",
            "vendor/third_party/protobuf-lite/repeated_field.cc",
            "vendor/third_party/protobuf-lite/status.cc",
            "vendor/third_party/protobuf-lite/statusor.cc",
            "vendor/third_party/protobuf-lite/stringpiece.cc",
            "vendor/third_party/protobuf-lite/stringprintf.cc",
            "vendor/third_party/protobuf-lite/structurally_valid.cc",
            "vendor/third_party/protobuf-lite/strutil.cc",
            "vendor/third_party/protobuf-lite/time.cc",
            "vendor/third_party/protobuf-lite/wire_format_lite.cc",
            "vendor/third_party/protobuf-lite/zero_copy_stream.cc",
            "vendor/third_party/protobuf-lite/zero_copy_stream_impl.cc",
            "vendor/third_party/protobuf-lite/zero_copy_stream_impl_lite.cc",
            "vendor/src/builtin_pb/sentencepiece.pb.cc",
            "vendor/src/builtin_pb/sentencepiece_model.pb.cc",
            "vendor/src/bpe_model.cc",
            "vendor/src/char_model.cc",
            "vendor/src/error.cc",
            "vendor/src/filesystem.cc",
            "vendor/src/model_factory.cc",
            "vendor/src/model_interface.cc",
            "vendor/src/normalizer.cc",
            "vendor/src/sentencepiece_processor.cc",
            "vendor/src/unigram_model.cc",
            "vendor/src/util.cc",
            "vendor/src/word_model.cc",
            "vendor/third_party/absl/flags/flag.cc"
        ], publicHeadersPath: "include",
                cxxSettings: [.headerSearchPath("vendor"), .headerSearchPath("vendor/src"),
                    .headerSearchPath("vendor/src/builtin_pb"), .headerSearchPath("vendor/third_party"),
                    .headerSearchPath("vendor/third_party/protobuf-lite"), .define("HAVE_PTHREAD", to: "1"),
                    .define("_USE_INTERNAL_STRING_VIEW"), .define("DISABLE_EMBEDDED_DATA"),
                    // Upstream uses 32-bit protobuf lengths and SentencePiece IDs.
                    // Keep this exception within the bundled C++ dependency; Bridge.cc
                    // re-enables narrowing diagnostics for our own wrapper code.
                    .unsafeFlags(["-Wno-shorten-64-to-32"])]),
        .target(name: "CVimeABI"),
        .target(
            name: "VimeDictionary",
            dependencies: [
                "KanaKanjiConverterModuleWithDefaultDictionary",
            ]),
        .target(
            name: "VimeCore",
            dependencies: [
                "CVimeABI",
                "CRime",
                "CSentencePiece",
                "KanaKanjiConverterModule",
            ] + androidShims.map {
                .target(name: $0, condition: .when(platforms: [.android]))
            },
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("MemberImportVisibility")]),
        .target(name: "CABIProbe", dependencies: ["CVimeABI"], path: "Tests/CABIProbe"),
        .testTarget(name: "VimeCoreTests", dependencies: [
            "VimeCore", "CABIProbe", "VimeDictionary", "KanaKanjiConverterModule",
        ]),
    ] + azooKeyTargets + androidTargets,
    cxxLanguageStandard: .cxx17
)
