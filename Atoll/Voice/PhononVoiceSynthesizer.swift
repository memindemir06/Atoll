import AVFoundation
import Compression
import Foundation
import Observation
import PhononTTS

private struct SendablePCMBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

@Observable
@MainActor
final class PhononVoiceSynthesizer: VoiceSynthesizing {
    nonisolated static let defaultDownloadURL = URL(
        string: "https://github.com/gradium-ai/xn-ptts/releases/download/v0.10.2/phonon-31m-en-coreml.zip"
    )!
    nonisolated static let defaultVoicePreference = "alfie"
    private nonisolated static let alfieVoiceIDHint = "x6nceqf285gr04gb"

    let modelDirectory: URL
    let downloadURL: URL

    var isDownloadedOnDisk: Bool {
        if Self.hasValidBundle(at: modelDirectory) { return true }
        if let bundled = Bundle.main.url(forResource: "Models", withExtension: nil),
           Self.hasValidBundle(at: bundled) {
            return true
        }
        return false
    }

    var playbackRate: Float = 1.08 {
        didSet {
            let clamped = max(0.85, min(1.45, playbackRate))
            if clamped != playbackRate {
                playbackRate = clamped
                return
            }
            timePitchNode.rate = clamped
        }
    }

    private(set) var isSpeaking = false
    private(set) var statusDescription: String
    private(set) var isModelReady = false
    private(set) var isPreparing = false
    private(set) var downloadProgress: Double?
    private(set) var availableVoices: [String] = []
    private(set) var selectedVoiceName: String
    private(set) var lastTTFAMilliseconds: Int?

    @ObservationIgnored private var preferredVoice: String
    @ObservationIgnored private var phonon: Phonon?

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private let playerNode = AVAudioPlayerNode()
    @ObservationIgnored private let timePitchNode = AVAudioUnitTimePitch()
    @ObservationIgnored private let format = AVAudioFormat(
        standardFormatWithSampleRate: Phonon.sampleRate,
        channels: 1
    )!
    @ObservationIgnored private var engineNeedsRestart = false
    @ObservationIgnored nonisolated(unsafe) private var configChangeObserver: NSObjectProtocol?

    @ObservationIgnored private var utteranceToken = UUID()
    @ObservationIgnored private var synthesisTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledBuffers = 0
    @ObservationIgnored private var completedBuffers = 0
    @ObservationIgnored private var generationComplete = false
    @ObservationIgnored private var didFireStart = false
    @ObservationIgnored private var didFireFinish = false
    @ObservationIgnored private var currentOnStart: (@MainActor () -> Void)?
    @ObservationIgnored private var currentOnFinish: (@MainActor () -> Void)?
    @ObservationIgnored private var lastProgressPercent = -1

