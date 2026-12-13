import SwiftUI

/// What the person switched off in a kit, and whether they let its "allow" rules in.
/// Sent with the import as `leave_out` and `keep_allows`.
struct NewBotKitChoices: Equatable {
    /// The skills and routines left out, by name.
    var skills: Set<String> = []
    var routines: Set<String> = []
    var keepAllows = false

    var toImport: Json {
        [
            "keep_allows": .bool(keepAllows),
            "leave_out": ["skills": JSON(skills.sorted()), "routines": JSON(routines.sorted())],
        ]
    }
}

/// An approval rule's action, in words — as the Rules screen names them.
let newBotRuleActions: [String: String] = [
    "*": "Any action",
    "navigate": "Opening a page",
    "click": "Clicking",
    "type": "Typing",
    "select": "Choosing an option",
    "press": "Pressing a key",
    "upload": "Uploading files to a site",
    "paste": "Pasting",
    "download": "Downloading files",
    "point": "Clicking outside the page",
    "sign_in": "Signing in with a saved login",
    "run_command": "Running commands in the sandbox",
    "run_local": "Running commands on this computer",
    "use_connector": "Using a connected app",
]

/// A rule's decision, in words.
let newBotRuleDecisions = ["allow": "Allow", "ask": "Ask first", "deny": "Never"]

private func newBotRule(_ r: JSON) -> String {
    let action = newBotRuleActions[r["action_type"].string] ?? r["action_type"].display
    let host = r["host"].string
    return host.isEmpty ? action : "\(action) on \(host)"
}

/// What a template adds to the agent it makes, before the agent exists — the web's
/// `KitReview`: its skills, routines, approval rules and suggested apps, and for a team,
/// each helper. Every skill and routine has a switch; the server leaves out what is off.
///
/// The rules are the server's (`domain/templates.py`) and this only shows them: gallery
/// skills arrive ready, routines arrive paused, "allow" rules are kept only if the person
/// ticks the box, and apps are suggestions, never installed here.
struct NewBotKitReview: View {
    /// The gallery template as `catalogueTemplate` returns it.
    var kit: JSON
    @Binding var choices: NewBotKitChoices

    var body: some View {
        let template = kit["template"]
        let name = template["name"].stringOrNil ?? "It"
        let plan = kit["plan"]
        let skills = plan["skills"].array
        let routines = plan["routines"].array
        let rules = plan["rules"].array
        let allows = plan["allows"].array
        let apps = plan["apps"].array
        let helpers = kit["helpers"].array
        let autoReview = template["auto_review"].bool

        VStack(alignment: .leading, spacing: 0) {
            if !skills.isEmpty {
                BotDetailsLabel("Skills · \(skills.count - choices.skills.count)")
                intro("Procedures \(name) follows for its main jobs. Read one before you keep it — a skill is instructions.")
                BotDetailsRowGroup(inset: 16) {
                    ForEach(Array(skills.enumerated()), id: \.offset) { _, s in
                        NewBotSkillRow(skill: s, on: toggle(\.skills, s["name"].string))
                    }
                }
            }

            if !routines.isEmpty {
                BotDetailsLabel("Routines · \(routines.count - choices.routines.count)")
                intro("Work it can do on a schedule or when something happens. They arrive paused: turn each one on in Routines once you’ve read it.")
                BotDetailsRowGroup(inset: 16) {
                    ForEach(Array(routines.enumerated()), id: \.offset) { _, r in
                        let routineName = r["name"].display
                        let when = r["when"].display
                        NewBotSwitchable(
                            on: toggle(\.routines, routineName),
                            semantics: "Add the \(routineName) routine",
                            title: routineName,
                            meta: [when.isEmpty ? nil : when, "Paused"].compactMap { $0 }.joined(separator: " · "),
                            detail: r["instruction"].display
                        )
                    }
                }
            }

            if !rules.isEmpty || !allows.isEmpty || autoReview {
                BotDetailsLabel("Approvals")
                intro("Added to the defaults: it already asks before anything consequential.")
                BotDetailsRowGroup(inset: 16) {
                    ForEach(Array(rules.enumerated()), id: \.offset) { _, r in
                        let decision = r["decision"].string
                        HStack(spacing: 12) {
                            Text(newBotRule(r)).font(.system(size: 15)).foregroundStyle(Palette.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(newBotRuleDecisions[decision] ?? decision)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(decision == "deny" ? Palette.danger : Palette.textDim)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .frame(minHeight: 48)
                    }
                    if autoReview {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Auto Review").font(.system(size: 15)).foregroundStyle(Palette.text)
                            Text("A second model checks each risky step against what you asked")
                                .font(.system(size: 13)).lineSpacing(2).foregroundStyle(Palette.textFaint)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .frame(minHeight: 48)
                    }
                    if !allows.isEmpty {
                        NewBotCheckRow(
                            on: $choices.keepAllows,
                            text: "Also let it go ahead without asking for \(allows.map(newBotRule).joined(separator: "; ")). Leave this off unless you trust whoever made the template."
                        )
                    }
                }
            }

            if !apps.isEmpty {
                BotDetailsLabel("Works best with")
                intro("Apps from the marketplace it can use directly. Nothing is installed now — add them in the web app’s Apps when you want them.")
                BotDetailsRowGroup(inset: 16) {
                    ForEach(Array(apps.enumerated()), id: \.offset) { _, a in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a["title"].display).font(.system(size: 15)).foregroundStyle(Palette.text)
                            Text(a["blurb"].display + (a["needs_token"].bool ? " Needs a token from you." : ""))
                                .font(.system(size: 13)).lineSpacing(2).foregroundStyle(Palette.textFaint)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                }
            }

            if !helpers.isEmpty {
                BotDetailsLabel("Its team · \(helpers.count)")
                intro("Helpers made with it, under it. \(name) hands them work; they share its files, and each brings its own skills.")
                BotDetailsRowGroup(inset: 16) {
                    ForEach(Array(helpers.enumerated()), id: \.offset) { _, h in
                        helper(h)
                    }
                }
            }
        }
    }

    private func intro(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).lineSpacing(2).foregroundStyle(Palette.textFaint)
            .padding(.horizontal, 6).padding(.bottom, 8)
    }

    private func toggle(_ set: WritableKeyPath<NewBotKitChoices, Set<String>>, _ name: String) -> Binding<Bool> {
        Binding(
            get: { !choices[keyPath: set].contains(name) },
            set: { on in
                if on { choices[keyPath: set].remove(name) } else { choices[keyPath: set].insert(name) }
            }
        )
    }

    private func helper(_ h: JSON) -> some View {
        let t = h["template"]
        let skills = h["plan"]["skills"].array
        let mission = t["brief"]["mission"].string
        let line = [
            t["label"].display.isEmpty ? nil : t["label"].display,
            skills.isEmpty ? nil : skills.map { "/\($0["name"].display)" }.joined(separator: ", "),
        ].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 2) {
            Text(t["name"].display).font(.system(size: 15)).foregroundStyle(Palette.text)
            Text(line).font(.system(size: 13)).lineSpacing(2).foregroundStyle(Palette.textFaint)
            if !mission.isEmpty {
                Text(mission).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Palette.textDim).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

/// A box to tick, before its words (Flutter's leading `CheckboxListTile`).
private struct NewBotCheckRow: View {
    @Binding var on: Bool
    var text: String

    var body: some View {
        Button {
            Haptic.tap()
            on.toggle()
        } label: {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(on ? Palette.accent : .clear)
                    RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Palette.accent : Palette.lineStrong, lineWidth: 1.5)
                    if on { Icon(.check, size: 15).foregroundStyle(Palette.onAccent) }
                }
                .frame(width: 22, height: 22)
                .padding(.top, 1)
                Text(text).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Palette.textDim)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(BotDetailsRowPress())
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.smooth(duration: 0.15), value: on)
    }
}

