import SwiftUI

/// The calendar — Orgbots' own, kept on the server: a month, and the day picked in it.
/// Events belong to the person's main space or to a project, picked at the top; an
/// agent can be an attendee, and is woken when its event starts. Reminders come to this
/// phone as notifications.
struct CalendarView: View {
    /// The project whose calendar opens first; nil for the main space.
    var projectId: String? = nil

    @Environment(Session.self) private var session
    @State private var space: String?
    @State private var projects: [Project] = []
    @State private var bots: [Bot] = []
    @State private var month = CalendarMath.cal.dateInterval(of: .month, for: .now)?.start ?? .now
    @State private var day = CalendarMath.cal.startOfDay(for: .now)
    @State private var page: CalendarPage?
    @State private var error: String?
    @State private var loads = 0
    @State private var started = false
    @State private var editor: CalendarEditorTarget?
    @State private var opened: CalOccurrence?
    @State private var afterSheet: CalendarEventAction?
    @State private var deleting: CalOccurrence?

    /// The agents of the space shown: the ones that may attend its events.
    private var spaceAgents: [Bot] { bots.filter { space == nil ? $0.projectId == nil : $0.projectId == space } }

    private var gridStart: Date { CalendarMath.gridStart(month) }
    private var gridEnd: Date { CalendarMath.cal.date(byAdding: .day, value: 42, to: gridStart) ?? gridStart }

    private func on(_ d: Date) -> [CalOccurrence] {
        let next = CalendarMath.cal.date(byAdding: .day, value: 1, to: d) ?? d
        return (page?.occurrences ?? []).filter { $0.start < next && $0.end > d }.sorted { $0.start < $1.start }
    }

