import AVFoundation
import Speech

/// One long-lived analyzer per audio route. The microphone and command gate
/// stay in WorkoutVoice, shared with the iOS 17–18 recognition fallback.
@MainActor
protocol StreamingRecognition: AnyObject {
    nonisolated func append(_ buffer: AVAudioPCMBuffer)
    func finalize() async throws
    func cancel()
}

@available(iOS 26, *)
private struct SendablePCMBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

@available(iOS 26, *)
@MainActor
final class StreamingSpeech: StreamingRecognition {
    enum Failure: Error { case unavailable, inputOverrun, conversionFailed }
    private let analyzer: SpeechAnalyzer
    private let module: SpeechTranscriber
    private let stream: AsyncThrowingStream<SendablePCMBuffer, Error>
    private nonisolated let sink: AsyncThrowingStream<SendablePCMBuffer, Error>.Continuation
    private var reader: Task<Void, Never>?

    static func installedEnglish() async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let english = await SpeechTranscriber.installedLocales.filter { $0.language.languageCode == "en" }
        return english.first { $0.region == "GB" } ?? english.first { $0.region == "US" } ?? english.first
    }

    /// Called explicitly in Settings, never as a side effect of starting the mic.
    static func installEnglish() async throws {
        if await installedEnglish() != nil { return }
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-GB")) else {
            throw Failure.unavailable
        }
        let model = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let request = try await AssetInventory.assetInstallationRequest(supporting: [model])
        try await request?.downloadAndInstall()
        guard await installedEnglish() != nil else { throw Failure.unavailable }
    }

    init(locale: Locale) {
        (stream, sink) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(120))
        module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                   reportingOptions: [.volatileResults, .fastResults],
                                   attributeOptions: [.transcriptionConfidence])
        analyzer = SpeechAnalyzer(modules: [module])
    }

    func start(context: [String], receive: @escaping (String, Bool, Float) -> Void,
               failed: @escaping () -> Void) async throws {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw Failure.unavailable
        }
        let hints = AnalysisContext()
        hints.contextualStrings = [.general: context]
        try await analyzer.setContext(hints)
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        let converter = StreamResampler(format: format)
        let sequence = stream.map { @Sendable chunk in try converter.convert(chunk.buffer) }
        try await analyzer.start(inputSequence: sequence)
        try Task.checkCancellation()
        reader = Task { [module] in
            do {
                for try await result in module.results {
                    guard !Task.isCancelled else { return }
                    let text = result.text
                    // Ignore whitespace-only attributes and words without a
                    // recognizer-reported score. Averaging positive word scores
                    // avoids letting one nil/zero word silently drop a sentence.
                    let scores = text.runs.compactMap { run -> Double? in
                        guard text[run.range].characters.contains(where: { $0.isLetter || $0.isNumber }),
                              let conf = run.transcriptionConfidence, conf > 0 else { return nil }
                        return conf
                    }
                    let score: Double = scores.isEmpty ? 0.85 : scores.reduce(0, +) / Double(scores.count)
                    receive(String(text.characters), result.isFinal, Float(score))
                }
            } catch { /* The common exit below falls back to on-device dictation. */ }
            if !Task.isCancelled { failed() }
        }
    }

    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        // Resampling is driven by the consumer, never by the audio tap. Do not
        // construct AnalyzerInput from raw hardware buffers before resampling.
        guard let snapshot = Self.cloneBuffer(buffer) else {
            return sink.finish(throwing: Failure.conversionFailed)
        }
        // Drop oldest frames smoothly under brief CoreML/ANE backpressure
        // rather than permanently tearing down the live audio stream.
        _ = sink.yield(SendablePCMBuffer(buffer: snapshot))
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

    func finalize() async throws {
        // Results continue arriving asynchronously after this returns. Only
        // the reader's isFinal results are eligible for a workout mutation.
        try await analyzer.finalize(through: nil)
    }

    func cancel() {
        reader?.cancel()
        reader = nil
        sink.finish()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}

/// The analyzer serially consumes one mapped sequence. Reuse the converter
/// across buffers so fractional sample rates don't drift over a long session.
@available(iOS 26, *)
private final class StreamResampler: @unchecked Sendable {
    let format: AVAudioFormat
    private var converter: AVAudioConverter?
    private var nextBuffer: AVAudioPCMBuffer?

    init(format: AVAudioFormat) { self.format = format }

    func convert(_ input: AVAudioPCMBuffer) throws -> AnalyzerInput {
        if input.format == format { return AnalyzerInput(buffer: input) }
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: format)
            converter?.primeMethod = .none
        }
        let capacity = ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate) + 1
        guard let converter, converter.inputFormat == input.format,
              capacity.isFinite, capacity > 0, capacity <= Double(UInt32.max),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else {
            throw StreamingSpeech.Failure.conversionFailed
        }
        var error: NSError?
        nextBuffer = input
        let status = converter.convert(to: output, error: &error) { [self] _, state in
            guard let nextBuffer else {
                state.pointee = .noDataNow
                return nil
            }
            self.nextBuffer = nil
            state.pointee = .haveData
            return nextBuffer
        }
        if let error { throw error }
        guard status != .error, output.frameLength > 0 else { throw StreamingSpeech.Failure.conversionFailed }
        return AnalyzerInput(buffer: output)
    }
}