/// A part of the kit that can be left out: its name, a line about it, a switch.
struct NewBotSwitchable<More: View>: View {
    @Binding var on: Bool
    var semantics: String
    var title: String
    var meta: String
    var detail = ""
    @ViewBuilder var more: () -> More

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(meta).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(semantics, isOn: $on).labelsHidden().tint(Palette.accent)
            }
            if !detail.isEmpty {
                Text(detail).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Palette.textDim).padding(.top, 6)
            }
            more()
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
        .opacity(on ? 1 : 0.55)
        .animation(.smooth(duration: 0.2), value: on)
        .sensoryFeedback(.selection, trigger: on)
    }
}

extension NewBotSwitchable where More == EmptyView {
    init(on: Binding<Bool>, semantics: String, title: String, meta: String, detail: String = "") {
        self.init(on: on, semantics: semantics, title: title, meta: meta, detail: detail) { EmptyView() }
    }
}

/// A skill in the kit: what it is, whether the library already has it, its steps.
struct NewBotSkillRow: View {
    var skill: JSON
    @Binding var on: Bool
    @State private var open = false

    var body: some View {
        let s = skill
        let name = s["name"].display
        let title = s["title"].display
        let existing = s["existing"]
        let status = existing.isObject
            ? "In your library · it uses that one\(existing["status"].string == "draft" ? ", still a draft" : "")"
            : s["status"].string == "draft" ? "Draft · offered once you mark it ready" : "Ready · for this agent only"
        let steps = s["steps"].array.map(\.display)
        let checks = s["checks"].display
        let approvals = s["approvals"].display
        NewBotSwitchable(
            on: $on,
            semantics: "Add the /\(name) skill",
            title: title.isEmpty ? "/\(name)" : "/\(name) — \(title)",
            meta: status,
            detail: s["when"].display
        ) {
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button(open ? "Hide the steps" : "Read the steps") {
                        Haptic.tap()
                        withAnimation(.smooth) { open.toggle() }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.textDim)
                    .buttonStyle(.plain)
                    .frame(minHeight: 36)
                    if open {
                        ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                            Text("\(i + 1). \(step)")
                        }
                        if !checks.isEmpty { Text("Checks: \(checks)") }
                        if !approvals.isEmpty { Text("Needs approval: \(approvals)") }
                    }
                }
                .font(.system(size: 14)).lineSpacing(3)
                .foregroundStyle(Palette.textDim)
            }
        }
    }
}
