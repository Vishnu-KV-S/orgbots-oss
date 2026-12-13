import AVFoundation
import CoreMotion
import SwiftUI

/// Talk to a bot hands-free: what you say is sent, each reply read aloud.
///
/// A voice chat with one bot, as on the web. What the person says becomes a message
/// (marked as spoken, so the bot answers in a few spoken sentences) and each new reply
/// is read aloud. A phone's recognizer has no echo cancellation: left listening, it
/// would hear the bot through the speaker and cut it off. So the microphone rests while
/// the bot speaks, and Interrupt cuts it short. Hanging up leaves a card in the
/// conversation; every turn of the call is already there as a message.
///
/// It uses the open conversation's own `Conversation`, so nothing polls twice.
struct VoiceCallView: View {
    let bot: Bot
    let conversation: Conversation

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var call: VoiceCallModel?
    @State private var pickingVoice = false
    @State private var phoneTurn = PhoneTurn()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let call = call ?? VoiceCallModel.placeholder
        let look = Look.resolve(id: bot.id, saved: bot.appearance)
        let glow = Self.glow(look)
        ZStack {
            // A call's screen: dark, lit faintly from the top in the bot's own colour.
            Color.black.ignoresSafeArea()
            // The sound of the call, rising from the foot behind the call's buttons.
            SpectrumGlow(meter: call.meter, color: glow, fromBottom: true)
                .frame(height: 340)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Who, and for how long — as a phone call shows it.
                VStack(spacing: 6) {
                    Text(bot.name)
                        .font(.system(size: 34)).tracking(-0.4)
                        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                    CallClock(since: call.connectedAt ?? call.started, connected: call.ready && !call.connecting,
                              failed: call.error != nil && !call.ready)
                }
                .padding(.top, 40)

                Spacer(minLength: 16)

                // Its feelings (a smile when the call connects, a start when talked over) and
                // a breath with its own voice, turning with the phone.
                Bot3D(botId: bot.id, appearance: bot.appearance, mood: mood(call), size: 210, interactive: true,
                      act: call.act, actCount: call.actCount, turn: reduceMotion ? nil : phoneTurn.head)
                    .scaleEffect(1 + (call.phase == .speaking ? 0.05 * call.botLevel : 0), anchor: .bottom)
                    .animation(.easeOut(duration: 0.14), value: call.botLevel)
                    .modifier(HeadGlow(color: glow, active: call.phase == .speaking
                        || (call.phase == .listening && (!call.heard.isEmpty || call.youLevel > 0.15))))
                    .frame(height: 260)

                VoiceStatusLine(text: status(call), waiting: call.phase == .waiting,
                                heard: call.phase == .listening && !call.heard.isEmpty)
                    .padding(.horizontal, 12).padding(.top, 8)

                if let error = call.error {
                    BotDetailsNotice(error)
                        .onTapGesture { withAnimation(.smooth) { call.error = nil } }
                        .padding(.top, 10)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                Spacer(minLength: 24)

                // The call's buttons, round with their names under them, in Liquid Glass.
                GlassEffectContainer(spacing: 20) {
                HStack(spacing: 0) {
                    CallControl(icon: .micOff, label: "Mute",
                                on: call.phase == .paused, enabled: !(call.error != nil && !call.ready)) { call.togglePause() }
                    CallControl(icon: call.speaker ? .speakerHigh : .speakerLow, label: "Speaker",
                                on: call.speaker, enabled: call.ready) { call.toggleSpeaker() }
                    // On the server's voice, talking over the bot interrupts it.
                    if call.phase == .speaking && !call.server {
                        CallControl(icon: .backHandOutlined, label: "Interrupt") { call.interrupt() }
                    } else {
                        CallControl(icon: .recordVoiceOverOutlined, label: "Voice", enabled: !call.voices.isEmpty) { pickingVoice = true }
                    }
                }
                .padding(.horizontal, 8)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Task { await hangUp() }
                } label: {
                    Icon(.callEnd, size: 32).foregroundStyle(.white)
                        .frame(width: 78, height: 78)
                        .glassEffect(.regular.tint(Color(red: 0.92, green: 0.23, blue: 0.21).opacity(0.85)).interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("End call")
                .padding(.top, 30).padding(.bottom, 12)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 560)
        }
        .preferredColorScheme(.dark)
        .animation(.smooth, value: call.phase)
        .animation(.smooth, value: call.error)
        .sensoryFeedback(.impact(weight: .light), trigger: call.phase)
        .solidSheet(isPresented: $pickingVoice) {
            VoicePicker(voices: call.voices, chosen: call.chosen, server: call.server, styles: call.styles,
                        style: call.style, setStyle: { call.style = $0 }) { picked in call.chosen = picked }
                .presentationDetents([.fraction(0.6), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(BotDetailsGround.page)
        }
        .task {
            guard self.call == nil else { return }
            let model = VoiceCallModel(api: session.api, bot: bot, conversation: conversation)
            self.call = model
            UIApplication.shared.isIdleTimerDisabled = true
            await model.begin()
        }
        .onAppear { if !reduceMotion { phoneTurn.start() } }
        .onDisappear {
            phoneTurn.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            self.call?.close()
        }
        // Each bot reply that arrives during the call is spoken, in order.
        .onChange(of: conversation.messages.last?.seq) {
            self.call?.changed()
            self.call?.stepsChanged()
        }
        .onChange(of: conversation.working) { self.call?.changed() }
        .onChange(of: conversation.loaded) { self.call?.changed() }
        .interactiveDismissDisabled()
    }

    /// The call's colour: the bot's own body colour; its screen's glow when the body is
    /// too dark to show on black.
    static func glow(_ look: Json) -> Color {
        let body = look["body"]?.string ?? "#2b49a3"
        let digits = body.replacingOccurrences(of: "#", with: "")
        if let v = UInt32(digits, radix: 16), digits.count == 6 {
            let r = Double((v >> 16) & 0xFF) / 255, g = Double((v >> 8) & 0xFF) / 255, b = Double(v & 0xFF) / 255
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if luminance < 0.16 { return Color(hex: look["screen"]?.string ?? "#7fe7ff") }
        }
        return Color(hex: body)
    }

    private func mood(_ call: VoiceCallModel) -> String {
        switch call.phase {
        case .speaking: "speaking"
        case .listening: "listening"
        case .paused: "idle"
        case .waiting:
            conversation.working
                ? Look.mood(of: conversation.messages, working: true, waiting: conversation.waiting)
                : "thinking"
        }
    }

    private func status(_ call: VoiceCallModel) -> String {
        if call.connecting { return "Connecting…" }
        switch call.phase {
        case .listening:
            if !call.heard.isEmpty { return call.heard }
            return call.server ? "Listening… talk any time" : "Listening…"
        case .waiting: return conversation.working || call.working ? "\(bot.name) is working…" : "Thinking…"
        case .speaking:
            if call.server && !call.botLine.isEmpty { return call.botLine }
            return "\(bot.name) is speaking"
        case .paused: return "Muted"
        }
    }

    private func hangUp() async {
        if let call { await call.hangUp() }
        dismiss()
    }
}

/// The call's clock, as a phone shows it: "Connecting…" until it is, then 0:42.
private struct CallClock: View {
    var since: Date
    var connected: Bool
    var failed: Bool

    var body: some View {
        SwiftUI.Group {
            if connected {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let s = max(0, Int(ctx.date.timeIntervalSince(since)))
                    Text(s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60))
                        .monospacedDigit()
                }
            } else {
                Text(failed ? "Call failed" : "Connecting…")
            }
        }
        .font(.system(size: 17)).foregroundStyle(.white.opacity(0.65))
        .contentTransition(.opacity)
        .animation(.easeOut(duration: 0.25), value: connected)
    }
}

/// The sound of the call, slowly followed: five bands, low to high. Set by the
/// microphone while words are being heard, or by each word the bot speaks; it rises
/// over a third of a second and settles over about a second, so it moves like breath,
/// not like a meter's needle. Read by the glow each frame; nothing else redraws.
final class CallMeter {
    private var target: [Float] = Array(repeating: 0, count: 5)
    private var shown: [Float] = Array(repeating: 0, count: 5)
    private var targetAt = Date.distantPast
    private var last = Date.now

