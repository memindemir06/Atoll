import AVFoundation
import CoreML
import FluidAudio
import Foundation
import Observation

/// Shared coordinator for checking, downloading, loading, and caching the
/// Silero VAD and Parakeet EOU Core ML models (Apple Neural Engine).
@Observable
@MainActor
final class FluidAudioModelStore {
    static let shared = FluidAudioModelStore()

    enum StoreError: Error, LocalizedError {
        case modelsNotCached

        var errorDescription: String? {
            switch self {
            case .modelsNotCached:
                return "Parakeet EOU and Silero VAD models are not downloaded yet."
            }
        }
    }

    let chunkSize: StreamingChunkSize
    private(set) var isModelsReady: Bool = false
    private(set) var isVADReady: Bool = false
    private(set) var isPreparing: Bool = false
    private(set) var preparationStatus: String = "Not downloaded"

    private(set) var vadManager: VadManager?
    private(set) var eouManager: StreamingEouAsrManager?

    init(chunkSize: StreamingChunkSize = .ms320) {
        self.chunkSize = chunkSize
        refreshAvailability()
    }

    /// Checks cached model directories on disk without triggering downloads.
    func refreshAvailability() {
        let vadReady = vadManager != nil || Self.hasCachedVADModels()
        let eouReady = eouManager != nil || Self.hasCachedEOUModels(chunkSize: chunkSize)
        isVADReady = vadReady
        isModelsReady = vadReady && eouReady
        guard !isPreparing else { return }
        if isModelsReady {
            preparationStatus = "Ready (Parakeet + Silero VAD)"
        } else if eouReady {
            preparationStatus = "Silero VAD not downloaded"
        } else if vadReady {
            preparationStatus = "Parakeet EOU not downloaded"
        } else {
            preparationStatus = "Not downloaded"
        }
    }

    /// Explicitly downloads (if missing) and loads both Silero VAD and Parakeet EOU
    /// Core ML models on the Apple Neural Engine. Call from Settings, never as a
    /// side effect of starting the microphone.
    func prepareModels() async {
        guard !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }

        do {
            if vadManager == nil {
                preparationStatus = "Downloading Silero VAD…"
                let vadConfig = Self.defaultVadConfig()
                vadManager = try await VadManager(config: vadConfig)
            }

            if eouManager == nil {
                preparationStatus = "Preparing Parakeet EOU…"
                let mlConfig = Self.defaultMLConfiguration()
                let eou = StreamingEouAsrManager(
                    configuration: mlConfig,
                    chunkSize: chunkSize,
                    eouDebounceMs: 1280
                )
                try await eou.loadModels()
                eouManager = eou
            }

            isVADReady = true
            isModelsReady = true
            preparationStatus = "Ready (Parakeet + Silero VAD)"
        } catch {
            isVADReady = vadManager != nil || Self.hasCachedVADModels()
            isModelsReady = false
            preparationStatus = "Failed: \(error.localizedDescription)"
        }
    }

    /// Loads already-cached Core ML bundles from disk without hitting the network.
    /// Throws `StoreError.modelsNotCached` if required model files are absent so
    /// callers can fall back immediately to Apple `SpeechAnalyzer`.
    func loadCachedModelsIfNeeded(requireVAD: Bool) async throws -> (vad: VadManager?, eou: StreamingEouAsrManager) {
        guard Self.hasCachedEOUModels(chunkSize: chunkSize) || eouManager != nil else {
            refreshAvailability()
            throw StoreError.modelsNotCached
        }
        if requireVAD, !(Self.hasCachedVADModels() || vadManager != nil) {
            refreshAvailability()
            throw StoreError.modelsNotCached
        }

        if eouManager == nil {
            let eou = StreamingEouAsrManager(
                configuration: Self.defaultMLConfiguration(),
                chunkSize: chunkSize,
                eouDebounceMs: 1280
            )
            try await eou.loadModels(from: Self.eouModelDirectory(chunkSize: chunkSize))
            eouManager = eou
        }

        if requireVAD, vadManager == nil {
            let modelURL = Self.vadModelDirectory().appendingPathComponent(ModelNames.VAD.sileroVadFile)
            let compiledModel = try await MLModel.load(contentsOf: modelURL, configuration: Self.defaultMLConfiguration())
            vadManager = VadManager(config: Self.defaultVadConfig(), vadModel: compiledModel)
        }

        refreshAvailability()
        guard let eou = eouManager else { throw StoreError.modelsNotCached }
        return (requireVAD ? vadManager : nil, eou)
    }

    /// Loads only the cached Silero VAD Core ML bundle from disk without loading
    /// the much larger Parakeet EOU model. Returns `nil` when VAD is not cached.
    func loadCachedVADIfNeeded() async throws -> VadManager? {
        if let vadManager { return vadManager }
        guard Self.hasCachedVADModels() else {
            refreshAvailability()
            return nil
        }
        let modelURL = Self.vadModelDirectory().appendingPathComponent(ModelNames.VAD.sileroVadFile)
        let compiledModel = try await MLModel.load(contentsOf: modelURL, configuration: Self.defaultMLConfiguration())
        let manager = VadManager(config: Self.defaultVadConfig(), vadModel: compiledModel)
        vadManager = manager
        refreshAvailability()
        return manager
    }

    // MARK: - Cache Paths & Defaults

    private static func defaultMLConfiguration() -> MLModelConfiguration {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        return config
    }

    private static func defaultVadConfig() -> VadConfig {
        VadConfig(defaultThreshold: 0.5, debugMode: false, computeUnits: .cpuAndNeuralEngine)
    }

    private static func fluidAudioModelsRoot() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("FluidAudio", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    private static func vadModelDirectory() -> URL {
        fluidAudioModelsRoot()
            .appendingPathComponent(Repo.vad.folderName, isDirectory: true)
    }

    private static func eouModelDirectory(chunkSize: StreamingChunkSize) -> URL {
        let repo: Repo
        switch chunkSize {
        case .ms160:
            repo = .parakeetEou160
        case .ms320:
            repo = .parakeetEou320
        case .ms1280:
            repo = .parakeetEou1280
        }
        return fluidAudioModelsRoot()
            .appendingPathComponent("parakeet-eou-streaming", isDirectory: true)
            .appendingPathComponent(repo.folderName, isDirectory: true)
    }

    private static func hasCachedVADModels() -> Bool {
        let dir = vadModelDirectory()
        return ModelNames.VAD.requiredModels.allSatisfy { file in
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path)
        }
    }

    private static func hasCachedEOUModels(chunkSize: StreamingChunkSize) -> Bool {
        let dir = eouModelDirectory(chunkSize: chunkSize)
        return ModelNames.ParakeetEOU.requiredModels.allSatisfy { file in
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path)
        }
    }
}

private struct SendableAudioBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

/// Streaming speech recognizer backed by FluidAudio's Silero VAD and Parakeet EOU
/// Core ML models. Conforms to `StreamingRecognition` for drop-in use in `WorkoutVoice`.
///
/// Parakeet EOU does not expose word-level confidence scores. Non-empty transcripts
/// are reported with a calibrated confidence of `0.85` (above `VoiceTurnGate`'s `0.35`
/// acceptance floor), and empty strings report `0.0`.
@MainActor
final class FluidAudioSpeechSession: StreamingRecognition {
    enum Failure: Error, LocalizedError {
        case modelsNotCached
        case inputOverrun
        case conversionFailed
        case alreadyStarted

        var errorDescription: String? {
            switch self {
            case .modelsNotCached:
                return "FluidAudio models are not cached on disk."
            case .inputOverrun:
                return "Audio buffer queue overrun."
            case .conversionFailed:
                return "Audio buffer conversion failed."
            case .alreadyStarted:
                return "FluidAudio speech session is already active."
            }
        }
    }

    private static let calibratedConfidence: Float = 0.85
    private static let targetSampleRate: Double = Double(VadManager.sampleRate)

    private let modelStore: FluidAudioModelStore
    private let useSileroVAD: Bool
    private let onSpeechActivity: (@Sendable (Bool, TimeInterval) -> Void)?

    private let stream: AsyncThrowingStream<SendableAudioBuffer, Error>
    private nonisolated let sink: AsyncThrowingStream<SendableAudioBuffer, Error>.Continuation

    private var consumerTask: Task<Void, Never>?
    private var activeEouManager: StreamingEouAsrManager?
    private var activeVadManager: VadManager?
    private var receiveCallback: (@MainActor (String, Bool, Float) -> Void)?
    private var generation: UInt64 = 0
    private var isCancelled = false

