import SwiftUI

private let calendarRepeats: [(value: String, label: String)] = [
    ("", "Does not repeat"),
    ("daily", "Every day"),
    ("weekdays", "Every weekday"),
    ("weekly", "Every week"),
    ("fortnightly", "Every 2 weeks"),
    ("monthly", "Every month"),
    ("yearly", "Every year"),
]

private let calendarReminderChoices = [-1, 0, 5, 10, 15, 30, 60, 1440]

/// A new event, or changes to one. `onSave` gets the fields the API takes, and saves
/// them; a failure stays on the form.
struct CalendarEventEditor: View {
    var event: CalEvent?
    var agents: [Bot]
    var onSave: (Json) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var location: String
    @State private var notes: String
    @State private var people: String
    @State private var allDay: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var repeatRule: String
    @State private var reminder: Int
    @State private var picked: Set<String>
    @State private var problem: String?
    @State private var busy = false
    @FocusState private var focus: CalendarEditorField?

    private enum CalendarEditorField: Hashable { case title, location, people, notes }

    init(event: CalEvent?, day: Date, agents: [Bot], onSave: @escaping (Json) async throws -> Void) {
        self.event = event
        self.agents = agents
        self.onSave = onSave
        let cal = CalendarMath.cal
        _title = State(initialValue: event?.title ?? "")
        _location = State(initialValue: event?.location ?? "")
        _notes = State(initialValue: event?.notes ?? "")
        _people = State(initialValue: (event?.attendees ?? []).filter { $0.kind == "person" }
            .map { $0.email.isEmpty ? $0.name : "\($0.name) <\($0.email)>" }.joined(separator: ", "))
        _allDay = State(initialValue: event?.allDay ?? false)
        // A new one starts on the day picked, at the hour after this one.
        let nextHour = cal.component(.hour, from: Date.now.addingTimeInterval(3600))
        let s = event?.start ?? (cal.date(bySettingHour: nextHour, minute: 0, second: 0, of: day) ?? day)
        _start = State(initialValue: s)
        let e: Date
        if let event {
            // An all-day event ends the midnight after its last day; the form shows the last day.
            e = event.allDay ? (cal.date(byAdding: .day, value: -1, to: event.end) ?? event.end) : event.end
        } else {
            e = s.addingTimeInterval(3600)
        }
        _end = State(initialValue: e)
        _repeatRule = State(initialValue: Self.initialRepeat(event))
        _reminder = State(initialValue: event.map { $0.reminders.first ?? -1 } ?? 10)
        _picked = State(initialValue: Set((event?.attendees ?? []).filter { $0.kind == "agent" }.map(\.id)))
    }

    private static func initialRepeat(_ e: CalEvent?) -> String {
        guard let e, e.repeats else { return "" }
        let known = [
            "FREQ=DAILY": "daily",
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR": "weekdays",
            "FREQ=WEEKLY": "weekly",
            "FREQ=WEEKLY;INTERVAL=2": "fortnightly",
            "FREQ=MONTHLY": "monthly",
            "FREQ=YEARLY": "yearly",
        ]
        return known[e.repeat] ?? e.repeat
    }

