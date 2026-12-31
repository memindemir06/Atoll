import Accelerate
import AVFoundation
import FluidAudio
import Foundation

private enum TranscribeInputEvent: @unchecked Sendable {
    case audio(AVAudioPCMBuffer)
    case flush
}

/// Hybrid STT: runs Silero VAD **locally** on the Apple Neural Engine to detect
/// speech boundaries (zero silence uploaded or billed), encodes only the active
/// 2-6s utterance to compact 16 kHz mono WAV, and transcribes with OpenAI
/// (`gpt-4o-mini-transcribe` or `gpt-4o-transcribe`) for far stronger accuracy
/// on non-native English accents and gym terminology.
@MainActor
final class OpenAITranscribeSession: StreamingRecognition {
    enum Failure: Error { case alreadyStarted, conversionFailed, missingAPIKey, httpError(Int) }

    private nonisolated static let targetSampleRate: Double = 16_000
    private nonisolated static let preRollSamples = 5_600            // 350 ms at 16 kHz
    private nonisolated static let minActiveSpeechSamples = 4_000    // 250 ms of active speech
    private nonisolated static let minFlushActiveSamples = 2_400     // 150 ms for manual tap-to-send
    private nonisolated static let minSpeechPeakRMS: Float = 0.008
    private nonisolated static let maxTrailingSilenceSamples = 4_000 // 250 ms tail after speech
    private nonisolated static let maxUtteranceSamples = 320_000     // 20 s safety cap
    private nonisolated static let silenceEndDuration: TimeInterval = 0.80
    private nonisolated static let workoutPrompt = "Voice log for strength training in English with Atoll. Vocabulary: kg, reps, RIR, RPE, partials, drop set, T-bar row, lat pulldown."

    private let modelStore: FluidAudioModelStore
    private let model: String
    private let apiKeyProvider: () -> String?
    private let onSpeechStart: (@MainActor () -> Void)?
    private let onBilledAudio: (@MainActor (String, Double) -> Void)?
    private let onTranscriptionLatency: (@MainActor (Int) -> Void)?
    private let onEmptyFlush: (@MainActor () -> Void)?
    private let shouldSuppressCapture: (@Sendable () -> Bool)?
    private let urlSession: URLSession

    private let stream: AsyncThrowingStream<TranscribeInputEvent, Error>
    private let sink: AsyncThrowingStream<TranscribeInputEvent, Error>.Continuation
    private var consumerTask: Task<Void, Never>?
    private var receiveCallback: (@MainActor (String, Bool, Float) -> Void)?
    private var generation = 0
    private var isCancelled = false

    private(set) var isUsingSileroVAD = false
    private let vadLock = NSLock()
    private nonisolated(unsafe) var _isSpeechActive = false
    private nonisolated(unsafe) var _lastSpeechActivityTime: TimeInterval?

    nonisolated var isSpeechActive: Bool {
        vadLock.withLock { _isSpeechActive }
    }

    nonisolated var lastSpeechActivityTime: TimeInterval? {
        vadLock.withLock { _lastSpeechActivityTime }
    }