    private nonisolated let vadLock = NSLock()
    private nonisolated(unsafe) var _isSpeechActive = false
    private nonisolated(unsafe) var _lastSpeechActivityTime: TimeInterval?

    /// True while Silero VAD detects active human speech above threshold.
    nonisolated var isSpeechActive: Bool {
        vadLock.lock()
        defer { vadLock.unlock() }
        return _isSpeechActive
    }

    /// Timestamp of the last Silero VAD speech detection in `CFAbsoluteTimeGetCurrent()`
    /// timebase, matching `SpeechTail`.
    nonisolated var lastSpeechActivityTime: TimeInterval? {
        vadLock.lock()
        defer { vadLock.unlock() }
        return _lastSpeechActivityTime
    }

    init(
        modelStore: FluidAudioModelStore = .shared,
        useSileroVAD: Bool = true,
        onSpeechActivity: (@Sendable (Bool, TimeInterval) -> Void)? = nil
    ) {
        self.modelStore = modelStore
        self.useSileroVAD = useSileroVAD
        self.onSpeechActivity = onSpeechActivity
        (self.stream, self.sink) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(120))
    }

    func start(
        receive: @escaping @MainActor (String, Bool, Float) -> Void,
        failed: @escaping @MainActor () -> Void
    ) async throws {
        guard consumerTask == nil else { throw Failure.alreadyStarted }
        isCancelled = false
        generation &+= 1
        let sessionToken = generation
        receiveCallback = receive

        let models: (vad: VadManager?, eou: StreamingEouAsrManager)
        do {
            models = try await modelStore.loadCachedModelsIfNeeded(requireVAD: useSileroVAD)
        } catch {
            throw Failure.modelsNotCached
        }
        try Task.checkCancellation()
        guard !isCancelled, generation == sessionToken else { return }

        let eou = models.eou
        let vad = models.vad
        activeEouManager = eou
        activeVadManager = vad

        await eou.reset()
        try Task.checkCancellation()
        guard !isCancelled, generation == sessionToken else { return }

        await eou.setPartialCallback { [weak self] transcript in
            let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            let confidence = Self.calibratedConfidence
            Task { @MainActor [weak self] in
                guard let self, self.generation == sessionToken, !self.isCancelled else { return }
                self.receiveCallback?(cleaned, false, confidence)
            }
        }

        await eou.setEouCallback { [weak self, eou] transcript in
            let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor [weak self] in
                guard let self, self.generation == sessionToken, !self.isCancelled else { return }
                // Rearm before/as we emit so post-EOU audio feeds the next turn cleanly
                // without repeating the already-emitted transcript.
                if !cleaned.isEmpty {
                    self.receiveCallback?(cleaned, true, Self.calibratedConfidence)
                }
                try? await eou.rearm(keepTranscript: false)
            }
        }

        let vadState = if let vad { await vad.makeStreamState() } else { nil as VadStreamState? }
        let vadThreshold: Float = if let vad { await vad.currentConfig.defaultThreshold } else { 0.5 }
        let vadConfig = VadSegmentationConfig(
            minSpeechDuration: 0.15,
            minSilenceDuration: 0.35,
            maxSpeechDuration: 14.0,
            speechPadding: 0.1,
            silenceThresholdForSplit: 0.3,
            negativeThreshold: nil,
            negativeThresholdOffset: 0.15
        )
        let speechActivityHandler = self.onSpeechActivity

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw Failure.conversionFailed
        }

        let inputStream = self.stream
        consumerTask = Task.detached(priority: .userInitiated) { [weak self, eou, vad] in
            let resampler = PCMResampler16k(targetFormat: targetFormat)
            var currentVadState = vadState
            var vadSampleBuffer: [Float] = []
            vadSampleBuffer.reserveCapacity(VadManager.chunkSize * 2)

            do {
                for try await chunk in inputStream {
                    try Task.checkCancellation()
                    guard let self else { break }

                    let resampled = try resampler.convert(chunk.buffer)

                    if let vad, let state = currentVadState {
                        let samples = Self.extractMonoFloatSamples(from: resampled)
                        vadSampleBuffer.append(contentsOf: samples)
                        var updatedState = state

                        while vadSampleBuffer.count >= VadManager.chunkSize {
                            let vadChunk = Array(vadSampleBuffer.prefix(VadManager.chunkSize))
                            vadSampleBuffer.removeFirst(VadManager.chunkSize)

                            let result = try await vad.processStreamingChunk(
                                vadChunk,
                                state: updatedState,
                                config: vadConfig
                            )
                            updatedState = result.state

                            let active = result.state.triggered || result.probability >= vadThreshold
                            let now = CFAbsoluteTimeGetCurrent()
                            self.updateVADState(isSpeech: active, at: now)
                            speechActivityHandler?(active, now)
                        }
                        currentVadState = updatedState
                    }

                    _ = try await eou.process(audioBuffer: resampled)
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.generation == sessionToken, !self.isCancelled else { return }
                    failed()
                }
            }
        }
    }

    /// Deep-copies tap buffers using `memcpy` on the caller thread without ever
    /// calling `buffer.copy()` or running Core ML inference on the audio tap thread.
    /// Drops oldest frames smoothly under brief backpressure instead of killing the session.
    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        guard let snapshot = Self.cloneBuffer(buffer) else {
            sink.finish(throwing: Failure.conversionFailed)
            return
        }
        _ = sink.yield(SendableAudioBuffer(buffer: snapshot))
    }

    func finalize() async throws {
        guard let eou = activeEouManager, !isCancelled else { return }
        let sessionToken = generation
        let finalText = try await eou.finish().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isCancelled, generation == sessionToken else { return }
        if !finalText.isEmpty {
            receiveCallback?(finalText, true, Self.calibratedConfidence)
        }
        await eou.reset()
        updateVADState(isSpeech: false, at: nil)
    }

    func cancel() {
        isCancelled = true
        generation &+= 1
        receiveCallback = nil
        consumerTask?.cancel()
        consumerTask = nil
        sink.finish()
        updateVADState(isSpeech: false, at: nil)

        if let eou = activeEouManager {
            activeEouManager = nil
            Task { [eou] in
                await eou.setEouCallback { _ in }
                await eou.setPartialCallback { _ in }
                await eou.reset()
            }
        }
        activeVadManager = nil
    }

    // MARK: - Helpers

    private nonisolated func updateVADState(isSpeech: Bool, at timestamp: TimeInterval?) {
        vadLock.lock()
        _isSpeechActive = isSpeech
        if isSpeech, let timestamp {
            _lastSpeechActivityTime = timestamp
        }
        vadLock.unlock()
    }

    private nonisolated static func extractMonoFloatSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
        guard let channelData = buffer.floatChannelData else { return [] }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: channelData[0], count: count))
    }

    private nonisolated static func cloneBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = source.frameLength
        guard frames > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: frames) else {
            return nil
        }
        copy.frameLength = frames
        let srcList = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return nil }
        for index in 0..<srcList.count {
            guard let srcData = srcList[index].mData, let dstData = dstList[index].mData else { return nil }
            let byteCount = min(Int(srcList[index].mDataByteSize), Int(dstList[index].mDataByteSize))
            memcpy(dstData, srcData, byteCount)
            dstList[index].mDataByteSize = UInt32(byteCount)
        }
        return copy
    }
}

