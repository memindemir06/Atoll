# Personal AI Fitness Companion — Product and Functional Requirements

## 1. Project vision

Build a personal, voice-first AI fitness companion for my iPhone 15 Pro.

This is exclusively for my own use. There is no commercial ambition, so prioritise functionality, reliability, low recurring cost and an exceptional user experience over scalability, monetisation or polished onboarding.

The application should feel like having an intelligent personal trainer in my ear throughout a workout, rather than using a conventional workout tracker or talking to a generic chatbot.

The core objective is to eliminate the friction of manually recording workouts while accumulating high-quality training data that the AI can use for meaningful long-term discussions and recommendations.

I should be able to complete an entire workout without unlocking my phone or manually entering a set.

## 2. Existing project

An existing iOS application has been developed that displays live heart rate using Dynamic Island and Live Activities.

Inspect the existing repository and implementation before making architectural changes. Reuse the existing heart rate functionality, native iOS components and useful code wherever appropriate.

Do not preserve unnecessary architecture simply because it already exists, but do not discard working functionality without justification.

## 3. Core product principles

1. Voice is the primary interface during workouts.
2. Chat, dashboard and lock screen are secondary interfaces into the same underlying system.
3. Workouts are spontaneous and flexible, not constrained by predefined programmes.
4. The AI should feel conversational, contextual and intelligent.
5. The AI must know when to remain silent.
6. Workout data must remain reliable, structured and owned by the application.
7. The application must not rely on an LLM to maintain its source of truth.
8. Minimise recurring costs without unnecessarily sacrificing user experience.
9. Prefer existing libraries and models over reinventing sophisticated infrastructure.
10. Optimise for one technically capable user.

---

# 4. Core workout experience

## FR-001 — Starting a workout

The user can initiate a completely unplanned workout through natural language.

Examples:

- "Let's do back today."
- "Starting an upper-body session."
- "I'm doing legs."
- "Let's train shoulders and chest."
- "Start a workout."

The application must:

- Create a workout session.
- Record its start time.
- Infer or assign an appropriate workout name.
- Start the relevant heart rate monitoring.
- Start a Live Activity.
- Activate the workout voice interface, subject to permissions.
- Restore relevant context from previous workouts.

The user must not be required to select a template, define a routine, choose exercises in advance or specify the number of sets.

## FR-002 — Selecting exercises

The user can select any exercise conversationally.

Examples:

- "Starting with lat pulldowns."
- "Let's do chest-supported rows."
- "Moving to the cable machine."
- "Next, single-arm dumbbell rows."
- "Actually, let's do pull-ups instead."

The application must:

- Understand common exercise names and aliases.
- Resolve the exercise against previously performed exercises.
- Create a new exercise when no existing match is appropriate.
- Preserve distinctions between meaningfully different exercise variants.
- Change the current exercise without ending the workout.
- Allow previously completed exercises to be resumed.

Exercise names must not be limited to a hard-coded catalogue.

When the intended exercise is ambiguous, ask a concise clarifying question rather than guessing incorrectly.

## FR-003 — Exercise history

When selecting an exercise, the assistant should automatically retrieve relevant previous performance.

Example:

User: "Starting with incline dumbbell press."

Assistant: "Last time you did 32 kilos for ten, nine and eight."

Historical context should include, when available:

- Most recent performance.
- Previous working weights.
- Number of repetitions per set.
- Relevant technique or execution notes.
- Recent progression.
- Personal records.
- Previous exercise-specific rest preferences.

The assistant should communicate the most useful information concisely, rather than automatically reading all historical data.

The user can request more information conversationally.

## FR-004 — Logging sets

Sets must be recorded through natural language.

Supported examples include:

- "80 kilos for eight."
- "70 for twelve."
- "Same weight, ten reps."
- "Same again."
- "Two more than last time."
- "Bodyweight for fifteen."
- "Twenty kilos each side, eight reps."
- "That was a warm-up."
- "Ten reps, last two were partials."
- "Eight, one rep in reserve."
- "Went to failure."

