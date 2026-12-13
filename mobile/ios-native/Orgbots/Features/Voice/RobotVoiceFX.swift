import AVFoundation
import Foundation

/// The robot voice on the phone, the same as the server's (`voice/orgbots_voice/robot.py`),
/// for calls in the phone's own voice: a warble, the pitch wobbling a little, fast over
/// slow, as a modern robot's chirps do. No old robot's buzz or tin can. The raised pitch is
/// the phone voice's own (`pitchMultiplier`), so the pace stays.
///
/// Its clock and history carry from one chunk of speech to the next, so the seams never
/// click. `amount` 0 is the plain voice; 1 is the most robotic.
nonisolated final class RobotVoiceFX {
    static let warbleHz = 6.5, warbleDepth = 0.034
    static let driftHz = 1.1, driftDepth = 0.02
    static let maxPitch = 0.22

    let amount: Double
    private let rate: Double
    private var warbleT = 0
    private let swing: (Double, Double)
    private var warbleTail: [Float]

    /// How much higher the voice is at this amount.
    var pitch: Float { Float(1 + Self.maxPitch * amount) }

    init(amount: Double, rate: Double) {
        self.amount = min(1, max(0, amount))
        self.rate = rate
        let fast = Self.warbleDepth * self.amount * rate / (2 * .pi * Self.warbleHz)
        let slow = Self.driftDepth * self.amount * rate / (2 * .pi * Self.driftHz)
        swing = (fast, slow)
        warbleTail = [Float](repeating: 0, count: Int(2 * (fast + slow)) + 4)
    }

    /// A chunk of samples in −1…1, made robotic; the same length.
    func process(_ x: [Float]) -> [Float] {
        guard amount > 0, !x.isEmpty else { return x }
        return warble(x)
    }

    private func warble(_ x: [Float]) -> [Float] {
        let (fast, slow) = swing
        guard fast + slow > 0 else { return x }
        let joined = warbleTail + x
        let base = fast + slow + 2
        var out = [Float](repeating: 0, count: x.count)
        for i in 0..<x.count {
            let s = Double(warbleT + i) / rate
            let delay = base + fast * sin(2 * .pi * Self.warbleHz * s) + slow * sin(2 * .pi * Self.driftHz * s)
            // Read between samples, the voice a swinging distance behind.
            let at = Double(warbleTail.count + i) - delay
            let lo = max(0, Int(at)), hi = min(joined.count - 1, lo + 1)
            let f = Float(at - Double(lo))
            out[i] = joined[lo] * (1 - f) + joined[hi] * f
        }
        warbleT += x.count
        warbleTail = Array(joined.suffix(warbleTail.count))
        return out
    }
}
