import SwiftUI

/// How a project's agents — or the main agent and its helpers — work together (§5).
///
/// Three ways of working first, each a sentence, one tap; then the few choices that matter
/// in plain words; the numbers last, folded away. A value the organization fixed says so.
struct CollabSettingsView: View {
    @Environment(Session.self) private var session
    var projectId: String?
    var projectName: String?

    @State private var view: CollabSettings?
    @State private var error: String?

    private static let presets: [(key: String, title: String, line: String, symbol: Ic)] = [
        ("hands_off", "Hands-off", "For big projects you look in on once a day. A morning summary; only what needs you reaches your phone.", .sunHorizon),
        ("close_watch", "Close watch", "For new or risky work. Questions come to you, every task is reviewed by you, and you hear about everything.", .visibilityOutlined),
        ("fast_team", "Fast team", "For many agents passing work back and forth. Longer chains, shorter waits.", .lightning),
    ]

    private static let notifyWords: [(String, String)] = [
        ("needs_you", "When something needs me"), ("blocked", "Blocked tasks"), ("review", "Ready for my review"),
        ("overdue", "Overdue work"), ("dropped", "Requests that were dropped"), ("task_done", "Finished tasks"),
        ("routine_failed", "Routines that failed"), ("agent_replies", "Agents’ replies to each other"),
    ]

    var body: some View {
        ShellPage("How agents work", subtitle: projectName ?? "Your main agent and its helpers", leading: .back) {
            EmptyView()
        } content: {
            if let view {
                content(view)
            } else if let error {
                ErrorState(message: error, retry: load)
            } else {
                LoadingState().frame(height: 240)
            }
        }
        .task { await load() }
    }

    @ViewBuilder private func content(_ v: CollabSettings) -> some View {
        let s = v.settings
        SectionLabel("Ways of working")
        VStack(spacing: 10) {
            ForEach(Self.presets, id: \.key) { p in
                Button { Task { await save([:], preset: p.key) } } label: {
                    HStack(alignment: .top, spacing: 14) {
                        Icon(p.symbol, size: 22).foregroundStyle(Palette.text)
                            .frame(width: 26, alignment: .center).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                            Text(p.line).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)

        SectionLabel("When you write to a busy agent")
        choice(on: s["interrupt_policy"].string == "queue",
               yes: "It finishes what it is doing for the other agent, then answers you",
               no: "It stops that work — saved for later — and answers you now") { on in
            await save(["interrupt_policy": .string(on ? "queue" : "interrupt")])
        }
        SectionLabel("A question while working for another agent")
        choice(on: s["inner_needs_person"].string == "ask_asker",
               yes: "It asks the agent that gave it the work",
               no: "It asks you") { on in
            await save(["inner_needs_person": .string(on ? "ask_asker" : "ask_me")])
        }

        SectionLabel("Tell me about")
        VStack(spacing: 0) {
            ForEach(Array(Self.notifyWords.enumerated()), id: \.element.0) { index, pair in
                Toggle(isOn: Binding(get: { v.notify.contains(pair.0) }, set: { on in
                    var next = v.notify
                    if on { next.insert(pair.0) } else { next.remove(pair.0) }
                    Task { await save(["notify": JSON(next.sorted())]) }
                })) {
                    Text(pair.1).font(.system(size: 15.5)).foregroundStyle(Palette.text)
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                if index < Self.notifyWords.count - 1 { Divider().padding(.leading, 18) }
            }
            Picker("Summary", selection: Binding(get: { s["digest"].string }, set: { d in
                Task { await save(["digest": .string(d)]) }
            })) {
                Text("No summary").tag("off")
                Text("Every morning").tag("morning")
                Text("Every evening").tag("evening")
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
        }
        .background(Palette.surface, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)

        DisclosureGroup {
            VStack(spacing: 0) {
                number("Replies between agents in one chain", "max_hops", s, v)
                number("Minutes a request waits for a busy agent", "wait_for_busy_minutes", s, v)
                number("Hours before an untouched task is stale", "stale_after_hours", s, v)
                number("Review rounds before a task is blocked", "max_review_rounds", s, v)
                number("Messages each agent may send others a day", "daily_bot_messages", s, v)
                number("Minutes to wait for a helper", "helper_timeout_minutes", s, v)
            }
        } label: {
            Text("Limits").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
        }
        .padding(.horizontal, 22).padding(.top, 22)
    }

    private func choice(on: Bool, yes: String, no: String, set: @escaping (Bool) async -> Void) -> some View {
        VStack(spacing: 0) {
            ForEach([true, false], id: \.self) { option in
                Button { Task { await set(option) } } label: {
                    HStack(spacing: 12) {
                        Icon(on == option ? .radioOn : .circleOutlined, size: 22).foregroundStyle(on == option ? Palette.text : Palette.textFaint)
                        Text(option ? yes : no).font(.system(size: 15)).foregroundStyle(Palette.text)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12).contentShape(.rect)
                }
                .buttonStyle(.plain)
                if option { Divider().padding(.leading, 48) }
            }
        }
        .background(Palette.surface, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
    }

    private func number(_ label: String, _ key: String, _ s: JSON, _ v: CollabSettings) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 14.5)).foregroundStyle(Palette.text)
                if v.source[key] == "org" {
                    Text("Set by your organization").font(.system(size: 12)).foregroundStyle(Palette.textFaint)
                }
            }
            Spacer()
            Stepper("\(s[key].int)", value: Binding(get: { s[key].int }, set: { n in
                Task { await save([key: JSON(n)]) }
            }))
            .labelsHidden()
            Text("\(s[key].int)").font(.system(size: 15, weight: .semibold).monospacedDigit()).frame(minWidth: 36, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .disabled(v.source[key] == "org")
    }

    private func load() async {
        do {
            view = try await session.api.collabSettings(projectId: projectId)
            error = nil
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    private func save(_ settings: JSON, preset: String? = nil) async {
        await attempt(session, "Couldn’t save that") {
            let saved = try await session.api.saveCollabSettings(projectId: projectId, settings, preset: preset)
            withAnimation(.smooth) { view = saved }
            Haptic.success()
            if let preset, let p = Self.presets.first(where: { $0.key == preset }) { session.say("\(p.title) is on") }
        }
    }
}

/// What happened in a project lately, as one feed: task changes, requests between its
/// agents, cards waiting on you — each a line, newest first.
struct ProjectTimelineView: View {
    @Environment(Session.self) private var session
    var projectId: String
    var projectName: String
    @State private var events: [TimelineEvent]?

    var body: some View {
        ShellPage("Timeline", subtitle: projectName, leading: .back, refresh: load) {
            EmptyView()
        } content: {
            if let events {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.element.id) { index, e in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                Circle().fill(e.kind == "approval" ? Palette.warn : e.kind == "request" ? Palette.signal : Palette.textFaint)
                                    .frame(width: 8, height: 8).padding(.top, 6)
                                if index < events.count - 1 {
                                    Rectangle().fill(Palette.line).frame(width: 1).frame(maxHeight: .infinity)
                                }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.text).font(.system(size: 14.5)).foregroundStyle(Palette.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(shortAgo(e.at)).font(.system(size: 12)).foregroundStyle(Palette.textFaint)
                            }
                            .padding(.bottom, 16)
                        }
                        .padding(.horizontal, 22)
                    }
                }
            } else {
                LoadingState().frame(height: 240)
            }
        }
        .task { await load() }
    }

    private func load() async { events = (try? await session.api.timeline(projectId: projectId)) ?? events ?? [] }
}
