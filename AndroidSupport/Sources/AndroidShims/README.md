# Android stand-ins for Apple modules

Vime's shared code (`Sources/VimeCore`) imports a few Apple frameworks. On
Android these targets take their place, so that code builds unchanged. Each
covers only what VimeCore uses:

- `os`: `Logger`, writing to logcat-visible stderr (debug messages dropped).
- `CoreGraphics`: Foundation already has CGFloat/CGPoint/CGRect/CGSize.
- `Darwin`: the Android libc module.
- `CryptoKit`: `SHA256` only.
- `Accelerate`: the handful of vDSP/vForce functions the generators call, as plain loops.
- `CoreML`: types whose models never load, so every language model reports
  itself unavailable and the sessions fall back to dictionary ranking (as on
  iOS when a model is missing). Real on-device models are milestone M4.

The macOS build of the engine uses the real frameworks; these targets are
linked only for Android.