The application must use the active exercise, preceding set and relevant workout context to interpret shorthand.

It must not require the user to repeat the exercise name, unit, set number or rest preference unnecessarily.

When information cannot reliably be inferred, request clarification.

A successful set log must:

1. Validate the intended data.
2. Write it to the workout database.
3. Update the active session state.
4. Update the dashboard and Live Activity.
5. Start the appropriate rest timer, when applicable.
6. Provide a brief spoken acknowledgement.

The AI must not claim that a set was recorded before the write succeeds.

## FR-005 — Flexible exercise execution

Support different training methods without requiring the user to configure complex modes in advance.

Required capabilities:

- Working sets.
- Warm-up sets.
- Drop sets.
- Supersets.
- Giant sets.
- Rest-pause sets.
- Partial repetitions.
- Assisted repetitions.
- Training to failure.
- RPE and RIR.
- Unilateral exercises.
- Different repetitions or weights on each side.
- Bodyweight exercises.
- Weighted bodyweight exercises.
- Assisted bodyweight exercises.
- Timed holds.
- Duration-based exercises.
- Distance-based exercises.
- Exercise-specific notes.

Examples:

"Did 12 at 60, dropped to 40 and did another eight."

"Superset this with cable curls."

"Left arm did ten, right arm did twelve."

"Same weight, but with a three-second eccentric."

"Eight full reps and three partials."

Complex set relationships must be represented in the underlying data rather than flattened into inaccurate ordinary sets.

Preserve the original spoken notes when information does not fit an existing structured field.

## FR-006 — Weight semantics

The application must distinguish between:

- Total weight.
- Weight per dumbbell.
- Weight per side.
- Additional weight on a bodyweight movement.
- Assistance weight.
- Machine stack markings.
- Bodyweight-only movements.

Never assume that 30 kg means the same thing across all exercise types.

Remember established weight conventions for each exercise and allow the user to override them.

Default to kilograms for my personal usage.

## FR-007 — Corrections and undo

All important operations must be correctable through natural language.

Examples:

- "Actually, that was 75 kilos."
- "Make that nine reps."
- "The last two were partials."
- "That wasn't a working set."
- "Delete the last set."
- "Undo that."
- "I meant incline press, not flat press."

Corrections must update the intended existing record rather than creating an additional set.

Support undo for recent workout modifications.

Maintain enough change history to recover from accidental or incorrectly interpreted operations.

Duplicate tool calls, retries and network reconnects must not create duplicate workout records.

## FR-008 — Rest management

The assistant should automatically start a rest timer after an appropriate set.

Rest durations can be determined from:

- Exercise-specific preferences.
- User-defined default rest periods.
- Previous rest periods.
- The current training method.
- Explicit user instructions.

Examples:

- "Give me two minutes."
- "Another thirty seconds."
- "Skip the rest."
- "How long have I got left?"
- "I'm ready now."
- "Don't start a timer for this one."

The rest timer must:

- Continue while the screen is locked.
- Display the remaining time in the Live Activity.
- Remain accurate during connectivity interruptions.
- Provide an optional brief spoken or haptic notification when completed.
- Be adjustable or cancellable.

Do not require a cloud LLM to maintain timers or generate routine timer notifications.

## FR-009 — Ending a workout

Examples:

- "That's it for today."
- "Finish workout."
- "We're done."

The application must:

- Save the completed session.
- Stop workout-specific monitoring.
- End or update the Live Activity.
- Stop listening unless the user explicitly continues a conversation.
- Generate an optional concise workout summary.

The user must be able to edit a completed workout afterwards.

## FR-010 — Interruption and session recovery

If the app crashes, the network disconnects, an incoming call interrupts the audio session or the phone restarts, recover the workout where possible.

Previously recorded sets must not be lost.

The user should be able to resume an unfinished session or explicitly discard it.

