import SwiftUI

/// A new routine, or the changes to `routine`: closes with the draft to create, or only
/// the fields that changed (empty when nothing did).
struct RoutineEditor: View {
    let routine: Routine?
    var onDone: (Json) -> Void

    @State private var name: String
    @State private var instruction: String
    @State private var events: String
    @State private var contains: String
    @State private var actor: String
    @State private var secret = ""
    @State private var kind: String
    @State private var source: String
    /// Nil: a schedule the choices can't make, kept as it is unless one is picked.
    @State private var every: RoutineEvery?
    @State private var hour: Int
    @State private var minute: Int
    @State private var weekday: Int
    @State private var drafts: Bool
    @State private var pickingTime = false
    /// The zone a new routine is saved in: the phone's; nil means UTC.
    private let zone = RoutineText.phoneZone

    init(routine: Routine?, onDone: @escaping (Json) -> Void) {
        self.routine = routine
        self.onDone = onDone
        let parsed = RoutineText.parseCron(routine?.cron)
        _name = State(initialValue: routine?.name ?? "")
        _instruction = State(initialValue: routine?.instruction ?? "")
        _events = State(initialValue: routine?.matchEvents.joined(separator: ", ") ?? "")
        _contains = State(initialValue: routine?.matchContains ?? "")
        _actor = State(initialValue: routine?.matchActor ?? "")
        _kind = State(initialValue: routine?.kind ?? "schedule")
        _source = State(initialValue: routine?.source ?? "github")
        let every: RoutineEvery? = routine == nil || routine?.kind != "schedule" ? .weekdays : parsed?.every
        _every = State(initialValue: every)
        _hour = State(initialValue: parsed?.hour ?? 9)
        _minute = State(initialValue: parsed?.minute ?? 0)
        _weekday = State(initialValue: parsed?.weekday ?? 1)
        _drafts = State(initialValue: routine?.approval == "drafts")
    }

