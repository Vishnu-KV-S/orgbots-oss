import SwiftUI

/// The organization's plan on a hosted server: what it is on, what it used this month,
/// the plans it may move to, the card on file and what it paid — `GET /billing`, as the
/// web's Billing settings show it. Owners and admins change it; everyone else reads it.
///
/// A paid plan is bought on the server's hosted checkout (Stripe or Razorpay), opened in
/// Safari as the web app does; the plan is read again when the app comes back to the
/// front. (The app has no App Store in-app purchase: the Flutter app doesn't either.)
struct BillingScreen: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var billing: Billing?
    @State private var error: String?
    @State private var yearly = false
    /// What is being done: a plan's id, `portal` or `cancel`.
    @State private var busy: String?
    @State private var switchTo: Plan?
    @State private var payFor: BillingPurchase?
    @State private var confirmCancel = false

    var body: some View {
        SwiftUI.Group {
            if let billing {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if billing.edition == "self_hosted" {
                            SettingsNotice("This server is self-hosted: every feature is included, with no plan to pay for.", error: false)
                        } else {
                            content(billing)
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 32)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .refreshable { await load() }
            } else if let error {
                SettingsNotice(error).padding(20).frame(maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .settingsGroupedPage("Billing")
        .task { await load() }
        // Back from the browser — a checkout or the card portal — the plan may have changed.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .confirmationDialog(switchTo.map { "Switch to \($0.name)?" } ?? "", isPresented: Binding(get: { switchTo != nil }, set: { if !$0 { switchTo = nil } }),
                            titleVisibility: .visible, presenting: switchTo)
        { plan in
            Button("Switch") { Task { await switchFree(plan) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            if let current = billing?.plan, !current.free {
                Text("Your current plan stays until the end of the period you paid for.")
            }
        }
        .confirmationDialog("Pay with", isPresented: Binding(get: { payFor != nil }, set: { if !$0 { payFor = nil } }),
                            titleVisibility: .visible, presenting: payFor)
        { purchase in
            ForEach(billing?.providers ?? [], id: \.self) { name in
                Button {
                    Task { await buy(purchase.plan, interval: purchase.interval, provider: name) }
                } label: {
                    Label { Text(billingProviderLabel(name)) } icon: { Icon(name == "razorpay" ? .public : SettingsIc.creditCard) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Cancel \(billing?.plan?.name ?? "your plan")?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel plan", role: .destructive) { Task { await cancel() } }
            Button("Keep it", role: .cancel) {}
        } message: {
            if let end = billing?.subscription?.currentPeriodEnd {
                Text("It stays until \(billingDate(end)), then your workspace moves to the free plan.")
            } else {
                Text("Your plan ends now.")
            }
        }
    }

    @ViewBuilder
    private func content(_ billing: Billing) -> some View {
        let sub = billing.subscription
        let canCancel = billing.canChange && sub != nil && !(sub?.cancelAtPeriodEnd ?? true) && sub?.provider != "manual"
            && ["active", "trialing", "past_due"].contains(sub?.status ?? "")
        let yearlyOffered = billing.plans.contains { $0.yearlyPriceCents > 0 }
        let canPortal = billing.canManage && billing.canChange

        if billing.status == "suspended" {
            SettingsNotice(billing.suspendedReason.isEmpty
                ? "Your workspace is suspended. Your agents are paused until it’s restored."
                : "Your workspace is suspended: \(billing.suspendedReason)")
                .padding(.bottom, 12)
        }
        if let error { SettingsNotice(error).padding(.bottom, 12) }

        BillingCurrentPlan(billing: billing)

        SettingsSectionLabel("This month")
        BillingUsage(usage: billing.usage)

        if canPortal || canCancel {
            SettingsSectionLabel("Manage")
            SettingsGroup {
                if canPortal {
                    SettingsButtonRow(icon: SettingsIc.creditCard, label: "Payment method & invoices") {
                        if busy == nil { Task { await portal() } }
                    } trailing: {
                        if busy == "portal" { SettingsSpinner() } else { Icon(.arrowForwardIosRounded, size: 14).foregroundStyle(Palette.textFaint) }
                    }
                }
                if canCancel {
                    SettingsButtonRow(icon: .close, label: "Cancel plan", danger: true) {
                        if busy == nil { confirmCancel = true }
                    } trailing: {
                        if busy == "cancel" { SettingsSpinner() }
                    }
                }
            }
        }

        if !billing.plans.isEmpty {
            SettingsSectionLabel("Plans") {
                if yearlyOffered {
                    Picker("Billed", selection: $yearly) {
                        Text("Monthly").tag(false)
                        Text("Yearly").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            if !billing.canChange {
                Text("Only owners and admins can change the plan.")
                    .font(.system(size: 13.5)).foregroundStyle(Palette.textFaint)
                    .padding(.leading, 6).padding(.bottom, 10)
            }
            ForEach(billing.plans) { plan in
                BillingPlanCard(plan: plan, yearly: yearly, current: plan.id == billing.plan?.id,
                                canChoose: billing.canChange && busy == nil, busy: busy == plan.id)
                { choose(plan) }
                .padding(.bottom, 10)
            }
        }

        if !billing.payments.isEmpty {
            SettingsSectionLabel("Payments")
            SettingsGroup {
                ForEach(billing.payments) { BillingPaymentRow(payment: $0) }
            }
        }

        if let soldBy = billing.soldBy {
            Text("Sold by \(soldBy)")
                .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        }
    }

    // MARK: actions

    private func load() async {
        do {
            let next = try await session.api.billing()
            // Show prices the way the plan is paid, the first time.
            if billing == nil { yearly = next.subscription?.interval == "year" }
            withAnimation(.smooth) { billing = next }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func run(_ what: String, _ action: () async throws -> Void) async {
        busy = what
        error = nil
        do { try await action() } catch is CancellationError {} catch { self.error = error.localizedDescription }
        busy = nil
    }

    private func interval(for plan: Plan) -> String { yearly && plan.yearlyPriceCents > 0 ? "year" : "month" }

    private func choose(_ plan: Plan) {
        guard let billing else { return }
        let interval = interval(for: plan)
        let price = interval == "year" ? plan.yearlyPriceCents : plan.priceCents
        Haptic.tap()
        if price == 0 {
            switchTo = plan
        } else if billing.providers.count > 1 {
            payFor = BillingPurchase(plan: plan, interval: interval)
        } else {
            Task { await buy(plan, interval: interval, provider: billing.providers.first) }
        }
    }

    private func switchFree(_ plan: Plan) async {
        let interval = interval(for: plan)
        await run(plan.id) {
            let done = try await session.api.checkout(planId: plan.id, interval: interval)
            await load()
            session.say(done.atPeriodEnd ? "\(plan.name) starts when your current period ends" : "You’re on \(plan.name)")
        }
    }

    /// Buys a paid plan on the server's hosted checkout, in Safari.
    private func buy(_ plan: Plan, interval: String, provider: String?) async {
        await run(plan.id) {
            let out = try await session.api.checkout(planId: plan.id, interval: interval, provider: provider)
            if let link = out.url, let url = URL(string: link) {
                open(url)
                return
            }
            await load()
            if out.done { session.say("You’re on \(plan.name)") }
        }
    }

    private func portal() async {
        await run("portal") {
            let link = try await session.api.billingPortal()
            guard !link.isEmpty, let url = URL(string: link) else {
                throw APIError(message: "There’s no card on file to manage", status: 0)
            }
            open(url)
        }
    }

    private func cancel() async {
        await run("cancel") {
            let next = try await session.api.cancelPlan()
            withAnimation(.smooth) { billing = next }
        }
    }

    private func open(_ url: URL) {
        openURL(url) { accepted in
            if !accepted { error = "Couldn’t open the payment page" }
        }
    }
}

private struct BillingPurchase {
    var plan: Plan
    var interval: String
}

/// The plan the organization is on, what it costs and where its subscription stands.
private struct BillingCurrentPlan: View {
    var billing: Billing

    var body: some View {
        let plan = billing.plan
        let sub = billing.subscription
        let yearly = sub?.interval == "year" && (plan?.yearlyPriceCents ?? 0) > 0
        let price: String? = plan.map { p in
            p.free ? "Free" : yearly ? "\(billingMoney(p.yearlyPriceCents, p.currency)) / year" : "\(billingMoney(p.priceCents, p.currency)) / month"
        }
        let status = Self.status(sub)
        VStack(alignment: .leading, spacing: 4) {
            Text("Current plan").font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
            HStack(alignment: .firstTextBaseline) {
                Text(plan?.name ?? "No plan")
                    .font(.system(size: 24, weight: .semibold)).tracking(-0.4)
                    .foregroundStyle(Palette.text)
                Spacer()
                if let price { Text(price).font(.system(size: 16)).foregroundStyle(Palette.textDim) }
            }
            if let status {
                BillingChip(text: status.text, warn: status.warn).padding(.top, 4)
            }
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    static func status(_ sub: Subscription?) -> (text: String, warn: Bool)? {
        guard let sub else { return nil }
        let end = sub.currentPeriodEnd
        if sub.cancelAtPeriodEnd, let end { return ("Cancels on \(billingDate(end))", true) }
        switch sub.status {
        case "trialing": return (end.map { "Trial until \(billingDate($0))" } ?? "Trial", false)
        case "past_due": return ("Payment past due — update your card", true)
        case "pending": return ("Waiting for payment", true)
        case "canceled": return ("Canceled", true)
        case "expired": return ("Expired", true)
        default: return (end.map { "Renews on \(billingDate($0))" } ?? "Active", false)
        }
    }
}

private struct BillingChip: View {
    var text: String
    var warn = false
    var body: some View {
        let color = warn ? Palette.danger : Palette.textDim
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(color.opacity(0.12), in: .capsule)
    }
}

/// Agents, people and AI spend this month against the plan's limits.
private struct BillingUsage: View {
    var usage: Usage
    var body: some View {
        let l = usage.limits
        VStack(spacing: 16) {
            BillingMeter(label: "Agents", used: usage.agents, limit: l.maxAgents) { "\($0)" }
            BillingMeter(label: "People", used: usage.members, limit: l.maxMembers) { "\($0)" }
            BillingMeter(label: "AI spend", used: usage.aiCents, limit: l.monthlyAiCents,
                         note: usage.ownKeys.isEmpty ? nil : "Not counting your own keys (\(usage.ownKeys.joined(separator: ", ")))")
            { billingMoney($0, "usd") }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .settingsCard()
    }
}

private struct BillingMeter: View {
    var label: String
    var used: Int
    var limit: Int?
    var note: String?
    var format: (Int) -> String

    var body: some View {
        let share = limit.map { $0 == 0 ? 1.0 : min(max(Double(used) / Double($0), 0), 1) }
        let full = limit.map { used >= $0 } ?? false
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.system(size: 15.5)).foregroundStyle(Palette.text)
                Spacer()
                Text(limit.map { "\(format(used)) of \(format($0))" } ?? "\(format(used)) · Unlimited")
                    .font(.system(size: 14.5).monospacedDigit())
                    .foregroundStyle(full ? Palette.danger : Palette.textDim)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line)
                    Capsule().fill(full ? Palette.danger : Palette.accent).frame(width: g.size.width * (share ?? 0))
                }
            }
            .frame(height: 6)
            if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(Palette.textFaint) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(format(used)) of \(limit.map(format) ?? "unlimited")")
    }
}

/// A plan to choose: its price for the chosen period, what it gives, and Choose.
private struct BillingPlanCard: View {
    var plan: Plan
    var yearly: Bool
    var current: Bool
    var canChoose: Bool
    var busy: Bool
    var onChoose: () -> Void

    var body: some View {
        let byYear = yearly && plan.yearlyPriceCents > 0
        let price: String = plan.free ? "Free" : byYear ? billingMoney(plan.yearlyPriceCents, plan.currency) : billingMoney(plan.priceCents, plan.currency)
        let per: String? = plan.free ? nil : byYear ? "/ year" : (yearly ? "/ month · monthly only" : "/ month")
        let saving = byYear && plan.priceCents > 0 ? 1 - Double(plan.yearlyPriceCents) / Double(plan.priceCents * 12) : 0
        let perks = [saving >= 0.01 ? "Save \(Int((saving * 100).rounded()))%" : nil,
                     plan.trialDays > 0 && !plan.free ? "\(plan.trialDays)-day free trial" : nil].compactMap { $0 }
        var gives: [String] = []
        if plan.hasLimits {
            gives.append(Self.limit(plan.limits.maxAgents, "agent", "agents"))
            gives.append(Self.limit(plan.limits.maxMembers, "person", "people"))
            gives.append(plan.limits.monthlyAiCents.map { "\(billingMoney($0, "usd")) of AI a month" } ?? "Unlimited AI")
            if plan.limits.byok { gives.append("Your own AI keys") }
        }
        gives += plan.features

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(plan.name).font(.system(size: 18, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer()
                if current { BillingChip(text: "Current") }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(price).font(.system(size: 22, weight: .semibold)).foregroundStyle(Palette.text)
                if let per { Text(per).font(.system(size: 14)).foregroundStyle(Palette.textDim) }
            }
            .padding(.top, 6)
            .contentTransition(.numericText())
            .animation(.smooth, value: yearly)
            if !perks.isEmpty {
                Text(perks.joined(separator: " · "))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Palette.signal)
                    .padding(.top, 4)
            }
            if !plan.description.isEmpty {
                Text(plan.description).font(.system(size: 14.5)).lineSpacing(4).foregroundStyle(Palette.textDim).padding(.top, 8)
            }
            if !gives.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(gives, id: \.self) { line in
                        HStack(alignment: .top, spacing: 8) {
                            Icon(.check, size: 16).foregroundStyle(Palette.textDim).padding(.top, 2)
                            Text(line).font(.system(size: 14.5)).foregroundStyle(Palette.text)
                        }
                    }
                }
                .padding(.top, 10)
            }
            if !current && canChoose || busy {
                SettingsWidePill(label: "Choose \(plan.name)", kind: plan.free ? .secondary : .primary, busy: busy,
                                 enabled: canChoose || busy, action: onChoose)
                    .padding(.top, 10)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard(strong: current)
    }

    static func limit(_ n: Int?, _ one: String, _ many: String) -> String {
        n.map { "\($0) \($0 == 1 ? one : many)" } ?? "Unlimited \(many)"
    }
}

private struct BillingPaymentRow: View {
    var payment: Payment
    var body: some View {
        let pay = payment
        let failed = !["paid", "succeeded", "captured"].contains(pay.status)
        let detail = [pay.occurredAt.map(billingDate),
                      failed && !pay.status.isEmpty ? billingCapital(pay.status.replacingOccurrences(of: "_", with: " ")) : nil]
            .compactMap { $0 }.joined(separator: " · ")
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(pay.description.isEmpty ? billingProviderLabel(pay.provider) : pay.description)
                    .font(.system(size: 15.5))
                    .lineLimit(1)
                    .foregroundStyle(Palette.text)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 13)).foregroundStyle(failed ? Palette.danger : Palette.textFaint)
                }
            }
            Spacer()
            Text(billingMoney(pay.amountCents, pay.currency)).font(.system(size: 15.5).monospacedDigit()).foregroundStyle(Palette.text)
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .frame(minHeight: 58)
    }
}

// MARK: formatting

private func billingCapital(_ s: String) -> String { s.isEmpty ? s : s.prefix(1).uppercased() + s.dropFirst() }

func billingProviderLabel(_ name: String) -> String {
    switch name {
    case "stripe": "Card (Stripe)"
    case "razorpay": "Razorpay — UPI, cards, net banking"
    case "revenuecat": "App store"
    case "manual": "Arranged with us"
    default: billingCapital(name)
    }
}

private let billingSymbols = ["usd": "$", "eur": "€", "gbp": "£", "inr": "₹", "jpy": "¥", "aud": "A$", "cad": "CA$", "sgd": "S$"]

/// `$12.50`, `₹1,999` — cents in a currency, as a person reads it; whole amounts without
/// their cents.
func billingMoney(_ cents: Int, _ currency: String) -> String {
    let code = currency.lowercased()
    let negative = cents < 0
    let abs = Swift.abs(cents)
    let digits = String(abs / 100)
    var grouped = ""
    for (i, ch) in digits.enumerated() {
        if i > 0 && (digits.count - i) % 3 == 0 { grouped += "," }
        grouped.append(ch)
    }
    let rest = abs % 100
    let amount = rest == 0 ? grouped : "\(grouped).\(String(format: "%02d", rest))"
    let text = billingSymbols[code].map { "\($0)\(amount)" } ?? "\(amount) \(code.uppercased())"
    return negative ? "-\(text)" : text
}

/// `9 Dec 2026`, in the phone's time zone.
func billingDate(_ when: Date) -> String {
    when.formatted(.dateTime.day().month(.abbreviated).year())
}