    init(
        modelDirectory: URL = PhononModels.defaultDirectory,
        downloadURL: URL = PhononVoiceSynthesizer.defaultDownloadURL,
        preferredVoice: String = PhononVoiceSynthesizer.defaultVoicePreference
    ) {
        self.modelDirectory = modelDirectory
        self.downloadURL = downloadURL
        self.preferredVoice = preferredVoice
        self.selectedVoiceName = preferredVoice

        if Self.hasValidBundle(at: modelDirectory) {
            self.statusDescription = "Ready to load"
        } else if let bundled = Bundle.main.url(forResource: "Models", withExtension: nil),
                  Self.hasValidBundle(at: bundled) {
            self.statusDescription = "Bundled · Ready to load"
        } else {
            self.statusDescription = "Not downloaded"
        }

        timePitchNode.rate = playbackRate
        audioEngine.attach(playerNode)
        audioEngine.attach(timePitchNode)
        audioEngine.connect(playerNode, to: timePitchNode, format: format)
        audioEngine.connect(timePitchNode, to: audioEngine.mainMixerNode, format: format)

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engineNeedsRestart = true
            }
        }
    }

    deinit {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        playerNode.stop()
        audioEngine.stop()
    }

    func prepareModels() async {
        await prepareModels(forceReload: false)
    }

    func prepareModels(forceReload: Bool) async {
        guard (!isModelReady || forceReload), !isPreparing else { return }
        if forceReload {
            stop(onStopped: nil)
            isModelReady = false
            phonon = nil
        }
        isPreparing = true
        defer { isPreparing = false }

        do {
            try await ensureModelsInstalled()
            downloadProgress = nil

            if Phonon.needsCompiling(modelDirectory) {
                statusDescription = "Compiling voice for Neural Engine…"
            } else {
                statusDescription = "Loading voice…"
            }

            let loaded = try await Phonon.load(
                models: modelDirectory,
                language: .english,
                computeUnit: .neuralEngine
            )
            phonon = loaded
            availableVoices = loaded.voices

            if let matched = Self.matchVoice(in: loaded.voices, preferred: preferredVoice) {
                try await loaded.setVoice(matched)
            }
            selectedVoiceName = loaded.voice
            isModelReady = true
            statusDescription = "Ready · \(Self.displayName(for: selectedVoiceName))"
        } catch {
            downloadProgress = nil
            isModelReady = false
            statusDescription = "Error: \(error.localizedDescription)"
        }
    }

    func setVoice(_ name: String) async {
        preferredVoice = name
        guard let phonon else {
            selectedVoiceName = name
            return
        }
        guard let matched = Self.matchVoice(in: phonon.voices, preferred: name) else { return }
        do {
            try await phonon.setVoice(matched)
            selectedVoiceName = phonon.voice
            statusDescription = "Ready · \(Self.displayName(for: selectedVoiceName))"
        } catch {
            statusDescription = "Error: \(error.localizedDescription)"
        }
    }

    func speak(
        _ text: String,
        onStart: @escaping @MainActor () -> Void,
        onFinish: @escaping @MainActor () -> Void
    ) {
        stop(onStopped: nil)

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            onFinish()
            return
        }
        guard let phonon, isModelReady else {
            onFinish()
            return
        }

        let token = UUID()
        let startedAt = Date()
        let format = self.format

        utteranceToken = token
        scheduledBuffers = 0
        completedBuffers = 0
        generationComplete = false
        didFireStart = false
        didFireFinish = false
        currentOnStart = onStart
        currentOnFinish = onFinish
        isSpeaking = true

        synthesisTask = Task { [weak self] in
            do {
                try await phonon.speak(text) { [weak self] chunk in
                    guard !chunk.isEmpty,
                          let pcmBuffer = Self.makePCMBuffer(from: chunk, format: format) else {
                        return
                    }
                    let sendable = SendablePCMBuffer(buffer: pcmBuffer)
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            self?.scheduleBuffer(sendable.buffer, token: token, startedAt: startedAt)
                        }
                    }
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finishGeneration(token: token)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.statusDescription = "Speech error: \(message)"
                        self?.completeUtterance(token: token)
                    }
                }
            }
        }
    }

    func stop(onStopped: (@MainActor () -> Void)?) {
        utteranceToken = UUID()
        synthesisTask?.cancel()
        synthesisTask = nil
        scheduledBuffers = 0
        completedBuffers = 0
        generationComplete = false
        didFireStart = false
        didFireFinish = false
        currentOnStart = nil
        currentOnFinish = nil
        isSpeaking = false

        playerNode.stop()
        playerNode.reset()

        onStopped?()
    }

    // MARK: - Playback Scheduling

    private func ensureEngineStarted() throws {
        if engineNeedsRestart {
            audioEngine.stop()
            audioEngine.reset()
            if playerNode.engine == nil {
                audioEngine.attach(playerNode)
            }
            if timePitchNode.engine == nil {
                audioEngine.attach(timePitchNode)
            }
            audioEngine.connect(playerNode, to: timePitchNode, format: format)
            audioEngine.connect(timePitchNode, to: audioEngine.mainMixerNode, format: format)
            timePitchNode.rate = playbackRate
            engineNeedsRestart = false
        }
        if !audioEngine.isRunning {
            audioEngine.prepare()
            try audioEngine.start()
        }
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    private func scheduleBuffer(_ buffer: AVAudioPCMBuffer, token: UUID, startedAt: Date) {
        guard utteranceToken == token, !didFireFinish else { return }

        do {
            try ensureEngineStarted()
        } catch {
            statusDescription = "Audio error: \(error.localizedDescription)"
            completeUtterance(token: token)
            return
        }

        scheduledBuffers += 1
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.bufferDidFinish(token: token)
                }
            }
        }

        if !didFireStart {
            didFireStart = true
            lastTTFAMilliseconds = Int(Date().timeIntervalSince(startedAt) * 1000)
            let callback = currentOnStart
            currentOnStart = nil
            callback?()
        }
    }

    private func bufferDidFinish(token: UUID) {
        guard utteranceToken == token, !didFireFinish else { return }
        completedBuffers += 1
        checkCompletion(token: token)
    }

    private func finishGeneration(token: UUID) {
        guard utteranceToken == token, !didFireFinish else { return }
        generationComplete = true
        checkCompletion(token: token)
    }

    private func checkCompletion(token: UUID) {
        guard utteranceToken == token, generationComplete, completedBuffers >= scheduledBuffers else {
            return
        }
        completeUtterance(token: token)
    }

    private func completeUtterance(token: UUID) {
        guard utteranceToken == token, !didFireFinish else { return }
        didFireFinish = true
        isSpeaking = false
        synthesisTask = nil
        let finish = currentOnFinish
        currentOnStart = nil
        currentOnFinish = nil
        finish?()
    }

    private nonisolated static func makePCMBuffer(
        from samples: [Float],
        format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let count = samples.count
        guard count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let destination = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(count)
        samples.withUnsafeBufferPointer { source in
            if let baseAddress = source.baseAddress {
                destination.update(from: baseAddress, count: count)
            }
        }
        return buffer
    }

    // MARK: - Model Installation & Download

    private func ensureModelsInstalled() async throws {
        if Self.hasValidBundle(at: modelDirectory) {
            return
        }

        if let bundled = Bundle.main.url(forResource: "Models", withExtension: nil),
           Self.hasValidBundle(at: bundled) {
            statusDescription = "Installing bundled voice…"
            downloadProgress = nil
            try Self.installBundledModels(from: bundled, to: modelDirectory)
            return
        }

        try await downloadAndInstallModels(from: downloadURL, to: modelDirectory)
    }

    private func updateProgress(_ overall: Double, phase: String, percent: Int) {
        downloadProgress = overall
        if percent != lastProgressPercent {
            lastProgressPercent = percent
            statusDescription = "\(phase)… \(percent)%"
        }
    }

    private func downloadAndInstallModels(from url: URL, to destination: URL) async throws {
        lastProgressPercent = -1
        updateProgress(0, phase: "Downloading", percent: 0)

        let delegate = DownloadProgressDelegate { [weak self] fraction in
            let clamped = min(max(fraction, 0), 1)
            let overall = clamped * 0.85
            let percent = Int((clamped * 100).rounded(.down))
            guard let owner = self else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    owner.updateProgress(overall, phase: "Downloading", percent: percent)
                }
            }
        }

        let (tempZipURL, response) = try await URLSession.shared.download(from: url, delegate: delegate)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: tempZipURL) }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PhononError(description: "Download failed (HTTP \(http.statusCode))")
        }

        lastProgressPercent = -1
        updateProgress(0.85, phase: "Unpacking voice", percent: 0)

        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(
            path: "\(destination.lastPathComponent).staging-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? fm.removeItem(at: staging) }

        let reportUnpackProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            let clamped = min(max(fraction, 0), 1)
            let overall = 0.85 + clamped * 0.15
            let percent = Int((clamped * 100).rounded(.down))
            guard let owner = self else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    owner.updateProgress(overall, phase: "Unpacking voice", percent: percent)
                }
            }
        }

        try await Task.detached(priority: .userInitiated) {
            try ZipArchive.extract(archiveAt: tempZipURL, to: staging, progress: reportUnpackProgress)

            let bundleRoot = try Self.resolveExtractedBundleRoot(in: staging)
            guard Self.hasValidBundle(at: bundleRoot) else {
                throw PhononError(description: "Downloaded archive is missing bundle.json")
            }

            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: bundleRoot, to: destination)
            try Self.excludeFromBackup(destination)
        }.value

        downloadProgress = 1.0
    }

    private nonisolated static func installBundledModels(from source: URL, to destination: URL) throws {
        do {
            try PhononModels.install(bundled: source, to: destination)
        } catch {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fm.copyItem(at: source, to: destination)
            try excludeFromBackup(destination)
        }
    }

    private nonisolated static func hasValidBundle(at directory: URL) -> Bool {
        if PhononModels.isInstalled(at: directory) {
            return true
        }
        return FileManager.default.fileExists(atPath: directory.appending(path: "bundle.json").path)
    }

    private nonisolated static func resolveExtractedBundleRoot(in staging: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: staging.appending(path: "bundle.json").path) {
            return staging
        }
        let entries = try fm.contentsOfDirectory(
            at: staging,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { $0.lastPathComponent != "__MACOSX" }

        if entries.count == 1,
           let isDirectory = try entries[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory,
           isDirectory,
           fm.fileExists(atPath: entries[0].appending(path: "bundle.json").path) {
            return entries[0]
        }
        throw PhononError(description: "Downloaded archive does not contain a valid Phonon model bundle")
    }

    private nonisolated static func excludeFromBackup(_ url: URL) throws {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)
    }

    // MARK: - Voice Selection

    private static func matchVoice(in voices: [String], preferred: String) -> String? {
        guard !voices.isEmpty else { return nil }
        let target = preferred.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if !target.isEmpty {
            if let exact = voices.first(where: { $0.lowercased() == target }) {
                return exact
            }
            if let contains = voices.first(where: { $0.lowercased().contains(target) }) {
                return contains
            }
        }

        if let alfie = voices.first(where: {
            let lower = $0.lowercased()
            return lower.contains("alfie") || lower.contains(alfieVoiceIDHint)
        }) {
            return alfie
        }

        if let british = voices.first(where: {
            let lower = $0.lowercased()
            return lower.contains("en-gb") || lower.contains("en_gb")
                || lower.contains("uk") || lower.contains("british")
        }) {
            return british
        }

        return voices.first
    }

    private static func displayName(for voiceID: String) -> String {
        let trimmed = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Default" }
        if trimmed.lowercased().contains("alfie") || trimmed.lowercased().contains(alfieVoiceIDHint) {
            return "Alfie"
        }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }
}

