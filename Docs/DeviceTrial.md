# One locked workout on iPhone 15 Pro

**Awaiting a handset trial.** Six in-memory Mac speech renders (three phrases each in UK and US English) triggered the level detector and settled within 520 ms of silence. This only checks level handling. Recognition, false activations, music, lock behaviour and audible latency remain unmeasured.

Use a test build with separate storage or an identifiable test session. The numbers below are spoken test data. No lifting is required. Select kg, 90 seconds of rest, spoken rest cues and quiet mode off. Note the last lat pulldown and cable row results. Connect earphones, play familiar music and leave the sensor disconnected.

Enable voice in the foreground. Grant microphone and speech permissions. If [local recognition](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition) is unavailable, record that and check manual entry. The initial tap and a successful reply each open a 12-second window. Say “Hey Atoll” before commands after a gap, or every time in strict mode. Voice stops after 30 seconds outside a workout.

## Run without unlocking

1. Say “Back day, starting with pulldowns.” Check the exercise, history and Live Activity. Lock immediately after starting.
2. Say “70 for twelve.” Start a separate stopwatch on acknowledgement. Say “Give me another thirty seconds.” Expect 120 seconds from the save. Wait for the spoken cue. Check [music ducking](https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer/usesapplicationaudiosession) and volume recovery.
3. Say “Same weight, ten.” Interrupt the reply with “Actually, nine.” Expect **two** sets, 70 × 12 and 70 × 9. Say “Eight, last two partials” then “Drop to 40 and do another eight.” Expect six full and two partial reps at 70, linked to eight at 40.
4. Say “Switch to cable rows.” Ask “What did I do last time?” Check the answer. Say “Twenty per side” then “Left ten, right twelve.” Verify both sides retain the load convention without an extra set.
5. Say “Skip the rest.” Let the window close. Simulate a silent set, then have an unrelated conversation including “70 for twelve.” Expect silence and no write. Test “yeah” versus “wait” during an answer.
6. Say “Hey Atoll, finish workout.” Check that the mic indicator and Live Activity stop. Unlock and compare saved records with the script. Count every extra interaction.

## Separate fault checks

- Connect a BLE sensor. Disable networking while keeping Bluetooth enabled. Save a set, force-quit, relaunch, verify the set and deadline, and resume voice explicitly. Check for duplicates on reconnect and monitoring shutdown on finish.
- Take a call mid-reply. Check silence, resumption and unintended writes. Remove earphones and verify voice pauses. Reconnect and resume. Try a denied permission separately.
- Say “Eighty kilos for… actually, seventy-five for eight” with a one-second pause. Expect one set at 75. Correct it by text, then say “Same again.” Verify the corrected value carries over.
- Run 60–90 minutes with idle periods over a minute. Repeat with voice off and comparable music, sensor, network and screen use. Compare battery loss. Use Instruments for CPU, memory and energy. Record thermal state and unavailable counters.

## Trial sheet

Repeat with identical history, tools and noise conditions. See [provider constraints](Providers.md) before any cloud trial. Require consent and a spending limit. Verify local fallback at the limit and reconcile usage with the bill.

| Build, iOS, headset, mic, provider | Minutes, conditions | Correct / attempted, clarifications, misses | False writes, duplicates, unlocks | Reply median / p95 / worst ms | Interruption ms | Battery start / end, thermal | Inference / hosting |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Pending | — | — | — | — | — | — | — |

Use a second observer or local timing trace in a private test space. Measure end of speech to **first audible sound** (target under 800 ms) and start of interruption to **audible silence** (around 200 ms). The app’s software interval excludes recognition and acoustic delay. Record expected and actual values per turn, noise, music quality and naturalness. A short run cannot establish 99% accuracy. Any false success, unintended write or duplicate fails the trial.