    /// What the microphone heard while someone was speaking, with the room's hush taken off.
    func heard(_ b: [Float]) {
        target = b.map { min(1, max(0, ($0 - 0.2) / 0.62)) }
        targetAt = .now
    }

    /// A word spoken aloud: a swell shaped like a voice, fullest in the middle bands.
    func word() {
        let shape: [Float] = [0.7, 0.95, 1, 0.85, 0.55]
        target = shape.map { $0 * Float.random(in: 0.8...1) }
        targetAt = .now
    }

    /// A loudness alone (the server's voice gives no spectrum): a voice's shape at it.
    func loud(_ level: Double) {
        let shape: [Float] = [0.6, 0.9, 1, 0.75, 0.45]
        let v = Float(min(1, max(0, level)) * 1.25)
        target = shape.map { min(1, $0 * v * Float.random(in: 0.85...1)) }
        targetAt = .now
    }

    /// The bands to draw now, eased toward what was last heard.
    func sample(_ now: Date) -> [Float] {
        let dt = Float(min(0.1, max(0, now.timeIntervalSince(last))))
        last = now
        // Nothing new for a moment: what was heard fades away.
        let fade = Float(exp(-max(0, now.timeIntervalSince(targetAt) - 0.2) * 1.4))
        for i in shown.indices {
            let goal = target[i] * fade
            let tau: Float = goal > shown[i] ? 0.28 : 0.9
            shown[i] += (goal - shown[i]) * (1 - exp(-dt / tau))
        }
        return shown
    }
}

/// The glow at the top of the call, as a spectrum meter would show it but blurred to
/// colour: a soft blob for each band, each swelling, stretching and brightening with
/// its share of the sound, faintly breathing in the quiet.
private struct SpectrumGlow: View {
    var meter: CallMeter
    var color: Color
    /// Rising from the foot rather than hanging from the top, its bands mirrored.
    var fromBottom = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        TimelineView(.animation(paused: reduce)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let bands = meter.sample(ctx.date)
            Canvas { g, size in
                let n = bands.count
                for i in 0..<n {
                    let v = CGFloat(bands[fromBottom ? n - 1 - i : i])
                    let idle = 0.06 * CGFloat(sin(t * 0.9 + Double(i) * 1.3) + 1)
                    let level = min(1, v + idle)
                    let slot = size.width / CGFloat(n)
                    let x = slot * (CGFloat(i) + 0.5) + CGFloat(sin(t * 0.6 + Double(i) * 2.1)) * 6
                    let w = slot * (1.4 + level * 1.3)
                    let h = size.height * (0.28 + level * 0.95)
                    let tint = color.mix(with: .white, by: Double(level) * 0.45)
                    let y = fromBottom ? size.height - h * 0.55 : -h * 0.45
                    g.fill(Ellipse().path(in: CGRect(x: x - w / 2, y: y, width: w, height: h)),
                           with: .color(tint.opacity(0.16 + Double(level) * 0.68)))
                }
            }
            .blur(radius: 48)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The phone's turn since the call began, from its motion sensors, handed to the head:
/// the head turns the same way the phone does, about the same axes, as far as looks
/// right for a head. The page springs it there, so a fast turn swings with some weight.
private final class PhoneTurn {
    let head = HeadTurn()
    private let manager = CMMotionManager()
    private var reference: CMAttitude?
    private var shookAt = Date.distantPast

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        reference = nil
        manager.deviceMotionUpdateInterval = 1.0 / 60
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] motion, _ in
            guard let self, let attitude = motion?.attitude else { return }
            guard let reference = self.reference else {
                // Where the phone is when the call opens is straight ahead.
                self.reference = attitude.copy() as? CMAttitude
                return
            }
            guard let turned = attitude.copy() as? CMAttitude, let motion else { return }
            turned.multiply(byInverseOf: reference)
            // The phone's axes are the screen's (x right, y up, z out), as the head's are;
            // the page takes a fraction of the turn and keeps it within a neck's reach.
            let spin = motion.rotationRate
            self.head.send(x: turned.pitch, y: turned.roll, z: turned.yaw, rx: spin.x, ry: spin.y, rz: spin.z)
            // A shake: a hard jolt of the phone, in g, beyond what carrying it does.
            let a = motion.userAcceleration
            let jolt = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            if jolt > 1.35, Date.now.timeIntervalSince(self.shookAt) > 2.5 {
                self.shookAt = .now
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                self.head.shake(min(1, (jolt - 1.0) / 1.5))
            }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        head.send(x: 0, y: 0, z: 0)
    }
}

/// A glow that takes the head's own shape — drawn from its outline, not a circle —
/// close and faint at rest, wider and brighter, breathing, while someone talks.
private struct HeadGlow: ViewModifier {
    var color: Color
    var active: Bool
    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        let lift = active && breathe && !reduce
        content
            .shadow(color: color.opacity(active ? 0.55 : 0.28), radius: active ? (lift ? 22 : 14) : 9)
            .shadow(color: color.opacity(active ? 0.3 : 0.12), radius: active ? (lift ? 40 : 28) : 18)
            .animation(.easeInOut(duration: 0.45), value: active)
            // Breathes only while someone talks: started afresh each time, settled after.
            .onChange(of: active, initial: true) { _, now in
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { breathe = false }
                guard now, !reduce else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathe = true }
            }
    }
}