    init(
        modelStore: FluidAudioModelStore,
        model: String = "gpt-4o-mini-transcribe",
        apiKeyProvider: @escaping () -> String?,
        onSpeechStart: (@MainActor () -> Void)? = nil,
        onBilledAudio: (@MainActor (String, Double) -> Void)? = nil,
        onTranscriptionLatency: (@MainActor (Int) -> Void)? = nil,
        onEmptyFlush: (@MainActor () -> Void)? = nil,
        shouldSuppressCapture: (@Sendable () -> Bool)? = nil,
        urlSession: URLSession = .shared
    ) {
        self.modelStore = modelStore
        self.model = model
        self.apiKeyProvider = apiKeyProvider
        self.onSpeechStart = onSpeechStart
        self.onBilledAudio = onBilledAudio
        self.onTranscriptionLatency = onTranscriptionLatency
        self.onEmptyFlush = onEmptyFlush
        self.shouldSuppressCapture = shouldSuppressCapture
        self.urlSession = urlSession
        (self.stream, self.sink) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(120))
    }

    func start(
        receive: @escaping @MainActor (String, Bool, Float) -> Void,
        failed: @escaping @MainActor () -> Void
    ) async throws {
        guard consumerTask == nil else { throw Failure.alreadyStarted }
        guard let initialKey = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !initialKey.isEmpty else {
            throw Failure.missingAPIKey
        }

        isCancelled = false
        generation &+= 1
        let sessionToken = generation
        receiveCallback = receive

        // Load cached Silero VAD directly (without pulling Parakeet EOU); fall back cleanly to RMS gating otherwise.
        let vad = try? await modelStore.loadCachedVADIfNeeded()
        isUsingSileroVAD = (vad != nil)
        let vadState = if let vad { await vad.makeStreamState() } else { nil as VadStreamState? }
        let vadThreshold: Float = if let vad { await vad.currentConfig.defaultThreshold } else { 0.55 }
        let vadConfig = VadSegmentationConfig(
            minSpeechDuration: 0.14,
            minSilenceDuration: 0.35,
            maxSpeechDuration: 20.0,
            speechPadding: 0.1,
            silenceThresholdForSplit: 0.3,
            negativeThreshold: nil,
            negativeThresholdOffset: 0.15
        )

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw Failure.conversionFailed
        }

        let inputStream = self.stream
        let model = self.model
        let urlSession = self.urlSession
        let suppressCheck = self.shouldSuppressCapture

        consumerTask = Task.detached(priority: .userInitiated) { [weak self, vad] in
            let resampler = TranscribeResampler16k(targetFormat: targetFormat)
            var currentVadState = vadState
            var vadSampleBuffer: [Float] = []
            vadSampleBuffer.reserveCapacity(VadManager.chunkSize * 2)

            var preRoll: [Float] = []
            preRoll.reserveCapacity(Self.preRollSamples + 2048)

            var isCollecting = false
            var collected: [Float] = []
            var silenceStart: TimeInterval?
            var rmsFloor: Float = 0.008
            var activeSpeechSamples = 0
            var peakSpeechRMS: Float = 0
            var lastSpeechSampleIndex = 0
            var wasSuppressed = false

            do {
                for try await event in inputStream {
                    try Task.checkCancellation()
                    guard let self else { break }

                    let buffer: AVAudioPCMBuffer
                    switch event {
                    case .flush:
                        let trimmedEnd = min(collected.count, lastSpeechSampleIndex + Self.maxTrailingSilenceSamples)
                        let segment = isCollecting ? Array(collected.prefix(trimmedEnd)) : []
                        let isValidSpeech = isCollecting && activeSpeechSamples >= Self.minFlushActiveSamples && peakSpeechRMS >= Self.minSpeechPeakRMS
                        collected.removeAll(keepingCapacity: true)
                        isCollecting = false
                        silenceStart = nil
                        preRoll.removeAll(keepingCapacity: true)
                        activeSpeechSamples = 0
                        peakSpeechRMS = 0
                        lastSpeechSampleIndex = 0
                        self.updateVADState(isSpeech: false, at: nil)
                        if isValidSpeech {
                            await self.transcribeSegment(
                                segment,
                                model: model,
                                sessionToken: sessionToken,
                                urlSession: urlSession,
                                failed: failed
                            )
                        } else {
                            await MainActor.run { [weak self] in
                                guard let self, self.generation == sessionToken, !self.isCancelled else { return }
                                self.onEmptyFlush?()
                            }
                        }
                        continue
                    case .audio(let audioBuffer):
                        buffer = audioBuffer
                    }

                    // Suppress microphone accumulation while speaking over phone speaker
                    // (plus acoustic tail) so Atoll never transcribes its own voice.
                    if suppressCheck?() == true {
                        if isCollecting {
                            isCollecting = false
                            collected.removeAll(keepingCapacity: true)
                            silenceStart = nil
                        }
                        activeSpeechSamples = 0
                        peakSpeechRMS = 0
                        lastSpeechSampleIndex = 0
                        if !preRoll.isEmpty { preRoll.removeAll(keepingCapacity: true) }
                        if !vadSampleBuffer.isEmpty { vadSampleBuffer.removeAll(keepingCapacity: true) }
                        if !wasSuppressed {
                            wasSuppressed = true
                            if let vad {
                                currentVadState = await vad.makeStreamState()
                            }
                        }
                        self.updateVADState(isSpeech: false, at: nil)
                        continue
                    }
                    wasSuppressed = false

                    let resampled = try resampler.convert(buffer)
                    let samples = Self.extractMonoFloatSamples(from: resampled)
                    guard !samples.isEmpty else { continue }

                    var speechEvents: [(Bool, [Float])] = []

                    if let vad, let state = currentVadState {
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
                            speechEvents.append((active, vadChunk))
                        }
                        currentVadState = updatedState
                    } else {
                        var rms: Float = 0
                        samples.withUnsafeBufferPointer { ptr in
                            if let base = ptr.baseAddress {
                                vDSP_rmsqv(base, 1, &rms, vDSP_Length(ptr.count))
                            }
                        }
                        let active = rms > max(0.012, rmsFloor * 3.0)
                        rmsFloor += (rms - rmsFloor) * (rms < rmsFloor ? 0.12 : 0.015)
                        speechEvents.append((active, samples))
                    }

                    for (isSpeech, frameSamples) in speechEvents {
                        let now = CFAbsoluteTimeGetCurrent()
                        self.updateVADState(isSpeech: isSpeech, at: now)

                        if isSpeech {
                            var frameRMS: Float = 0
                            frameSamples.withUnsafeBufferPointer { ptr in
                                if let base = ptr.baseAddress {
                                    vDSP_rmsqv(base, 1, &frameRMS, vDSP_Length(ptr.count))
                                }
                            }
                            silenceStart = nil
                            if !isCollecting {
                                isCollecting = true
                                collected = preRoll
                                activeSpeechSamples = 0
                                peakSpeechRMS = 0
                                lastSpeechSampleIndex = collected.count
                                Task { @MainActor [weak self] in
                                    guard let self, self.generation == sessionToken, !self.isCancelled else { return }
                                    self.onSpeechStart?()
                                }
                            }
                            collected.append(contentsOf: frameSamples)
                            activeSpeechSamples += frameSamples.count
                            peakSpeechRMS = max(peakSpeechRMS, frameRMS)
                            lastSpeechSampleIndex = collected.count
                            if collected.count >= Self.maxUtteranceSamples {
                                let trimmedEnd = min(collected.count, lastSpeechSampleIndex + Self.maxTrailingSilenceSamples)
                                let segment = Array(collected.prefix(trimmedEnd))
                                let isValidSpeech = activeSpeechSamples >= Self.minActiveSpeechSamples && peakSpeechRMS >= Self.minSpeechPeakRMS
                                collected.removeAll(keepingCapacity: true)
                                isCollecting = false
                                silenceStart = nil
                                preRoll.removeAll(keepingCapacity: true)
                                activeSpeechSamples = 0
                                peakSpeechRMS = 0
                                lastSpeechSampleIndex = 0
                                if isValidSpeech {
                                    await self.transcribeSegment(
                                        segment,
                                        model: model,
                                        sessionToken: sessionToken,
                                        urlSession: urlSession,
                                        failed: failed
                                    )
                                }
                            }
                        } else if isCollecting {
                            collected.append(contentsOf: frameSamples)
                            if silenceStart == nil {
                                silenceStart = now
                            } else if now - (silenceStart ?? now) >= Self.silenceEndDuration {
                                let trimmedEnd = min(collected.count, lastSpeechSampleIndex + Self.maxTrailingSilenceSamples)
                                let segment = Array(collected.prefix(trimmedEnd))
                                let isValidSpeech = activeSpeechSamples >= Self.minActiveSpeechSamples && peakSpeechRMS >= Self.minSpeechPeakRMS
                                collected.removeAll(keepingCapacity: true)
                                isCollecting = false
                                silenceStart = nil
                                preRoll.removeAll(keepingCapacity: true)
                                activeSpeechSamples = 0
                                peakSpeechRMS = 0
                                lastSpeechSampleIndex = 0
                                if isValidSpeech {
                                    await self.transcribeSegment(
                                        segment,
                                        model: model,
                                        sessionToken: sessionToken,
                                        urlSession: urlSession,
                                        failed: failed
                                    )
                                }
                            }
                        } else {
                            preRoll.append(contentsOf: frameSamples)
                            if preRoll.count > Self.preRollSamples {
                                preRoll.removeFirst(preRoll.count - Self.preRollSamples)
                            }
                        }
                    }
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

    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        guard let snapshot = Self.cloneBuffer(buffer) else {
            sink.finish(throwing: Failure.conversionFailed)
            return
        }
        _ = sink.yield(.audio(snapshot))
    }

    func flushCurrentUtterance() {
        _ = sink.yield(.flush)
    }

    func finalize() async throws {
        // Segmentation completes automatically on Silero VAD silence boundaries.
    }

    func cancel() {
        isCancelled = true
        generation &+= 1
        receiveCallback = nil
        consumerTask?.cancel()
        consumerTask = nil
        sink.finish()
        updateVADState(isSpeech: false, at: nil)
    }

    // MARK: - OpenAI Transcription Request

    private nonisolated func transcribeSegment(
        _ samples: [Float],
        model: String,
        sessionToken: Int,
        urlSession: URLSession,
        failed: @escaping @MainActor () -> Void
    ) async {
        let durationSeconds = Double(samples.count) / Self.targetSampleRate
        let apiKey: String? = await MainActor.run { [weak self] in
            self?.apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let apiKey, !apiKey.isEmpty else {
            await MainActor.run { [weak self] in
                guard let self, self.generation == sessionToken, !self.isCancelled else { return }
                failed()
            }
            return
        }

        let wavData = Self.encodeWAV16kMonoPCM16(samples: samples)
        let boundary = "Boundary-\(UUID().uuidString)"
        let body = Self.buildMultipartBody(
            boundary: boundary,
            wavData: wavData,
            model: model,
            language: "en",
            prompt: Self.workoutPrompt
        )

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            let requestStart = CFAbsoluteTimeGetCurrent()
            let (data, response) = try await urlSession.data(for: request)
            let sttMs = max(0, Int(((CFAbsoluteTimeGetCurrent() - requestStart) * 1000).rounded()))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw Failure.httpError(code)
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawText = obj["text"] as? String else {
                return
            }
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            await MainActor.run { [weak self] in
                guard let self, self.generation == sessionToken, !self.isCancelled else { return }
                self.onBilledAudio?(model, durationSeconds)
                self.onTranscriptionLatency?(sttMs)
                guard !text.isEmpty, !VoiceTurnGate.isHallucinatedTranscript(text, prompt: Self.workoutPrompt) else {
                    return
                }
                self.receiveCallback?(text, true, 0.92)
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

    // MARK: - Helpers

    private nonisolated func updateVADState(isSpeech: Bool, at time: TimeInterval?) {
        vadLock.withLock {
            _isSpeechActive = isSpeech
            if isSpeech, let time {
                _lastSpeechActivityTime = time
            } else if time == nil {
                _lastSpeechActivityTime = nil
            }
        }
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

    private nonisolated static func extractMonoFloatSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
        guard buffer.frameLength > 0, let ptr = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: Int(buffer.frameLength)))
    }

    private nonisolated static func encodeWAV16kMonoPCM16(samples: [Float]) -> Data {
        let numChannels: UInt16 = 1
        let sampleRate: UInt32 = 16_000
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)

        var data = Data(capacity: 44 + Int(dataSize))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) + dataSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(numChannels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            appendLE(Int16((clamped * 32767.0).rounded()))
        }
        return data
    }

    private nonisolated static func buildMultipartBody(
        boundary: String,
        wavData: Data,
        model: String,
        language: String,
        prompt: String
    ) -> Data {
        var body = Data()
        func appendField(name: String, value: String) {
            body.append(contentsOf: "--\(boundary)\r\n".utf8)
            body.append(contentsOf: "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8)
            body.append(contentsOf: "\(value)\r\n".utf8)
        }
        appendField(name: "model", value: model)
        appendField(name: "language", value: language)
        appendField(name: "response_format", value: "json")
        appendField(name: "prompt", value: prompt)
        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(wavData)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        return body
    }
}

private final class TranscribeResampler16k: @unchecked Sendable {
    let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    func convert(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if input.format.sampleRate == targetFormat.sampleRate,
           input.format.channelCount == targetFormat.channelCount,
           input.format.commonFormat == .pcmFormatFloat32,
           !input.format.isInterleaved {
            return input
        }
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: targetFormat)
            converter?.primeMethod = .none
        }
        let ratio = targetFormat.sampleRate / max(1, input.format.sampleRate)
        let capacity = AVAudioFrameCount(max(1, ceil(Double(input.frameLength) * ratio) + 1))
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw OpenAITranscribeSession.Failure.conversionFailed
        }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error else { throw OpenAITranscribeSession.Failure.conversionFailed }
        return output
    }
}