---

# 5. Voice assistant requirements

## FR-011 — Natural conversational interaction

Voice is not simply speech-to-text attached to a set-logging form.

The assistant must understand unrestricted conversational language and distinguish between:

- Workout commands.
- Corrections.
- Questions.
- Training discussions.
- Instructions for future behaviour.
- Casual conversational comments.
- Speech that is not directed at the assistant.

It should support natural follow-up questions without requiring the user to repeat context.

Example:

User: "How much did I do last time?"

Assistant: "70 for twelve, ten and eight."

User: "Let's stay there but go slower."

Assistant: "Got it."

User: "Twelve."

Assistant: "Logged, 70 for twelve."

## FR-012 — Turn-taking

The application must not assume that a temporary pause means the user has finished speaking.

Examples:

- "Eighty kilos for... actually, seventy-five for eight."
- "I did ten reps, and... the last three were assisted."
- "Let's switch to... cable rows."

Use semantic or audio-based end-of-turn detection where practical.

Partial speech transcripts must not commit destructive or state-changing workout actions.

## FR-013 — Natural interruptions

The user must be able to interrupt the assistant while it is speaking.

Examples:

- "Wait."
- "Stop."
- "Actually, no."
- "That's not what I meant."
- "Make that seventy-five."

The application should:

- Stop or pause spoken output promptly when appropriate.
- Cancel obsolete response generation where possible.
- Process the new instruction.
- Retain the relevant conversational context.
- Avoid repeating unnecessary information.

Distinguish genuine interruptions from acknowledgements such as "yeah" or "mm-hmm" where feasible.

Do not confuse gym noise, breathing or coughing with intentional interruptions.

## FR-014 — Voice activation

The assistant should remain accessible throughout an active workout without requiring repeated screen interactions.

Investigate and support the best practical combination of:

- Explicit workout-based activation.
- Local voice activity detection.
- Local wake-word or wake-phrase detection.
- Speaker identification or voice filtering.
- A conversational window following initial activation.
- Manual activation from the application or lock screen.

Do not require the user to repeat a wake word before every sentence during an ongoing conversation.

However, do not treat all detected speech as a command. Gym conversations, background voices and music must not accidentally modify workout records.

Outside an explicitly active voice session, the microphone must not listen unnecessarily.

Provide a clear way to pause voice interaction.

## FR-015 — Audio quality

The assistant must have a natural, consistent and pleasant speaking voice.

Prioritise:

- Intelligible weight and repetition numbers.
- Natural pacing.
- Appropriate emphasis.
- Concise responses.
- Fast speech onset.
- Interruptible playback.
- Consistent personality.

Phonon 13M is a preferred local TTS candidate because its voice quality is already acceptable to me.

Alternative voice models are acceptable if they provide a demonstrably better experience.

## FR-016 — Music coexistence

The assistant should work while I listen to music through Bluetooth earphones.

Investigate:

- Simultaneous microphone capture and playback.
- Background music mixing.
- Temporarily lowering music volume during assistant speech.
- Restoring music volume afterwards.
- Bluetooth microphone quality.
- Audio route switching.
- Echo cancellation.
- Incoming call interruptions.

Do not introduce Spotify or Apple Music API integrations merely to achieve ordinary background music coexistence.

Test the actual experience on an iPhone with Bluetooth earphones and the device locked.

## FR-017 — Proactive assistance

The assistant can initiate speech independently of a user message when there is a relevant event.

Examples:

- Rest completed.
- Personal record achieved.
- Meaningful progression.
- A user-configured reminder.
- A requested workout summary.

Use deterministic application events rather than continuously prompting an AI model to decide whether to speak.

Proactive speech must be interruptible and configurable.

## FR-018 — Knowing when to remain silent

The assistant should be aware of the current workout phase.

During lifting:

- Avoid unnecessary speech.
- Do not interrupt the user with unsolicited coaching.

After a set:

- Provide a concise acknowledgement.
- Mention only genuinely useful information.

During rest:

- Remain available for questions and discussions.
- Speak proactively only when appropriate.

Avoid excessive motivation, repeated encouragement, long explanations and robotic confirmations.

Support a quiet mode in which only essential confirmations, corrections and timer notifications are spoken.

## FR-019 — Voice personality

The assistant should sound like a competent, relaxed personal trainer who knows me well.

Desired behaviour:

- Conversational and informal.
- Direct.
- Concise by default.
- Genuinely knowledgeable.
- Able to engage in deeper discussions when requested.
- Occasionally humorous when appropriate.
- Honest about uncertainty.
- No excessive praise.
- No generic motivational speeches.
- No repeating my entire message back to me.

Routine responses should normally be short.

When I ask a meaningful coaching question, it should be capable of giving a detailed, evidence-aware answer.

---

# 6. AI intelligence and memory

## FR-020 — Context awareness

Every relevant AI interaction must have access to the current application state.

This includes:

- Active workout.
- Current exercise.
- Current set number.
- Previous sets.
- Exercise weight conventions.
- Rest status.
- Recent conversational context.
- Relevant historical performance.
- User preferences.

The AI must not depend on its chat transcript to reconstruct the authoritative workout state.

## FR-021 — Long-term personal memory

Maintain persistent memory across workouts and conversations.

Store different categories separately:

### Objective training data

- Completed workouts.
- Sets and repetitions.
- Weights.
- Execution methods.
- Exercise history.
- Heart rate summaries where available.
- Relevant workout timestamps.

### Personal preferences

- Favourite exercises.
- Preferred rest periods.
- Coaching style.
- Training methods.
- Exercise aliases.
- Preferred units.
- Notification preferences.

### Personal goals and constraints

- Strength and physique goals.
- Conditioning goals.
- Training priorities.
- User-declared injuries and limitations.
- Time constraints.
- Explicit personal coaching instructions.

### Coaching discussions

- Previous observations.
- Decisions made together.
- Training experiments.
- Goals agreed upon.
- Questions or issues to revisit.

Retrieve only relevant information for each interaction.

Do not send the entire lifetime workout history or conversation history to a model on every request.

Distinguish between recorded facts, user preferences and AI-generated interpretations.

## FR-022 — Learning from feedback

Examples:

- "I prefer three minutes of rest on heavy compounds."
- "Don't remind me about PRs every time."
- "I'm currently focusing on shoulders."
- "When I say rows, I normally mean chest-supported rows."
- "Remind me next time to control the eccentric."

The assistant should recognise persistent preferences and store them appropriately.

The user must be able to inspect, correct and delete remembered information.

Do not convert speculative AI observations into established personal facts.

## FR-023 — Intelligent coaching

The assistant should use actual training data to answer questions such as:

- "What should I start with today?"
- "Have I progressed on this exercise?"
- "Why might my bench be stalling?"
- "How much back work have I done recently?"
- "Am I neglecting my shoulders?"
- "Compare this workout to last week."
- "What did we decide about my training last month?"
- "Suggest a workout based on what I've been doing."

Recommendations should consider recent workload, historical performance, goals, preferences and relevant constraints.

The assistant is advisory. It must not force a predefined programme or automatically override my preferred exercise selection.

Do not invent training data, diagnose injuries or imply that heart rate alone establishes recovery or readiness.

## FR-024 — Evidence-based analysis

Where calculations are possible, calculate them directly from the database.

Examples:

- Training volume.
- Frequency.
- Best performances.
- Exercise progression.
- Workout duration.
- Set counts.
- Estimated one-repetition maximum, with appropriate limitations.
- Trends over time.

Pass verified results to the model for interpretation.

The AI must not independently invent or mentally reconstruct statistics that the application can calculate accurately.

---

# 7. Chat interface

## FR-025 — Shared conversational interface

Provide an in-app text chat interface.