/// A round call button with its name under it: light when it is on, as Mute and
/// Speaker show on a phone call.
private struct CallControl: View {
    var icon: Ic
    var label: String
    var on = false
    var enabled = true
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            VStack(spacing: 8) {
                Icon(icon, size: 28)
                    .foregroundStyle(on ? Color.black : Color.white)
                    .frame(width: 76, height: 76)
                    // Liquid Glass: clear over the call's colour, filled white when on.
                    .glassEffect(on ? .regular.tint(.white.opacity(0.9)).interactive() : .regular.interactive(), in: .circle)
                    .animation(.smooth(duration: 0.2), value: on)
                Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// What the call is doing; a gentle pulse while it waits for the bot.
private struct VoiceStatusLine: View {
    var text: String
    var waiting: Bool
    var heard: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 17))
            .lineSpacing(5)
            .multilineTextAlignment(.center)
            .lineLimit(4)
            .foregroundStyle(heard ? Palette.text : Palette.textDim)
            .contentTransition(.opacity)
            .phaseAnimator(waiting ? [1.0, 0.45] : [1.0]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in .easeInOut(duration: 0.9) }
            .frame(minHeight: 56)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The phone's voices to read replies in.
private struct VoicePicker: View {
    @Environment(\.dismiss) private var dismiss
    var voices: [VoiceChoice]
    var chosen: VoiceChoice?
    /// The server's voices (Kokoro); else the phone's.
    var server = false
    /// How the voice sounds: natural, or one of the robots. Changes at once.
    var styles: [VoiceStyle] = VoiceStyle.all
    var style: String = VoiceStyle.natural
    var setStyle: (String) -> Void = { _ in }
    var pick: (VoiceChoice?) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                heading("Style")
                ForEach(styles) { styleRow($0) }
                heading("Voice")
                if !server { row(nil) }
                ForEach(groups, id: \.self) { group in
                    if !group.isEmpty { heading(group, quiet: true) }
                    ForEach(voices.filter { $0.group == group }) { row($0) }
                }
            }
            .padding(.top, 20).padding(.bottom, 12)
        }
    }

    private func heading(_ text: String, quiet: Bool = false) -> some View {
        Text(text)
            .font(.system(size: quiet ? 13 : 15, weight: .semibold))
            .foregroundStyle(quiet ? Palette.textFaint : Palette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, quiet ? 14 : 18).padding(.bottom, 4)
    }

    /// A style: its name, what it sounds like, a tick on the one in use. The call picks it
    /// up at once; the sheet stays, so the voice can be picked too.
    private func styleRow(_ s: VoiceStyle) -> some View {
        Button {
            Haptic.tap()
            setStyle(s.id)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name).font(.system(size: 16.5)).tracking(-0.2).lineLimit(1).foregroundStyle(Palette.text)
                    Text(s.about).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if style == s.id { Icon(.check).foregroundStyle(Palette.text) }
            }
            .padding(.horizontal, 24).padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(BotDetailsRowPress())
    }

    /// The headings, in the order their first voice comes.
    private var groups: [String] {
        var seen: [String] = []
        for v in voices where !seen.contains(v.group) { seen.append(v.group) }
        return seen
    }

    private func row(_ voice: VoiceChoice?) -> some View {
        Button {
            Haptic.tap()
            pick(voice)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(voice?.name ?? "Default voice").font(.system(size: 16.5)).tracking(-0.2).lineLimit(1).foregroundStyle(Palette.text)
                    if let voice { Text(voice.locale).font(.system(size: 13)).foregroundStyle(Palette.textFaint) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if chosen == voice { Icon(.check).foregroundStyle(Palette.text) }
            }
            .padding(.horizontal, 24).padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(BotDetailsRowPress())
    }
}

