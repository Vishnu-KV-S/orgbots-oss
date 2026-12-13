import SwiftUI

/// Settings → Notifications: everything about what reaches the phone, on one page.
/// Whether notifications are on at all; how much comes (everything, what you're waiting
/// for, or only what needs you); the Lock Screen; each agent; and Orgbots' own news.
struct NotificationSettingsView: View {
    @Environment(Session.self) private var session
    @State private var switching = false
    @State private var level = "waiting"
    @State private var showsWork = LiveActivities.showsWork
    @State private var promotions = false
    @State private var agents: [Bot]?
    @State private var muted: Set<String> = []

    var body: some View {
        let push = Push.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsGroup { mainSwitch(push) }
                if push.state == .on {
                    SettingsSectionLabel("What reaches you")
                    SettingsGroup {
                        levelRow("all", "Everything", "Every reply and task update, with sound")
                        levelRow("waiting", "When I’m waiting or needed",
                                 "Replies ring only from an agent you messaged in the last 30 minutes; others arrive silently")
                        levelRow("needed", "Only when an agent needs me",
                                 "Approvals, sign-ins and questions. No replies or updates")
                    }
                    Text("Approvals, sign-ins and questions always reach you, even in a Focus. Agents waiting on you share one card on the Lock Screen and take turns.")
                        .font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineSpacing(3)
                        .padding(.horizontal, 6).padding(.top, 8)

                    SettingsSectionLabel("Lock Screen")
                    SettingsGroup {
                        SettingsRowLabel(icon: .schedule, label: "Long tasks on the Lock Screen",
                                         detail: "While an agent works on something you asked, show it there with a Stop button") {
                            Toggle("Long tasks on the Lock Screen", isOn: Binding(
                                get: { showsWork },
                                set: { on in
                                    showsWork = on
                                    LiveActivities.showsWork = on
                                }
                            ))
                            .labelsHidden()
                        }
                    }

                    SettingsSectionLabel("Agents")
                    SettingsGroup { agentRows }

                    SettingsSectionLabel("From Orgbots")
                    SettingsGroup {
                        // The opt-in Apple asks for before any promotion: off unless turned on.
                        SettingsRowLabel(icon: .recordVoiceOverOutlined, label: "Announcements and offers",
                                         detail: "News, offers and upgrade deals. Service notices like maintenance always come") {
                            Toggle("Announcements and offers", isOn: Binding(
                                get: { promotions },
                                set: { on in
                                    promotions = on
                                    Task {
                                        do { try await push.setPromotions(on, session: session) } catch {
                                            promotions = !on
                                            session.say("Couldn’t change that: \(error.localizedDescription)")
                                        }
                                    }
                                }
                            ))
                            .labelsHidden()
                        }
                    }

                    SettingsGroup {
                        SettingsButtonRow(icon: .sendOutlined, label: "Send a test notification") {
                            Task {
                                do {
                                    try await push.test(session: session)
                                    session.say("Test sent. It should arrive in a few seconds.")
                                } catch {
                                    session.say(error.localizedDescription)
                                }
                            }
                        }
                    }
                    .padding(.top, 18)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 40)
            .animation(.smooth, value: push.state)
        }
        .settingsGroupedPage("Notifications")
        .task {
            level = Push.level(session)
            promotions = Push.promotions(session)
            async let all = try? session.api.listBots(level: "all")
            async let main = try? session.api.listBots(level: "main")
            async let quiet = try? session.api.mutedAgents()
            var seen = Set<String>()
            let list = ((await main ?? []) + (await all ?? [])).filter { !$0.hidden && seen.insert($0.id).inserted }
            muted = await quiet ?? []
            withAnimation(.smooth) { agents = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
        }
    }

    @ViewBuilder private func mainSwitch(_ push: Push) -> some View {
        let (why, can): (String?, Bool) = switch push.state {
        case .unsupported: ("This build of the app wasn’t given a Firebase project.", false)
        case .serverOff: ("Your server isn’t set up to notify phones yet.", false)
        case .denied: ("Notifications are off for Orgbots in the phone’s settings.", false)
        default: (push.error, true)
        }
        SettingsRowLabel(icon: .notificationsOutlined, label: "Notifications", detail: why ?? "When an agent replies or needs you") {
            Toggle("Notifications", isOn: Binding(
                get: { push.state == .on },
                set: { on in
                    switching = true
                    Task {
                        if on { await push.enable(session: session) } else { await push.disable(session: session, remember: true) }
                        switching = false
                    }
                }
            ))
            .labelsHidden()
            .disabled(!can || switching)
        }
        .sensoryFeedback(.selection, trigger: push.state)
        if push.state == .denied, let settings = URL(string: UIApplication.openNotificationSettingsURLString) {
            SettingsButtonRow(icon: .settingsOutlined, label: "Open the phone’s settings") {
                UIApplication.shared.open(settings)
            }
        }
    }

    /// One choice of how much reaches the phone, ticked when chosen.
    private func levelRow(_ value: String, _ label: String, _ detail: String) -> some View {
        SettingsButtonRow(icon: nil, label: label, detail: detail, chevron: false) {
            let before = level
            withAnimation(.smooth(duration: 0.2)) { level = value }
            Task {
                do { try await Push.shared.setLevel(value, session: session) } catch {
                    level = before
                    session.say("Couldn’t change that: \(error.localizedDescription)")
                }
            }
        } trailing: {
            Icon(.check, size: 18)
                .foregroundStyle(Palette.text)
                .opacity(level == value ? 1 : 0)
        }
        .sensoryFeedback(.selection, trigger: level)
    }

    /// Each agent with its own switch: off, it never notifies (approvals still show in
    /// the app).
    @ViewBuilder private var agentRows: some View {
        if let agents {
            if agents.isEmpty {
                Text("No agents yet.").font(.system(size: 15)).foregroundStyle(Palette.textFaint)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
            }
            ForEach(agents) { bot in
                HStack(spacing: 12) {
                    BotAvatar(botId: bot.id, appearance: bot.appearance, size: 30)
                    Text(bot.name).font(.system(size: 16)).foregroundStyle(Palette.text).lineLimit(1)
                    Spacer(minLength: 8)
                    Toggle(bot.name, isOn: Binding(
                        get: { !muted.contains(bot.id) },
                        set: { on in
                            if on { muted.remove(bot.id) } else { muted.insert(bot.id) }
                            Task {
                                do { try await session.api.setMuted(bot.id, !on) } catch {
                                    if on { muted.insert(bot.id) } else { muted.remove(bot.id) }
                                    session.say("Couldn’t change that: \(error.localizedDescription)")
                                }
                            }
                        }
                    ))
                    .labelsHidden()
                }
                .padding(.horizontal, 18).padding(.vertical, 9)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 18)
        }
    }
}