The chat assistant must access the same workout tools, memory and historical data as the voice assistant.

A user should be able to start a conversation through voice and continue it in text, or vice versa.

Required capabilities:

- Log exercises and sets.
- Correct records.
- Review previous workouts.
- Discuss training plans.
- Analyse progress.
- Change preferences.
- Review remembered information.
- Ask general fitness questions.

Chat and voice should not maintain conflicting versions of application state.

## FR-026 — Optional external ChatGPT integration

Investigate exposing structured workout history and analytics through an authenticated MCP interface in the future.

This would allow deeper discussions using ChatGPT outside the application.

This is optional and must not be a dependency of core workout functionality.

Do not assume that an existing ChatGPT subscription provides free API inference.

---

# 8. Native application interface

## FR-027 — Active workout screen

Provide a minimal, functional active workout interface containing:

- Current workout.
- Current exercise.
- Recent sets.
- Previous performance.
- Rest timer.
- Live heart rate where available.
- Voice assistant status.
- Quick correction and undo.
- Exercise switching.
- Workout completion control.

Voice remains the primary control mechanism, but the screen provides a reliable fallback.

Prioritise fast interaction and readability over visual complexity.

## FR-028 — Live Activity and Dynamic Island

Extend the existing Live Activity implementation to display relevant workout information.

Depending on available screen space, show:

- Active exercise.
- Set number.
- Latest set performance.
- Rest countdown.
- Heart rate.
- Workout elapsed time.
- Voice interaction state, where useful.

Provide supported quick actions such as:

- Extend rest.
- Skip rest.
- Undo the last set.
- Open the active workout.

Explore voice activation through supported iOS mechanisms, but do not assume a Live Activity itself can directly capture microphone audio.

## FR-029 — Dashboard

Provide a useful personal training dashboard.

Required views:

- Recent workouts.
- Workout calendar or history.
- Exercise search.
- Individual exercise history.
- Weight and repetition progression.
- Personal records.
- Training frequency.
- Training volume trends.
- Session duration.
- Relevant heart rate summaries.

Charts should distinguish materially different exercise variants and weight conventions.

Allow filtering by exercise, workout type and time range.

## FR-030 — Workout editing

The user must be able to manually inspect and edit any recorded workout, exercise occurrence or set.

Manual editing must remain available when voice recognition or AI interpretation fails.

Changes must propagate to analytics and subsequent AI context.

## FR-031 — Settings

Provide simple settings for:

- Preferred voice.
- Default rest duration.
- Voice activation behaviour.
- Notification frequency.
- Proactive coaching frequency.
- Units.
- AI provider.
- Voice provider.
- Privacy controls.
- Usage and spending information.
- Offline behaviour.

Do not build a complex account management system for a single-user application.

---

# 9. Heart rate and sensor integration

## FR-032 — Existing heart rate functionality

Preserve and integrate the existing live heart rate functionality.

Heart rate monitoring should be associated with active workout sessions rather than unnecessary 24/7 monitoring.

Where available:

- Display current heart rate.
- Record time-stamped samples or appropriate summaries.
- Display relevant workout heart rate trends.
- Allow heart rate-related questions.

Missing sensor data must not prevent workout logging.

Do not treat heart rate as a definitive indication of fatigue, readiness or physiological recovery.

## FR-033 — Future sensor extensibility

Keep the architecture extensible for:

- Apple Health / HealthKit.
- Existing Bluetooth heart rate sensors.
- Wearables.
- Additional activity data.

Do not implement integrations without a practical reason.

---

# 10. Data ownership and reliability

## FR-034 — Local source of truth

Prefer a persistent local database such as SwiftData or SQLite.

Core workout data must not exist exclusively in a voice provider, AI conversation history or external fitness service.

The application must remain the authoritative owner of the workout state.

## FR-035 — Conceptual data entities

The data model should represent at least:

- Workout session.
- Exercise definition.
- Exercise alias.
- Exercise variant.
- Exercise occurrence within a workout.
- Set.
- Set group or complex set relationship.
- Execution method.
- Rest event.
- Workout note.
- Heart rate sample or summary.
- Personal goal.
- Personal preference.
- Coaching memory.
- Conversation.
- Conversation message.
- Workout modification or event history.

Exact implementation details are left to engineering judgement.

Avoid unnecessarily rigid schemas that prevent future exercise methods from being represented.

## FR-036 — Data portability

Provide a means to export personal workout records.

Prefer a structured format such as JSON and optionally human-readable CSV exports.

Do not lock my workout history into a third-party service.

## FR-037 — Offline functionality

Without internet access, the application should still support as much of the following as practically possible:

- Active workout state.
- Manual set logging.
- Exercise selection.
- Previous exercise history.
- Timers.
- Heart rate display.
- Workout completion.
- Local voice commands, when available.

Clearly communicate when AI reasoning or cloud voice functionality is unavailable.

Reconnect gracefully without losing or duplicating data.

---

# 11. Technical and architectural requirements

## TR-001 — AI-independent workout engine

The workout engine is deterministic application logic.

AI models interpret natural language and request structured actions. They do not directly own or arbitrarily mutate workout state.

Expose well-defined operations for:

- Starting a workout.
- Selecting or creating an exercise.
- Retrieving exercise history.
- Logging a set.
- Logging complex sets.
- Correcting a set.
- Deleting a set.
- Undoing an operation.
- Querying rest status.
- Starting, extending or cancelling rest.
- Completing a workout.
- Querying historical statistics.
- Updating persistent preferences.
- Retrieving relevant memory.

Validate every operation independently of the AI.

Use typed arguments and structured responses.

Ensure operations are idempotent where needed to prevent duplicate writes from retries.

## TR-002 — Interchangeable AI and voice providers

Do not tightly couple the workout engine to a specific model or inference provider.

Use appropriate abstractions for:

- Speech recognition.
- Voice activity and turn detection.
- Speech synthesis.
- Realtime voice sessions.
- Conversational language models.
- Deep reasoning models.
- Tool execution.
- Memory retrieval.

However, avoid excessive abstraction where it does not provide practical value.

## TR-003 — Initial voice technology experiment

Start by evaluating LiveKit Agents with Fish Audio Realtime1-Mini.

Use the actual model and framework documentation to verify:

- Current pricing and free allowances.
- Tool calling support.
- Interruption behaviour.
- Proactive responses.
- iOS SDK capabilities.
- Hosting requirements.
- Limitations around forced tool calls.

Fish Audio currently appears unusually inexpensive through LiveKit, but this must be verified rather than assumed to remain free.

Prefer self-hosting the agent if that avoids an unnecessary recurring subscription and does not undermine availability.

## TR-004 — Local-first voice experiment

Evaluate an alternative using some combination of:

- FluidAudio for local audio processing.
- Parakeet EOU or Apple SpeechAnalyzer for streaming recognition.
- Local or existing semantic turn detection.
- Phonon 13M for speech synthesis.
- Apple Foundation Models for lightweight local intelligence.
- A fast inexpensive cloud text model for more flexible reasoning.
- Native Swift audio and event handling.

Use existing frameworks rather than implementing speech models from scratch.

Investigate Liquid AI LFM3-Audio-2B as an alternative unified local audio model, but verify its complete conversational and tool-calling capabilities on my actual device.

Do not treat theoretical local model support as proof of acceptable real-world performance.

## TR-005 — Premium reference implementation

Benchmark the inexpensive approaches against a premium realtime model, such as GPT-Live or Gemini Live Duplex.

The comparison should use identical workout scenarios and tool definitions.

Compare:

- Naturalness.
- Response latency.
- Interruption quality.
- Transcription accuracy.
- Number interpretation.
- Tool execution reliability.
- Gym noise handling.
- Background audio behaviour.
- Battery usage.
- Actual cost per workout.