enum VoicePhase { case listening, waiting, speaking, paused }

/// The call itself: listening, sending what was said, reading replies aloud.
@Observable
final class VoiceCallModel {
    /// The voice picked in this session, kept for the next call.
    static var chosenVoice: VoiceChoice?
    static let placeholder = VoiceCallModel()

    var phase: VoicePhase = .listening {
        didSet {
            if phase == .speaking && oldValue != .speaking { tones.speaking() }
            toneBed()
        }
    }
    var heard = ""
    var error: String?
    var voices: [VoiceChoice] = []
    var chosen: VoiceChoice? = VoiceCallModel.chosenVoice {
        didSet {
            if server {
                UserDefaults.standard.set(chosen?.id, forKey: Self.serverVoiceKey)
                if chosen != oldValue { reconnect() }
            } else {
                Self.chosenVoice = chosen
            }
        }
    }
    private(set) var ready = false {
        didSet { toneBed() }
    }
    /// The call goes through the server's voice (`ServerVoiceLink`), not the phone's.
    private(set) var server = false
    private(set) var connecting = false {
        didSet { toneBed() }
    }
    /// The bot is working on what was said (the server says so).
    private(set) var working = false
    /// The sentence the bot is speaking, shown while it speaks.
    private(set) var botLine = ""
    /// How loud the bot and the person are right now, 0 to 1: the bot moves with them.
    private(set) var botLevel = 0.0
    private(set) var youLevel = 0.0
    /// A feeling the bot acts out over its mood (`Bot3D`'s `act`); the count replays it.
    private(set) var act: String?
    private(set) var actCount = 0
    /// Held to the ear: the earpiece, as in a phone call, and the screen off.
    private(set) var atEar = false
    /// How the voice sounds (`VoiceStyle`): natural unless a robot was picked; kept for
    /// the next call. A change on the server's voice starts the call's voice again with it.
    var style: String = UserDefaults.standard.string(forKey: VoiceCallModel.styleKey) ?? VoiceStyle.natural {
        didSet {
            guard style != oldValue else { return }
            UserDefaults.standard.set(style, forKey: Self.styleKey)
            if server { reconnect() }
        }
    }
    /// The styles on offer: the server's, else the same ones on the phone's own voice.
    private(set) var styles: [VoiceStyle] = VoiceStyle.all

