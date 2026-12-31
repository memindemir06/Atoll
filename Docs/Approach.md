# First workout decision

## Audit before implementation

The working tree is ahead of the README and contains uncommitted app, widget and local package changes. The baseline simulator build passed on Xcode 26.3 and 15 Swift tests passed. No device was online. Preserve CoreBluetooth discovery and restoration, connection watchdog, HR summaries, the Swift session reducer, ActivityKit, App Intents, cardio controls and optional existing routine support. The app compiles package source files directly into both targets. Use the checked-in Xcode project.

The old Quick Strength path supplied bench, squat and row targets. It could overwrite an active session on another start, automatically queue every strength session for Hevy, lose a session between clearing and saving, silently ignore failed writes and truncate the archive at 100 records. The target product needs none of those behaviours. The existing shared store falls back to per-app Application Support without App Group provisioning. Keep mutations in the app process via LiveActivityIntent. Do not enable a new entitlement that silently changes the storage location.

## Proposed slice

Use a single Apple audio session, explicit mic start and local recognition. A short addressed window allows follow-ups. Only final turns reach the same typed interpreter as text. Use an open-ended branch in the current strength state. Persist a validated candidate, request ID and completion in a single local transaction before publishing state, speaking or starting side effects. Keep BLE updates out of the write loop. Persist timestamps for rest, recover on launch with the mic off. Use Apple speech synthesis for initial feedback and optionally the local system language model for advisory questions only. No API keys, always-on server, network inference or transcript upload. Retain exact structured values for analysis. Treat provider selection as provisional until the physical test.

## Early voice probes

* Local, synthetic speech only. macOS AVSpeechSynthesizer.write produced 37,907 frames for “Seventy kilos for twelve.”, first buffer around 92 ms. A separate run of say writing three acknowledgements to disk took 182–247 ms (Daniel) and 247–262 ms (Samantha), including process launch. These are Mac synthesis checks, not iPhone response latency.
* The Mac recognizer reported on-device recognition unavailable for en-GB and en-US in this context. No mic access requested. A Foundation number parser read “seventy five” as 7005. Test word numbers explicitly.
* No LiveKit, Fish or Gemini credentials exposed to this process. No cloud calls or uploaded audio. A Fish or premium run requires explicit cloud enablement, credentials and controlled spend. See [provider research](Providers.md).
* [Apple speech recognition](https://developer.apple.com/documentation/speech/sfspeechrecognizer) warns about recognition limits. Finalisation, renewal and background capture must be tested across many turns. [Playback and recording](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/playandrecord) with the audio background mode and [mixing](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/mixwithothers) provides the starting configuration. Bluetooth input can switch the headset profile, degrade music or change routes. The Live Activity cannot serve as the microphone. Start explicitly while foregrounded.