Choose the best architecture based on measured performance rather than model marketing or benchmark scores alone.

Do not permanently maintain multiple complex voice implementations unless they are useful.

## TR-006 — Cost-aware intelligence

Routine operations should not require expensive AI inference.

Examples of local deterministic operations:

- Rest timers.
- Set acknowledgement.
- Retrieving current workout state.
- Correcting simple records.
- Calculating statistics.
- Detecting personal records.
- Refreshing the Live Activity.

Use inexpensive models for straightforward natural-language interpretation.

Use more capable models selectively for meaningful coaching discussions, complex analysis or ambiguous requests.

The user should experience a consistent assistant regardless of which model processes an interaction.

## TR-007 — Cloud credentials and privacy

Do not embed unrestricted API secrets in the application source code.

Use appropriately scoped credentials, a trusted backend or secure credential storage as appropriate.

Protect personal training data and conversational history.

Disable unnecessary raw audio recording and telemetry.

Do not upload raw audio or personal memory to external services unless required by the selected provider and explicitly enabled.

Provide visibility into provider usage.

---

# 12. Non-functional requirements

## NFR-001 — Responsiveness

Target:

- Routine local responses: under 800 ms from the end of a completed user turn to audible acknowledgement.
- Interruption response: stop audible output within approximately 200 ms where practical.
- Conversational replies: begin streaming as soon as possible.
- Database operations: effectively instantaneous from the user's perspective.

Measure real end-to-end latency, not just individual model inference time.

Optimise both median and worst-case performance.

## NFR-002 — Recurring cost

Target total recurring AI inference expenditure below £5 per month for approximately:

- Six workouts per week.
- 60–90 minutes per workout.
- Approximately 20–40 conversational interactions per workout.

Lower costs are preferred if the experience remains excellent.

Do not require paid inference merely to wait for a user who is lifting or resting.

Include:

- Actual provider usage measurements.
- Estimated and actual inference costs.
- Configurable spending limits.
- Warnings before unexpectedly expensive usage.
- Graceful fallback when a budget is exceeded.

Measure hosting costs separately.

## NFR-003 — Accuracy and reliability

Prioritise reliable workout records over immediate responses.

Target at least 99% correct set interpretation on a representative test suite of workout utterances.

Ambiguous or low-confidence commands should be clarified instead of silently corrupting training history.

There must be no unintended duplicate records caused by provider retries or session recovery.

## NFR-004 — Battery and thermal performance

The application must be practical for a 60–90-minute workout.

Measure:

- Incremental battery consumption.
- Device temperature.
- Memory consumption.
- CPU, GPU and Neural Engine utilisation where measurable.

Avoid unnecessarily running large local models continuously.

## NFR-005 — Background operation

Validate the complete experience with:

- The phone locked.
- The application in the background.
- Bluetooth earphones connected.
- Music playing.
- Poor network connectivity.
- Incoming calls and audio interruptions.

Do not claim seamless background operation until verified on a physical device.

## NFR-006 — Maintainability

Keep the application modular and testable.

Prefer understandable, conventional engineering over premature complexity.

Do not introduce microservices, Kubernetes, vector databases or multi-agent systems unless a demonstrated requirement justifies them.

---

# 13. Mandatory acceptance scenarios

Implement automated tests for deterministic workout state and structured tool execution, alongside manual real-device tests for audio behaviour.