    var body: some View {
        let dayEvents = on(day)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !projects.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ProjectsChip(label: "Main", selected: space == nil) { pick(nil) }
                            ForEach(projects) { pr in
                                ProjectsChip(label: pr.name, selected: space == pr.id) { pick(pr.id) }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: 40)
                }
                if let error { Notice(text: error).padding(.horizontal, 16).padding(.top, 10) }
                CalendarMonthGrid(month: month, start: gridStart, selected: $day, busy: { !on($0).isEmpty }, onMove: moveMonth, onToday: goToday)
                    .padding(EdgeInsets(top: 6, leading: 8, bottom: 10, trailing: 8))
                    .projectsCard(face: ProjectsSheet.card)
                    .padding(.horizontal, 16).padding(.top, 10)
                Text(CalendarMath.dayTitle(day)).font(.system(size: 14)).foregroundStyle(Palette.textDim)
                    .padding(EdgeInsets(top: 22, leading: 22, bottom: 8, trailing: 22))
                    .contentTransition(.opacity)
                VStack(spacing: 10) {
                    if page == nil && error == nil {
                        ProgressView().frame(maxWidth: .infinity).padding(24)
                    } else if dayEvents.isEmpty {
                        Text("Nothing on this day.").font(.system(size: 15)).foregroundStyle(Palette.textFaint)
                            .frame(maxWidth: .infinity).padding(.vertical, 18)
                    }
                    ForEach(dayEvents) { o in
                        Button { Haptic.tap(); opened = o } label: { CalendarOccurrenceRow(occurrence: o) }
                            .buttonStyle(PressScale(scale: 0.98))
                            .contextMenu {
                                Button { editor = .edit(o.event) } label: { Label { Text("Edit") } icon: { Icon(.editOutlined) } }
                                if o.event.repeats {
                                    Button { skip(o) } label: { Label { Text("Cancel only this one") } icon: { Icon(.close) } }
                                }
                                Button(role: .destructive) { deleting = o } label: { Label { Text("Delete event") } icon: { Icon(.deleteOutline) } }
                            }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 8).padding(.bottom, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .background(ProjectsSheet.ground.ignoresSafeArea())
        .navigationTitle("Calendar")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Haptic.tap(); editor = .new(day) } label: { Icon(.add) }
                    .accessibilityLabel("New event")
            }
        }
        .refreshable { await load() }
        .task {
            guard !started else { return }
            started = true
            space = projectId
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await loadSpaces() }
                g.addTask { await load() }
            }
        }
        .sensoryFeedback(.selection, trigger: day)
        .solidSheet(item: $editor) { target in
            CalendarEventEditor(event: target.event, day: target.day, agents: spaceAgents) { fields in
                if let e = target.event {
                    _ = try await session.api.updateEvent(e.id, .object(fields))
                } else {
                    _ = try await session.api.createEvent(fields, projectId: space)
                }
                await load()
            }
        }
        .solidSheet(item: $opened, onDismiss: runAfterSheet) { o in
            CalendarEventSheet(occurrence: o) { action in
                afterSheet = action
                opened = nil
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog("Delete “\(deleting?.event.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let o = deleting { run { try await session.api.deleteEvent(o.event.id) } }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text(deleting?.event.repeats == true
                 ? "Every occurrence of it goes. To drop only this one, cancel it instead."
                 : "It goes from everyone’s calendar.")
        }
    }

    // MARK: loading

    private func loadSpaces() async {
        // The calendar works without them: no project switcher, no agents to invite.
        async let p = try? session.api.listProjects()
        async let b = try? session.api.listBots()
        let (ps, bs) = await (p, b)
        if let ps { projects = ps }
        if let bs { bots = bs }
    }

    private func load() async {
        loads += 1
        let ticket = loads
        do {
            let fresh = try await session.api.listEvents(start: gridStart, end: gridEnd, projectId: space)
            guard ticket == loads else { return }
            page = fresh
            error = nil
        } catch is CancellationError {} catch {
            if ticket == loads { self.error = error.localizedDescription }
        }
    }

    private func pick(_ id: String?) {
        guard id != space else { return }
        Haptic.tap()
        space = id
        page = nil
        Task { await load() }
    }

    private func moveMonth(_ by: Int) {
        withAnimation(.smooth) {
            month = CalendarMath.cal.date(byAdding: .month, value: by, to: month) ?? month
            day = month
            page = nil
        }
        Task { await load() }
    }

    private func goToday() {
        let m = CalendarMath.cal.dateInterval(of: .month, for: .now)?.start ?? .now
        let changed = m != month
        withAnimation(.smooth) {
            month = m
            day = CalendarMath.cal.startOfDay(for: .now)
            if changed { page = nil }
        }
        if changed { Task { await load() } }
    }

    // MARK: actions

    private func runAfterSheet() {
        guard let action = afterSheet else { return }
        afterSheet = nil
        switch action {
        case .edit(let o): editor = .edit(o.event)
        case .skip(let o): skip(o)
        case .delete(let o): deleting = o
        }
    }

    private func skip(_ o: CalOccurrence) {
        run { _ = try await session.api.skipOccurrence(o.event.id, start: o.start) }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch is CancellationError {} catch { self.error = error.localizedDescription }
            await load()
        }
    }
}

/// What the event sheet asked for, done once it has gone.
enum CalendarEventAction { case edit(CalOccurrence), skip(CalOccurrence), delete(CalOccurrence) }

/// The editor's subject: a new event on a day, or an event to change.
enum CalendarEditorTarget: Identifiable {
    case new(Date)
    case edit(CalEvent)
    var id: String { switch self { case .new(let d): "new-\(d.timeIntervalSince1970)"; case .edit(let e): e.id } }
    var event: CalEvent? { if case .edit(let e) = self { return e }; return nil }
    var day: Date {
        switch self {
        case .new(let d): d
        case .edit(let e): CalendarMath.cal.startOfDay(for: e.start)
        }
    }
}

// MARK: dates

