import AVFoundation
import Foundation

/// The small sounds of a call, so it feels live between the words: a robot's chirp when
/// it connects, a short one as your words go to the bot, quiet beep-boop chatter now and
/// then while it thinks, a tick for each step it takes, a low burble at the end.
///
/// The sounds are a robot's own noises (`Resources/robot-noises.m4a`: ten of them, each a
/// warbling, stepping chirp), cut apart once with soft edges and played quietly on an
/// engine of their own, over whatever voice the call uses. The engine is made on the first
/// sound, so a call screen that never makes one costs nothing.
@MainActor
final class CallTones {
    private var engine: AVAudioEngine?
    private let shots = AVAudioPlayerNode()
    private let chatter = AVAudioPlayerNode()
    private var thinkingOn = false
    private var murmur: Task<Void, Never>?
    private var changes: NSObjectProtocol?
    private var closed = false

    // MARK: what the call does

    func connected() { play(.hello, volume: 0.26) }

    /// Your words went to the bot.
    func sent() { play(.sent, volume: 0.2) }

    /// The bot took a step (ran a command, opened a page…) while you wait.
    func step() { play(.step, volume: 0.13, trim: 0.3) }

    /// The bot is about to speak: its voice says it all, so nothing here.
    func speaking() {}

    /// The bot is thinking or working: now and then, a quiet chirp of its own.
    func thinking(_ on: Bool) {
        guard on != thinkingOn, !closed else { return }
        thinkingOn = on
        murmur?.cancel()
        murmur = nil
        guard on else {
            // What is playing finishes on its own; nothing new starts.
            return
        }
        murmur = Task { [weak self] in
            // A moment first: a quick answer needs no chatter.
            try? await Task.sleep(for: .milliseconds(900))
            var last: RobotNoises.Piece?
            while !Task.isCancelled {
                guard let self, self.thinkingOn else { return }
                let piece = RobotNoises.chatter.filter { $0 != last }.randomElement()!
                last = piece
                let length = self.mumble(piece)
                // Its length, then a pause of a second or two: never a stream.
                try? await Task.sleep(for: .seconds(length + Double.random(in: 1.1...2.6)))
            }
        }
    }

    /// The call ended: a low burble, then quiet for good.
    func hangUp() {
        guard !closed else { return }
        thinking(false)
        play(.bye, volume: 0.24)
        closed = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            self?.stop()
        }
    }

    func stop() {
        closed = true
        murmur?.cancel()
        murmur = nil
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        shots.stop()
        chatter.stop()
        engine?.stop()
        engine = nil
    }

    // MARK: playing

    private func play(_ piece: RobotNoises.Piece, volume: Float, trim: Double? = nil) {
        guard !closed, ready(), let buffer = RobotNoises.shared.buffer(piece, upTo: trim) else { return }
        shots.volume = volume
        shots.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !shots.isPlaying { shots.play() }
    }

    /// One chirp of the thinking chatter, quiet; returns how long it lasts.
    private func mumble(_ piece: RobotNoises.Piece) -> Double {
        guard !closed, ready(), let buffer = RobotNoises.shared.buffer(piece) else { return 1 }
        chatter.volume = Float.random(in: 0.07...0.11)
        chatter.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !chatter.isPlaying { chatter.play() }
        return Double(buffer.frameLength) / buffer.format.sampleRate
    }

    /// The engine running, made on first use; false when the phone won't play.
    private func ready() -> Bool {
        if let engine, engine.isRunning { return true }
        guard let format = RobotNoises.shared.format else { return false }
        let engine = self.engine ?? make(format)
        do { try engine.start() } catch { return false }
        return true
    }

    private func make(_ format: AVAudioFormat) -> AVAudioEngine {
        let engine = AVAudioEngine()
        engine.attach(shots)
        engine.attach(chatter)
        engine.connect(shots, to: engine.mainMixerNode, format: format)
        engine.connect(chatter, to: engine.mainMixerNode, format: format)
        self.engine = engine
        // A route change (earpiece, headphones) stops the engine: start it again.
        changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                _ = self.ready()
            }
        }
        return engine
    }
}

/// The robot's noises, read once from the bundled recording and cut into its pieces.
@MainActor
final class RobotNoises {
    static let shared = RobotNoises()

    /// Each noise by what it is for; the times are where it sits in the recording.
    enum Piece: CaseIterable {
        case low, bright, long, warble, deep, chirp, short, rising, bye, twitter
        static let hello = Piece.warble
        static let sent = Piece.bright
        static let step = Piece.chirp

        /// Seconds in the recording, a little either side of the sound.
        var span: (Double, Double) {
            switch self {
            case .low: (0.04, 0.80)
            case .bright: (1.44, 2.02)
            case .long: (2.40, 4.28)
            case .warble: (4.64, 5.60)
            case .deep: (6.00, 7.24)
            case .chirp: (7.86, 8.50)
            case .short: (9.00, 9.74)
            case .rising: (10.14, 12.04)
            case .bye: (12.46, 13.78)
            case .twitter: (14.26, 15.58)
            }
        }
    }

    /// The ones the bot mutters while it thinks: the shorter, softer ones.
    static let chatter: [Piece] = [.low, .short, .twitter, .deep, .warble]

    private(set) var format: AVAudioFormat?
    private var whole: AVAudioPCMBuffer?
    private var cut: [Piece: AVAudioPCMBuffer] = [:]

    private init() {
        guard let url = Bundle.main.url(forResource: "robot-noises", withExtension: "m4a"),
              let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil else { return }
        format = file.processingFormat
        whole = buffer
    }

    /// The piece as its own buffer, with 15 ms fades so it never clicks; cut at `upTo`
    /// seconds (with a longer fade) for a shorter version.
    func buffer(_ piece: Piece, upTo: Double? = nil) -> AVAudioPCMBuffer? {
        if upTo == nil, let b = cut[piece] { return b }
        guard let whole, let format, let src = whole.floatChannelData else { return nil }
        let rate = format.sampleRate
        let start = Int(piece.span.0 * rate)
        var end = min(Int(whole.frameLength), Int(piece.span.1 * rate))
        if let upTo { end = min(end, start + Int(upTo * rate)) }
        let count = end - start
        guard count > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let dst = out.floatChannelData else { return nil }
        out.frameLength = AVAudioFrameCount(count)
        let fadeIn = Int(0.015 * rate), fadeOut = Int((upTo == nil ? 0.015 : 0.08) * rate)
        for ch in 0..<Int(format.channelCount) {
            for i in 0..<count {
                var g: Float = 1
                if i < fadeIn { g = Float(i) / Float(fadeIn) }
                if i > count - fadeOut { g = min(g, Float(count - i) / Float(fadeOut)) }
                dst[ch][i] = src[ch][start + i] * g
            }
        }
        if upTo == nil { cut[piece] = out }
        return out
    }
}
