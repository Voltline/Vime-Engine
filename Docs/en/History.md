# History

[Documentation home](README.md) · [Integration guide](Integration.md) · [Research reports](Research/README.md) · [中文](../History.md)

Vime for iOS and Vime for Android each used to have their own conversion code. In December 2026, their sessions, ranking and learning were merged into this Swift package.

| Stage | Change |
|---|---|
| Merge | Started from the existing iOS and Android implementations and filled in the gaps between them. Chinese uses Rime, Japanese uses azooKey, and Korean is composed in Swift |
| One interface | Both keyboards use the same commands. Android calls them through a C interface; see [Session interface](SessionABI.md) |
| Separate integration | iOS uses remote SwiftPM pinned to a commit and Android uses an encrypted AAR, so everyday builds need no engine checkout |
| Performance and ranking | Improvements to lookup, the model, abbreviated Pinyin, personalization and more; see the [research reports](Research/README.md) |

The merge kept the candidate order each platform already had, and every step checked the first candidate and the top five. On the iOS simulator, P95 for synchronous calls in Chinese input went from 0.038 ms to 0.037 ms, and Japanese key-to-candidate time went from 65.6 ms to 63.6 ms.

## Why there is no home-grown converter

There was a plan to replace Rime and azooKey with our own lookup, sentence composition, dictionaries and learning format. The prototype is kept on the `feat/native-engine` branch. On a real device its first candidates arrived sooner: with the model on, nine-key P95 was 8.97 ms, against 26.72 ms for the shared engine at the time.

The project is on hold. Building the nine-key graph takes only about 6% of input time, and removing repeated lookups has already closed part of the gap. A home-grown converter would also have to redo the dictionaries, schemas and learning migration, along with every behavior of abbreviated Pinyin, mixed Pinyin and segment-by-segment selection. It shows candidates first and reorders them afterwards: replaying a 60-key sentence on a Mac, the top five changed again after 49 of the keys, compared with 0 for the shared engine.

Before reconsidering, we would first need to show that the remaining latency cannot be solved within the existing converters, and list every behavior that a replacement would change. The full design and the acceptance records for each stage are in [f130a4f](https://github.com/Voltline/Vime-Engine/tree/f130a4f/Docs), in `History/Rewrite.md` and `SharedEngine.md`.