/// Serial 16 kHz mono Float32 resampler that recreates `AVAudioConverter` cleanly
/// whenever the hardware input format changes across audio route switches.
private final class PCMResampler16k: @unchecked Sendable {
    let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var pendingBuffer: AVAudioPCMBuffer?

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    func convert(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if input.format == targetFormat {
            return input
        }
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: targetFormat)
            converter?.primeMethod = .none
        }
        let capacity = ceil(Double(input.frameLength) * targetFormat.sampleRate / input.format.sampleRate) + 1
        guard let converter,
              converter.inputFormat == input.format,
              capacity.isFinite, capacity > 0, capacity <= Double(UInt32.max),
              let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(capacity)) else {
            throw FluidAudioSpeechSession.Failure.conversionFailed
        }

        var conversionError: NSError?
        pendingBuffer = input
        let status = converter.convert(to: output, error: &conversionError) { [self] _, outStatus in
            guard let buffer = pendingBuffer else {
                outStatus.pointee = .noDataNow
                return nil
            }
            pendingBuffer = nil
            outStatus.pointee = .haveData
            return buffer
        }
        if let conversionError { throw conversionError }
        guard status != .error, output.frameLength > 0 else {
            throw FluidAudioSpeechSession.Failure.conversionFailed
        }
        return output
    }
}
