# Session interface v1

[Documentation home](README.md) · [Host integration](Integration.md) · [Input flow](Architecture.md) · [中文](../SessionABI.md)

Each operation follows `send → read → ack`. Only edits that carry a nonzero receipt need confirmation. Text lengths are in UTF-8 bytes; the preedit cursor is in UTF-16 code units.

In SwiftPM, depend on the `VimeABI` product; C or C++ code includes [VimeABI.h](../../Sources/CVimeABI/include/VimeABI.h). At run time you still need Swift, Rime, azooKey and their resources. This interface is maintained separately from the standalone C++ experiment in `feat/native-engine`.

## Sending one key press

1. On the main thread, with a main queue that can process tasks, check that `vime_v1_version() == 1`, then call `vime_v1_open` for the language. A return value of zero means initialization failed. Chinese needs the host to put RimeData.bundle in place first; Japanese conversion needs the default dictionary.
2. Send the operation with `vime_v1_send`. For text, pass the UTF-8 byte count; to move the cursor, pass the UTF-16 offset within the preedit text. The cursor and the text are returned separately. After a move, the converter may segment the syllables differently.
3. Call `vime_v1_read`. The callback delivers the edit commands, the preedit text with its selection, and the candidate strip, in that order. Strings passed to the callback are valid only during that call, so copy them by length. Collect the whole frame before touching the text field, and never send a command to the same session from inside the callback.
4. If the frame carries a nonzero `receipt`, execute that batch of commands exactly once. Then call `vime_v1_ack` with 1 on success, or 0 if the text field has changed or the write failed. On failure the engine drops the pending edits and resets the session. After acknowledging, read another frame, and repeat until no commands are pending. Until you acknowledge, reading returns the same batch again and sending a new key returns `VIME1_BUSY`.
5. The main queue updates candidates and commits asynchronously. When refreshing, the host can check `vime_v1_revision` and read again if it has changed. When the user picks a candidate, pass the index and revision from the same frame to `VIME1_SELECT`. On `VIME1_STALE`, refresh the candidates and discard the tap.
6. Call `vime_v1_close` when done. Handles are valid only within the current process.

## Current scope

A standalone session exposes only the first 60 items of the candidate strip. The Android host interface also supports switching layouts, paging through the expanded panel, synchronizing context, personalization policy, private mode and asynchronous notifications. A new C session keeps its own input state and cannot process the same keys as an existing keyboard at the same time.

The [minimal C client](../../Tests/CABIProbe/probe.c) is compiled and run by `swift test`. To verify with the real Chinese dictionaries, run the following from the engine repository. The test uses a temporary user directory.

```sh
VIME_RIME_DATA="$PWD/../Vime/Shared/Resources/RimeData.bundle" swift test
```

## Android host

After checking the version, JNI calls `vime_v1_host_start` once and registers a main-thread update callback. Key presses and host control go through `vime_v1_host_send`. Common operations reuse the v1 command numbers; extensions such as settings and dictionaries use `VIME1_CONTROL`. Language numbers follow Android's 0, 1 and 2, which are separate from the standalone session's constants such as `VIME1_ZH`.

User text and JSON results are passed with their length in UTF-16 units, and JNI copies them into Java strings during the callback. The context of a synchronous callback is valid only for that call; background candidates and delayed commits use the callback registered at startup. The host keeps its own edit-confirmation logic and does not call the standalone session's `ack`. For field definitions, see the [integration guide](Integration.md).
