import Accelerate
import AVFoundation
import Observation
import Speech
import UIKit

/// The audio tap runs on an audio thread. A single tap stays installed across
/// speech tasks, and stops appending *before* an old task receives endAudio().
private final class SpeechInput: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var stream: StreamingRecognition?
    private var fluidSession: FluidAudioSpeechSession?
    private var openAITranscribeSession: OpenAITranscribeSession?
    private var useSileroVAD = false
    private var tail = SpeechTail()

    var needsMoreAudio: Bool {
        lock.withLock {
            let now = CFAbsoluteTimeGetCurrent()
            if useSileroVAD, let fluidSession {
                if fluidSession.isSpeechActive {
                    tail.sampleVAD(isSpeech: true, at: now)
                    return true
                }
                if let lastVAD = fluidSession.lastSpeechActivityTime {
                    tail.sampleVAD(isSpeech: true, at: lastVAD)
                    return tail.needsMoreAudio(at: now)
                }
            }
            if let openAITranscribeSession {
                if openAITranscribeSession.isSpeechActive {
                    tail.sampleVAD(isSpeech: true, at: now)
                    return true
                }
                if let lastVAD = openAITranscribeSession.lastSpeechActivityTime {
                    tail.sampleVAD(isSpeech: true, at: lastVAD)
                    return tail.needsMoreAudio(at: now)
                }
            }
            return tail.needsMoreAudio(at: now)
        }
    }

    var lastAudioRise: Date? {
        lock.withLock {
            if useSileroVAD, let lastVAD = fluidSession?.lastSpeechActivityTime, lastVAD.isFinite {
                return Date(timeIntervalSinceReferenceDate: lastVAD)
            }
            return tail.lastRise.isFinite ? Date(timeIntervalSinceReferenceDate: tail.lastRise) : nil
        }
    }

    func attach(_ request: SFSpeechAudioBufferRecognitionRequest?,
                stream: StreamingRecognition? = nil,
                fluidSession: FluidAudioSpeechSession? = nil,
                openAITranscribeSession: OpenAITranscribeSession? = nil,
                useSileroVAD: Bool = false) {
        lock.withLock {
            self.request = request
            self.stream = stream
            self.fluidSession = fluidSession
            self.openAITranscribeSession = openAITranscribeSession
            self.useSileroVAD = useSileroVAD
        }
    }

    func install(on input: AVAudioInputNode) {
        lock.withLock { tail = SpeechTail() }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            var level: Float = 0
            if buffer.frameLength > 0, let channel = buffer.floatChannelData?.pointee {
                vDSP_rmsqv(channel, vDSP_Stride(buffer.stride), &level, vDSP_Length(buffer.frameLength))
            }
            self.lock.withLock {
                self.tail.sample(rms: level, at: CFAbsoluteTimeGetCurrent())
                self.request?.append(buffer)
                self.stream?.append(buffer)
            }
        }
    }
}

/// The coordinator owns workout state. This object owns the explicitly enabled
/// audio session, only delivering addressed, finalized transcriptions.
@Observable @MainActor
final class WorkoutVoice: NSObject {
    var onCommand: ((String, UUID) async -> String?)?
    var onSpeechStartLatency: ((UUID, Int) -> Void)?
    var onStatusChange: (() -> Void)?
    var preferPhoneMic = false
    var tapToSpeak = true
    var ttsEngine: String = "phonon"
    var phononVoice: String = PhononVoiceSynthesizer.defaultVoicePreference {
        didSet {
            guard oldValue != phononVoice else { return }
            Task { await phononSynth.setVoice(phononVoice) }
        }
    }
    var sttEngine: String = "fluidAudio"
    var useSileroVAD: Bool = true
    var earconsEnabled: Bool = true
    var quietMode: Bool = false
    var speechRate: Double = 1.08 {
        didSet {
            let clamped = Float(max(0.85, min(1.45, speechRate)))
            phononSynth.playbackRate = clamped
            appleSynth.playbackRate = clamped
        }
    }
    var openAITranscribeModel: String = "gpt-4o-transcribe"
    var openAITranscribeAPIKey: (() -> String?)?
    var canUseOpenAITranscribe: (() -> Bool)?
    var onAudioTranscribed: ((String, Double) -> Void)?

    let phononSynth = PhononVoiceSynthesizer()
    let appleSynth = AppleVoiceSynthesizer()
    let fluidStore = FluidAudioModelStore.shared

    var activeTTSLabel: String {
        if ttsEngine != "apple", phononSynth.isModelReady {
            return "Phonon · \(phononSynth.selectedVoiceName.capitalized)"
        }
        return "Apple Speech"
    }

    private var activeSynth: VoiceSynthesizing {
        ttsEngine != "apple" && phononSynth.isModelReady ? phononSynth : appleSynth
    }