    static let styleKey = "voiceCall.style"
    static let serverVoiceKey = "voiceCall.serverVoice"

    @ObservationIgnored private var link: ServerVoiceLink?
    @ObservationIgnored private var serverInfo: ServerVoice?
    @ObservationIgnored private var saidThisTurn = ""
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var proximity: NSObjectProtocol?
    @ObservationIgnored private let api: API?
    @ObservationIgnored private let bot: Bot?
    @ObservationIgnored private let conversation: Conversation?
    @ObservationIgnored private let speech: VoiceSpeech?
    /// When the call began, for its clock.
    @ObservationIgnored let started = Date.now
    /// When the call connected, for its clock (it counts from here, not from the tap).
    private(set) var connectedAt: Date?
    /// The loudspeaker (on) or the earpiece.
    var speaker = true
    /// The sound right now, read only by the glow so its changes redraw nothing else.
    @ObservationIgnored let meter = CallMeter()
    /// The call's small sounds: a chime, blips, the thinking bed, a tick per step.
    @ObservationIgnored private let tones = CallTones()
    /// Steps up to this one were taken before now: a newer one ticks.
    @ObservationIgnored private var stepsUpTo: Int?
    /// When the recognizer last found words in what it heard.
    @ObservationIgnored private var wordsAt = Date.distantPast
    /// The server hears the person speaking (between its start and stop).
    @ObservationIgnored private var youTalking = false
    @ObservationIgnored private var turns = 0
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var restart: Task<Void, Never>?
    /// Replies up to this one were there before the call; nil until the conversation has
    /// loaded, so a transcript arriving late is not read out.
    @ObservationIgnored private var spokenUpTo: Int?
    @ObservationIgnored private var speakingQueue = false
    @ObservationIgnored private var toSpeak: [BotMessage] = []

    private init() {
        api = nil; bot = nil; conversation = nil; speech = nil
    }

