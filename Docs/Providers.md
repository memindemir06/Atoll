# Voice options for one iPhone

Reviewed 30 December 2026. Prices are USD list prices before tax. These are estimates from published rates. No invoice, handset recording, latency trace or side-by-side listening score was available for this comparison.

**Start with a local speech loop and local tool execution.** Keep the choice of speech engine provisional until a locked iPhone trial. The first cloud challenger is Fish through LiveKit. It has an attractive listed inference price, but its automatic tool selection and audio output create a specific risk of saying “logged” without a successful write.

## Fish Realtime 1 Mini through LiveKit Agents

- [LiveKit's Fish integration](https://docs.livekit.io/agents/models/realtime/fishaudio/) supports Python and Node.js agents. Use `inference.RealtimeModel(model="fishaudio/realtime-1-mini")` for LiveKit billing. The Fish plugin with a Fish key uses a different bill. The model has been evaluated in English. LiveKit lists no EU inference endpoint for this model.
- Fish accepts JSON-schema function tools. A named or required tool choice still behaves like automatic selection. The LiveKit plugin omits `tool_choice` even on `generate_reply()` and always requests audio. [Fish's direct API](https://docs.fish.audio/features/fish-realtime) also offers text-only output. Fish describes simultaneous listening and speaking, while [LiveKit classifies this integration as turn-based](https://docs.livekit.io/agents/models/realtime/). Measure overlapping speech on the actual path.
- Default semantic turn detection can cancel a reply on renewed speech. Set `create_response=False` to give the agent control of when it replies. Server cancellation and client playback interruption are separate controls. [Agent-initiated replies](https://docs.livekit.io/agents/multimodality/audio/) can request a greeting or a reminder. The generated wording is uncertain. Use a local, interruptible announcement for rest completion and write receipts.
- In a trial, first run against disposable workout data. Keep unsolicited model audio out of the write path. A [LiveKit RPC](https://docs.livekit.io/transport/data/rpc/) can carry a proposal to the phone. Bind it to the active session, final turn ID and expected state, validate locally, commit once and return the stored result. A lost response warrants looking up the same ID. [Interrupting a tool](https://docs.livekit.io/agents/logic/tools/definition/) can leave it running. Test that failure and late completion explicitly.

## What six workouts a week would cost

At 52 weeks divided over 12 months, 26 sessions of 60–90 minutes mean 1,560–2,340 connected minutes and 520–1,040 user interactions. Keeping a duration-billed connection open through every rest counts all those minutes.

| Inference path | Published rate | Per workout | Monthly estimate |
| --- | ---: | ---: | ---: |
| Native on-device recognition, rules and speech | No metered API | $0 | $0 |
| [LiveKit Inference, Fish](https://livekit.com/pricing/inference) | $0.00/min | $0 at listed rate | $0 at listed rate |
| [Direct Fish realtime WebSocket](https://docs.fish.audio/developer-guide/models-pricing/pricing-and-rate-limits) | $1.20/session hour including silence | $1.20–1.80 | $31.20–46.80 |
| [LiveKit Inference, Gemini Live Duplex 1](https://livekit.com/pricing/inference) | $0.09/min | $5.40–8.10 | $140.40–210.60 |

[LiveKit's main pricing page](https://livekit.com/pricing) also labels Fish free. Recheck before enabling, then reconcile a short timed test with the project's usage delta. Check **hosting and transport separately**.

- [Build quotas](https://docs.livekit.io/deploy/admin/quotas-and-limits/) include 1,000 hosted agent minutes, 5,000 WebRTC participant minutes, 50 GB downstream and $2.50 shared inference credits per month. Build caps usage. A cloud-hosted agent for every full workout would exceed the minutes even with zero-cost inference. Ship starts at $50/month.
- [Running just the agent on an existing Mac](https://docs.livekit.io/deploy/custom/deployments/) avoids the managed agent allowance. The worker opens an outbound WebSocket and must stay awake and connected during the workout. Counting both endpoints conservatively gives 3,120–4,680 participant minutes before reconnects and other projects. Verify the meter. Electricity, internet availability and any rented server remain separate. There is little reason to run a media server for this test.
- For occasional reasoning, [LiveKit lists Gemini 3.1 Flash Lite](https://livekit.com/pricing/inference) at $0.25 input and $1.50 output per million tokens. Assuming 1,000 uncached input and 150 output tokens per interaction gives $0.25–0.49/month before credits. Count all billed tokens and retries. Send only consented, relevant text and app-calculated values.
- Keep metered paths disabled until explicitly enabled. A future spending guard should reserve worst-case cost per request or time slice using a current GBP rate and tax margin, warn before the configured cap, then close the connection and continue locally if price, remaining balance or connectivity is unknown. The £5 monthly target allows about 19p per workout. These calculations do not establish actual spend.

## iOS and privacy checks

The [Swift SDK](https://docs.livekit.io/transport/sdk-platforms/swift/) connects to rooms, publishes the mic and receives audio. It [manages the audio session automatically](https://github.com/livekit/client-sdk-swift/blob/main/Docs/audio.md) unless the app takes ownership. Choose one owner. Issue short-lived, room-scoped tokens from a [trusted endpoint](https://docs.livekit.io/frontends/build/authentication/). Keep API secrets off the phone. Obtain explicit consent before connecting audio. Pass [`record=False`](https://docs.livekit.io/reference/agents/session-recording-options/) and disable observability uploads. This still sends audio for inference.

Activate [playAndRecord and background audio](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/playandrecord) while the user has enabled voice. Test [music mixing](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/mixwithothers) first, then [temporary ducking](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/duckothers) only during prompts. Compare headset mic with phone mic plus stereo output. [A2DP](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/allowbluetootha2dp) is output-only. Hands-free routing can take precedence. [High-quality Bluetooth capture](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/bluetoothhighqualityrecording) depends on the headset and default mode and can add latency. Check the actual ports, echo, volume recovery, calls, route loss, lock and thermal load before choosing a route.

## Local challengers and premium control

| Trial | What to verify on the same iPhone 15 Pro |
| --- | --- |
| Apple Speech | Require [on-device recognition](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition) when using the legacy recognizer and plan for [short tasks](https://developer.apple.com/documentation/speech/sfspeechrecognizer). Compare iOS 26 [SpeechAnalyzer and SpeechTranscriber](https://developer.apple.com/videos/play/wwdc2025/277/) with locale assets installed. Distinguish stable transcript segments from a complete directed turn. |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) | Compare [Parakeet EOU](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/GettingStarted.md) at 160 and 320 ms chunks. Its silence debounce can still split a self-correction. Evaluate speaker matching only if a wake phrase and short follow-up window let through nearby gym voices. |
| [Gradium Phonon 13.3M English](https://huggingface.co/gradium/phonon-13.3m-en) | First alternative to native speech. The [Swift runtime](https://github.com/gradium-ai/xn-ptts/blob/main/ios/PhononTTS/README.md) targets iOS 18+, streams audio and ships separately from weights. Its default release bundle is 31M. Export the correct 13.3M Core ML bundle and retain the CC BY-NC attribution. Compare decimal loads, partials, first audio, cancellation and sustained energy on this handset. |
| [Apple Foundation Models](https://developer.apple.com/foundation-models-framework/) | Check on-device model availability and try guided extraction for missed phrasings. Compare wrong writes and clarification rates against rules. Keep the explicit validator. |
| [Liquid LFM3-Audio-2B](https://huggingface.co/LiquidAI/LFM3-Audio-2B) | The model card describes English streaming voice chat and spoken tool calls. [FluidAudio](https://github.com/FluidInference/FluidAudio) lists transcription, captions and synthesis. Require a real multi-turn tool call, result round trip, interruption and sustained memory test before treating these as a working Swift conversation stack. |
| [Gemini Live Duplex 1](https://docs.livekit.io/agents/models/realtime/gemini/) | Use a short, explicitly enabled benchmark. The model can talk while tools execute and lacks agent-triggered `generate_reply()`. Google advises against always-on use. Five minutes at the listed rate costs $0.45 before credits. |

Run every provider against the same starting data, tool definitions and utterances. Include a failed save, duplicate delivery, mid-sentence pause, barge-in, background conversation and idle lifting. Record correct writes, false writes, clarifications, missed turns, end-of-speech to first audible sound, overlap to silence, battery change and provider bill. Treat a false success acknowledgement as a failed run. No provider has passed this physical comparison yet.

## Optional external analysis

[ChatGPT connects to remote MCP servers](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt). If exports prove insufficient, an opt-in, read-only service could expose date-bounded exercise summaries and trends through [OAuth-protected tools](https://modelcontextprotocol.io/specification/2025-06-18/basic/authorization). Use a revocable snapshot, omit raw conversations and keep local workout writes independent. [ChatGPT and API billing are separate](https://help.openai.com/en/articles/9039756-managing-billing-for-chatgpt-and-the-api-platform).