    var body: some View {
        let knownRepeat = calendarRepeats.contains { $0.value == repeatRule }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(event == nil ? "New event" : "Edit event")
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
                field("Title", $title, .title)
                Toggle(isOn: $allDay.animation()) {
                    Text("All day").font(.system(size: 16)).foregroundStyle(Palette.text)
                }
                .tint(Palette.accent)
                .frame(minHeight: 48)
                when("Starts", $start)
                when("Ends", $end)
                dropdown(calendarRepeats.first { $0.value == repeatRule }?.label ?? "Custom repeat") {
                    Picker("Repeat", selection: $repeatRule) {
                        ForEach(calendarRepeats, id: \.value) { r in Text(r.label).tag(r.value) }
                        if !knownRepeat { Text("Custom repeat").tag(repeatRule) }
                    }
                }
                dropdown(reminder < 0 ? "No reminder" : "Remind \(CalendarMath.before(reminder))") {
                    Picker("Reminder", selection: $reminder) {
                        ForEach(calendarReminderChoices, id: \.self) { m in
                            Text(m < 0 ? "No reminder" : "Remind \(CalendarMath.before(m))").tag(m)
                        }
                        if !calendarReminderChoices.contains(reminder) {
                            Text("Remind \(CalendarMath.before(reminder))").tag(reminder)
                        }
                    }
                }
                field("Location or link", $location, .location)
                    .textContentType(.location)
                if !agents.isEmpty {
                    Text("Agents attending — woken when it starts").font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
                    ProjectsFlow(spacing: 8, runSpacing: 6) {
                        ForEach(agents) { b in
                            let on = picked.contains(b.id)
                            ProjectsChip(label: b.name, icon: on ? .check : nil, selected: on) {
                                Haptic.tap()
                                if on { picked.remove(b.id) } else { picked.insert(b.id) }
                            }
                        }
                    }
                }
                field("People: Asha <asha@company.com>, Ravi", $people, .people)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                field("Notes", $notes, .notes, lines: 2)
                if let problem { Notice(text: problem) }
                ProjectsPill(label: event == nil ? "Add" : "Save", busy: busy) { Task { await save() } }
            }
            .padding(EdgeInsets(top: 26, leading: 20, bottom: 12, trailing: 20))
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDragIndicator(.visible)
        .onChange(of: start) { old, new in
            // Moving the start keeps the length.
            end = end.addingTimeInterval(new.timeIntervalSince(old))
        }
        .onAppear { if event == nil { focus = .title } }
    }

    private func field(_ hint: String, _ text: Binding<String>, _ which: CalendarEditorField, lines: Int = 1) -> some View {
        SwiftUI.Group {
            if lines == 1 {
                TextField("", text: text, prompt: Text(hint).foregroundStyle(Palette.textFaint))
            } else {
                TextField("", text: text, prompt: Text(hint).foregroundStyle(Palette.textFaint), axis: .vertical)
                    .lineLimit(lines...6)
            }
        }
        .textInputAutocapitalization(.sentences)
        .focused($focus, equals: which)
        .projectsField(focused: focus == which)
        .accessibilityLabel(hint)
    }

    /// "Starts  Wed 11 Dec 2026  10:00": the day and the time, each a tap away from its picker.
    private func when(_ label: String, _ date: Binding<Date>) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 14)).foregroundStyle(Palette.textDim).frame(width: 56, alignment: .leading)
            DatePicker(label, selection: date, displayedComponents: .date)
                .labelsHidden()
            if !allDay {
                DatePicker(label, selection: date, displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
            Spacer(minLength: 0)
        }
        .tint(Palette.signal)
    }

    /// A dropdown on a filled field, as Flutter's `DropdownButtonFormField`.
    private func dropdown<Choices: View>(_ shown: String, @ViewBuilder choices: () -> Choices) -> some View {
        Menu {
            choices()
        } label: {
            HStack {
                Text(shown).foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 8)
                Icon(.expandMore, size: 20).foregroundStyle(Palette.textDim)
            }
            .projectsField()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let wallFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    private func save() async {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            withAnimation { problem = "Give the event a title." }
            return
        }
        let cal = CalendarMath.cal
        let lastDay = cal.startOfDay(for: end)
        if allDay ? lastDay < cal.startOfDay(for: start) : end <= start {
            withAnimation { problem = "The event has to end after it starts." }
            return
        }
        problem = nil
        Self.dayFormat.timeZone = .current
        Self.wallFormat.timeZone = .current
        let attendees: [JSON] = agents.filter { picked.contains($0.id) }.map { CalAttendee(kind: "agent", name: $0.name, id: $0.id).json }
            + people.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map(Self.person).map(\.json)
        let fields: Json = [
            "title": .string(t),
            "timezone": .string(TimeZone.current.identifier),
            "all_day": .bool(allDay),
            "start": .string(allDay ? Self.dayFormat.string(from: start) : Self.wallFormat.string(from: start)),
            // An all-day event ends the midnight after its last day.
            "end": .string(allDay ? Self.dayFormat.string(from: cal.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay) : Self.wallFormat.string(from: end)),
            "repeat": .string(repeatRule.isEmpty ? "none" : repeatRule),
            "location": .string(location.trimmingCharacters(in: .whitespacesAndNewlines)),
            "notes": .string(notes.trimmingCharacters(in: .whitespacesAndNewlines)),
            "reminders": reminder < 0 ? [] : [.number(Double(reminder))],
            "attendees": .array(attendees),
        ]
        busy = true
        do {
            try await onSave(fields)
            Haptic.success()
            dismiss()
        } catch is CancellationError {
            busy = false
        } catch {
            busy = false
            withAnimation { problem = error.localizedDescription }
        }
    }

    /// "Asha <asha@company.com>", a bare address, or just a name.
    private static func person(_ s: String) -> CalAttendee {
        if let m = s.wholeMatch(of: /(.*?)\s*<([^>]+)>/) {
            return CalAttendee(kind: "person", name: String(m.1), email: String(m.2))
        }
        if s.contains("@") && !s.contains(" ") { return CalAttendee(kind: "person", name: s, email: s) }
        return CalAttendee(kind: "person", name: s)
    }
}