    private var ready: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var signed: Bool { source == "github" || source == "slack" }

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
        } set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            hour = c.hour ?? 9
            minute = c.minute ?? 0
        }
    }

    private var zoneNote: String? {
        if let old = routine {
            return !old.timezone.isEmpty && old.timezone != RoutineText.phoneZone ? "Times are in \(old.timezone)." : nil
        }
        return zone == nil ? "Your phone’s time, saved in UTC." : nil
    }

    var body: some View {
        BotDetailsSheet(routine == nil ? "New routine" : "Edit routine") {
            TextField("Name", text: $name, prompt: botDetailsHint("Name, like “Morning price check”"))
                .textInputAutocapitalization(.sentences)
                .botDetailsField()
                .padding(.top, 14)
            TextField("Instruction", text: $instruction, prompt: botDetailsHint("What should it do each time?"), axis: .vertical)
                .lineLimit(3...6)
                .textInputAutocapitalization(.sentences)
                .botDetailsField()
                .padding(.top, 10)

            // The kind is chosen once: an edit keeps it, as on the web.
            if routine == nil {
                BotDetailsLabel("Runs")
                chips([("schedule", "On a schedule"), ("event", "When something happens")], kind) { kind = $0 }
            }

            if kind == "schedule" { scheduleSection } else { eventSection }

            BotDetailsSwitchRow(title: "Drafts only", detail: "It never sends, posts or buys: it leaves drafts for you.", isOn: $drafts)
                .padding(.leading, -16).padding(.trailing, -16)
                .padding(.top, 10)
            BotDetailsPill(label: routine == nil ? "Create routine" : "Save", enabled: ready) { onDone(draft()) }
                .padding(.top, 14)
        }
        .animation(.smooth, value: kind)
        .animation(.smooth, value: every)
    }

    private func chips(_ options: [(String, String)], _ value: String?, pick: @escaping (String) -> Void) -> some View {
        BotDetailsFlow {
            ForEach(options, id: \.0) { key, label in
                BotDetailsChip(label: label, selected: value == key, height: 48) { pick(key) }
            }
        }
    }

    /// A choice from a list, drawn as a field (Flutter's `DropdownButtonFormField`).
    private func dropdown<T: Hashable>(_ title: String, _ selection: Binding<T>, _ options: [(T, String)]) -> some View {
        Menu {
            Picker(title, selection: selection) {
                ForEach(options, id: \.0) { value, label in Text(label).tag(value) }
            }
        } label: {
            HStack {
                Text(options.first { $0.0 == selection.wrappedValue }?.1 ?? "").lineLimit(1)
                Spacer(minLength: 8)
                Icon(.expandMore, size: 20).foregroundStyle(Palette.textFaint)
            }
            .botDetailsField()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var scheduleSection: some View {
        BotDetailsLabel("When")
        BotDetailsFlow {
            ForEach(RoutineEvery.allCases) { e in
                BotDetailsChip(label: e.label, selected: every == e, height: 48) { every = e }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            if let every {
                switch every {
                case .hour:
                    dropdown("Minute", Binding(get: { [0, 15, 30, 45].contains(minute) ? minute : 0 }, set: { hour = 0; minute = $0 }),
                             [0, 15, 30, 45].map { ($0, "At \(String(format: "%02d", $0)) past the hour") })
                default:
                    if every == .week {
                        dropdown("Day", $weekday, (0..<7).map { ($0, "On \(RoutineText.days[$0])") })
                    }
                    BotDetailsPill(label: "At \(time.wrappedValue.formatted(date: .omitted, time: .shortened))", icon: .schedule, kind: .secondary) {
                        pickingTime = true
                    }
                    .popover(isPresented: $pickingTime) {
                        DatePicker("At", selection: time, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .padding()
                            .presentationCompactAdaptation(.popover)
                    }
                }
            } else {
                Text("Custom schedule: \(routine?.cron ?? ""). Pick one above to replace it.")
                    .font(.system(size: 14.5)).lineSpacing(3).foregroundStyle(Palette.textDim)
            }
            if let zoneNote {
                Text(zoneNote).font(.system(size: 13)).foregroundStyle(Palette.textFaint).padding(.top, -2)
            }
        }
        .padding(.top, 10)
    }

    @ViewBuilder private var eventSection: some View {
        BotDetailsLabel("From")
        if routine == nil {
            chips([("github", "GitHub"), ("slack", "Slack"), ("webhook", "Any webhook")], source) { source = $0 }
        } else {
            Text(RoutineText.sources[source] ?? source).font(.system(size: 16)).foregroundStyle(Palette.text)
        }
        BotDetailsLabel("Only these · leave blank for every delivery")
        TextField("Events", text: $events, prompt: botDetailsHint(source == "slack" ? "Events, like app_mention, message" : "Events, like issues.opened, pull_request"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .botDetailsField()
        TextField("Containing", text: $contains, prompt: botDetailsHint("Containing (optional)"))
            .botDetailsField()
            .padding(.top, 10)
        TextField("From user", text: $actor, prompt: botDetailsHint("From user (optional)"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .botDetailsField()
            .padding(.top, 10)
        BotDetailsLabel(routine?.hasSecret == true ? "Signing secret · type a new one to replace it"
            : signed ? "Signing secret · required" : "Signing secret · recommended")
        SecureField("Signing secret", text: $secret, prompt: botDetailsHint("Signing secret"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .botDetailsField()
        Text(signed ? "Deliveries without it are refused." : "So only the real sender can start it.")
            .font(.system(size: 13)).foregroundStyle(Palette.textDim)
            .padding(.top, 8)
    }

    private var match: Json {
        [
            "events": JSON(events.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }),
            "contains": .string(contains.trimmingCharacters(in: .whitespaces)),
            "actor": .string(actor.trimmingCharacters(in: .whitespaces)),
        ]
    }

    private func draft() -> Json {
        let schedule = kind == "schedule"
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let approval = drafts ? "drafts" : "default"
        guard let old = routine else {
            // Saved in the phone's zone; where it can't say, in UTC shifted by its offset.
            let offset = zone == nil ? TimeZone.current.secondsFromGMT() / 60 : 0
            var d: Json = [
                "name": .string(trimmedName),
                "instruction": .string(trimmedInstruction),
                "kind": .string(kind),
                "cron": schedule ? .string(RoutineText.scheduleCron(every ?? .weekdays, hour: hour, minute: minute, weekday: weekday, offsetMinutes: offset)) : .null,
                "timezone": .string(zone ?? "UTC"),
                "source": schedule ? .null : .string(source),
                "inputs": "",
                "output": "",
                "approval": .string(approval),
                "when_missing": "",
                "active": true,
                "match": schedule ? ["events": [], "contains": "", "actor": ""] : .object(match),
            ]
            if !schedule && !secret.isEmpty { d["signing_secret"] = .string(secret) }
            return d
        }
        // An edit keeps the routine's own zone: the times shown are in it.
        let cron = schedule && every != nil ? RoutineText.scheduleCron(every!, hour: hour, minute: minute, weekday: weekday) : old.cron
        let m = match
        let filtered = m["events"]!.strings.joined(separator: ",") != old.matchEvents.joined(separator: ",")
            || m["contains"]!.string != old.matchContains || m["actor"]!.string != old.matchActor
        var d: Json = [:]
        if trimmedName != old.name { d["name"] = .string(trimmedName) }
        if trimmedInstruction != old.instruction { d["instruction"] = .string(trimmedInstruction) }
        if schedule && cron != old.cron { d["cron"] = JSON(cron) }
        if !schedule && filtered { d["match"] = .object(m) }
        if approval != old.approval { d["approval"] = .string(approval) }
        if !schedule && !secret.isEmpty { d["signing_secret"] = .string(secret) }
        return d
    }
}
