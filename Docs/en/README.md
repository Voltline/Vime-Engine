# Vime Engine documentation

[中文](../README.md)

The engine turns key presses and context into preedit text, candidates and edit commands. Rime handles lookup and sentence composition for Chinese, and azooKey handles Japanese conversion. VimeCore owns session state, ranking, personalization and delivery. The host owns the keyboard, the system text field and resource deployment.

The English pages mirror the file layout of the [Chinese ones](../README.md). When you change one language, update the other.

## Integration and debugging

| What you want to know | Where to look |
|---|---|
| How each platform pins a version, deploys resources and runs a first session | [Integration guide](Integration.md) |
| Which modules a key press passes through, and why the preedit can stay while the candidates change | [Input flow](Architecture.md) |
| How C or C++ code sends commands, reads snapshots and confirms writes | [Session interface v1](SessionABI.md) |
| Why the same keys give different results on the two platforms | [Troubleshooting order](Integration.md#the-same-keys-give-different-results-on-the-two-platforms) |

## Research and decisions

The [research reports](Research/README.md) cover one topic each, with conclusions, counterexamples and commands to check them. Read [Measurement methods](Research/Methods.md) before interpreting any numbers.

## Maintenance and history

- To upgrade a dependency, start with the [upstream maintenance process](Upstream/Maintenance.md). For each component, see the difference maps for [Rime](Upstream/Rime.md) and [azooKey](Upstream/AzooKey.md) and the [past reviews](Upstream/Reviews).
- For origins, licenses and build adaptations, see [VimeRime](../../Dependencies/VimeRime/UPSTREAM.md), [VimeSentencePiece](../../Dependencies/VimeSentencePiece/UPSTREAM.md) and [AndroidShims](../../AndroidSupport/Sources/AndroidShims/README.md).
- [History](History.md) explains how the two platforms were merged and why there is no home-grown converter.
