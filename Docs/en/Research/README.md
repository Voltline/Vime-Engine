# Research reports

[Documentation home](../README.md) · [Measurement methods](Methods.md) · [中文](../../Research/README.md)

One report per topic, each with its conclusions, key data, rejected approaches and commands to check the results.

| Topic | Question | Main conclusion |
|---|---|---|
| [Lookup, sentence composition and the candidate menu](Decoding.md) | Where does the time go before candidates reach the model? | Keep Rime and remove repeated lookups. On a real device, nine-key first-list P95 went from 37.82 to 26.72 ms |
| [Model scoring](ModelScoring.md) | Is scoring worth it, how long should we wait, and can we compute less? | Across 3,000 Chinese inputs, top-5 hits went from 2,012 to 2,356. Waiting longer brings no gain |
| [Correction and candidate stability](Corrections.md) | How can late corrections help without getting in the way? | Protect positions already shown; when abbreviated Pinyin can be read as typed, corrections do not take first place |
| [Abbreviated Pinyin, mixed Pinyin and nine-key](Abbreviations.md) | How do you rank well when there is less of the reading to go on? | For short abbreviations, score more candidates and penalize position less: top-5 hits went from 36 to 47 (out of 96) |
| [Personalized learning](Personalization.md) | What is learned, when does it apply, and can it make things worse? | Enlarge the context memory and keep old preferences from doing harm; three options are off by default |
| [Japanese conversion](Japanese.md) | Where do target words get lost? | Add 3 whole-sentence candidates from the same decoding pass: top-5 hits went from 35 to 39 (out of 40) |
| [Benchmarks and interaction simulation](Benchmarks.md) | How do we judge a change, and how reliable are the readings? | Mistyped input needs longer observation, and local metrics cannot stand in for the whole pipeline |

Most data comes from a Mac; results from real devices are marked as such. All samples are made-up everyday phrases, so hit rates should not be read as accuracy in real use.
