import SwiftUI

/// General settings: who you are, how the app looks, the server, and signing out.
///
/// The drawer's account opens it as a sheet, with a way on to every other setting in the
/// Control center; the Control center's General row pushes it.
struct SettingsView: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    /// In the drawer's sheet: a close button, and a row on to the Control center.
    var inSheet = true
    var onAllSettings: () -> Void = {}
    @State private var showAbout = false

    var body: some View {
        @Bindable var themed = session
        let me = session.me
        ShellPage(inSheet ? "Account" : "General", leading: inSheet ? .close : .back, ground: SettingsTone.ground) {
            Button { showAbout = true } label: { Icon(.infoOutline) }
                .accessibilityLabel("About Orgbots")
        } content: {
            // Grouped cards and nothing over them, as iOS's settings are: who you are,
            // how the app looks and tells you things, what your bots share, the server.
            VStack(spacing: 0) {
                SettingsGroup {
                    HStack(spacing: 14) {
                        Text(me?.initial ?? "O")
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .frame(width: 48, height: 48)
                            .background(Palette.raised, in: .circle)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(me.map { $0.name.isEmpty ? $0.email : $0.name } ?? "You")
                                .font(.system(size: 17.5))
                                .foregroundStyle(Palette.text)
                            Text(me.map { "\($0.email) · \(settingsRole($0.role))" } ?? "Single user · \(settingsHost(session.server))")
                                .font(.system(size: 14.5))
                                .foregroundStyle(Palette.textDim)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .frame(minHeight: 72)
                    .accessibilityElement(children: .combine)
                }
                .riseIn(0)

                SettingsGroup {
                    Menu {
                        Picker("Appearance", selection: $themed.theme) {
                            ForEach(ThemeChoice.allCases) { choice in
                                Label { Text(choice.title) } icon: { Icon(settingsThemeIcon(choice)) }.tag(choice)
                            }
                        }
                    } label: {
                        SettingsRowLabel(icon: settingsThemeIcon(session.theme), label: "Appearance",
                                         value: session.theme.title, chevron: true)
                    }
                    .buttonStyle(SettingsRowPress())
                }
                .padding(.top, 18)
                .riseIn(1)

                if inSheet {
                    SettingsGroup {
                        SettingsButtonRow(icon: .settingsOutlined, label: "All settings",
                                          detail: "Notifications, models, usage, team and more, in the Control center") { onAllSettings() }
                    }
                    .padding(.top, 18)
                    .riseIn(2)
                }

                SettingsGroup {
                    SettingsRowLabel(icon: .dnsOutlined, label: "Server", value: settingsHost(session.server))
                    SettingsButtonRow(icon: .openInNew, label: "Open the web app") {
                        if let url = URL(string: session.server) { openURL(url) }
                    }
                }
                .padding(.top, 18)
                .riseIn(4)

                // Last, in a card of its own, so it is easy to find.
                if session.mode == "members" {
                    SettingsGroup {
                        SettingsButtonRow(icon: .logout, label: "Sign out", detail: me.map { "Signed in as \($0.email)" }, danger: true) {
                            Task { await session.signOut() }
                        }
                    }
                    .padding(.top, 18)
                    .riseIn(5)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
        .solidSheet(isPresented: $showAbout) {
            SettingsAboutSheet(server: session.server)
                .presentationDetents([.height(230)])
                .presentationDragIndicator(.visible)
        }
    }
}

func settingsHost(_ server: String) -> String {
    server.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
}

private func settingsRole(_ role: String) -> String { role.isEmpty ? role : role.prefix(1).uppercased() + role.dropFirst() }

private func settingsThemeIcon(_ choice: ThemeChoice) -> Ic {
    switch choice {
    case .system: .phoneIphone
    case .light: .lightMode
    case .dark: .darkMode
    }
}

/// What Orgbots is and where it is connected, from Settings' ⓘ.
private struct SettingsAboutSheet: View {
    var server: String
    var body: some View {
        VStack(spacing: 8) {
            Text("Orgbots").font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
            Text("Persistent AI employees that work in their own browser, remember what you teach them and ask before anything consequential.")
                .font(.system(size: 15))
                .lineSpacing(4)
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.textDim)
            Text("Connected to \(settingsHost(server)) · open source, MIT")
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.textFaint)
                .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }
}

/// The hosted service's rows: Billing for owners and admins, and the
/// platform's or a reseller's web panel for whoever runs one. Nothing on a server from
/// before plans, or when there is nothing to show.
struct SettingsAccountRows: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    var access: PlatformAccess?

    var body: some View {
        if let access, !access.edition.isEmpty {
            let me = session.me
            // Without members there is one person, and they run everything.
            let admin = me == nil || me?.role == "owner" || me?.role == "admin"
            let many = access.resellers.count > 1
            // AI providers are set up on the platform's admin panel, not here.
            let hasRows = (admin && access.saas) || (access.saas && access.platformAdmin) || !access.resellers.isEmpty
            if hasRows {
                SettingsGroup {
                    if admin && access.saas {
                        SettingsLinkRow(icon: SettingsIc.creditCard, label: "Billing") { BillingScreen() }
                    }
                    // The panels are web pages: they are for a desk, not a phone.
                    if access.saas && access.platformAdmin {
                        SettingsButtonRow(icon: SettingsIc.shieldUser, label: "Platform admin") { open("/platform") } trailing: {
                            Icon(.openInNew, size: 18).foregroundStyle(Palette.textFaint)
                        }
                    }
                    ForEach(access.resellers) { r in
                        if many {
                            SettingsButtonRow(icon: SettingsIc.store, label: "Reseller panel", value: r.name) {
                                open("/reseller/\(API.enc(r.id))")
                            }
                        } else {
                            SettingsButtonRow(icon: SettingsIc.store, label: "Reseller panel", detail: r.name) {
                                open("/reseller/\(API.enc(r.id))")
                            } trailing: {
                                Icon(.openInNew, size: 18).foregroundStyle(Palette.textFaint)
                            }
                        }
                    }
                }
                .padding(.top, 18)
                .riseIn(3)
            }
        }
    }

    private func open(_ path: String) {
        if let url = URL(string: "\(session.server)\(path)") { openURL(url) }
    }
}
