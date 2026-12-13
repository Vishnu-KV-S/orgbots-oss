import SwiftUI

/// What a bot does by itself: on a schedule, or when an event arrives. "Run now" runs one
/// at once, drafts only, so it can be tried without anything being sent.
struct RoutinesView: View {
    let bot: Bot
    @Environment(Session.self) private var session
    @State private var routines: [Routine]?
    @State private var error: String?
    @State private var creating = false
    @State private var opened: Routine?
    @State private var deleting: Routine?

    var body: some View {
        content
            .navigationTitle("Routines")
            .navigationBarTitleDisplayMode(.inline)
            .background(BotDetailsGround.page.ignoresSafeArea())
            .overlay(alignment: .bottomTrailing) {
                if routines != nil {
                    BotDetailsAddButton(label: "New routine") { creating = true }
                }
            }
            .task { await load() }
            .navigationDestination(item: $opened) { r in
                RoutineDetailView(bot: bot, routine: r) { Task { await load() } }
            }
            .solidSheet(isPresented: $creating) {
                RoutineEditor(routine: nil) { draft in
                    creating = false
                    Task {
                        await attempt(session, "Couldn’t create the routine") {
                            _ = try await session.api.createRoutine(bot.id, .object(draft))
                        }
                        await load()
                    }
                }
            }
            .confirmationDialog("Delete this routine?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    guard let r = deleting else { return }
                    Task {
                        await attempt(session, "Couldn’t delete") { try await session.api.deleteRoutine(bot.id, routineId: r.id) }
                        await load()
                    }
                }
            } message: {
                Text("“\(deleting?.name ?? "")” stops running and its history goes with it.")
            }
    }

    @ViewBuilder private var content: some View {
        if let routines {
            BotDetailsPage(horizontal: 16, refresh: load) {
                if let error {
                    BotDetailsNotice(error).padding(.bottom, 8)
                }
                if routines.isEmpty {
                    BotDetailsEmpty(
                        icon: .schedule, title: "No routines yet",
                        text: "Give \(bot.name) something to do by itself, like a check every weekday morning."
                    )
                    .padding(.horizontal, 16).padding(.top, 48)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(routines) { r in
                            RoutineRow(routine: r, onOpen: {
                                Haptic.tap()
                                opened = r
                            }, onToggle: { on in toggle(r, on) })
                            .riseIn()
                            .contextMenu {
                                Button { opened = r } label: { Label { Text("Open") } icon: { Icon(.openInNew) } }
                                Button { toggle(r, !r.active) } label: {
                                    Label { Text(r.active ? "Pause" : "Turn on") } icon: { Icon(r.active ? .pauseCircleOutline : .playCircleOutline) }
                                }
                                Button(role: .destructive) { deleting = r } label: { Label { Text("Delete") } icon: { Icon(.deleteOutline) } }
                            }
                        }
                    }
                    .padding(.bottom, 72)
                    .animation(.smooth, value: routines.map(\.id))
                }
            }
        } else if let error {
            VStack(spacing: 10) {
                BotDetailsNotice(error)
                BotDetailsPill(label: "Try again", kind: .secondary) { Task { await load() } }
            }
            .padding(16)
            .frame(maxWidth: 720, maxHeight: .infinity)
        } else {
            LoadingState()
        }
    }

    private func load() async {
        do {
            let list = try await session.api.listRoutines(bot.id)
            routines = list
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func toggle(_ r: Routine, _ on: Bool) {
        Haptic.tap()
        // Shown at once; the server's answer replaces it.
        if let i = routines?.firstIndex(where: { $0.id == r.id }) { routines?[i].active = on }
        Task {
            await attempt(session, "Couldn’t change it") {
                _ = try await session.api.updateRoutine(bot.id, routineId: r.id, ["active": .bool(on)])
            }
            await load()
        }
    }
}

/// A routine in the list: its name, when it runs, how it last went, and its switch.
private struct RoutineRow: View {
    let routine: Routine
    var onOpen: () -> Void
    var onToggle: (Bool) -> Void

    var body: some View {
        let r = routine
        BotDetailsCard {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(r.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(r.active ? Palette.text : Palette.textDim)
                        .lineLimit(2)
                    Text(lines.joined(separator: " · "))
                        .font(.system(size: 13)).lineSpacing(2)
                        .foregroundStyle(Palette.textFaint)
                    if r.needsSecret {
                        HStack(spacing: 6) {
                            Icon(.warningAmberRounded, size: 16)
                            Text("Needs a signing secret: open it and tap Edit").font(.system(size: 13))
                        }
                        .foregroundStyle(Palette.danger)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture(perform: onOpen)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen() }

                Toggle(r.active ? "Pause \(r.name)" : "Turn on \(r.name)", isOn: Binding(get: { r.active }, set: onToggle))
                    .labelsHidden()
                    .tint(Palette.accent)
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 12)
        }
    }

    private var lines: [String] {
        let r = routine
        var out = [RoutineText.trigger(r)]
        if r.active, let next = r.nextFireAt { out.append("Next: \(RoutineText.at(next))") }
        if let last = r.lastRun { out.append("\(RoutineText.runStatus[last.status] ?? last.status) \(timeAgo(last.createdAt)) ago") }
        if r.approval == "drafts" { out.append("Drafts only") }
        return out
    }
}
