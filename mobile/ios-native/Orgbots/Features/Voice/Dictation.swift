import AVFoundation
import Speech
import SwiftUI

/// Speech to text for the composer, with the iPhone's own recognizer — the one the
/// keyboard's dictation uses, on the phone where it can be. It listens until it is
/// stopped (no cut-off on a pause), writes the words into the message as they come,
/// and reports the microphone's level for the waveform.
@MainActor
@Observable
final class Dictation {
    /// Listening now.
    private(set) var active = false
    /// The microphone's level, 0…1, smoothed: drives the bars.
    private(set) var level: CGFloat = 0
    var error: String?

    /// Made on the first dictation, not with the composer (which SwiftUI makes again and
    /// again as the chat redraws).
    @ObservationIgnored private var engine: AVAudioEngine?
    /// Between the tap and the microphone being ready: a second tap, or a stop, waits.
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var cancelled = false
    /// Sessions in a row that ended in an error with no words: past a few, it gives up
    /// rather than start one after another.
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest? {
        didSet { current.set(request) }
    }
    /// The same request, for the audio thread.
    @ObservationIgnored private let current = RequestBox()
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var generation = 0
    /// The words of the sessions already finished in this dictation; the recognizer
    /// starts a new one after a long pause, and those words must stay.
    @ObservationIgnored private var done = ""
    @ObservationIgnored private var onText: ((String) -> Void)?

    /// Start listening; `onText` hears all the words so far, each time they change.
    func start(onText: @escaping (String) -> Void) async {
        guard !active, !starting else { return }
        starting = true
        cancelled = false
        defer { starting = false }
        error = nil
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard speech == .authorized, microphone else {
            error = "Allow the microphone and speech recognition in Settings to dictate."
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            error = "Dictation isn’t available right now."
            return
        }
        // Stopped while it was asking for permission.
        if cancelled { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            self.error = "The microphone couldn’t be used."
            return
        }
        self.onText = onText
        done = ""
        failures = 0
        active = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        do { try session(recognizer) } catch {
            self.error = "The microphone couldn’t be used."
            stop()
        }
    }

    /// One recognition session over the running microphone.
    private func session(_ recognizer: SFSpeechRecognizer) throws {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request
        let engine = self.engine ?? AVAudioEngine()
        self.engine = engine
        if !engine.isRunning {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { throw URLError(.cannotOpenFile) }
            Self.feed(input, format: format, into: current) { [weak self] level in self?.heard(level) }
            engine.prepare()
            try engine.start()
        }
        generation += 1
        let mine = generation
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let failed = error != nil
            let ended = (result?.isFinal ?? false) || failed
            Task { @MainActor in
                guard let self, self.active, self.generation == mine else { return }
                if let words { self.onText?(Self.join(self.done, words)) }
                if ended {
                    // A pause long enough to end the session: keep its words, go on.
                    if let words { self.done = Self.join(self.done, words) }
                    self.failures = words == nil && failed ? self.failures + 1 : 0
                    if self.failures >= 3 {
                        self.error = "Dictation stopped: the phone couldn’t make out any words."
                        self.stop()
                        return
                    }
                    do { try self.session(recognizer) } catch { self.stop() }
                }
            }
        }
    }

    /// The microphone into whichever request is current, off the main thread; its level
    /// back to the main actor.
    nonisolated private static func feed(_ input: AVAudioInputNode, format: AVAudioFormat, into box: RequestBox,
                                         level: @escaping @MainActor (Float) -> Void) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            box.get()?.append(buffer)
            var sum: Float = 0
            let count = Int(buffer.frameLength)
            if let data = buffer.floatChannelData?[0] {
                for i in 0..<count { sum += data[i] * data[i] }
            }
            let rms = count > 0 ? sqrt(sum / Float(count)) : 0
            Task { @MainActor in level(rms) }
        }
    }

    private func heard(_ rms: Float) {
        guard active else { return }
        // Speech sits around −50…−10 dB: spread that over 0…1.
        let db = 20 * log10(max(rms, 0.000_01))
        let target = CGFloat(min(1, max(0, (db + 52) / 40)))
        level = level * 0.55 + target * 0.45
    }

    private static func join(_ a: String, _ b: String) -> String {
        a.isEmpty ? b : b.isEmpty ? a : a + " " + b
    }

    /// Stop listening; the words stay where they were written.
    func stop() {
        if starting { cancelled = true }
        guard let engine, active || engine.isRunning else { return }
        generation += 1
        active = false
        level = 0
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        onText = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

/// The current recognition request, handed to the audio thread under a lock.
nonisolated final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    func set(_ r: SFSpeechAudioBufferRecognitionRequest?) { lock.withLock { request = r } }
    func get() -> SFSpeechAudioBufferRecognitionRequest? { lock.withLock { request } }
}

/// Bars that rise with the voice, as a recording shows it.
struct DictationBars: View {
    var level: CGFloat
    var color: Color
    private static let shape: [CGFloat] = [0.45, 0.8, 1, 0.7, 0.5]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(Self.shape.indices, id: \.self) { i in
                    let wobble = 0.75 + 0.25 * sin(t * 9 + Double(i) * 1.7)
                    Capsule().fill(color)
                        .frame(width: 3, height: 4 + 14 * Self.shape[i] * max(0.12, level) * wobble)
                }
            }
            .frame(height: 20)
            .animation(.easeOut(duration: 0.08), value: level)
        }
    }
}
