import Accelerate
import AVFoundation
import Foundation
import Speech

/// One of the phone's voices; `id` is what the phone knows it by.
struct VoiceChoice: Identifiable, Hashable {
    var id, name, locale: String
    /// The heading it's listed under ("Female voices", "Male voices"); empty for none.
    var group = ""
}

/// The phone's own speech, recognition and synthesis both, as the web uses the
/// browser's: nothing goes through the server but the words. `SFSpeechRecognizer` on
/// the microphone through `AVAudioEngine` listens; `AVSpeechSynthesizer` speaks.
@MainActor
final class VoiceSpeech: NSObject {
    private let engine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var silence: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var speaking: CheckedContinuation<Void, Never>?
    private var onEnd: (() -> Void)?

    var isListening: Bool { request != nil }
    /// The microphone's sound in a few bands, low to high, 0…1, as it comes.
    var onBands: (([Float]) -> Void)?
    /// Each word as it is spoken aloud (the plain voice).
    var onWord: (() -> Void)?
    /// The robot voice's own sound in bands, as it plays.
    var onVoiceBands: (([Float]) -> Void)?
    /// How robotic the phone's voice is, 0…1 (the call's Robot slider).
    var robot = 0.0
    /// The robot voice's playback: the phone's speech, made robotic, on an engine of its own.
    private var voiceEngine: AVAudioEngine?
    private let voicePlayer = AVAudioPlayerNode()
    private var voiceFormat: AVAudioFormat?
    /// Counts up with each utterance (and each stop): late buffers of an old one are dropped.
    private var utterance = 0
    private var robotSpeaking = false
    nonisolated private let spectrum = Spectrum()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Get ready to listen and speak: permissions and the audio session. An error to
    /// show, or nil when ready. `onEnd` hears each listening session end by itself.
    func start(onEnd: @escaping () -> Void) async -> String? {
        self.onEnd = onEnd
        let speech = await Self.speechPermission()
        let microphone = await AVAudioApplication.requestRecordPermission()
        if speech == .denied || !microphone {
            return "Microphone access was refused. Allow it in Settings to talk."
        }
        guard speech == .authorized, let recognizer, recognizer.isAvailable else {
            return "This phone can’t listen right now: speech recognition is off or the microphone was refused."
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers])
            try session.setActive(true)
        } catch {
            return "This phone can’t listen right now: speech recognition is off or the microphone was refused."
        }
        return nil
    }

    nonisolated private static func speechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
    }

    /// One listening session; `onWords` hears partial results, then the final one. It
    /// ends by itself three seconds after the last word (or after a minute), and
    /// `start`'s `onEnd` is told.
    func listen(_ onWords: @escaping (String, Bool) -> Void) throws {
        guard request == nil, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw APIError(message: "No microphone to listen with", status: 0) }
        Self.feed(input, format: format, into: request, spectrum: spectrum) { [weak self] b in self?.onBands?(b) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.request = request
        generation += 1
        let mine = generation
        task = Self.recognize(recognizer, request) { [weak self] words, isFinal, ended in
            guard let self, self.generation == mine else { return }
            if let words, !words.isEmpty {
                onWords(words, isFinal)
                if !isFinal { self.armSilence() }
            }
            if ended {
                self.finish()
                self.onEnd?()
            }
        }
        limit?.cancel()
        limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, let self, self.generation == mine else { return }
            self.request?.endAudio()
        }
    }

    /// The microphone's audio, straight into the recognizer, off the main thread; its
    /// spectrum back to the main actor.
    nonisolated private static func feed(_ input: AVAudioInputNode, format: AVAudioFormat, into request: SFSpeechAudioBufferRecognitionRequest,
                                         spectrum: Spectrum, bands: @escaping @MainActor ([Float]) -> Void) {
        nonisolated(unsafe) let request = request
        let rate = format.sampleRate
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard let data = buffer.floatChannelData?[0] else { return }
            let b = spectrum.bands(data, count: Int(buffer.frameLength), rate: rate)
            if !b.isEmpty { Task { @MainActor in bands(b) } }
        }
    }

    /// The recognizer's answers, back on the main actor: the words so far, whether they
    /// are final, and whether the session is over.
    nonisolated private static func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                                              _ handle: @escaping @MainActor (String?, Bool, Bool) -> Void) -> SFSpeechRecognitionTask
    {
        recognizer.recognitionTask(with: request) { result, error in
            let words = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let ended = isFinal || error != nil
            Task { @MainActor in handle(words, isFinal, ended) }
        }
    }

    /// Three seconds without a new word ends what was said.
    private func armSilence() {
        silence?.cancel()
        let mine = generation
        silence = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.generation == mine else { return }
            self.request?.endAudio()
        }
    }

    private func finish() {
        silence?.cancel(); limit?.cancel()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        task = nil
    }

    func stopListening() {
        generation += 1
        task?.cancel()
        finish()
    }

    /// Returns when `text` has been spoken, or was stopped.
    func speak(_ text: String, voice: VoiceChoice?) async {
        let said = AVSpeechUtterance(string: text)
        if let voice, let v = AVSpeechSynthesisVoice(identifier: voice.id) {
            said.voice = v
        } else {
            said.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier(.bcp47))
        }
        utterance += 1
        let mine = utterance
        guard robot > 0.01 else {
            robotSpeaking = false
            await withCheckedContinuation { c in
                speaking?.resume()
                speaking = c
                synthesizer.speak(said)
            }
            return
        }
        // The robot voice: the speech rendered to buffers, made robotic, then played.
        robotSpeaking = true
        var fx: RobotVoiceFX?
        said.pitchMultiplier = Float(1 + RobotVoiceFX.maxPitch * min(1, robot))
        let amount = robot
        var queued = 0
        var finished = false
        await withCheckedContinuation { c in
            speaking?.resume()
            speaking = c
            synthesizer.write(said) { buffer in
                // Copied here (the buffer is the synthesizer's), handled in order on main.
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                let samples = Self.samples(pcm)
                let rate = pcm.format.sampleRate
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.utterance == mine else { return }
                        if samples.isEmpty {
                            finished = true
                            if queued == 0 { self.spoke() }
                            return
                        }
                        if fx == nil { fx = RobotVoiceFX(amount: amount, rate: rate) }
                        guard let out = self.robotBuffer(fx!.process(samples), rate: rate) else { return }
                        queued += 1
                        self.voicePlayer.scheduleBuffer(out) {
                            DispatchQueue.main.async {
                                MainActor.assumeIsolated {
                                    guard self.utterance == mine else { return }
                                    queued -= 1
                                    if finished && queued == 0 { self.spoke() }
                                }
                            }
                        }
                        if !self.voicePlayer.isPlaying { self.voicePlayer.play() }
                    }
                }
            }
        }
    }

    /// The first channel of a speech buffer as floats, whatever the synthesizer gave.
    nonisolated private static func samples(_ pcm: AVAudioPCMBuffer) -> [Float] {
        let n = Int(pcm.frameLength)
        guard n > 0 else { return [] }
        if let f = pcm.floatChannelData { return Array(UnsafeBufferPointer(start: f[0], count: n)) }
        if let i = pcm.int16ChannelData { return (0..<n).map { Float(i[0][$0]) / 32768 } }
        if let i = pcm.int32ChannelData { return (0..<n).map { Float(i[0][$0]) / 2_147_483_648 } }
        return []
    }

    /// A buffer of robot voice for the player, starting the engine on the first one (and
    /// again for a new sample rate).
    private func robotBuffer(_ samples: [Float], rate: Double) -> AVAudioPCMBuffer? {
        if voiceFormat?.sampleRate != rate || voiceEngine?.isRunning != true {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return nil }
            voiceEngine?.stop()
            let engine = voiceEngine ?? AVAudioEngine()
            if voiceEngine == nil { engine.attach(voicePlayer) }
            engine.disconnectNodeOutput(voicePlayer)
            engine.connect(voicePlayer, to: engine.mainMixerNode, format: format)
            // Its own sound, in bands, for the glow while it speaks.
            engine.mainMixerNode.removeTap(onBus: 0)
            Self.listen(to: engine.mainMixerNode, spectrum: spectrum) { [weak self] b in self?.onVoiceBands?(b) }
            voiceEngine = engine
            voiceFormat = format
            do { try engine.start() } catch { return nil }
        }
        guard let format = voiceFormat, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let dst = out.floatChannelData else { return nil }
        out.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { dst[0].update(from: $0.baseAddress!, count: samples.count) }
        return out
    }

    nonisolated private static func listen(to node: AVAudioMixerNode, spectrum: Spectrum, bands: @escaping @MainActor ([Float]) -> Void) {
        let rate = node.outputFormat(forBus: 0).sampleRate
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let data = buffer.floatChannelData?[0] else { return }
            let b = spectrum.bands(data, count: Int(buffer.frameLength), rate: rate)
            if !b.isEmpty { Task { @MainActor in bands(b) } }
        }
    }

    func stopSpeaking() {
        utterance += 1
        synthesizer.stopSpeaking(at: .immediate)
        voicePlayer.stop()
        speaking?.resume()
        speaking = nil
    }

    /// The phone's voices in its language, by name.
    func voices() -> [VoiceChoice] {
        let language = (Locale.current.language.languageCode?.identifier ?? "en").lowercased()
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(language) }
            .map { VoiceChoice(id: $0.identifier, name: $0.name, locale: $0.language) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// The earpiece, as in a phone call, or the loudspeaker.
    func setEarpiece(_ on: Bool) {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .duckOthers]
        if !on { options.insert(.defaultToSpeaker) }
        try? session.setCategory(.playAndRecord, mode: on ? .voiceChat : .default, options: options)
        try? session.overrideOutputAudioPort(on ? .none : .speaker)
    }

    func close() {
        onEnd = nil
        stopListening()
        stopSpeaking()
        voiceEngine?.mainMixerNode.removeTap(onBus: 0)
        voiceEngine?.stop()
        voiceEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    fileprivate func spoke() {
        speaking?.resume()
        speaking = nil
    }

    /// The synthesizer finished: the plain voice is done; the robot voice is done when
    /// its last buffer has played, not when it was written.
    fileprivate func synthesized() {
        if !robotSpeaking { spoke() }
    }
}

