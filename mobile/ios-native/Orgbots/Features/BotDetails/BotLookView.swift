import SwiftUI

/// Every animation the head has, as the web's designer names them (`mood.ts`).
let botLookMoods: [(id: String, name: String)] = [
    ("idle", "Idle"), ("thinking", "Thinking"), ("browsing", "Browsing"), ("clicking", "Clicking"),
    ("typing", "Typing"), ("speaking", "Replying"), ("listening", "Listening"), ("waiting", "Needs you"),
    ("error", "Error"), ("happy", "Done"), ("creating", "New helper"), ("delegating", "Asking helper"),
    ("remembering", "Remembering"), ("sleeping", "Sleeping"), ("stopped", "Stopped"),
]

/// Feelings the head acts out on demand, over whatever it is doing.
let botLookFeelings: [(id: String, name: String)] = [
    ("curious", "Curious"), ("surprised", "Surprised"), ("sceptical", "Sceptical"), ("smile", "Smile"),
    ("joy", "Joy"), ("sad", "Sad"), ("shy", "Shy"), ("sleepy", "Sleepy"), ("angry", "Angry"),
]

private let botLookShapeNames = [
    "rectangle": "Classic", "square": "Square", "circle": "Round", "hexagon": "Hexagon", "pill": "Pill",
    "tablet": "Tablet", "octagon": "Octagon", "pentagon": "Pentagon", "shield": "Shield", "diamond": "Diamond",
]

/// Change a bot's robot head, with the web's designer.
struct BotLookView: View {
    let bot: Bot
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    private let saved: Json
    @State private var look: Json
    @State private var mood = "happy"
    @State private var busy = false
    @State private var error: String?

    init(bot: Bot) {
        self.bot = bot
        let resolved = Look.resolve(id: bot.id, saved: bot.appearance)
        saved = resolved
        _look = State(initialValue: resolved)
    }

    private var dirty: Bool { look != saved }

    var body: some View {
        BotDetailsPage("Look") {
            BotLookDesigner(botId: bot.id, look: $look, mood: $mood)
            if let error {
                BotDetailsNotice(error).padding(.top, 20)
            }
            HStack(spacing: 10) {
                BotDetailsPill(label: "Reset", kind: .secondary, enabled: dirty) {
                    withAnimation(.smooth) { look = saved }
                }
                BotDetailsPill(label: "Save look", busy: busy, enabled: dirty) { save() }
            }
            .padding(.top, error == nil ? 20 : 12)
        }
    }

