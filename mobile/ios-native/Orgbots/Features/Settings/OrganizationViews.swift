import SwiftUI

// The organization's pages in the Control center: its people, its defaults and limits,
// and the cloud computer. Each reads and writes only what `/v1/members`, `/v1/admin` and
// `/v1/computer` offer.

private func roleWord(_ role: String) -> String { role.isEmpty ? role : role.prefix(1).uppercased() + role.dropFirst() }

/// Team and members: who is here; an owner or admin invites people, changes roles,
/// suspends and restores, makes sign-in links and resets two-step sign-in.
struct MembersView: View {
    @Environment(Session.self) private var session
    @State private var members: [JSON]?
    @State private var meId = ""
    @State private var invites: [JSON] = []
    @State private var error: String?
    @State private var email = ""
    @State private var role = "member"
    @State private var inviting = false
    /// A link just made, to send: an invitation or a sign-in link.
    @State private var link: (title: String, url: String)?
    @State private var resetting: JSON?
    @State private var suspending: JSON?

    private var admin: Bool {
        let me = session.me
        return me == nil || me?.role == "owner" || me?.role == "admin"
    }

    var body: some View {
        ShellPage("Team and members", subtitle: members.map { "\($0.count) \($0.count == 1 ? "person" : "people")" }, leading: .back,
                  refresh: load, ground: SettingsTone.ground) {
            EmptyView()
        } content: {
            VStack(spacing: 0) {
                if let error { SettingsNotice(error) }
                if let link {
                    SettingsSectionLabel(link.title)
                    SettingsGroup {
                        SettingsRowLabel(icon: .openInNew, label: link.url) {
                            ShareLink(item: link.url) { Icon(.sendOutlined, size: 20).foregroundStyle(Palette.text) }
                        }
                        SettingsButtonRow(icon: .contentCopy, label: "Copy link", chevron: false) {
                            UIPasteboard.general.string = link.url
                            session.say("Link copied")
                        }
                    }
                    Text("It works once. Send it only to the person it is for.")
                        .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.top, 6)
                }
                if let members {
                    SettingsSectionLabel("People")
                    SettingsGroup {
                        ForEach(members, id: \.self) { m in memberRow(m) }
                    }
                } else if error == nil {
                    ProgressView().padding(.top, 40)
                }
                if admin {
                    SettingsSectionLabel("Invite someone")
                    VStack(spacing: 10) {
                        TextField("Email", text: $email)
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .settingsField()
                        HStack(spacing: 8) {
                            ForEach(["member", "admin"], id: \.self) { r in
                                SettingsPick(label: roleWord(r), selected: role == r) { role = r }
                            }
                            Spacer()
                        }
                        SettingsWidePill(label: "Make invitation link", busy: inviting, enabled: email.contains("@")) { invite() }
                    }
                    if !invites.isEmpty {
                        SettingsSectionLabel("Invitations not yet used")
                        SettingsGroup {
                            ForEach(invites, id: \.self) { i in
                                SettingsRowLabel(icon: .personAddAlt, label: i["email"].string,
                                                 detail: "\(roleWord(i["role"].string)) · expires \(i["expires_at"].date.map { timeAgo($0) } ?? "")") {
                                    Button("Revoke", role: .destructive) { run { try await session.api.revokeInvite(i["id"].string) } }
                                        .buttonStyle(.glass).controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .task { await load() }
        .confirmationDialog("Reset two-step sign-in?", isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } }),
                            titleVisibility: .visible, presenting: resetting) { m in
            Button("Reset", role: .destructive) { run { try await session.api.resetTwoStep(m["id"].string) } }
        } message: { m in
            Text("For someone who lost their phone and recovery codes. \(name(m)) is signed out everywhere and sets two-step up again.")
        }
        .confirmationDialog("Suspend this person?", isPresented: Binding(get: { suspending != nil }, set: { if !$0 { suspending = nil } }),
                            titleVisibility: .visible, presenting: suspending) { m in
            Button("Suspend", role: .destructive) { run { try await session.api.updateMember(m["id"].string, ["active": false]) } }
        } message: { m in
            Text("\(name(m)) can’t sign in until restored. Their agents and chats stay.")
        }
    }

    private func name(_ m: JSON) -> String { m["name"].string.isEmpty ? m["email"].string : m["name"].string }

    private func memberRow(_ m: JSON) -> some View {
        let isMe = m["id"].string == meId
        let active = m["active"].boolOrNil ?? true
        let detail = [
            isMe ? "You" : nil,
            m["name"].string.isEmpty ? nil : m["email"].string,
            active ? nil : "Suspended",
            m["two_step"].bool ? "Two-step on" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
        return SettingsRowLabel(icon: nil, label: name(m), detail: detail.isEmpty ? nil : detail) {
            HStack(spacing: 8) {
                Text(roleWord(m["role"].string)).font(.system(size: 15)).foregroundStyle(Palette.textDim)
                if admin && !isMe {
                    Menu {
                        Section("Role") {
                            ForEach(["owner", "admin", "member"], id: \.self) { r in
                                Button {
                                    run { try await session.api.updateMember(m["id"].string, ["role": .string(r)]) }
                                } label: {
                                    if m["role"].string == r { Label { Text(roleWord(r)) } icon: { Icon(.check) } } else { Text(roleWord(r)) }
                                }
                            }
                        }
                        Button { makeSignInLink(m) } label: { Label { Text("Make a sign-in link") } icon: { Icon(.keyOutlined) } }
                        if m["two_step"].bool {
                            Button { resetting = m } label: { Label { Text("Reset two-step sign-in") } icon: { Icon(.lockOutline) } }
                        }
                        if active {
                            Button(role: .destructive) { suspending = m } label: { Label { Text("Suspend") } icon: { Icon(.circlePause) } }
                        } else {
                            Button { run { try await session.api.updateMember(m["id"].string, ["active": true]) } } label: {
                                Label { Text("Restore") } icon: { Icon(.restore) }
                            }
                        }
                    } label: {
                        Icon(.moreVert, size: 19).foregroundStyle(Palette.textDim).frame(width: 32, height: 36).contentShape(.rect)
                    }
                    .accessibilityLabel("Change \(name(m))")
                }
            }
        }
    }

    private func load() async {
        do {
            let found = try await session.api.members()
            withAnimation(.smooth) {
                members = found.members.sorted { a, b in
                    let rank = ["owner": 0, "admin": 1, "member": 2]
                    let (ra, rb) = (rank[a["role"].string] ?? 3, rank[b["role"].string] ?? 3)
                    return ra != rb ? ra < rb : name(a).localizedCompare(name(b)) == .orderedAscending
                }
                meId = found.me
            }
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
        if admin, let i = try? await session.api.invites() { invites = i }
    }

    private func invite() {
        inviting = true
        Task {
            await attempt(session, "Couldn’t invite") {
                let made = try await session.api.invite(email: email.trimmingCharacters(in: .whitespaces), role: role)
                withAnimation(.smooth) { link = ("Invitation for \(made["email"].string)", made["link"].string) }
                email = ""
                Haptic.success()
                await load()
            }
            inviting = false
        }
    }

    private func makeSignInLink(_ m: JSON) {
        Task {
            await attempt(session, "Couldn’t make a link") {
                let url = try await session.api.signInLink(m["id"].string)
                withAnimation(.smooth) { link = ("Sign-in link for \(name(m))", url) }
                Haptic.success()
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            await attempt(session, "Couldn’t change that") {
                try await work()
                Haptic.success()
                await load()
            }
        }
    }
}

/// The organization's defaults and limits, for owners and admins: what every agent may
/// reach and do, and the budgets and ceilings every project and main agent works under.
struct OrganizationView: View {
    @Environment(Session.self) private var session
    @State private var policy: JSON?
    @State private var error: String?
    @State private var saving = false
    // The policy.
    @State private var requireReview = false
    @State private var templateLinks = true
    @State private var membersAddApps = false
    @State private var allowlist = false
    @State private var maxFileMb = ""
    // Collaboration defaults and ceilings, as text while edited ("" for none).
    @State private var dailyBudget = ""
    @State private var monthlyBudget = ""
    @State private var messagesCeiling = ""
    @State private var retention = ""

    var body: some View {
        ShellPage("Organization", subtitle: "Defaults and limits for every agent and project.", leading: .back, ground: SettingsTone.ground) {
            EmptyView()
        } content: {
            VStack(spacing: 0) {
                if let error { SettingsNotice(error) }
                if let policy {
                    SettingsSectionLabel("What agents may do")
                    SettingsGroup {
                        toggle(.verifiedUserOutlined, "Review risky steps", "Every agent has a second model check risky steps.", $requireReview)
                        toggle(.openInNew, "Share agents by link", "People can share an agent’s template as a link.", $templateLinks)
                        toggle(.apps, "Members add apps", "Members, not only admins, can connect apps.", $membersAddApps)
                        toggle(.dnsOutlined, "Only allowed websites",
                               "\(policy["allowed_hosts"].strings.count) allowed. The list is edited on the web.", $allowlist)
                    }
                    SettingsSectionLabel("Limits")
                    SettingsGroup {
                        number("Daily budget", "Dollars a day, for each project and main agent", $dailyBudget, decimal: true)
                        number("Monthly budget", "Dollars a month, for each project and main agent", $monthlyBudget, decimal: true)
                        number("Messages between agents", "The most any project may allow a day", $messagesCeiling)
                        number("Keep history", "Days, 7 to 3650", $retention)
                        number("Largest file", "MB, up to \(policy["max_file_mb_ceiling"].int)", $maxFileMb)
                    }
                    Text("Blank means no limit set here. A project or main agent can be stricter, never looser than a ceiling.")
                        .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.top, 8)
                    SettingsWidePill(label: "Save", busy: saving) { save() }
                        .padding(.top, 18)
                } else if error == nil {
                    ProgressView().padding(.top, 40)
                }
            }
            .padding(.horizontal, 16)
        }
        .task { await load() }
    }

    private func toggle(_ icon: Ic, _ label: String, _ detail: String, _ on: Binding<Bool>) -> some View {
        SettingsRowLabel(icon: icon, label: label, detail: detail) { Toggle("", isOn: on).labelsHidden() }
    }

    private func number(_ label: String, _ detail: String, _ text: Binding<String>, decimal: Bool = false) -> some View {
        SettingsRowLabel(icon: nil, label: label, detail: detail) {
            TextField("None", text: text)
                .keyboardType(decimal ? .decimalPad : .numberPad)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 16))
                .frame(width: 90)
        }
    }

    private func load() async {
        do {
            let p = try await session.api.adminPolicy()
            let c = p["collab"]
            requireReview = p["require_review"].bool
            templateLinks = p["template_links"].boolOrNil ?? true
            membersAddApps = p["members_add_apps"].bool
            allowlist = p["network"].string == "allowlist"
            maxFileMb = p["max_file_mb"].intOrNil.map(String.init) ?? ""
            dailyBudget = c["defaults"]["budget_daily_cents"].intOrNil.map(Self.dollars) ?? ""
            monthlyBudget = c["defaults"]["budget_monthly_cents"].intOrNil.map(Self.dollars) ?? ""
            messagesCeiling = c["ceilings"]["daily_bot_messages"].intOrNil.map(String.init) ?? ""
            retention = c["retention_days"].intOrNil.map(String.init) ?? ""
            withAnimation(.smooth) { policy = p }
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    static func dollars(_ cents: Int) -> String { cents % 100 == 0 ? "\(cents / 100)" : String(format: "%.2f", Double(cents) / 100) }

    private static func cents(_ text: String) -> Int? {
        Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)).map { Int(($0 * 100).rounded()) }
    }

    private func save() {
        guard let policy else { return }
        saving = true
        Task {
            await attempt(session, "Couldn’t save") {
                // Every field of the policy goes back: one left out would be reset.
                var p: Json = [
                    "network": .string(allowlist ? "allowlist" : "open"),
                    "allowed_hosts": policy["allowed_hosts"],
                    "require_review": .bool(requireReview),
                    "template_links": .bool(templateLinks),
                    "members_add_apps": .bool(membersAddApps),
                ]
                if let mb = Int(maxFileMb.trimmingCharacters(in: .whitespaces)) { p["max_file_mb"] = .number(Double(mb)) }
                try await session.api.saveAdminPolicy(.object(p))

                // The defaults and ceilings go back whole, with only these changed.
                var defaults = policy["collab"]["defaults"].object
                var ceilings = policy["collab"]["ceilings"].object
                defaults["budget_daily_cents"] = Self.cents(dailyBudget).map { .number(Double($0)) }
                defaults["budget_monthly_cents"] = Self.cents(monthlyBudget).map { .number(Double($0)) }
                ceilings["daily_bot_messages"] = Int(messagesCeiling).map { .number(Double($0)) }
                var c: Json = ["defaults": .object(defaults), "ceilings": .object(ceilings)]
                if let days = Int(retention) { c["retention_days"] = .number(Double(days)) }
                try await session.api.saveAdminCollab(.object(c))
                Haptic.success()
                session.say("Saved")
                await load()
            }
            saving = false
        }
    }
}

/// The person's cloud computer: whether it is up, the screens on it, and a restart.
struct ComputerView: View {
    @Environment(Session.self) private var session
    @State private var status: JSON?
    @State private var error: String?
    @State private var confirmReset = false
    @State private var resetting = false

    var body: some View {
        let up = status?["reachable"].bool ?? false
        ShellPage("Cloud computer", subtitle: "Where your agents browse and work.", leading: .back, refresh: load, ground: SettingsTone.ground) {
            EmptyView()
        } content: {
            VStack(spacing: 0) {
                if let error { SettingsNotice(error) }
                if let status {
                    SettingsGroup {
                        SettingsRowLabel(icon: .desktopWindowsOutlined, label: "Status",
                                         value: up ? "Running" : (status["stopped"].bool ? "Asleep" : "Not reachable"))
                        if up {
                            SettingsRowLabel(icon: .layers, label: "Screens open", value: "\(status["screens"].array.count)")
                        }
                    }
                    if !up {
                        Text("It starts on its own when one of your agents needs it.")
                            .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.top, 8)
                    }
                    SettingsGroup {
                        SettingsButtonRow(icon: .refresh, label: "Restart the browsers", detail: "If a screen is stuck. Your agents’ work in them stops.",
                                          chevron: false, danger: true) { confirmReset = true } trailing: {
                            if resetting { SettingsSpinner() }
                        }
                    }
                    .padding(.top, 18)
                } else if error == nil {
                    ProgressView().padding(.top, 40)
                }
            }
            .padding(.horizontal, 16)
        }
        .task { await load() }
        .confirmationDialog("Restart the browsers?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Restart", role: .destructive) { reset() }
        } message: {
            Text("Every one of your agents’ browsers restarts. What they were doing on a page stops.")
        }
    }

    private func load() async {
        do {
            let s = try await session.api.computerStatus()
            withAnimation(.smooth) { status = s }
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func reset() {
        resetting = true
        Task {
            await attempt(session, "Couldn’t restart") {
                try await session.api.resetComputer()
                Haptic.success()
                session.say("Restarted")
                await load()
            }
            resetting = false
        }
    }
}
