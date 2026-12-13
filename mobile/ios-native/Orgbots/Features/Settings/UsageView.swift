import Charts
import SwiftUI

/// Settings → Usage: the tokens the organization's agents have used (an admin's view)
/// or the person's own agents (anyone else's), over a period — in total, per day, per
/// agent and per model. An agent opens on what its tokens went on.
struct UsageView: View {
    @Environment(Session.self) private var session
    @State private var days = 30
    @State private var summary: UsageSummary?
    @State private var error: String?

    var body: some View {
        ShellPage("Usage", subtitle: summary.map { $0.scope == "mine" ? "Tokens used by the agents you can see." : "Tokens used by every agent in your organization." },
                  leading: .back, refresh: load, ground: SettingsTone.ground) {
            EmptyView()
        } header: {
            UsagePeriodPicker(days: $days)
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if let summary {
                    UsageTotalsGroup(totals: summary.totals)
                    UsageDailyChart(days: summary.daily)

                    let agents = summary.bots.filter { $0.totals.totalTokens > 0 }
                    SettingsSectionLabel("By agent")
                    if agents.isEmpty {
                        SettingsNotice("No agent has used any tokens in this period.", error: false)
                    } else {
                        UsageList(rows: agents, whole: summary.totals.totalTokens) { row in
                            BotUsageView(botId: row.id, name: row.title, days: days)
                        }
                    }

                    let other = summary.other.filter { $0.totals.totalTokens > 0 }
                    if !other.isEmpty {
                        SettingsSectionLabel("Other work")
                        UsageList(rows: other.map(\.readable), whole: summary.totals.totalTokens)
                    }

                    let models = summary.models.filter { $0.totals.totalTokens > 0 }
                    if !models.isEmpty {
                        SettingsSectionLabel("By model")
                        UsageList(rows: models, whole: summary.totals.totalTokens)
                    }

                    Text("Cached tokens are prompt tokens the AI provider re-read from its cache, at a fraction of the price. Costs are estimated from each model's prices.")
                        .font(.system(size: 13)).lineSpacing(3)
                        .foregroundStyle(Palette.textFaint)
                        .padding(.horizontal, 6).padding(.top, 16)
                } else if let error {
                    SettingsNotice(error)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(.horizontal, 16)
        }
        .task(id: days) { await load() }
    }

    private func load() async {
        do {
            let got = try await session.api.usage(days: days)
            withAnimation(.smooth) {
                summary = got
                error = nil
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The period, on the app's own segments.
private struct UsagePeriodPicker: View {
    @Binding var days: Int
    var body: some View {
        Segments(labels: UsagePeriod.all.map(\.label),
                 selected: Binding(get: { UsagePeriod.all.firstIndex { $0.days == days } ?? 1 },
                                   set: { days = UsagePeriod.all[$0].days }))
    }
}

struct UsagePeriod: Hashable {
    var days: Int
    var label: String
    static let all = [
        UsagePeriod(days: 7, label: "7 days"),
        UsagePeriod(days: 30, label: "30 days"),
        UsagePeriod(days: 90, label: "90 days"),
        UsagePeriod(days: 0, label: "All"),
    ]
}

/// One agent's tokens: the totals, per day, what they went on, and on which models.
struct BotUsageView: View {
    @Environment(Session.self) private var session
    var botId: String
    var name: String
    @State var days: Int
    @State private var usage: BotUsage?
    @State private var error: String?

    var body: some View {
        ShellPage(name, subtitle: "What its tokens went on.", leading: .back, refresh: load, ground: SettingsTone.ground) {
            EmptyView()
        } header: {
            UsagePeriodPicker(days: $days)
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if let usage {
                    UsageTotalsGroup(totals: usage.totals)
                    UsageDailyChart(days: usage.daily)
                    let activities = usage.activities.filter { $0.totals.totalTokens > 0 }
                    if !activities.isEmpty {
                        SettingsSectionLabel("What the tokens went on")
                        UsageList(rows: activities, whole: usage.totals.totalTokens)
                    }
                    let models = usage.models.filter { $0.totals.totalTokens > 0 }
                    if !models.isEmpty {
                        SettingsSectionLabel("By model")
                        UsageList(rows: models, whole: usage.totals.totalTokens)
                    }
                } else if let error {
                    SettingsNotice(error)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(.horizontal, 16)
        }
        .task(id: days) { await load() }
    }

    private func load() async {
        do {
            let got = try await session.api.botUsage(botId, days: days)
            withAnimation(.smooth) {
                usage = got
                error = nil
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The headline numbers, as rows of one card: what it is on the left, the number on the
/// right, as Settings lists its values.
private struct UsageTotalsGroup: View {
    var totals: UsageTotals

    var body: some View {
        VStack(spacing: 0) {
            SettingsGroup {
                SettingsRowLabel(icon: .activity, label: "Total tokens", detail: "\(totals.calls.formatted()) AI calls",
                                 value: usageTokens(totals.totalTokens))
                SettingsRowLabel(icon: SettingsIc.creditCard, label: "Cost", detail: "Estimated", value: usageCost(totals.costCents))
            }
            SettingsSectionLabel("Tokens")
            SettingsGroup {
                SettingsRowLabel(icon: .arrowDownwardRounded, label: "Input", detail: "Read fresh", value: usageTokens(totals.inputTokens))
                SettingsRowLabel(icon: .arrowUpwardRounded, label: "Output", detail: "Written by the AI", value: usageTokens(totals.outputTokens))
                SettingsRowLabel(icon: .history, label: "Cached",
                                 detail: "\(Int((totals.cacheHitRate * 100).rounded()))% of input from cache",
                                 value: usageTokens(totals.cacheReadTokens))
                SettingsRowLabel(icon: .uploadOutlined, label: "Cache writes", detail: "Saved for reuse", value: usageTokens(totals.cacheWriteTokens))
            }
        }
        .monospacedDigit()
    }
}

/// Total tokens per day: one series, bars from zero; touch a bar for its day.
private struct UsageDailyChart: View {
    var days: [UsageDay]
    @State private var picked: Date?

    var body: some View {
        let shown = picked.flatMap { p in days.first { Calendar.current.isDate($0.date, inSameDayAs: p) } }
        SettingsSectionLabel("Per day") {
            if let shown {
                Text("\(shown.date.formatted(.dateTime.month(.abbreviated).day())) · \(usageTokens(shown.totals.totalTokens)) · \(usageCost(shown.totals.costCents))")
                    .font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.textDim)
                    .padding(.trailing, 6)
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            if days.isEmpty || days.allSatisfy({ $0.totals.totalTokens == 0 }) {
                Text("No usage in this period.").font(.system(size: 14)).foregroundStyle(Palette.textFaint)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Chart(days) { d in
                    BarMark(
                        x: .value("Day", d.date, unit: .day),
                        y: .value("Tokens", d.totals.totalTokens)
                    )
                    .foregroundStyle(Palette.accent.opacity(shown == nil || shown?.day == d.day ? 0.9 : 0.35))
                    .cornerRadius(2)
                    .accessibilityLabel(d.date.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue("\(d.totals.totalTokens) tokens")
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(Palette.lineStrong)
                        AxisValueLabel { if let n = value.as(Int.self) { Text(usageTokens(n)) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
                .chartXSelection(value: $picked)
                .frame(height: 150)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .settingsCard()
    }
}

/// A card of usage rows, biggest first: the top five, and the rest a tap away. With
/// [destination], each row opens a page of its own.
private struct UsageList<Destination: View>: View {
    var rows: [UsageRow]
    var whole: Int
    var destination: ((UsageRow) -> Destination)?
    @State private var all = false

    init(rows: [UsageRow], whole: Int, destination: ((UsageRow) -> Destination)?) {
        self.rows = rows
        self.whole = whole
        self.destination = destination
    }

    var body: some View {
        let sorted = rows.sorted { $0.totals.totalTokens > $1.totals.totalTokens }
        let shown = all ? sorted : Array(sorted.prefix(5))
        SettingsGroup {
            ForEach(shown) { row in
                if let destination {
                    NavigationLink { destination(row) } label: { UsageRowLabel(row: row, whole: whole, chevron: true) }
                        .buttonStyle(SettingsRowPress())
                } else {
                    UsageRowLabel(row: row, whole: whole)
                }
            }
            if sorted.count > shown.count {
                Button {
                    Haptic.tap()
                    withAnimation(.smooth) { all = true }
                } label: {
                    Text("Show all \(sorted.count)").font(.system(size: 16)).foregroundStyle(Palette.textDim)
                        .padding(.horizontal, 18)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(SettingsRowPress())
            }
        }
    }
}

extension UsageList where Destination == EmptyView {
    init(rows: [UsageRow], whole: Int) {
        self.init(rows: rows, whole: whole, destination: nil)
    }
}

extension UsageRow {
    /// "bot-operations-lead-662fd6" → "Operations lead": the worker's name without its
    /// prefix and id, in words.
    var readable: UsageRow {
        var name = title
        if name.hasPrefix("bot-") { name.removeFirst(4) }
        if let r = name.range(of: "-[0-9a-f]{6,}$", options: .regularExpression) { name.removeSubrange(r) }
        name = name.replacingOccurrences(of: "-", with: " ")
        guard !name.isEmpty else { return self }
        var copy = self
        copy.title = name.prefix(1).uppercased() + name.dropFirst()
        return copy
    }
}

/// A row of a usage list, as a Settings row: its name, its cost and share under it, and
/// its tokens on the right.
private struct UsageRowLabel: View {
    var row: UsageRow
    var whole: Int
    var chevron = false

    var body: some View {
        let share = whole > 0 ? Double(row.totals.totalTokens) / Double(whole) * 100 : 0
        let shareText = share > 0 && share < 1 ? "<1%" : "\(Int(share.rounded()))%"
        SettingsRowLabel(icon: nil, label: row.title, detail: "\(usageCost(row.totals.costCents)) · \(shareText)",
                         value: usageTokens(row.totals.totalTokens), chevron: chevron)
            .monospacedDigit()
            .accessibilityElement(children: .combine)
    }
}