    private func save() {
        busy = true
        error = nil
        Task {
            do {
                try await session.api.updateBot(bot.id, ["appearance": .object(look)])
                Haptic.success()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
}

/// The web's designer: a live head big enough to read, playing any animation or
/// feeling on demand — "what does it look like when it's typing?" is answered by
/// pressing Typing — then presets, the outline and every colour. Grouped, as iOS's
/// settings are: the head and what it can act out on one card, its look on another, each
/// choice a row of its own. Used to make a new bot and to change one's look.
struct BotLookDesigner: View {
    var botId: String
    @Binding var look: Json
    @Binding var mood: String
    var previewSize: CGFloat = 230
    /// Open the animation and feeling pages; by default the designer pushes them itself.
    var onAnimations: (() -> Void)? = nil
    var onFeelings: (() -> Void)? = nil

    @State private var animations = false
    @State private var feelings = false

    private func set(_ key: String, _ value: String) {
        look[key] = .string(value)
    }

    private func same(_ a: Json, _ b: Json) -> Bool {
        ["shape", "body", "trim", "screen"].allSatisfy { (a[$0]?.string ?? "").lowercased() == (b[$0]?.string ?? "").lowercased() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BotDetailsRowGroup(inset: 16) {
                VStack(spacing: 0) {
                    Bot3D(botId: botId, appearance: .object(look), mood: mood, size: previewSize, interactive: true)
                    Text("Tap the head to poke it").font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12).padding(.bottom, 4)
                BotDetailsNavRow(icon: .playCircleOutline, label: "Animation", value: botLookMoods.first { $0.id == mood }?.name ?? botLookMoods[0].name) {
                    if let onAnimations { onAnimations() } else { animations = true }
                }
                BotDetailsNavRow(icon: .mood, label: "Act out a feeling") {
                    if let onFeelings { onFeelings() } else { feelings = true }
                }
            }
            Text("Look").font(.system(size: 14)).foregroundStyle(Palette.textDim)
                .padding(.top, 20).padding(.bottom, 8).padding(.horizontal, 6)
            BotDetailsRowGroup(inset: 16) {
                row("Preset") {
                    BotDetailsChip(label: "Random", icon: .casinoOutlined, size: 14.5, weight: .regular, height: 48) {
                        withAnimation(.smooth) { look = Look.random(String(Date.now.timeIntervalSince1970 * 1_000_000)) }
                    }
                    ForEach(Look.presets, id: \.name) { p in
                        BotDetailsChip(label: p.name, selected: same(p.look, look), size: 14.5, weight: .regular, height: 48) { look = p.look }
                    }
                }
                row("Head") {
                    ForEach(Look.shapes, id: \.self) { s in
                        BotDetailsChip(label: botLookShapeNames[s] ?? s, selected: look["shape"]?.string == s, size: 14.5, weight: .regular, height: 48) { set("shape", s) }
                    }
                }
                swatches("body", "Shell", Look.bodyColors)
                swatches("trim", "Trim", Look.trimColors)
                swatches("screen", "Screen", Look.screenColors)
            }
        }
        .navigationDestination(isPresented: $animations) {
            BotLookAnimationsPage(botId: botId, look: look, mood: $mood)
        }
        .navigationDestination(isPresented: $feelings) {
            BotLookFeelingsPage(botId: botId, look: look, mood: mood)
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
            BotDetailsFlow { content() }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(label)
                .padding(.trailing, 16)
        }
        .padding(.leading, 16).padding(.vertical, 12)
    }

    private func swatches(_ key: String, _ name: String, _ colors: [String]) -> some View {
        let value = (look[key]?.string ?? "").lowercased()
        return VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
            BotDetailsFlow(spacing: 4, runSpacing: 4) {
                ForEach(Array(colors.enumerated()), id: \.offset) { i, c in
                    let selected = c.lowercased() == value
                    Button {
                        Haptic.tap()
                        set(key, c)
                    } label: {
                        Circle()
                            .fill(Color(hex: c))
                            .frame(width: 36, height: 36)
                            .overlay(Circle().strokeBorder(selected ? Palette.text : Palette.lineStrong, lineWidth: selected ? 3 : 1))
                            .frame(width: 48, height: 48)
                            .contentShape(.circle)
                    }
                    .buttonStyle(PressScale(scale: 0.9))
                    .accessibilityLabel("\(name) colour \(i + 1)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.trailing, 12)
        }
        .padding(.leading, 16).padding(.vertical, 12)
    }
}

/// A live head at the top of an animation page, on a card.
private struct BotLookStage: View {
    var botId: String
    var look: Json
    var mood: String
    var act: String?
    var acts = 0

    var body: some View {
        BotDetailsCard {
            Bot3D(botId: botId, appearance: .object(look), mood: mood, size: 170, interactive: true, act: act, actCount: acts)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }
}

/// Every animation the head has, as a list: tap one to watch it, or play them all.
/// Back keeps the one picked.
struct BotLookAnimationsPage: View {
    var botId: String
    var look: Json
    @Binding var mood: String
    @State private var playing = false

    var body: some View {
        BotDetailsPage("Animation", horizontal: 16) {
            BotLookStage(botId: botId, look: look, mood: mood)
            BotDetailsRowGroup {
                BotDetailsNavRow(icon: playing ? .stopCircleOutlined : .playCircleOutline, label: playing ? "Stop" : "Play all", chevron: false) {
                    playing.toggle()
                }
            }
            .padding(.top, 18)
            BotDetailsRowGroup {
                ForEach(botLookMoods, id: \.id) { m in
                    BotDetailsNavRow(icon: .animation, label: m.name, action: {
                        playing = false
                        mood = m.id
                    }, accessory: {
                        Icon(.check, size: 20).foregroundStyle(Palette.text)
                            .opacity(mood == m.id ? 1 : 0)
                            .animation(.easeOut(duration: 0.15), value: mood)
                    })
                }
            }
            .padding(.top, 18)
        }
        .task(id: playing) {
            guard playing else { return }
            var i = botLookMoods.firstIndex { $0.id == mood } ?? 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2200))
                if Task.isCancelled || !playing { break }
                i = (i + 1) % botLookMoods.count
                mood = botLookMoods[i].id
            }
        }
    }
}

/// The feelings the head can act out, as a list: tap one to watch it.
struct BotLookFeelingsPage: View {
    var botId: String
    var look: Json
    var mood: String
    @State private var feeling: String?
    @State private var acts = 0

    var body: some View {
        BotDetailsPage("Act out a feeling", horizontal: 16) {
            BotLookStage(botId: botId, look: look, mood: mood, act: feeling, acts: acts)
            BotDetailsRowGroup {
                ForEach(botLookFeelings, id: \.id) { f in
                    BotDetailsNavRow(icon: .mood, label: f.name, action: {
                        feeling = f.id
                        acts += 1
                    }, accessory: {
                        Icon(.playCircleOutline, size: 20).foregroundStyle(Palette.textFaint)
                    })
                }
            }
            .padding(.top, 18)
        }
    }
}
