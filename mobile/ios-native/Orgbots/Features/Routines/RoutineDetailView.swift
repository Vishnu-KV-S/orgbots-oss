import SwiftUI
import UIKit

/// One routine: what it does, when, its recent runs, and running it now.
struct RoutineDetailView: View {
    let bot: Bot
    @State var routine: Routine
    /// Something about it changed (or it was deleted): the list reloads.
    var onChanged: () -> Void = {}

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var runs: [RoutineRun]?
    @State private var error: String?
    @State private var notice: String?
    @State private var running = false
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var ranTick = 0

    var body: some View {
        let r = routine
        BotDetailsPage("Routine", refresh: load) {
            Text(r.name).font(.system(size: 24, weight: .bold)).foregroundStyle(Palette.text)
            Text(headline).font(.system(size: 15)).foregroundStyle(Palette.textDim).padding(.top, 6)
            BotDetailsRowGroup {
                BotDetailsSwitchRow(
                    title: "On",
                    detail: r.active && r.nextFireAt != nil ? "Next run \(RoutineText.at(r.nextFireAt!))" : r.active ? "Runs when an event arrives" : "Paused",
                    isOn: Binding(get: { routine.active }, set: { toggle($0) })
                )
            }
            .padding(.top, 14)
            if r.needsSecret {
                BotDetailsNotice("\(RoutineText.sources[r.source ?? ""] ?? "The sender") deliveries are refused until a signing secret is set. Tap Edit to set one.")
                    .padding(.top, 12)
            }
            BotDetailsLabel("Instruction")
            Text(r.instruction)
                .font(.system(size: 15.5)).lineSpacing(5)
                .foregroundStyle(Palette.text)
                .textSelection(.enabled)
            if let hook = r.hookUrl, !hook.isEmpty {
                BotDetailsLabel("Events go to")
                BotDetailsRowGroup {
                    HStack(spacing: 8) {
                        Text(hook).font(.system(size: 14)).foregroundStyle(Palette.text).lineLimit(2).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            Haptic.tap()
                            UIPasteboard.general.string = hook
                            session.say("Copied")
                        } label: {
                            Icon(.copy, size: 20).foregroundStyle(Palette.textFaint).frame(width: 44, height: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy address")
                    }
                    .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
                    .contextMenu {
                        Button { UIPasteboard.general.string = hook } label: { Label { Text("Copy") } icon: { Icon(.copy) } }
                        ShareLink(item: hook)
                    }
                }
                Text("Paste this into \(RoutineText.pasteInto[r.source ?? ""] ?? RoutineText.pasteInto["webhook"]!).")
                    .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.textFaint)
                    .padding(.horizontal, 4).padding(.top, 8)
            }
            VStack(spacing: 10) {
                if let notice { BotDetailsNotice(notice, error: false) }
                if let error { BotDetailsNotice(error) }
                BotDetailsPill(label: "Run now", icon: .playArrowRounded, busy: running) { Task { await runNow() } }
                    .sensoryFeedback(.success, trigger: ranTick)
            }
            .padding(.top, 20)
            Text("Drafts only: nothing is sent, posted or bought.")
                .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
            BotDetailsLabel("Recent runs")
            if let runs {
                if runs.isEmpty {
                    Text("It hasn’t run yet.").font(.system(size: 14.5)).foregroundStyle(Palette.textFaint)
                        .padding(.horizontal, 4).padding(.vertical, 8)
                } else {
                    BotDetailsRowGroup {
                        ForEach(runs) { run in RoutineRunRow(run: run) }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(16)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { editing = true } label: { Icon(.editOutlined) }
                    .accessibilityLabel("Edit routine")
                Button { confirmingDelete = true } label: { Icon(.deleteOutline, size: 20).foregroundStyle(Palette.danger) }
                    .accessibilityLabel("Delete routine")
            }
        }
        .task { await load() }
        .solidSheet(isPresented: $editing) {
            RoutineEditor(routine: routine) { fields in
                editing = false
                guard !fields.isEmpty else { return }
                Task { await save(fields) }
            }
        }
        .confirmationDialog("Delete this routine?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            Text("“\(routine.name)” stops running and its history goes with it.")
        }
    }

    private var headline: String {
        var parts = [RoutineText.trigger(routine)]
        if routine.kind == "schedule" && !routine.timezone.isEmpty { parts.append(routine.timezone) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            runs = try await session.api.listRoutineRuns(bot.id, routineId: routine.id)
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func toggle(_ on: Bool) {
        Haptic.tap()
        routine.active = on
        Task {
            do {
                routine = try await session.api.updateRoutine(bot.id, routineId: routine.id, ["active": .bool(on)])
                onChanged()
            } catch {
                routine.active = !on
                self.error = error.localizedDescription
            }
        }
    }

    private func runNow() async {
        running = true
        notice = nil
        error = nil
        do {
            let sent = try await session.api.testRoutine(bot.id, routineId: routine.id)
            if sent.admitted {
                notice = "\(bot.name) is running it now, drafts only."
                ranTick += 1
            } else {
                error = sent.refusalReason ?? "It couldn’t run right now."
            }
        } catch {
            self.error = error.localizedDescription
        }
        running = false
        await load()
    }

    private func save(_ fields: Json) async {
        do {
            routine = try await session.api.updateRoutine(bot.id, routineId: routine.id, .object(fields))
            error = nil
            onChanged()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() async {
        do {
            try await session.api.deleteRoutine(bot.id, routineId: routine.id)
            onChanged()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One run: how it went, what started it, when, and anything it said.
private struct RoutineRunRow: View {
    let run: RoutineRun

    var body: some View {
        let failed = run.status == "refused" || run.status == "missed"
        HStack(spacing: 16) {
            Icon(run.status == "started" ? .checkCircleOutline : run.status == "queued" ? .hourglassEmpty : .errorOutline, size: 24)
                .foregroundStyle(failed ? Palette.danger : Palette.textDim)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(RoutineText.runStatus[run.status] ?? run.status) · \(run.trigger == "test" ? "Run now" : run.trigger == "event" ? "Event" : "On schedule")")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.text)
                Text(([RoutineText.at(run.createdAt)] + (run.detail.isEmpty ? [] : [run.detail])).joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textFaint)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(minHeight: 56)
    }
}