extension VoiceSpeech: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        // The robot voice reports its real sound instead (`onVoiceBands`).
        Task { @MainActor in if !self.robotSpeaking { self.onWord?() } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.synthesized() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.synthesized() }
    }
}

/// Text as it should be read aloud: no markdown, no URLs read letter by letter.
func voiceForSpeech(_ text: String) -> String {
    var s = text
    func re(_ pattern: String, _ template: String) {
        s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
    re("```[\\s\\S]*?```", " (code) ")
    re("`([^`]*)`", "$1")
    re("\\[([^\\]]+)\\]\\([^)]+\\)", "$1")
    re("https?://\\S+", " (a link) ")
    re("[*_#>|]+", " ")
    re("(?m)^\\s*[-•]\\s+", "")
    re("\\s+", " ")
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// A voice's spectrum in five bands, from a window of microphone samples: an FFT, the
/// bins summed into bands spaced as the ear hears them, each made 0…1 by loudness.
nonisolated final class Spectrum: @unchecked Sendable {
    private let n = 1024
    private let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 1024, isHalfWindow: false)
    /// Band edges, in Hz: a voice's body, its vowels, and the bite of its consonants.
    private let edges: [Double] = [90, 250, 600, 1400, 3000, 7000]

    func bands(_ samples: UnsafePointer<Float>, count: Int, rate: Double) -> [Float] {
        guard let fft, count >= n, rate > 0 else { return [] }
        var input = [Float](UnsafeBufferPointer(start: samples, count: n))
        vDSP.multiply(input, window, result: &input)
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                input.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                }
                fft.forward(input: split, output: &split)
                vDSP.absolute(split, result: &mags)
            }
        }
        let hzPerBin = rate / Double(n)
        return (0..<(edges.count - 1)).map { i in
            let lo = max(1, Int(edges[i] / hzPerBin)), hi = min(n / 2, max(lo + 1, Int(edges[i + 1] / hzPerBin)))
            let mean = mags[lo..<hi].reduce(0, +) / Float(hi - lo)
            // Room hush around −75 dB, a raised voice near −25: spread over 0…1.
            let db = 20 * log10(max(mean / Float(n), 1e-9))
            return min(1, max(0, (db + 75) / 50))
        }
    }
}
