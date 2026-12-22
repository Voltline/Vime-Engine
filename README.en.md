<div align="center">

<img src="Docs/logo.svg" width="128" height="128" alt="Vime Engine">

# Vime Engine

[中文](README.md) · English

[![Swift tests](https://github.com/Voltline/Vime-Engine/actions/workflows/tests.yml/badge.svg)](.github/workflows/tests.yml) ![Platform](https://img.shields.io/badge/platform-iOS%2018%2B%20%7C%20macOS%2015%2B%20%7C%20Android-blue) ![Swift](https://img.shields.io/badge/Swift-6-orange) ![License](https://img.shields.io/badge/license-GPL--3.0--or--later-green)

</div>

Vime Engine is the input engine shared by [Vime for iOS](https://github.com/Voltline/Vime) and [Vime for Android](https://github.com/Voltline/Vime-Android). It takes key presses and the text around the cursor, and produces preedit text, candidates and edit commands. Each client draws its own keyboard, talks to the system text field, and ships the models and prebuilt dictionaries. Conversion, correction, ranking and learning all happen on the device.

## Input support

- **Chinese**: full Pinyin, nine-key, Shuangpin, Bopomofo, Cangjie, Quick, Wubi and Jyutping. Rime looks up words and composes sentences; the engine then ranks them using context. Entry point: [ChineseInputSession](Sources/VimeCore/Chinese/ChineseInputSession.swift).
- **Japanese**: romaji and kana input, clause conversion, correction, reconversion and prediction. Kana-kanji conversion uses azooKey. Entry point: [KeyboardSession](Sources/VimeCore/Input/KeyboardSession.swift).
- **Korean**: Dubeolsik and Cheonjiin composition, with completion, correction and word-frequency learning. Entry point: [KoreanInputSession](Sources/VimeCore/Korean/KoreanInputSession.swift).
- **English**: direct input, contractions, completion and glide typing, provided by the [input components](Sources/VimeCore/Input) together with each language's session.

All three sessions implement [KeyboardInputSession](Sources/VimeCore/Input/KeyboardInputSession.swift). The Swift package provides the `VimeCore` sessions, the `VimeABI` C interface and `VimeDictionary`, the default Japanese dictionary. Only the iOS keyboard extension links the default dictionary.

## Quick start

You need macOS 15 or later and a Swift 6.4 toolchain. The first run downloads the SwiftPM dependencies.

```sh
git clone https://github.com/Voltline/Vime-Engine.git
cd Vime-Engine
swift test --disable-automatic-resolution -j 4
```

The native Chinese integration tests use the dictionaries prebuilt by the client. Replace the path with your local dictionary directory:

```sh
VIME_RIME_DATA=/path/to/RimeData.bundle swift test --package-path Dependencies/VimeRime
```

## Using the engine in a client

On `dev`, iOS references a pinned commit through remote SwiftPM, and Android supports an [encrypted AAR](https://github.com/Voltline/Vime-Android/blob/dev/README.md#使用已发布的-android-引擎). Regular builds on either platform need no manual checkout of the engine. For building, preparing resources and tracking down candidate differences between the two platforms, see [Host integration and verification](Docs/en/Integration.md).

Day-to-day development happens on `dev`; stable versions live on `main`. [Continuous integration](.github/workflows/tests.yml) runs on pushes to `dev` and on pull requests to `dev` or `main`.

## Project layout

| Directory | Contents |
| --- | --- |
| `Sources/VimeCore/` | The engine itself: input sessions, candidates and ranking, on-device models, settings and host interfaces |
| `Sources/VimeDictionary/` | Brings in azooKey's default dictionary for the iOS keyboard extension to link |
| `Tests/VimeCoreTests/` | The engine's XCTest suite |
| `Dependencies/` | Bundled librime (`VimeRime`) and the SentencePiece tokenizer (`VimeSentencePiece`) |
| `AndroidSupport/` | Stand-ins for system frameworks and the model runtime needed to build `VimeCore` on Android |
| `Docs/` | Developer guides, research reports and upstream maintenance |

## Documentation

Start from the [documentation home](Docs/en/README.md) to find a guide by task. Performance data, the reasoning behind decisions and the steps to reproduce them are in the [research reports](Docs/en/Research/README.md).

| Topic | Entry points |
|---|---|
| Development | [Input flow](Docs/en/Architecture.md) · [Client integration](Docs/en/Integration.md) · [C interface](Docs/en/SessionABI.md) |
| Performance | [Lookup and composition](Docs/en/Research/Decoding.md) · [Model scoring](Docs/en/Research/ModelScoring.md) |
| Typing experience | [Correction and candidate stability](Docs/en/Research/Corrections.md) · [Abbreviated Pinyin and nine-key](Docs/en/Research/Abbreviations.md) · [Personalization](Docs/en/Research/Personalization.md) · [Japanese](Docs/en/Research/Japanese.md) |
| Maintenance | [Upstream reviews](Docs/en/Upstream/Maintenance.md) · [Benchmarks](Docs/en/Research/Benchmarks.md) · [History](Docs/en/History.md) |

## License and acknowledgements

Vime Engine is released under [GPL-3.0-or-later](LICENSE) with an [additional permission](LICENSE-EXCEPTION). Kana-kanji conversion uses [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter), Chinese input uses [librime](https://github.com/rime/librime) and [OpenCC](https://github.com/BYVoid/OpenCC), and tokenization uses [SentencePiece](https://github.com/google/sentencepiece). Third-party components keep their own license notices; for their origins, see [VimeRime](Dependencies/VimeRime/UPSTREAM.md), [AzooKey](Dependencies/AzooKey/UPSTREAM.md) and [VimeSentencePiece](Dependencies/VimeSentencePiece/UPSTREAM.md).
