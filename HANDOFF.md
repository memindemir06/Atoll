# Atoll handoff · 30 December 2026

Mehmet asked to stop here and resume later. Read [the original product specification](Docs/ProductRequirements.md) first, especially sections 13–16. The primary goal is one spontaneous voice-controlled workout on his iPhone 15 Pro with Bluetooth earphones, music and the screen locked. **This has not yet been demonstrated.**

## Resume here

1. Work from this checkout. The base is `main` at `a8de8a0`. Extensive uncommitted and untracked code predates this session, including the workout coordinator, BLE changes, Hevy and widget. All new work is also uncommitted. Preserve it. Do not reset, clean, regenerate the project from the stale project.yml, or rely on the older README. Use Atoll.xcodeproj.
2. Last verification passed with Xcode 26.3. All 35 Swift tests in five suites passed and the unsigned iOS Simulator app and widget built. No simulator UI walkthrough, signed install, live mic, BLE test or locked-device trial yet. Xcode listed the paired phone offline. No paid calls or audio uploads.
3. First run the simulator and inspect HomeView and CompanionViews. Tap **Type instead** and send “Back day, starting with pulldowns”, “70 for twelve”, “Same weight, ten”, “Actually, nine”, “Eight, last two partials”, “Drop to 40 and do another eight”, “Give me another thirty seconds”, “Switch to cable rows”, “Twenty per side”, “Left ten, right twelve”. Restart mid-session, verify the stored sets, finish and check history on a second workout. Add a single integrated parser → database test for this exact sequence. Existing parser, gate and storage tests run separately.
4. Run [the device trial](Docs/DeviceTrial.md) on the connected phone with permission. Start voice explicitly in the foreground. Say “Hey Atoll” after 12 seconds of inactivity. Check recognition renewal past a minute, interruptions, noise, music route, echo, rest, locked logging, battery and real audible latency. Record outcomes. The trial document is a protocol, not results.
5. Fix failures from that trial before expanding the AI stack. See [initial audit and probes](Docs/Approach.md) and [provider comparison with sources](Docs/Providers.md). LiveKit + Fish was researched first, not integrated. Tool calls cannot be forced and the hosted free minutes fall short. No credentials were available for a billed comparison. Local Apple speech is provisional. No Fish, Phonon, Liquid or premium side-by-side device benchmark yet.

## What changed

- AtollCore/Sources/AtollCore/WorkoutLanguage.swift parses directed English into CoachCommand. WorkoutEngine, StrengthTools and TrainingData extend the existing reducer with spontaneous exercise selection, history, shorthand, explicit load conventions, linked sets, corrections, undo and timestamp-based rest. Quick strength starts empty. Existing routine and cardio support remain.
- WorkoutDatabase.swift uses SQLite with Codable payloads, atomic completion, request receipts, revision checks and one-time legacy JSON import. Shared/WorkoutPersistenceStore.swift wraps this and retains old routine caches. Never acknowledge a write before commit. Preserve the same UUID on retries. Existing spontaneous sessions stay local. Previously configured Hevy routines retain their sync path.
- Atoll/Voice/WorkoutVoice.swift and VoiceTurnGate.swift implement on-device English SFSpeechRecognizer, final-only gating, interruptible Apple speech synthesis, route and call handling. No raw audio recording. The wake check is not speaker identification. LocalCoach.swift uses Apple Foundation Models for advisory questions only when available on iOS 26+. WorkoutSessionCoordinator.swift owns the shared text/voice path.
- HomeView.swift, CompanionViews.swift and TrainingHistoryView.swift were just wired up. They include voice, chat, manual entry, editing, charts and JSON export. The build passed but these screens have not been exercised. The history chart only counts explicit total loads for volume. Unspecified loads remain distinct.

## Known unfinished work

- SettingsView still needs the voice, wake, quiet, rest cue, advisory, chat retention, memory and diagnostic controls. The coordinator has preferences and methods for many of these. Conversation persistence is opt-in and currently off. Expose recovery resume/discard. Review stale preference retries when an initial command changes nothing.
- Shared/WorkoutActivityAttributes.swift and AtollWidgetExtension/WorkoutLiveActivity.swift still assume planned sets. Fix bogus denominators, empty exercise controls, latest performance and load labels, countdown counting upward after expiry, and voice status. Test cold intents and foreground reconciliation. Verify spoken expiry after Lock Screen rest extensions, which can bypass restUntil updates.
- Test manual and voice edits together, ambiguous commands, linked-set undo, history carryover and rest preferences. No 99% accuracy claim. Native speech needs physical testing. General conversation, coaching memory, proactive behaviour and analytics are partial. There is no metered inference route or budget UI. Keep cloud and audio uploads disabled unless explicitly enabled.

## Recheck from the repo root

```sh
git status --short --branch
swift test --package-path AtollCore
xcodebuild -project Atoll.xcodeproj -scheme Atoll -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/atoll-dd CODE_SIGNING_ALLOWED=NO build
xcrun xctrace list devices
```

