import AVFoundation
import Foundation
import UIKit

@MainActor
protocol VoiceSynthesizing: AnyObject {
    var isSpeaking: Bool { get }
    var statusDescription: String { get }
    var isModelReady: Bool { get }
    var isPreparing: Bool { get }
    var downloadProgress: Double? { get }
    var availableVoices: [String] { get }
    var selectedVoiceName: String { get }
    var lastTTFAMilliseconds: Int? { get }
    var playbackRate: Float { get set }

    func prepareModels() async
    func setVoice(_ name: String) async
    func speak(
        _ text: String,
        onStart: @escaping @MainActor () -> Void,
        onFinish: @escaping @MainActor () -> Void
    )
    func stop(onStopped: (@MainActor () -> Void)?)
}

@MainActor
final class AppleVoiceSynthesizer: NSObject, VoiceSynthesizing, AVSpeechSynthesizerDelegate {
    private let speaker = AVSpeechSynthesizer()
    private var preferredVoiceID: String
    private var activeUtteranceID: ObjectIdentifier?
    private var activeStartedAt: Date?
    private var activeOnStart: (@MainActor () -> Void)?
    private var activeOnFinish: (@MainActor () -> Void)?
    private var pendingStop: (id: ObjectIdentifier, callback: (@MainActor () -> Void)?)?

    private(set) var isSpeaking = false
    private(set) var lastTTFAMilliseconds: Int?
    var playbackRate: Float = 1.08

    let isModelReady = true
    let isPreparing = false
    let downloadProgress: Double? = nil

    init(voiceIdentifier: String = "") {
        self.preferredVoiceID = voiceIdentifier
        super.init()
        speaker.delegate = self
        speaker.usesApplicationAudioSession = false
    }

    private static func sortedEnglishVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter {
                $0.language.hasPrefix("en-")
                    && $0.voiceTraits.isEmpty
                    && $0.identifier.hasPrefix("com.apple.")
            }
            .sorted {
                if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
                if ($0.language == "en-GB") != ($1.language == "en-GB") { return $0.language == "en-GB" }
                return $0.name < $1.name
            }
    }

    var availableVoices: [String] {
        Self.sortedEnglishVoices().map(\.identifier)
    }

    private var resolvedVoice: AVSpeechSynthesisVoice? {
        let voices = Self.sortedEnglishVoices()
        if !preferredVoiceID.isEmpty,
           let match = voices.first(where: { $0.identifier == preferredVoiceID }) {
            return match
        }
        return voices.first { $0.language == "en-GB" && $0.quality != .default }
            ?? voices.first { $0.language == "en-US" && $0.quality != .default }
            ?? voices.first { $0.language == "en-GB" }
            ?? voices.first { $0.language == "en-US" }
            ?? AVSpeechSynthesisVoice(language: "en-GB")
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    var selectedVoiceName: String {
        resolvedVoice?.identifier ?? preferredVoiceID
    }

    var statusDescription: String {
        if let name = resolvedVoice?.name, !name.isEmpty {
            return "Ready · \(name)"
        }
        return "Ready"
    }

    func prepareModels() async {}

    func setVoice(_ name: String) async {
        preferredVoiceID = name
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

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = resolvedVoice
        let clamped = max(0.85, min(1.45, playbackRate))
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * clamped))

        let id = ObjectIdentifier(utterance)
        activeUtteranceID = id
        activeStartedAt = Date()
        activeOnStart = onStart
        activeOnFinish = onFinish
        isSpeaking = true
        speaker.speak(utterance)
    }

    func stop(onStopped: (@MainActor () -> Void)?) {
        let cancelledID = activeUtteranceID
        activeUtteranceID = nil
        activeStartedAt = nil
        activeOnStart = nil
        activeOnFinish = nil
        isSpeaking = false

        guard let cancelledID else {
            pendingStop = nil
            onStopped?()
            return
        }

        pendingStop = (id: cancelledID, callback: onStopped)
        if !speaker.stopSpeaking(at: .immediate) {
            let callback = pendingStop?.callback
            pendingStop = nil
            callback?()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didStart utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        let now = Date()
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == id else { return }
            if let startedAt = self.activeStartedAt {
                self.lastTTFAMilliseconds = Int(now.timeIntervalSince(startedAt) * 1000)
            }
            let callback = self.activeOnStart
            self.activeOnStart = nil
            callback?()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == id else { return }
            self.activeUtteranceID = nil
            self.activeStartedAt = nil
            self.activeOnStart = nil
            let callback = self.activeOnFinish
            self.activeOnFinish = nil
            self.isSpeaking = false
            callback?()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let pending = self.pendingStop, pending.id == id {
                self.pendingStop = nil
                pending.callback?()
                return
            }
            guard self.activeUtteranceID == id else { return }
            self.activeUtteranceID = nil
            self.activeStartedAt = nil
            self.activeOnStart = nil
            let callback = self.activeOnFinish
            self.activeOnFinish = nil
            self.isSpeaking = false
            callback?()
        }
    }
}

@MainActor
enum WorkoutFeedbackCue {
    private static let wakeGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func wake(enabled: Bool) {
        guard enabled else { return }
        wakeGenerator.impactOccurred()
    }

    static func logged(enabled: Bool) {
        guard enabled else { return }
        notificationGenerator.notificationOccurred(.success)
    }

    static func error(enabled: Bool) {
        guard enabled else { return }
        notificationGenerator.notificationOccurred(.warning)
    }
}