    init(api: API, bot: Bot, conversation: Conversation) {
        self.api = api
        self.bot = bot
        self.conversation = conversation
        self.speech = VoiceSpeech()
        if conversation.loaded {
            spokenUpTo = lastSeq
            stepsUpTo = conversation.messages.last { $0.role == "activity" }?.seq ?? 0
        }
    }

    private var lastSeq: Int { conversation?.messages.last?.seq ?? 0 }

    func begin() async {
        watchProximity()
        if await beginOnServer() { return }
        await beginOnPhone()
    }

    private func feel(_ expression: String) {
        act = expression
        actCount += 1
    }

    // MARK: At the ear

    /// The proximity sensor, as in a phone call: held to the ear, the screen goes off and
    /// the bot speaks through the earpiece; taken away, back to the loudspeaker. With
    /// headphones or a car connected the sound stays where it is.
    private func watchProximity() {
        let device = UIDevice.current
        device.isProximityMonitoringEnabled = true
        guard device.isProximityMonitoringEnabled else { return }  // no sensor (an iPad)
        proximity = NotificationCenter.default.addObserver(
            forName: UIDevice.proximityStateDidChangeNotification, object: device, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.proximityChanged() }
        }
    }

    private func proximityChanged() {
        guard !ended else { return }
        let near = UIDevice.current.proximityState
        guard near != atEar else { return }
        atEar = near
        guard Self.builtInAudio else { return }
        // At the ear, the earpiece; away from it, whichever the Speaker button chose.
        let earpiece = near || !speaker
        if server { link?.setEarpiece(earpiece) } else { speech?.setEarpiece(earpiece) }
    }

    /// The sound comes out of the phone itself, not headphones, a car or a speaker.
    private static var builtInAudio: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.allSatisfy {
            $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
        }
    }

    // MARK: The server's voice

    /// A call through the server when it has a voice service: its voices, its styles,
    /// talking over the bot. False to use the phone's own speech instead.
    private func beginOnServer() async -> Bool {
        guard let api, let bot else { return false }
        guard let info = try? await api.serverVoice(bot.id), info.available, !ended else { return false }
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Microphone access was refused. Allow it in Settings to talk."
            return true
        }
        serverInfo = info
        voices = info.voices
        let saved = UserDefaults.standard.string(forKey: Self.serverVoiceKey) ?? info.defaultVoice
        server = true
        chosen = info.voices.first { $0.id == saved } ?? info.voices.first
        styles = info.styles
        if !styles.contains(where: { $0.id == style }) { style = info.defaultStyle }
        if await connectServer() { return true }
        // The server's voice couldn't be reached: the phone's own speech, as before.
        server = false
        phase = .listening
        voices = []
        chosen = Self.chosenVoice
        return false
    }

    private func connectServer() async -> Bool {
        guard let api, let bot, let info = serverInfo else { return false }
        connecting = true
        phase = .waiting
        let link = ServerVoiceLink(relays: info.relays) { [weak self] in self?.handle($0) }
        self.link = link
        var headers = api.authHeaders
        if let timezone = api.timezone { headers["x-timezone"] = timezone }
        do {
            try await link.connect(offer: api.voiceOfferURL(bot.id, voice: chosen?.id, style: style), headers: headers, relays: info.relays)
        } catch {
            link.close()
            self.link = nil
            connecting = false
            return false
        }
        if ended { link.close(); return true }
        ready = true
        return true
    }

    /// A new voice or style: the call starts again with it. Nothing said is lost,
    /// since every turn is already in the conversation.
    func reconnect() {
        guard server, !ended, link != nil else { return }
        let muted = phase == .paused
        link?.close()
        link = nil
        Task {
            guard await connectServer() else {
                error = "Couldn’t reconnect the call."
                return
            }
            // Muted before the new voice: muted after it.
            if muted {
                link?.setMicrophone(false)
                phase = .paused
            }
        }
    }

    private func handle(_ event: ServerVoiceEvent) {
        guard !ended else { return }
        switch event {
        case .connected:
            connecting = false
            if connectedAt == nil { connectedAt = .now }
            if phase != .paused { phase = .listening }
            feel("joy")
            tones.connected()
            if atEar, Self.builtInAudio { link?.setEarpiece(true) }
        case .youStarted:
            youTalking = true
            settle?.cancel()
            if phase == .speaking { feel("surprised") } else if phase != .listening { feel("attentive") }
            if phase != .paused { phase = .listening }
        case .heard(let words, let final):
            guard phase != .paused else { return }
            if final {
                saidThisTurn = [saidThisTurn, words].filter { !$0.isEmpty }.joined(separator: " ")
                heard = saidThisTurn
            } else {
                heard = [saidThisTurn, words].filter { !$0.isEmpty }.joined(separator: " ")
            }
        case .youStopped:
            youTalking = false
        case .sent:
            tones.sent()
            feel("pondering")
            turns += 1
            heard = ""
            saidThisTurn = ""
            if phase != .paused { phase = .waiting }
            conversation?.poke()
        case .working(let on):
            working = on
            if !on { settleBack() }
            conversation?.poke()
        case .botStarted:
            settle?.cancel()
            botLine = ""
            feel("chatty")
            if phase != .paused { phase = .speaking }
        case .botSaid(let line):
            botLine = line
        case .botLevel(let level):
            botLevel = phase == .speaking ? min(max(level, 0), 1) : 0
            if phase == .speaking { meter.loud(botLevel) }
        case .youLevel(let level):
            youLevel = phase == .paused ? 0 : min(max(level, 0), 1)
            // Only while the server hears speech, not at a noise.
            if youTalking, phase == .listening { meter.loud(youLevel) }
        case .botStopped:
            botLine = ""
            botLevel = 0
            if phase == .speaking { phase = working ? .waiting : .listening }
        case .problem(let message):
            error = message
            feel("sad")
            if phase == .waiting { phase = .listening }
        case .dropped:
            error = "The call dropped. Tap Unmute to call again."
            link = nil
            ready = false
            phase = .paused
        }
    }

    /// The bot finished without (more) speech: back to listening, after a moment in
    /// which its last words may still start playing.
    private func settleBack() {
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.phase == .waiting, !self.working else { return }
            self.phase = .listening
        }
    }

    // MARK: The phone's own speech

    private func beginOnPhone() async {
        guard let speech else { return }
        let problem = await speech.start { [weak self] in self?.listenAgain() }
        if ended { return }
        if let problem {
            error = problem
            return
        }
        ready = true
        connectedAt = .now
        tones.connected()
        // The sound, for the glow at the top: your voice while it listens, the bot's
        // words while it speaks.
        speech.onBands = { [weak self] b in
            // Only speech: while the recognizer is finding words, not at a noise.
            guard let self, self.phase == .listening, Date.now.timeIntervalSince(self.wordsAt) < 1.0 else { return }
            self.meter.heard(b)
        }
        speech.onVoiceBands = { [weak self] b in
            guard let self, self.phase == .speaking else { return }
            self.meter.heard(b)
        }
        speech.onWord = { [weak self] in
            guard let self, self.phase == .speaking else { return }
            self.meter.word()
        }
        listen()
        voices = speech.voices()
    }

    private func listen() {
        guard !server, ready, !ended, phase != .paused, phase != .speaking, let speech else { return }
        do {
            try speech.listen { [weak self] words, isFinal in self?.heardWords(words, isFinal: isFinal) }
        } catch {
            listenAgain()
        }
    }

    /// A listening session ends on silence; another starts while the call is on.
    private func listenAgain() {
        guard !ended else { return }
        restart?.cancel()
        restart = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.listen()
        }
    }

    private func heardWords(_ words: String, isFinal: Bool) {
        guard !ended, phase != .paused else { return }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        // While it speaks, what the microphone hears is most likely the bot itself.
        if text.isEmpty || phase == .speaking { return }
        if text != heard { wordsAt = .now }
        if !isFinal {
            heard = text
            return
        }
        heard = ""
        tones.sent()
        phase = .waiting
        turns += 1
        Task { await send(text) }
    }

    private func send(_ text: String) async {
        guard let api, let bot, let conversation else { return }
        do {
            let sent = try await api.sendMessage(bot.id, text: text, attachments: [], voice: true)
            if !sent.admitted {
                error = sent.refusalReason ?? "\(bot.name) can’t take that right now."
                phase = .listening
            }
            conversation.poke()
        } catch {
            self.error = error.localizedDescription
            phase = .listening
        }
    }

    /// The conversation changed: speak each bot reply that arrived during the call.
    func changed() {
        // On the server's voice the server speaks the replies.
        guard !server, !ended, let conversation, let speech else { return }
        guard let upTo = spokenUpTo else {
            if conversation.loaded { spokenUpTo = lastSeq }
            return
        }
        let fresh = conversation.messages.filter { $0.seq > upTo && $0.role == "bot" }
        if fresh.isEmpty {
            // Back to listening once the run is over — not on a poll that lands before it
            // started, while the person's own words are still the last thing said.
            if !conversation.working && phase == .waiting && conversation.messages.last?.role != "user" {
                phase = .listening
            }
            return
        }
        spokenUpTo = fresh.last!.seq
        if phase == .paused { return }
        phase = .speaking
        heard = ""
        restart?.cancel()
        speech.stopListening()
        Task { await speakAll(fresh) }
    }

    private func speakAll(_ replies: [BotMessage]) async {
        guard let speech else { return }
        toSpeak += replies
        // A queue already running reads these too, before it goes back to listening.
        if speakingQueue { return }
        speakingQueue = true
        while !toSpeak.isEmpty && !ended && phase == .speaking {
            let text = voiceForSpeech(toSpeak.removeFirst().content)
            // The phone can't rebuild a voice as the server does: its robots all warble.
            speech.robot = style == VoiceStyle.natural ? 0 : 0.8
            if !text.isEmpty { await speech.speak(text, voice: chosen) }
        }
        // Cut short: what was left is in the conversation, not read later.
        toSpeak = []
        speakingQueue = false
        if !ended && phase == .speaking {
            phase = .listening
            listen()
        }
    }

    /// Cut the bot short and listen: the phone's version of talking over it.
    func interrupt() {
        guard phase == .speaking else { return }
        speech?.stopSpeaking()
        phase = .listening
        listen()
    }

    /// Loudspeaker or earpiece. With the earpiece, the screen goes dark at the ear, as
    /// it does on a call. Listening starts over on the new route.
    /// The thinking bed plays while the bot thinks or works on what was said — not while
    /// the call connects, nor once it is over.
    private func toneBed() {
        tones.thinking(phase == .waiting && !connecting && ready && !ended)
    }

    /// The conversation moved: each new step the bot takes while you wait ticks.
    func stepsChanged() {
        guard !ended, let conversation, conversation.loaded else { return }
        let steps = conversation.messages.filter { $0.role == "activity" }
        guard let upTo = stepsUpTo else {
            stepsUpTo = steps.last?.seq ?? 0
            return
        }
        let fresh = steps.filter { $0.seq > upTo }
        guard let newest = fresh.last else { return }
        stepsUpTo = newest.seq
        if phase == .waiting || working { tones.step() }
    }

    func toggleSpeaker() {
        speaker.toggle()
        // Held to the ear it stays on the earpiece; the choice shows when it comes away.
        let earpiece = atEar || !speaker
        guard Self.builtInAudio else { return }
        if server {
            link?.setEarpiece(earpiece)
            return
        }
        // The microphone stops before the route changes under it, and starts again after.
        let listening = phase == .listening
        if listening { speech?.stopListening() }
        speech?.setEarpiece(earpiece)
        if listening { listenAgain() }
    }

    func togglePause() {
        if server {
            if phase == .paused {
                error = nil
                if link == nil {
                    Task { if await !connectServer() { error = "Couldn’t reach the server’s voice." } }
                } else {
                    link?.setMicrophone(true)
                    phase = .listening
                }
            } else {
                link?.setMicrophone(false)
                phase = .paused
                heard = ""
            }
            return
        }
        if phase == .paused {
            phase = .listening
            listen()
        } else {
            speech?.stopSpeaking()
            speech?.stopListening()
            phase = .paused
            heard = ""
        }
    }

    func hangUp() async {
        guard !ended, let api, let bot else { return }
        close()
        let seconds = Int(Date.now.timeIntervalSince(started))
        // The call happened; the card is a nicety.
        try? await api.recordVoiceCall(bot.id, seconds: seconds, turns: turns)
        conversation?.poke()
    }

    /// Stop listening and speaking for good.
    func close() {
        guard !ended else { return }
        ended = true
        tones.hangUp()
        restart?.cancel()
        settle?.cancel()
        if let proximity { NotificationCenter.default.removeObserver(proximity) }
        proximity = nil
        UIDevice.current.isProximityMonitoringEnabled = false
        link?.close()
        link = nil
        speech?.close()
    }
}