enum CalendarMath {
    /// The phone's calendar, with weeks from Monday, as the Flutter app's grid has them.
    static var cal: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        return c
    }

    /// The grid's first day: the Monday of the week the month starts in.
    static func gridStart(_ month: Date) -> Date { cal.dateInterval(of: .weekOfMonth, for: month)?.start ?? month }

    private static func weekday(_ d: Date) -> String {
        let c = cal
        return c.weekdaySymbols[c.component(.weekday, from: d) - 1]
    }

    private static func monthName(_ d: Date) -> String {
        let c = cal
        return c.monthSymbols[c.component(.month, from: d) - 1]
    }

    /// "Today · Wednesday 11 December"
    static func dayTitle(_ d: Date) -> String {
        let name = "\(weekday(d)) \(cal.component(.day, from: d)) \(monthName(d))"
        if cal.isDateInToday(d) { return "Today · \(name)" }
        if cal.isDateInTomorrow(d) { return "Tomorrow · \(name)" }
        return name
    }

    /// "December 2026"
    static func monthTitle(_ d: Date) -> String { "\(monthName(d)) \(cal.component(.year, from: d))" }

    /// "Wed 11 Dec 2026"
    static func shortDay(_ d: Date) -> String {
        "\(weekday(d).prefix(3)) \(cal.component(.day, from: d)) \(monthName(d).prefix(3)) \(cal.component(.year, from: d))"
    }

    /// "09:30"
    static func clock(_ t: Date) -> String {
        String(format: "%02d:%02d", cal.component(.hour, from: t), cal.component(.minute, from: t))
    }

    static func span(_ o: CalOccurrence) -> String { o.event.allDay ? "All day" : "\(clock(o.start))–\(clock(o.end))" }

    static func before(_ minutes: Int) -> String {
        switch minutes {
        case 0: "at the start"
        case ..<60: "\(minutes) min before"
        case 1440: "1 day before"
        case _ where minutes % 1440 == 0: "\(minutes / 1440) days before"
        case _ where minutes % 60 == 0: "\(minutes / 60) h before"
        default: "\(minutes) min before"
        }
    }

    static func capital(_ s: String) -> String { s.isEmpty ? s : s.prefix(1).uppercased() + s.dropFirst() }
}

// MARK: the month

/// A month as six weeks of days from Monday, the busy ones dotted; swipe sideways for
/// the next, tap its name for today.
private struct CalendarMonthGrid: View {
    var month: Date
    var start: Date
    @Binding var selected: Date
    var busy: (Date) -> Bool
    var onMove: (Int) -> Void
    var onToday: () -> Void

