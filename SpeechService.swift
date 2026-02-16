import Foundation
import Speech
import AVFoundation

enum VoiceState: Equatable {
    case idle
    case listening
    case processing
    case speaking
}

struct VoiceOption: Identifiable, Hashable {
    let id: String          // AVSpeechSynthesisVoice.identifier
    let name: String
    let language: String
    let quality: String     // "default", "enhanced", "premium"
}

class SpeechService: NSObject, ObservableObject {
    @Published var voiceState: VoiceState = .idle
    @Published var transcript: String = ""
    @Published var audioLevel: CGFloat = 0

    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private var silenceTimer: Timer?

    // Voice customization (loaded from profile)
    var voiceIdentifier: String?   // nil = system default
    var speakingRate: Float = 0.93 // multiplier of default rate
    var pitchMultiplier: Float = 1.06
    var humanizedMode: Bool = true
    var fillersEnabled: Bool = true

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Permissions

    func requestPermissions() async -> Bool {
        let speechAuth = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechAuth == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    // MARK: - Listening

    func startListening() {
        guard voiceState == .idle, speechRecognizer?.isAvailable == true else { return }

        recognitionTask?.cancel()
        recognitionTask = nil
        silenceTimer?.invalidate()

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch { return }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if speechRecognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        recognitionRequest = request

        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    self.resetSilenceTimer()
                }
                if error != nil || (result?.isFinal ?? false) {
                    if self.voiceState == .listening {
                        self.finishListening()
                    }
                }
            }
        }

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.recognitionRequest?.append(buffer)
            let level = Self.rmsLevel(buffer)
            DispatchQueue.main.async { self?.audioLevel = level }
        }

        audioEngine.prepare()
        do { try audioEngine.start() } catch { return }

        transcript = ""
        voiceState = .listening
    }

    func stopListening() {
        guard voiceState == .listening else { return }
        finishListening()
    }

    // MARK: - Speaking

    func speak(_ text: String) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch { /* best effort */ }

        voiceState = .speaking

        if humanizedMode {
            speakHumanized(text)
        } else {
            let utterance = makeUtterance(text)
            synthesizer.speak(utterance)
        }
    }

    // MARK: - Humanized speech

    private func speakHumanized(_ text: String) {
        if fillersEnabled, shouldAddFiller(to: text) {
            let filler = fillerPhrase()
            let utterance = makeUtterance(filler)
            utterance.rate *= 0.95
            utterance.preUtteranceDelay = 0.05
            utterance.postUtteranceDelay = 0.08
            synthesizer.speak(utterance)
        }
        let sentences = splitSentences(text)
        for (index, sentence) in sentences.enumerated() {
            let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Add a micro-pause between sentences
            if index > 0 {
                let pause = AVSpeechUtterance(string: " ")
                pause.rate = AVSpeechUtteranceDefaultSpeechRate
                pause.preUtteranceDelay = TimeInterval.random(in: 0.15...0.45)
                pause.volume = 0
                synthesizer.speak(pause)
            }

            let utterance = makeUtterance(trimmed)
            // Subtle per-sentence variation for natural cadence
            utterance.rate *= Float.random(in: 0.95...1.05)
            utterance.pitchMultiplier *= Float.random(in: 0.97...1.03)

            // Slightly slow down the first sentence (warm start)
            if index == 0 {
                utterance.rate *= 0.97
            }
            // Slightly slow the last sentence (natural wind-down)
            if index == sentences.count - 1 {
                utterance.rate *= 0.96
                utterance.postUtteranceDelay = 0.1
            }

            synthesizer.speak(utterance)
        }
    }

    private func makeUtterance(_ text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)

        if let id = voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: id) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        }

        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * speakingRate
        utterance.pitchMultiplier = pitchMultiplier
        return utterance
    }

    private func splitSentences(_ text: String) -> [String] {
        var results: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sub, _, _, _ in
            if let s = sub { results.append(s) }
        }
        if results.isEmpty { results.append(text) }
        return results
    }

    private func shouldAddFiller(to text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 40 else { return false }
        let lower = trimmed.lowercased()
        let blockedPrefixes = ["okay", "alright", "sure", "got it", "thanks", "hey", "hi", "hmm", "well"]
        if blockedPrefixes.contains(where: { lower.hasPrefix($0) }) { return false }
        if lower.hasPrefix("http") { return false }
        return Double.random(in: 0...1) < 0.22
    }

    private func fillerPhrase() -> String {
        let options = ["Hmm...", "Okay...", "Alright...", "Let me think...", "So..."]
        return options[Int.random(in: 0..<options.count)]
    }

    // MARK: - Available voices

    static func availableVoices(language: String = "en") -> [VoiceOption] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                return lhs.name < rhs.name
            }
            .map { voice in
                let q: String
                switch voice.quality {
                case .premium:  q = "premium"
                case .enhanced: q = "enhanced"
                default:        q = "default"
                }
                return VoiceOption(id: voice.identifier, name: voice.name, language: voice.language, quality: q)
            }
    }

    func loadProfileSettings(from db: ClawdDatabase) {
        voiceIdentifier = {
            let v = db.getProfile(key: "voice_identifier", default: "")
            return v.isEmpty ? nil : v
        }()
        speakingRate = Float(db.getProfile(key: "voice_rate", default: "0.93")) ?? 0.93
        pitchMultiplier = Float(db.getProfile(key: "voice_pitch", default: "1.06")) ?? 1.06
        humanizedMode = db.getProfile(key: "voice_humanized", default: "on") == "on"
        fillersEnabled = db.getProfile(key: "voice_fillers", default: "on") == "on"
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
        voiceState = .idle
    }

    func reset() {
        stopSpeaking()
        silenceTimer?.invalidate()
        silenceTimer = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        transcript = ""
        audioLevel = 0
        voiceState = .idle
    }

    // MARK: - Private

    private func finishListening() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        audioLevel = 0
        voiceState = .processing
    }

    private func resetSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.voiceState == .listening else { return }
                self.finishListening()
            }
        }
    }

    static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let data = buffer.floatChannelData else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<count { let s = data[0][i]; sum += s * s }
        let rms = sqrt(sum / Float(count))
        let db = 20 * log10(max(rms, 1e-6))
        return CGFloat(max(0, min(1, (db + 50) / 50)))
    }
}

extension SpeechService: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.voiceState = .idle }
    }
}