    private(set) var preparationStatus = ""
    private(set) var isPreparing = false
    static var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en-") && $0.voiceTraits.isEmpty && $0.identifier.hasPrefix("com.apple.") }
            .sorted {
                if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
                if ($0.language == "en-GB") != ($1.language == "en-GB") { return $0.language == "en-GB" }
                return $0.name < $1.name
            }
    }

    func preview() {
        guard !interrupted else { return }
        if !isEnabled {
            try? audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? audio.setActive(true)
        }
        play("Seventy kilos for twelve. Ninety seconds of rest.", isPreview: true)
    }

    func preparePhonon(forceReload: Bool = false) async {
        await phononSynth.setVoice(phononVoice)
        await phononSynth.prepareModels(forceReload: forceReload)
    }

    func prepareFluidAudio() async {
        await fluidStore.prepareModels()
    }

    @available(iOS 26, *)
    func prepareEnglish() async {
        guard !isEnabled, !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        preparationStatus = "Checking English speech assets…"
        do {
            try await StreamingSpeech.installEnglish()
            preparationStatus = "Offline English is ready."
        } catch {
            preparationStatus = "Couldn’t prepare English. Check Wi-Fi and storage. Voice will try local dictation."
        }
    }
    var voiceID = "" {
        didSet {
            guard oldValue != voiceID else { return }
            Task { await appleSynth.setVoice(voiceID) }
        }
    }
    var requireWakePhrase = false {
        didSet { if isEnabled && turnID != nil { updateStatus() } }
    }
    var isWorkoutActive = false {
        didSet { if isWorkoutActive != oldValue { updateIdleLimit() } }
    }

    private(set) var isEnabled = false
    private(set) var isSpeaking = false
    private(set) var isProcessingTurn = false
    private(set) var status = "Voice off" {
        didSet { if status != oldValue { onStatusChange?() } }
    }
    private(set) var transcript = ""
    private(set) var currentRoute = ""
    /// Software interval, excluding recognition, Bluetooth and acoustic delay.
    private(set) var lastFinalToSpeechMS: Int?
    private(set) var lastSTTLatencyMS: Int?
    private var timings = VoiceTimings()
    private var levelTimings = VoiceTimings()
    private var stopTimings = VoiceTimings()
    private var monitoringStarted: Date?
    private var monitoringEnded: Date?
    private var batteryWasEnabled = false
    private var initialBattery: Float = -1
    private var finalBattery: Float?
    private var thermalAtStart = ""
    private var thermalAtEnd: String?
    private var provider = ""
    private var lastRoute = ""
    private var acceptedTurns = 0
    private var retries = 0
    private var pendingStop: (id: ObjectIdentifier, start: Date)?

    var diagnostics: [String] {
        guard let start = monitoringStarted else { return ["No voice session yet."] }
        let duration = max(0, Int((monitoringEnded ?? Date()).timeIntervalSince(start)))
        var lines = [
            "STT: \(provider) · TTS: \(activeTTSLabel) · \(duration / 60)m \(duration % 60)s",
            lastRoute,
            "\(acceptedTurns) directed turns · \(retries) recognition retries",
            "Thermal state \(thermalAtStart) → \(thermalAtEnd ?? thermalState)"
        ]
        if let ttfa = activeSynth.lastTTFAMilliseconds {
            lines.append("Last TTS first audio · \(ttfa) ms")
        }
        let battery = finalBattery ?? UIDevice.current.batteryLevel
        if initialBattery >= 0 && battery >= 0 {
            lines.append("Battery \(Int((initialBattery * 100).rounded()))% → \(Int((battery * 100).rounded()))%")
        }
        if let value = levelTimings.summary { lines.append("Last level rise to speech start · " + value) }
        if let value = timings.summary { lines.append("Final transcript to speech start · " + value) }
        if let value = stopTimings.summary { lines.append("Stop request to cancellation · " + value) }
        return lines.filter { !$0.isEmpty }
    }

    private var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    private func startMetrics() {
        timings = VoiceTimings()
        levelTimings = VoiceTimings()
        stopTimings = VoiceTimings()
        pendingStop = nil
        lastFinalToSpeechMS = nil
        acceptedTurns = 0
        retries = 0
        provider = "On device"
        lastRoute = ""
        monitoringStarted = Date()
        monitoringEnded = nil
        initialBattery = -1
        finalBattery = nil
        thermalAtStart = thermalState
        thermalAtEnd = nil
        batteryWasEnabled = UIDevice.current.isBatteryMonitoringEnabled
        UIDevice.current.isBatteryMonitoringEnabled = true
        initialBattery = UIDevice.current.batteryLevel
    }

    private func finishMetrics() {
        guard monitoringStarted != nil, monitoringEnded == nil else { return }
        monitoringEnded = Date()
        thermalAtEnd = thermalState
        finalBattery = UIDevice.current.batteryLevel
        if !batteryWasEnabled { UIDevice.current.isBatteryMonitoringEnabled = false }
    }

    private let audio = AVAudioSession.sharedInstance()
    private let input = SpeechInput()
    private var engine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    private var recognizer: SFSpeechRecognizer?
    private var streamLocale: Locale?
    private var stream: StreamingRecognition?
    private var fluidSession: FluidAudioSpeechSession?
    private var openAITranscribeSession: OpenAITranscribeSession?
    private var activeSpeechToken = UUID()
    private var activeSpeechSynth: VoiceSynthesizing?
    private var setup: Task<Void, Never>?
    private var setupTimeout: Task<Void, Never>?
    private var transcriptParts = VoiceTranscript()
    private var turnAddressTime: Date?
    private var finalizing = false
    private var speechWasPrivate = false
    private var initialCapture = false
    private static let vocabulary = ["Atoll", "Hey Atoll", "pulldowns", "reps", "kilos", "dumbbells", "RIR", "RPE"]
    private var observers: [NSObjectProtocol] = []
    private var activationID = UUID()
    private var interrupted = false
    private var gate = VoiceTurnGate()
    private var windowTimeout: Task<Void, Never>?
    private var idleTimeout: Task<Void, Never>?
    private var tapNoSpeechTimeout: Task<Void, Never>?
    private var oneShotPlayback = false
    private var restart: Task<Void, Never>?

    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var turnID: UUID?
    private var turnBegan = Date.distantPast
    private var overlapsSpeech = false
    private var lastSpeechEnd = Date.distantPast
    private var lastWords = ""
    private var rapidFailures = 0
    private var endpoint: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var reply: Task<Void, Never>?
    private var replyStart: Date?
    private var lastAudio: Date?
    private var spokenText = ""
    private var allowFollowUp = false
    private var isPreviewPlaying = false

    override init() {
        super.init()
        fluidStore.refreshAvailability()
        if phononSynth.isDownloadedOnDisk {
            Task { await phononSynth.prepareModels() }
        }
    }

    func start() async {
        guard !isEnabled else { return }
        silence()
        tapNoSpeechTimeout?.cancel()
        tapNoSpeechTimeout = nil
        isProcessingTurn = false
        oneShotPlayback = false
        lastSTTLatencyMS = nil
        isEnabled = true
        status = "Checking permissions…"
        let id = UUID()
        activationID = id
        if ttsEngine != "apple", phononSynth.isDownloadedOnDisk, !phononSynth.isModelReady {
            Task { await phononSynth.prepareModels() }
        }
        fluidStore.refreshAvailability()
        let openAIReady = sttEngine == "openaiTranscribe" && (canUseOpenAITranscribe?() == true)
        let fluidReady = sttEngine == "fluidAudio" && fluidStore.isModelsReady
        if #available(iOS 26, *), !openAIReady, !fluidReady {
            let locale = await StreamingSpeech.installedEnglish()
            guard activationID == id else { return }
            streamLocale = locale
        }
        // Apple's newer transcriber, OpenAI Transcribe, and FluidAudio don't need legacy speech
        // authorization. Only request it when using the legacy recognizer.
        var authorization = SFSpeechRecognizer.authorizationStatus()
        if !openAIReady && !fluidReady && streamLocale == nil && authorization == .notDetermined {
            authorization = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable in continuation.resume(returning: $0) }
            }
            guard activationID == id else { return }
        }
        if authorization == .authorized {
            recognizer = ["en-GB", "en-US"].lazy.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }
                .first { $0.supportsOnDeviceRecognition && $0.isAvailable }
        } else if !openAIReady && !fluidReady && streamLocale == nil {
            return fail("Enable Speech Recognition in Settings")
        }
        guard openAIReady || fluidReady || recognizer != nil || streamLocale != nil else {
            if #available(iOS 26, *) {
                return fail("On-device English unavailable. Try Prepare offline English in Atoll settings or type instead.")
            }
            return fail("On-device English unavailable. Enable English dictation or type instead.")
        }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard activationID == id else { return }
        guard allowed else { return fail("Enable Microphone in Settings") }
        await appleSynth.setVoice(voiceID)
        startMetrics()
        observeAudioSession()
        initialCapture = true
        speechWasPrivate = false
        updateIdleLimit()
        beginCapture()
    }

    func stop(finalMessage: String? = nil) {
        let shouldSpeak = isEnabled && !interrupted
        isEnabled = false
        isProcessingTurn = false
        oneShotPlayback = false
        lastSTTLatencyMS = nil
        activationID = UUID()
        interrupted = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        idleTimeout?.cancel()
        windowTimeout?.cancel()
        tapNoSpeechTimeout?.cancel()
        tapNoSpeechTimeout = nil
        endCapture()
        finishMetrics()
        recognizer = nil
        streamLocale = nil
        gate = VoiceTurnGate()
        transcript = ""
        status = "Voice off"
        if shouldSpeak, let finalMessage, !speechWasPrivate || hasHeadphones { play(finalMessage) }
    }

    func finishTapToSpeak() {
        guard tapToSpeak, isEnabled, !isSpeaking, !isProcessingTurn else { return }
        tapNoSpeechTimeout?.cancel()
        tapNoSpeechTimeout = nil
        if let openAI = openAITranscribeSession {
            status = "Finishing…"
            openAI.flushCurrentUtterance()
        } else if let id = turnID, !lastWords.isEmpty {
            if let stream {
                status = "Finishing…"
                Task { try? await stream.finalize() }
            } else {
                finishInput(id)
            }
        } else {
            stop()
        }
    }

    func speak(_ text: String) {
        if tapToSpeak && isWorkoutActive && !isEnabled && !interrupted && !isSpeaking && reply == nil {
            try? audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? audio.setActive(true)
            oneShotPlayback = true
            play(text)
            return
        }
        // A proactive timer cue must not talk over a user turn or a reply.
        guard isEnabled, !interrupted, turnID != nil, !isSpeaking, reply == nil,
              lastWords.isEmpty, !input.needsMoreAudio else { return }
        play(text)
    }

    private func fail(_ message: String) {
        stop()
        status = message
    }

    private func updateIdleLimit() {
        idleTimeout?.cancel()
        guard isEnabled && !isWorkoutActive else { return }
        idleTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, !self.isWorkoutActive else { return }
            self.stop()
        }
    }

    private var isForegroundListening: Bool {
        UIApplication.shared.applicationState == .active && !requireWakePhrase
    }

    private func openWindow() {
        gate.open(at: Date(), duration: 25)
        updateStatus()
        windowTimeout?.cancel()
        windowTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.engine != nil else { return }
            self.updateStatus()
        }
    }

    private func updateStatus() {
        if isProcessingTurn {
            status = "Thinking…"
        } else if tapToSpeak {
            status = "Listening…"
        } else if isForegroundListening || (!requireWakePhrase && gate.openUntil > Date()) {
            if openAITranscribeSession != nil {
                status = "Listening · OpenAI"
            } else if fluidSession != nil {
                status = "Listening · Parakeet"
            } else {
                status = "Listening on device"
            }
        } else {
            status = "Say “Hey Atoll”"
        }
    }

    // MARK: - Capture and route changes

    private func beginCapture() {
        guard isEnabled && !interrupted && engine == nil else { return }
        do {
            status = "Starting microphone…"
            // Always include .defaultToSpeaker so audio never drops to the tiny
            // call earpiece when headphones aren't connected. Omit HFP only when
            // preferPhoneMic is enabled to preserve stereo A2DP music output.
            var options: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
            if !preferPhoneMic {
                #if compiler(>=6.2)
                options.insert(.allowBluetoothHFP)
                #else
                options.insert(.allowBluetooth)
                #endif
            }
            try audio.setCategory(.playAndRecord, mode: .default, options: options)
            try audio.setActive(true)
            if preferPhoneMic, let phoneMic = audio.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? audio.setPreferredInput(phoneMic)
            } else {
                try? audio.setPreferredInput(nil)
            }
            guard !speechWasPrivate || hasHeadphones else {
                return fail("Earphones disconnected. Tap to resume.")
            }
            speechWasPrivate = hasHeadphones
            let capture = AVAudioEngine()
            let source = capture.inputNode
            // Do NOT enable voice processing here — on iOS it forces Voice-Chat / Call Mode
            // (routing sound to the top call earpiece and degrading audio quality).
            let format = source.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                return fail("No microphone available. Use text or try again.")
            }
            input.install(on: source)
            engine = capture
            capture.prepare()
            try capture.start()
            currentRoute = routeLabel
            lastRoute = currentRoute
            rapidFailures = 0
            let engineID = ObjectIdentifier(capture)
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: capture, queue: nil
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let capture = self.engine,
                          ObjectIdentifier(capture) == engineID, !capture.isRunning else { return }
                    self.restartCapture()
                }
            }
            beginRecognition()
        } catch {
            fail("Audio unavailable. Check your earphones and try again.")
        }
    }

    private func stopCaptureForReply() {
        restart?.cancel()
        setup?.cancel()
        setupTimeout?.cancel()
        tapNoSpeechTimeout?.cancel()
        tapNoSpeechTimeout = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        input.attach(nil)
        stream?.cancel()
        stream = nil
        fluidSession = nil
        openAITranscribeSession = nil
        clearTurn()
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        currentRoute = ""
    }

    private func endCapture() {
        restart?.cancel()
        setup?.cancel()
        setupTimeout?.cancel()
        cancelReply()
        silence()
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        input.attach(nil)
        stream?.cancel()
        stream = nil
        fluidSession = nil
        openAITranscribeSession = nil
        clearTurn()
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        currentRoute = ""
        if monitoringStarted != nil && monitoringEnded == nil {
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private let playbackGuardLock = NSLock()
    private nonisolated(unsafe) var speakerPlaying = false
    private nonisolated(unsafe) var speakerEndedAt: TimeInterval = -.infinity

    private nonisolated func shouldSuppressSpeakerCapture() -> Bool {
        playbackGuardLock.withLock {
            speakerPlaying || (CFAbsoluteTimeGetCurrent() - speakerEndedAt < 0.75)
        }
    }

    private func updateSpeakerGuard(playing: Bool, endedAt: TimeInterval? = nil) {
        playbackGuardLock.withLock {
            speakerPlaying = playing
            if let endedAt { speakerEndedAt = endedAt }
        }
    }

    func interrupt() {
        cancelReply()
        silence(interruptedByUser: true)
        if tapToSpeak {
            stop()
        } else if isEnabled && engine != nil {
            openWindow()
        }
    }

    private var hasHeadphones: Bool {
        audio.currentRoute.outputs.contains {
            [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio].contains($0.portType)
        }
    }

    private var routeLabel: String {
        let source = audio.currentRoute.inputs.map(\.portName).joined(separator: ", ")
        let output = audio.currentRoute.outputs.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", ")
        return "\(source) → \(output)"
    }

    private func restartCapture() {
        guard isEnabled, !interrupted else { return }
        endCapture()
        gate = VoiceTurnGate()
        status = "Changing audio route…"
        restart = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.beginCapture() }
        }
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: audio, queue: .main) { [weak self] note in
            let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                if kind == AVAudioSession.InterruptionType.began.rawValue {
                    self.interrupted = true
                    self.gate = VoiceTurnGate()
                    self.endCapture()
                    self.status = "Audio interrupted"
                } else if self.interrupted {
                    self.interrupted = false
                    if AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume) {
                        self.beginCapture()
                    } else {
                        self.fail("Voice paused. Tap to resume.")
                    }
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: audio, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  [.oldDeviceUnavailable, .newDeviceAvailable, .override, .routeConfigurationChange,
                   .noSuitableRouteForCategory].contains(reason) else { return }
            MainActor.assumeIsolated {
                guard let self, self.isEnabled, !self.interrupted else { return }
                if reason == .oldDeviceUnavailable && self.speechWasPrivate && !self.hasHeadphones {
                    // Don't accidentally speak a private reply through the phone speaker.
                    self.fail("Earphones disconnected. Tap to resume.")
                } else if reason == .noSuitableRouteForCategory {
                    self.fail("No audio route. Tap to resume.")
                } else if reason == .newDeviceAvailable || (self.engine != nil && self.routeLabel != self.currentRoute) {
                    self.restartCapture()
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fail("Audio reset. Tap to resume.") }
        })
    }

    // MARK: - Recognition

    private func beginRecognition() {
        if sttEngine == "openaiTranscribe", canUseOpenAITranscribe?() == true, let keyProvider = openAITranscribeAPIKey {
            let session = OpenAITranscribeSession(
                modelStore: fluidStore,
                model: openAITranscribeModel,
                apiKeyProvider: keyProvider,
                onSpeechStart: { [weak self] in
                    guard let self else { return }
                    self.tapNoSpeechTimeout?.cancel()
                    self.tapNoSpeechTimeout = nil
                    if self.isSpeaking && self.hasHeadphones {
                        self.interrupt()
                    }
                },
                onBilledAudio: { [weak self] model, duration in
                    self?.onAudioTranscribed?(model, duration)
                },
                onTranscriptionLatency: { [weak self] ms in
                    self?.lastSTTLatencyMS = ms
                },
                onEmptyFlush: { [weak self] in
                    guard let self, self.tapToSpeak, self.isEnabled, !self.isProcessingTurn, !self.isSpeaking else { return }
                    self.stop()
                },
                shouldSuppressCapture: { [weak self] in
                    self?.shouldSuppressSpeakerCapture() ?? false
                }
            )
            openAITranscribeSession = session
            fluidSession = nil
            stream = session
            status = "Starting OpenAI Transcribe…"
            setup = Task { [weak self, weak session] in
                guard let session else { return }
                do {
                    try await session.start { [weak self, weak session] words, final, confidence in
                        guard let self, let session, self.stream === session, let id = self.turnID else { return }
                        self.receive(words, final: final, confidence: confidence, id: id)
                    } failed: { [weak self, weak session] in
                        guard let self, let session, self.stream === session else { return }
                        self.fallbackFromOpenAI()
                    }
                } catch {
                    guard let self, self.stream === session, !Task.isCancelled else { return }
                    return self.fallbackFromOpenAI()
                }
                guard let self, self.stream === session, !Task.isCancelled else { return }
                self.setupTimeout?.cancel()
                self.input.attach(nil, stream: session, openAITranscribeSession: session, useSileroVAD: true)
                self.readyToListen()
            }
            setupTimeout = Task { [weak self, weak session] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, let session, self.stream === session else { return }
                self.fallbackFromOpenAI()
            }
            return
        }
        if sttEngine == "fluidAudio", fluidStore.isModelsReady {
            let session = FluidAudioSpeechSession(
                modelStore: fluidStore,
                useSileroVAD: useSileroVAD,
                onSpeechActivity: { [weak self] isSpeech, _ in
                    guard isSpeech else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.isSpeaking, self.hasHeadphones else { return }
                        self.cancelReply()
                        self.silence(interruptedByUser: true)
                    }
                }
            )
            fluidSession = session
            openAITranscribeSession = nil
            stream = session
            status = "Preparing Parakeet…"
            setup = Task { [weak self, weak session] in
                guard let session else { return }
                do {
                    try await session.start { [weak self, weak session] words, final, confidence in
                        guard let self, let session, self.stream === session, let id = self.turnID else { return }
                        self.receive(words, final: final, confidence: confidence, id: id)
                    } failed: { [weak self, weak session] in
                        guard let self, let session, self.stream === session else { return }
                        self.fallbackFromFluidAudio()
                    }
                } catch {
                    guard let self, self.stream === session, !Task.isCancelled else { return }
                    return self.fallbackFromFluidAudio()
                }
                guard let self, self.stream === session, !Task.isCancelled else { return }
                self.setupTimeout?.cancel()
                self.input.attach(nil, stream: session, fluidSession: session, useSileroVAD: self.useSileroVAD)
                self.readyToListen()
            }
            setupTimeout = Task { [weak self, weak session] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, let session, self.stream === session else { return }
                self.fallbackFromFluidAudio()
            }
            return
        }
        beginAppleRecognition()
    }

    private func fallbackFromOpenAI() {
        setup?.cancel()
        setupTimeout?.cancel()
        input.attach(nil)
        stream?.cancel()
        stream = nil
        openAITranscribeSession = nil
        retries += 1
        clearTurn()
        beginAppleRecognition()
    }

    private func fallbackFromFluidAudio() {
        setup?.cancel()
        setupTimeout?.cancel()
        input.attach(nil)
        stream?.cancel()
        stream = nil
        fluidSession = nil
        openAITranscribeSession = nil
        retries += 1
        clearTurn()
        beginAppleRecognition()
    }

    private func beginAppleRecognition() {
        guard #available(iOS 26, *), let locale = streamLocale else {
            return readyToListen()
        }
        let session = StreamingSpeech(locale: locale)
        fluidSession = nil
        stream = session
        status = "Preparing on-device speech…"
        setup = Task { [weak self, weak session] in
            guard let session else { return }
            do {
                try await session.start(context: Self.vocabulary) { [weak self, weak session] words, final, confidence in
                    guard let self, let session, self.stream === session, let id = self.turnID else { return }
                    self.receive(words, final: final, confidence: confidence, id: id)
                } failed: { [weak self, weak session] in
                    guard let self, let session, self.stream === session else { return }
                    self.fallbackToDictation()
                }
            } catch {
                guard let self, self.stream === session, !Task.isCancelled else { return }
                return self.fallbackToDictation()
            }
            guard let self, self.stream === session, !Task.isCancelled else { return }
            self.setupTimeout?.cancel()
            self.input.attach(nil, stream: session)
            self.readyToListen()
        }
        setupTimeout = Task { [weak self, weak session] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, let session, self.stream === session else { return }
            self.fallbackToDictation()
        }
    }

    private func fallbackToDictation() {
        setup?.cancel()
        setupTimeout?.cancel()
        input.attach(nil)
        stream?.cancel()
        stream = nil
        fluidSession = nil
        streamLocale = nil
        retries += 1
        clearTurn()
        readyToListen()
    }

    private func readyToListen() {
        if initialCapture {
            initialCapture = false
            openWindow()
            if tapToSpeak {
                WorkoutFeedbackCue.wake(enabled: earconsEnabled && !quietMode)
                tapNoSpeechTimeout?.cancel()
                tapNoSpeechTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let self,
                          self.isEnabled, self.tapToSpeak, !self.isProcessingTurn,
                          !self.isSpeaking, self.lastWords.isEmpty, !self.input.needsMoreAudio else { return }
                    self.stop()
                }
            }
        }
        beginTurn()
    }

    private func beginTurn() {
        guard let engine, engine.isRunning else {
            return fail("Microphone stopped. Tap to resume.")
        }
        let id = UUID()
        turnID = id
        turnBegan = Date()
        updateStatus()
        if let openAI = openAITranscribeSession {
            provider = "OpenAI Transcribe (\(openAITranscribeModel)) · " + (openAI.isUsingSileroVAD ? "Silero VAD" : "Energy gate")
            return
        }
        if fluidSession != nil {
            provider = useSileroVAD ? "Parakeet EOU + Silero VAD" : "Parakeet EOU"
            return
        }
        if let streamLocale, stream != nil {
            provider = "SpeechAnalyzer · " + streamLocale.identifier
            return
        }
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            return fail("Local speech unavailable. Use text or manual controls.")
        }
        provider = "On-device dictation · " + recognizer.locale.identifier
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = Self.vocabulary
        recognitionRequest = request
        recognitionTask = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let words = result?.bestTranscription.formattedString ?? ""
            let rawScores = result?.bestTranscription.segments.map(\.confidence).filter { $0 > 0 } ?? []
            let confidence: Float = rawScores.isEmpty ? 0.85 : rawScores.reduce(0, +) / Float(rawScores.count)
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.turnID == id else { return }
                if failed && !final { self.retryTurn() }
                else { self.receive(words, final: final, confidence: confidence, id: id) }
            }
        }
        input.attach(request)
        // Rotate before the recognizer's one-minute limit. If a turn is still
        // in progress at 50s, allow a further five seconds for a real endpoint.
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(50))
            guard !Task.isCancelled, let self, self.turnID == id else { return }
            if !self.lastWords.isEmpty || self.input.needsMoreAudio {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, self.turnID == id else { return }
                if !self.lastWords.isEmpty {
                    return self.finishInput(id)
                }
            }
            self.clearTurn()
            self.beginTurn()
        }
    }

    private func clearTurn() {
        turnID = nil
        if stream == nil { input.attach(nil) }
        endpoint?.cancel()
        watchdog?.cancel()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        lastWords = ""
        turnAddressTime = nil
        transcriptParts = VoiceTranscript()
        finalizing = false
        overlapsSpeech = false
        transcript = ""
    }

    private func retryTurn() {
        retries += 1
        clearTurn()
        rapidFailures = Date().timeIntervalSince(turnBegan) < 2 ? rapidFailures + 1 : 0
        guard rapidFailures < 3 else { return fail("Speech paused. Tap to retry or use text.") }
        let delay: Duration = rapidFailures == 0 ? .milliseconds(100) : .milliseconds(700)
        restart = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { self?.beginTurn() }
        }
    }

    private func finishInput(_ id: UUID) {
        guard turnID == id, let request = recognitionRequest else { return }
        input.attach(nil)
        recognitionRequest = nil
        request.endAudio()
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.turnID == id else { return }
            // A missing final must never promote a partial into a command.
            self.retryTurn()
        }
    }

    private func receive(_ segment: String, final: Bool, confidence: Float, id: UUID) {
        let now = Date()
        let fromStream = stream != nil
        if !fromStream, !final, recognitionRequest == nil { return }
        let finishing = finalizing && final
        if fromStream {
            if final {
                finalizing = false
                watchdog?.cancel()
            }
            transcriptParts.receive(segment, final: final, confidence: confidence)
        }
        let words = fromStream ? transcriptParts.words : segment
        if !words.isEmpty {
            if turnAddressTime == nil { turnAddressTime = now }
            if isForegroundListening { gate.open(at: now, duration: 25) }
            if isSpeaking || now.timeIntervalSince(lastSpeechEnd) < 0.35 {
                overlapsSpeech = true
            } else if overlapsSpeech && !isSpeaking && now.timeIntervalSince(lastSpeechEnd) >= 0.4 {
                overlapsSpeech = false
            }
        }

        // Only a legacy final represents a whole turn. OpenAI Transcribe and Parakeet EOU finals also
        // represent an end-of-utterance turn unless the phrase looks incomplete.
        if final && (!fromStream || openAITranscribeSession != nil || (fluidSession != nil && !VoiceTurnGate.needsContinuation(words))) {
            return complete(words, confidence: confidence, id: id)
        }
        if gate.evaluate(words, final: false, confidence: confidence, overlapsSpeech: overlapsSpeech,
                         requireWakePhrase: requireWakePhrase, at: turnAddressTime ?? now,
                         spokenText: spokenText, hasHeadphones: hasHeadphones) == .interrupt {
            cancelReply()
            silence(interruptedByUser: true)
        }
        guard final || words != lastWords || transcriptParts.overflow else { return }
        lastWords = words
        if !overlapsSpeech && (isForegroundListening || (!requireWakePhrase && gate.openUntil > now)) {
            transcript = words
        }
        endpoint?.cancel()
        let delay: Duration = finishing && !VoiceTurnGate.needsContinuation(words)
            ? .milliseconds(75) : VoiceTurnGate.endpointDelay(words)
        endpoint = Task { [weak self] in
            try? await Task.sleep(for: delay)
            while !Task.isCancelled && self?.input.needsMoreAudio == true {
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled, let self, self.turnID == id else { return }
            guard let stream = self.stream else { return self.finishInput(id) }
            let parts = self.transcriptParts
            if parts.overflow || parts.isEmpty {
                self.clearTurn()
                self.beginTurn()
            } else if parts.ready {
                self.complete(parts.words, confidence: parts.confidence, id: id)
            } else if !self.finalizing {
                self.finalizing = true
                let isFluid = self.fluidSession != nil
                self.watchdog = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, self.turnID == id, self.finalizing else { return }
                    // A missing final means this turn cannot be trusted.
                    self.fallbackToDictation()
                }
                do {
                    try await stream.finalize()
                    if isFluid, !Task.isCancelled, self.turnID == id, self.finalizing {
                        self.finalizing = false
                        self.watchdog?.cancel()
                        let fallbackWords = self.transcriptParts.words.isEmpty ? self.lastWords : self.transcriptParts.words
                        if !fallbackWords.isEmpty {
                            self.complete(fallbackWords, confidence: self.transcriptParts.confidence, id: id)
                        } else {
                            self.clearTurn()
                            self.beginTurn()
                        }
                    }
                } catch {
                    if !Task.isCancelled, self.stream === stream { self.fallbackToDictation() }
                }
            }
        }
    }

    private func complete(_ words: String, confidence: Float, id: UUID) {
        let now = Date()
        if !hasHeadphones, now.timeIntervalSince(lastSpeechEnd) < 6.0,
           VoiceTurnGate.isLikelyEcho(words, of: spokenText) {
            clearTurn()
            beginTurn()
            return
        }
        if tapToSpeak {
            gate.open(at: now, duration: 60)
        } else if isForegroundListening {
            gate.open(at: now, duration: 25)
        }
        let decision = gate.evaluate(words, final: true, confidence: confidence, overlapsSpeech: overlapsSpeech,
                                     requireWakePhrase: tapToSpeak ? false : requireWakePhrase, at: turnAddressTime ?? now,
                                     spokenText: spokenText, hasHeadphones: hasHeadphones)
        let lastLevel = input.lastAudioRise.flatMap { $0 >= turnBegan && now.timeIntervalSince($0) < 4 ? $0 : nil }
        clearTurn() // invalidate this UUID before processing or awaiting anything
        if decision == .pause { return stop() }
        rapidFailures = 0
        if !tapToSpeak {
            beginTurn()
        }
        guard isEnabled else { return }
        switch decision {
        case .wake, .repeatRequest:
            cancelReply()
            if tapToSpeak {
                stopCaptureForReply()
                oneShotPlayback = true
            } else {
                openWindow()
            }
            WorkoutFeedbackCue.wake(enabled: earconsEnabled && !quietMode)
            let prompt = requireWakePhrase && !tapToSpeak ? "Say the wake phrase and your command together." : "Could you repeat that?"
            play(decision == .wake && !tapToSpeak ? "Listening." : prompt, followUp: !tapToSpeak)
        case .command(let command):
            acceptedTurns += 1
            cancelReply()
            silence(interruptedByUser: true)
            tapNoSpeechTimeout?.cancel()
            tapNoSpeechTimeout = nil
            if tapToSpeak {
                stopCaptureForReply()
                isProcessingTurn = true
                status = "Thinking…"
            }
            reply = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                defer { if !Task.isCancelled { self.reply = nil } }
                guard let response = await self.onCommand?(command, id),
                      !Task.isCancelled, self.isEnabled, !response.isEmpty else {
                    if self.tapToSpeak { self.stop() }
                    return
                }
                if response.lowercased().hasPrefix("logged") {
                    WorkoutFeedbackCue.logged(enabled: self.earconsEnabled && !self.quietMode)
                }
                if self.tapToSpeak {
                    self.isProcessingTurn = false
                    self.oneShotPlayback = true
                    self.play(response, since: now, lastLevel: lastLevel, followUp: false, turnID: id)
                } else {
                    self.openWindow()
                    self.play(response, since: now, lastLevel: lastLevel, followUp: true, turnID: id)
                }
            }
        case .interrupt:
            cancelReply()
            silence(interruptedByUser: true)
            if tapToSpeak { stop() }
        case .pause, .ignore:
            if tapToSpeak { stop() }
        }
    }

    private func cancelReply() {
        reply?.cancel()
        reply = nil
    }

    // MARK: - Speech output

    private func play(_ text: String, since start: Date? = nil, lastLevel: Date? = nil, followUp: Bool = false, isPreview: Bool = false, turnID: UUID? = nil) {
        guard !text.isEmpty else { return }
        if isEnabled && speechWasPrivate && !hasHeadphones {
            return fail("Earphones disconnected. Tap to resume.")
        }
        silence()
        let token = UUID()
        activeSpeechToken = token
        let synth = activeSynth
        activeSpeechSynth = synth
        spokenText = text
        isSpeaking = true
        updateSpeakerGuard(playing: !hasHeadphones)
        allowFollowUp = followUp
        isPreviewPlaying = isPreview
        replyStart = start
        lastAudio = lastLevel
        let synthStart = Date()
        synth.speak(
            text,
            onStart: { [weak self] in
                guard let self, self.activeSpeechToken == token else { return }
                let now = Date()
                if let turnID {
                    let ttsMs = max(0, Int(now.timeIntervalSince(synthStart) * 1000))
                    self.onSpeechStartLatency?(turnID, ttsMs)
                }
                guard let replyStart = self.replyStart else { return }
                let value = Int(now.timeIntervalSince(replyStart) * 1000)
                self.lastFinalToSpeechMS = value
                self.timings.add(milliseconds: value)
                if let lastAudio = self.lastAudio {
                    self.levelTimings.add(milliseconds: Int(now.timeIntervalSince(lastAudio) * 1000))
                }
            },
            onFinish: { [weak self] in
                self?.ended(token)
            }
        )
    }

    private func silence(interruptedByUser: Bool = false) {
        let stopStart = Date()
        let wasSpeaking = isSpeaking
        if wasSpeaking {
            lastSpeechEnd = stopStart
            updateSpeakerGuard(playing: false, endedAt: CFAbsoluteTimeGetCurrent())
        } else {
            updateSpeakerGuard(playing: false)
        }
        activeSpeechToken = UUID()
        allowFollowUp = false
        isSpeaking = false
        let current = activeSpeechSynth
        activeSpeechSynth = nil
        if let current {
            if interruptedByUser && wasSpeaking {
                current.stop(onStopped: { [weak self] in
                    let ms = Int(Date().timeIntervalSince(stopStart) * 1000)
                    self?.stopTimings.add(milliseconds: ms)
                })
            } else {
                current.stop(onStopped: nil)
            }
        } else {
            phononSynth.stop(onStopped: nil)
            appleSynth.stop(onStopped: nil)
        }
    }

    private func ended(_ token: UUID) {
        guard token == activeSpeechToken else { return }
        activeSpeechSynth = nil
        isSpeaking = false
        lastSpeechEnd = Date()
        updateSpeakerGuard(playing: false, endedAt: CFAbsoluteTimeGetCurrent())
        let wasPreview = isPreviewPlaying
        isPreviewPlaying = false
        let shouldDeactivateAfterReply = oneShotPlayback
        oneShotPlayback = false
        if shouldDeactivateAfterReply {
            if tapToSpeak && isEnabled {
                stop()
            } else if !isEnabled {
                try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            }
        } else if wasPreview && !isEnabled {
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        }
        // Long coaching answers shouldn't use up the follow-up window. Rest
        // notifications, previews and finish acknowledgements never open it.
        if allowFollowUp, isEnabled, engine != nil { openWindow() }
        allowFollowUp = false
    }
}