    var body: some View {
        let cal = CalendarMath.cal
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { Haptic.tap(); onMove(-1) } label: {
                    Icon(.arrowBack, size: 20).frame(width: 48, height: 48).contentShape(.rect)
                }
                .accessibilityLabel("Previous month")
                Button { onToday() } label: {
                    Text(CalendarMath.monthTitle(month))
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .contentTransition(.numericText())
                }
                .accessibilityHint("Goes to today")
                Button { Haptic.tap(); onMove(1) } label: {
                    Icon(.arrowForward, size: 20).frame(width: 48, height: 48).contentShape(.rect)
                }
                .accessibilityLabel("Next month")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.text)
            HStack(spacing: 0) {
                ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, d in
                    Text(d).font(.system(size: 12.5)).foregroundStyle(Palette.textFaint).frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 4)
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<6, id: \.self) { week in
                    GridRow {
                        ForEach(0..<7, id: \.self) { d in
                            let date = cal.date(byAdding: .day, value: week * 7 + d, to: start) ?? start
                            dayCell(cal.startOfDay(for: date))
                        }
                    }
                }
            }
            .id(month)
            .transition(.opacity)
        }
        .contentShape(.rect)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24).onEnded { v in
                guard abs(v.translation.width) > abs(v.translation.height) * 1.5, abs(v.translation.width) > 50 else { return }
                onMove(v.translation.width < 0 ? 1 : -1)
            }
        )
    }

    private func dayCell(_ day: Date) -> some View {
        let cal = CalendarMath.cal
        let inMonth = cal.isDate(day, equalTo: month, toGranularity: .month)
        let isSelected = cal.isDate(day, inSameDayAs: selected)
        let isToday = cal.isDateInToday(day)
        let hasEvents = busy(day)
        return Button {
            withAnimation(.snappy) { selected = day }
        } label: {
            VStack(spacing: 2) {
                Text("\(cal.component(.day, from: day))")
                    .font(.system(size: 15, weight: isToday || isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Palette.onAccent : (inMonth ? Palette.text : Palette.textFaint))
                    .frame(width: 32, height: 32)
                    .background {
                        if isSelected { Circle().fill(Palette.accent) } else if isToday { Circle().fill(Palette.raised) }
                    }
                Circle().fill(hasEvents ? Palette.signal : .clear).frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(cal.component(.day, from: day)) \(cal.monthSymbols[cal.component(.month, from: day) - 1])" + (hasEvents ? ", has events" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: events

/// An occurrence in the day's list, on its card: when, where, which agents, how it repeats.
private struct CalendarOccurrenceRow: View {
    var occurrence: CalOccurrence

    var body: some View {
        let e = occurrence.event
        let agents = e.attendees.filter { $0.kind == "agent" }.map(\.name)
        let detail = [e.location, agents.isEmpty ? "" : "Agents: \(agents.joined(separator: ", "))", e.repeats ? e.repeatText : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(Palette.signal).frame(width: 4, height: 40)
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Text(CalendarMath.span(occurrence)).font(.system(size: 14)).foregroundStyle(Palette.textDim).padding(.top, 2)
                if !detail.isEmpty { Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(2) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if e.repeats { Icon(.refresh, size: 16).foregroundStyle(Palette.textFaint) }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .projectsCard(face: ProjectsSheet.card)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// An event in full, and what to do with it.
private struct CalendarEventSheet: View {
    var occurrence: CalOccurrence
    var onAction: (CalendarEventAction) -> Void

    var body: some View {
        let o = occurrence
        let e = o.event
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).font(.system(size: 21, weight: .semibold)).foregroundStyle(Palette.text)
                line(.schedule, "\(CalendarMath.dayTitle(CalendarMath.cal.startOfDay(for: o.start))) · \(CalendarMath.span(o))")
                if e.repeats { line(.refresh, CalendarMath.capital(e.repeatText)) }
                if !e.location.isEmpty { line(.nearMeOutlined, e.location) }
                if !e.attendees.isEmpty {
                    line(.groupOutlined, e.attendees.map { $0.kind == "agent" ? "\($0.name) (agent)" : $0.name }.joined(separator: ", "))
                }
                if !e.reminders.isEmpty { line(.notificationsOutlined, "Reminder \(e.reminders.map(CalendarMath.before).joined(separator: ", "))") }
                if !e.notes.isEmpty { line(.descriptionOutlined, e.notes) }
                Text("Made by \(e.createdBy.isEmpty ? "someone" : e.createdBy)\(!e.updatedBy.isEmpty && e.updatedBy != e.createdBy ? " · changed by \(e.updatedBy)" : "")")
                    .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                    .padding(.top, 12)
                VStack(spacing: 0) {
                    action(.editOutlined, "Edit") { onAction(.edit(o)) }
                    if e.repeats { action(.close, "Cancel only this one") { onAction(.skip(o)) } }
                    action(.deleteOutline, "Delete event", danger: true) { onAction(.delete(o)) }
                }
                .padding(.top, 8)
            }
            .padding(EdgeInsets(top: 26, leading: 22, bottom: 8, trailing: 22))
        }
    }

    private func line(_ icon: Ic, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(icon, size: 18).foregroundStyle(Palette.textDim)
            Text(text).font(.system(size: 15)).lineSpacing(15 * 0.15).foregroundStyle(Palette.text).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 10)
    }

    private func action(_ icon: Ic, _ label: String, danger: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button {
            Haptic.tap()
            run()
        } label: {
            HStack(spacing: 16) {
                Icon(icon)
                Text(label).font(.system(size: 16))
                Spacer(minLength: 0)
            }
            .foregroundStyle(danger ? Palette.danger : Palette.text)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