| Scenario | Expected result |
|---|---|
| "Back day, starting with pulldowns" | Workout starts, exercise selected, history retrieved |
| "70 for twelve" | Correct exercise, weight and reps recorded |
| "Same weight, ten" | Previous weight reused |
| "Actually, nine" | Previous set corrected |
| "Eight, last two partials" | Six full reps and two partials recorded |
| "Drop to 40 and do another eight" | Correct drop-set relationship maintained |
| "Left ten, right twelve" | Both sides recorded correctly |
| "Twenty per side" | Weight convention preserved |
| "Give me another thirty seconds" | Rest timer extended |
| User interrupts assistant speech | Assistant yields and processes new instruction |
| Unrelated gym conversation | No unwanted workout record created |
| Assistant is silent during a set | No unnecessary coaching interruption |
| Screen locked during rest | Timer remains accurate |
| Connectivity lost after recording a set | Previously saved set remains available |
| Duplicate tool request received | No duplicate set created |
| "Switch to cable rows" | Active exercise changes and relevant history appears |
| "What did I do last time?" | Accurate historical data retrieved |
| Workout edited in text chat | Voice context and dashboard reflect the correction |
| App restarted mid-workout | Recoverable session remains available |
| "Finish workout" | Session saved and appropriate monitoring stopped |
| No heart rate sensor connected | Core workout functionality still works |
| Budget limit reached | Clear explanation and functional fallback |

The most important end-to-end acceptance test:

**Complete an entire spontaneous gym workout without unlocking the phone, manually selecting an exercise, or manually recording a set, while achieving accurate workout history and a pleasant conversational experience.**

---

# 14. Implementation priorities

## Phase 1 — Validate the voice experience

- Inspect the existing repository.
- Preserve the working heart rate implementation.
- Build a minimal active workout state engine.
- Implement exercise selection, set logging, corrections and rest timers.
- Integrate an existing realtime voice solution.
- Test with actual earphones, music and a locked iPhone.
- Measure latency, accuracy and actual inference cost.

The primary deliverable is one genuinely usable voice-controlled workout.

## Phase 2 — Reliable daily companion

- Persistent workout database.
- Exercise history retrieval.
- Flexible exercise methods.
- Session recovery.
- Robust contextual shorthand.
- Proactive rest reminders.
- Natural interruptions.
- Expanded Live Activity.
- Manual fallback.

## Phase 3 — Cost and quality optimisation

- Experiment with local speech recognition and Phonon.
- Evaluate Apple on-device intelligence.
- Compare against alternative realtime models.
- Introduce cost-aware routing where justified.
- Improve offline operation.
- Optimise battery consumption.

## Phase 4 — Long-term intelligence

- Personal memory.
- Chat interface.
- Training analytics.
- Historical coaching discussions.
- Goal awareness.
- Preference learning.
- Personalised recommendations.

## Phase 5 — Useful optional integrations

Only implement integrations that solve a real problem discovered through daily use.

Potential examples include Apple Health, workout exports, ChatGPT MCP integration and additional sensors.

---

# 15. Explicitly out of scope

Do not spend development time on:

- Authentication and multi-user account systems.
- Subscriptions.
- Payments.
- Social features.
- Public leaderboards.
- Commercial onboarding.
- Personal trainer client management.
- Mandatory exercise templates.
- A comprehensive manually curated exercise catalogue.
- Hevy or Strava integration by default.
- Custom wearable hardware.
- Elaborate cloud infrastructure.
- An AI music DJ.
- Features intended solely to make the application marketable.

---

# 16. Instructions for the coding agent

Treat this document as the product specification, not as an instruction to blindly implement every named technology.

Before substantial implementation:

1. Audit the existing repository.
2. Identify what already works.
3. Verify current provider capabilities and pricing.
4. Identify iOS-specific risks.
5. Propose the simplest architecture that satisfies the requirements.
6. Define and execute a small set of meaningful voice experiments.
7. Implement an end-to-end vertical slice.

Prioritise hands-on usability over theoretical architecture.

Make decisions using evidence from real-device tests. Document uncertain assumptions and rejected alternatives.

If a simple inexpensive existing solution already delivers the required premium experience, use it rather than introducing unnecessary custom infrastructure.

If existing solutions fall short, we are willing to invest additional development time in a high-quality local-first implementation.

The final success criterion is not the number of features or technologies used.

**It is whether I genuinely prefer using this assistant every time I go to the gym.**