// MARK: - Download Delegate

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}
}

// MARK: - Pure-Swift Central Directory ZIP Extractor (Compression framework)

private enum ZipArchive {
    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4b50
    private static let centralDirectoryHeaderSignature: UInt32 = 0x0201_4b50
    private static let localFileHeaderSignature: UInt32 = 0x0403_4b50
    private static let methodStored: UInt16 = 0
    private static let methodDeflate: UInt16 = 8
    private static let chunkSize = 256 * 1024

    private struct CentralDirectoryEntry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
        let isSymlink: Bool
    }

    static func extract(
        archiveAt archiveURL: URL,
        to destination: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws {
        let data = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        let entries = try parseCentralDirectory(in: data)

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        let canonicalRoot = destination.standardizedFileURL.path
        let totalBytes = max(entries.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }, 1)
        var writtenBytes: Int64 = 0

        for entry in entries {
            if entry.isSymlink {
                throw PhononError(description: "Unsupported symlink entry in archive: \(entry.name)")
            }

            let sanitizedPath = try sanitize(entryPath: entry.name)
            if sanitizedPath.isEmpty {
                continue
            }

            let targetURL = destination.appending(path: sanitizedPath)
            let canonicalTarget = targetURL.standardizedFileURL.path
            guard canonicalTarget == canonicalRoot || canonicalTarget.hasPrefix(canonicalRoot + "/") else {
                throw PhononError(description: "Archive entry escapes destination: \(entry.name)")
            }

            if entry.name.hasSuffix("/") {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            let payloadRange = try localPayloadRange(in: data, entry: entry)
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            switch entry.compressionMethod {
            case methodStored:
                guard payloadRange.count == entry.uncompressedSize else {
                    throw PhononError(description: "Stored size mismatch for \(entry.name)")
                }
                let slice = data.subdata(in: payloadRange)
                try slice.write(to: targetURL, options: .atomic)
            case methodDeflate:
                try inflateStream(
                    from: data,
                    range: payloadRange,
                    expectedSize: entry.uncompressedSize,
                    to: targetURL
                )
            default:
                throw PhononError(
                    description: "Unsupported ZIP compression method \(entry.compressionMethod) for \(entry.name)"
                )
            }

            writtenBytes += Int64(entry.uncompressedSize)
            progress?(Double(writtenBytes) / Double(totalBytes))
        }

        progress?(1.0)
    }

    private static func parseCentralDirectory(in data: Data) throws -> [CentralDirectoryEntry] {
        guard let eocdOffset = findEndOfCentralDirectory(in: data) else {
            throw PhononError(description: "Invalid ZIP archive: missing end of central directory")
        }

        let totalEntries = Int(try readUInt16LE(data, at: eocdOffset + 10))
        let centralDirectorySize = Int(try readUInt32LE(data, at: eocdOffset + 12))
        let centralDirectoryOffset = Int(try readUInt32LE(data, at: eocdOffset + 16))

        if totalEntries == 0xFFFF
            || centralDirectorySize == Int(UInt32.max)
            || centralDirectoryOffset == Int(UInt32.max) {
            throw PhononError(description: "ZIP64 archives are not supported")
        }

        guard centralDirectoryOffset >= 0,
              centralDirectorySize >= 0,
              centralDirectoryOffset + centralDirectorySize <= data.count else {
            throw PhononError(description: "Invalid ZIP archive: corrupt central directory bounds")
        }

        var entries: [CentralDirectoryEntry] = []
        entries.reserveCapacity(totalEntries)

        var cursor = centralDirectoryOffset
        let end = centralDirectoryOffset + centralDirectorySize

        for _ in 0..<totalEntries {
            guard cursor + 46 <= end else {
                throw PhononError(description: "Invalid ZIP archive: truncated central directory header")
            }
            let signature = try readUInt32LE(data, at: cursor)
            guard signature == centralDirectoryHeaderSignature else {
                throw PhononError(description: "Invalid ZIP archive: bad central directory signature")
            }

            let compressionMethod = try readUInt16LE(data, at: cursor + 10)
            let compressedSize = Int(try readUInt32LE(data, at: cursor + 20))
            let uncompressedSize = Int(try readUInt32LE(data, at: cursor + 24))
            let fileNameLength = Int(try readUInt16LE(data, at: cursor + 28))
            let extraLength = Int(try readUInt16LE(data, at: cursor + 30))
            let commentLength = Int(try readUInt16LE(data, at: cursor + 32))
            let externalAttributes = try readUInt32LE(data, at: cursor + 38)
            let localHeaderOffset = Int(try readUInt32LE(data, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + fileNameLength
            let nextCursor = nameEnd + extraLength + commentLength
            guard nextCursor <= end else {
                throw PhononError(description: "Invalid ZIP archive: truncated entry metadata")
            }

            let nameRange = (data.startIndex + nameStart)..<(data.startIndex + nameEnd)
            guard let name = String(data: data[nameRange], encoding: .utf8)
                ?? String(data: data[nameRange], encoding: .isoLatin1) else {
                throw PhononError(description: "Invalid ZIP archive: unreadable entry name")
            }

            let fileTypeBits = (externalAttributes >> 16) & 0xF000
            let isSymlink = fileTypeBits == 0xA000

            entries.append(
                CentralDirectoryEntry(
                    name: name,
                    compressionMethod: compressionMethod,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localHeaderOffset,
                    isSymlink: isSymlink
                )
            )
            cursor = nextCursor
        }

        return entries
    }

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        let minEOCDSize = 22
        let maxCommentLength = 65_535
        guard data.count >= minEOCDSize else { return nil }

        let searchStart = max(0, data.count - minEOCDSize - maxCommentLength)
        var offset = data.count - minEOCDSize
        while offset >= searchStart {
            if let sig = try? readUInt32LE(data, at: offset), sig == endOfCentralDirectorySignature {
                let commentLength = Int((try? readUInt16LE(data, at: offset + 20)) ?? 0)
                if offset + minEOCDSize + commentLength == data.count {
                    return offset
                }
            }
            offset -= 1
        }
        return nil
    }

    private static func localPayloadRange(in data: Data, entry: CentralDirectoryEntry) throws -> Range<Int> {
        let offset = entry.localHeaderOffset
        guard offset >= 0, offset + 30 <= data.count else {
            throw PhononError(description: "Invalid ZIP archive: bad local header offset for \(entry.name)")
        }
        let signature = try readUInt32LE(data, at: offset)
        guard signature == localFileHeaderSignature else {
            throw PhononError(description: "Invalid ZIP archive: bad local file signature for \(entry.name)")
        }

        let nameLength = Int(try readUInt16LE(data, at: offset + 26))
        let extraLength = Int(try readUInt16LE(data, at: offset + 28))
        let payloadStart = offset + 30 + nameLength + extraLength
        let payloadEnd = payloadStart + entry.compressedSize

        guard payloadStart >= 0, payloadEnd <= data.count else {
            throw PhononError(description: "Invalid ZIP archive: payload out of bounds for \(entry.name)")
        }
        return (data.startIndex + payloadStart)..<(data.startIndex + payloadEnd)
    }

    private static func inflateStream(
        from data: Data,
        range: Range<Int>,
        expectedSize: Int,
        to fileURL: URL
    ) throws {
        if expectedSize == 0 {
            try Data().write(to: fileURL, options: .atomic)
            return
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            try fm.removeItem(at: fileURL)
        }
        guard fm.createFile(atPath: fileURL.path, contents: nil) else {
            throw PhononError(description: "Could not create file \(fileURL.lastPathComponent)")
        }

        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }

        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummyPtr,
            dst_size: 0,
            src_ptr: UnsafePointer(dummyPtr),
            src_size: 0,
            state: nil
        )

        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw PhononError(description: "Failed to initialize deflate decoder")
        }
        defer { compression_stream_destroy(&stream) }

        var outputBuffer = [UInt8](repeating: 0, count: chunkSize)
        var totalWritten = 0

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                throw PhononError(description: "Archive data buffer is unavailable")
            }
            stream.src_ptr = baseAddress.advanced(by: range.lowerBound - data.startIndex)
            stream.src_size = range.count

            try outputBuffer.withUnsafeMutableBufferPointer { dstBuffer in
                guard let dstBase = dstBuffer.baseAddress else {
                    throw PhononError(description: "Output buffer is unavailable")
                }

                while true {
                    stream.dst_ptr = dstBase
                    stream.dst_size = dstBuffer.count

                    let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    let status = compression_stream_process(&stream, flags)

                    let produced = dstBuffer.count - stream.dst_size
                    if produced > 0 {
                        let outData = Data(bytesNoCopy: dstBase, count: produced, deallocator: .none)
                        try handle.write(contentsOf: outData)
                        totalWritten += produced
                    }

                    switch status {
                    case COMPRESSION_STATUS_OK:
                        if produced == 0 && stream.src_size == 0 {
                            throw PhononError(description: "Deflate stream stalled unexpectedly")
                        }
                    case COMPRESSION_STATUS_END:
                        return
                    default:
                        throw PhononError(description: "Deflate decompression failed")
                    }
                }
            }
        }

        guard totalWritten == expectedSize else {
            throw PhononError(
                description: "Decompressed size mismatch for \(fileURL.lastPathComponent): expected \(expectedSize), got \(totalWritten)"
            )
        }
    }

    private static func sanitize(entryPath: String) throws -> String {
        if entryPath.contains("\0") || entryPath.contains("\\") {
            throw PhononError(description: "Invalid character in archive entry path: \(entryPath)")
        }
        if entryPath.hasPrefix("/") {
            throw PhononError(description: "Absolute path not allowed in archive: \(entryPath)")
        }
        let components = entryPath.split(separator: "/", omittingEmptySubsequences: true)
        for component in components {
            if component == ".." {
                throw PhononError(description: "Path traversal not allowed in archive: \(entryPath)")
            }
        }
        return components.filter { $0 != "." }.joined(separator: "/")
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) throws -> UInt16 {
        let base = data.startIndex + offset
        guard offset >= 0, offset + 2 <= data.count else {
            throw PhononError(description: "Unexpected end of ZIP archive")
        }
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) throws -> UInt32 {
        let base = data.startIndex + offset
        guard offset >= 0, offset + 4 <= data.count else {
            throw PhononError(description: "Unexpected end of ZIP archive")
        }
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }
}
