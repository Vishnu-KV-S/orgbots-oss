import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons_300.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/rows.dart';
import 'ai_keys.dart';

/// The icons for the hosted service's rows in Settings.
const billingIcon = LucideIcons300.creditCard;
const platformIcon = LucideIcons300.shieldUser;
const resellerIcon = LucideIcons300.store;

/// The organization's plan on a hosted server: what it is on, what it used this month,
/// the plans it may move to, the card on file and what it paid — `GET /billing`, as
/// the web's Billing settings show it. Owners and admins change it; everyone else
/// reads it.
class BillingScreen extends StatefulWidget {
  const BillingScreen({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const BillingScreen()));

  @override
  State<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends State<BillingScreen> with WidgetsBindingObserver {
  BillingView? _billing;
  String? _error;
  bool _yearly = false;

  /// What is being done: a plan's id, `portal` or `cancel`.
  String? _busy;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from the browser — a checkout or the card portal — the plan may have changed.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) _load();
  }

  Future<void> _load() async {
    try {
      final billing = await _api.billing();
      if (!mounted) return;
      setState(() {
        // Show prices the way the plan is paid, the first time.
        if (_billing == null) _yearly = billing.subscription?.interval == 'year';
        _billing = billing;
        _error = null;
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _say(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _run(String what, Future<void> Function() action) async {
    setState(() {
      _busy = what;
      _error = null;
    });
    try {
      await action();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _choose(Plan plan) async {
    final billing = _billing!;
    final interval = _yearly && plan.yearlyPriceCents > 0 ? 'year' : 'month';
    final price = interval == 'year' ? plan.yearlyPriceCents : plan.priceCents;
    if (price == 0) {
      final current = billing.plan;
      final paid = current != null && !current.free;
      final sure = await confirm(
        context,
        title: 'Switch to ${plan.name}?',
        message: paid ? 'Your current plan stays until the end of the period you paid for.' : null,
        action: 'Switch',
        danger: false,
      );
      if (!sure || !mounted) return;
      await _run(plan.id, () async {
        final done = await _api.checkout(plan.id, interval: interval);
        await _load();
        if (mounted) {
          _say(
            done.atPeriodEnd
                ? '${plan.name} starts when your current period ends'
                : 'You’re on ${plan.name}',
          );
        }
      });
      return;
    }
    String? provider;
    if (billing.providers.length > 1) {
      provider = await showActions<String>(
        context,
        title: 'Pay with',
        actions: [
          for (final name in billing.providers)
            SheetAction(name, _providerLabel(name), name == 'razorpay' ? Ic.public : billingIcon),
        ],
      );
      if (provider == null || !mounted) return;
    } else if (billing.providers.length == 1) {
      provider = billing.providers.first;
    }
    await _run(plan.id, () => _purchasePaidPlan(plan, interval: interval, provider: provider));
  }

  /// Buys a paid plan.
  ///
  /// App store rules: Apple and Google require a digital subscription bought inside an
  /// iOS or Android app to go through their in-app purchase. No purchases SDK is in the
  /// app yet, so for now this opens the server's hosted checkout (Stripe or Razorpay)
  /// in the browser, as the web app does, and the plan is refreshed when the app comes
  /// back to the front. This is the one place to swap for RevenueCat: on iOS/Android,
  /// configure it with `billing.appStore.iosKey` / `androidKey` and buy
  /// `billing.appStore.products[plan.code]` (`apple` / `google`); the server's
  /// RevenueCat webhook (`/v1/billing/webhooks/revenuecat`) then makes the plan live.
  Future<void> _purchasePaidPlan(Plan plan, {required String interval, String? provider}) async {
    final out = await _api.checkout(plan.id, interval: interval, provider: provider);
    if (out.url != null) {
      final opened = await launchUrl(Uri.parse(out.url!), mode: LaunchMode.externalApplication);
      if (!opened && mounted) setState(() => _error = 'Couldn’t open the payment page');
      return;
    }
    await _load();
    if (mounted && out.done) _say('You’re on ${plan.name}');
  }

  Future<void> _portal() => _run('portal', () async {
    final url = await _api.billingPortal();
    if (url.isEmpty) throw ApiError('There’s no card on file to manage', 0);
    final opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!opened && mounted) setState(() => _error = 'Couldn’t open the payment page');
  });

  Future<void> _cancel() async {
    final billing = _billing!;
    final end = billing.subscription?.currentPeriodEnd;
    final sure = await confirm(
      context,
      title: 'Cancel ${billing.plan?.name ?? 'your plan'}?',
      message: end == null
          ? 'Your plan ends now.'
          : 'It stays until ${formatDate(end)}, then your workspace moves to the free plan.',
      action: 'Cancel plan',
    );
    if (!sure || !mounted) return;
    await _run('cancel', () async {
      final next = await _api.cancelPlan();
      if (mounted) setState(() => _billing = next);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final billing = _billing;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(leadingWidth: 64, leading: const GlassBack(), title: const Text('Billing')),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: billing == null
                ? Center(
                    child: _error == null
                        ? const CircularProgressIndicator()
                        : Padding(padding: const EdgeInsets.all(20), child: Notice(_error!)),
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    color: p.text,
                    backgroundColor: p.raised,
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        12,
                        16,
                        32 + MediaQuery.paddingOf(context).bottom,
                      ),
                      children: billing.edition == 'self_hosted'
                          ? [
                              Notice(
                                'This server is self-hosted: every feature is included, '
                                'with no plan to pay for.',
                                error: false,
                              ),
                            ]
                          : _content(context, billing),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  List<Widget> _content(BuildContext context, BillingView billing) {
    final p = Palette.of(context);
    final sub = billing.subscription;
    final canCancel =
        billing.canChange &&
        sub != null &&
        !sub.cancelAtPeriodEnd &&
        sub.provider != 'manual' &&
        const {'active', 'trialing', 'past_due'}.contains(sub.status);
    final yearlyOffered = billing.plans.any((plan) => plan.yearlyPriceCents > 0);
    return [
      if (billing.status == 'suspended') ...[
        Notice(
          billing.suspendedReason.isEmpty
              ? 'Your workspace is suspended. Your agents are paused until it’s restored.'
              : 'Your workspace is suspended: ${billing.suspendedReason}',
        ),
        const SizedBox(height: 12),
      ],
      if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
      _CurrentPlan(billing: billing),
      const SectionLabel('This month'),
      _UsageCard(usage: billing.usage),
      if (billing.canManage && billing.canChange || canCancel) ...[
        const SectionLabel('Manage'),
        RowGroup(
          children: [
            if (billing.canManage && billing.canChange)
              NavRow(
                icon: billingIcon,
                label: 'Payment method & invoices',
                trailing: _busy == 'portal' ? const _Spinner() : null,
                onTap: _busy == null ? _portal : null,
              ),
            if (canCancel)
              NavRow(
                icon: Ic.close,
                label: 'Cancel plan',
                danger: true,
                trailing: _busy == 'cancel' ? const _Spinner() : null,
                onTap: _busy == null ? _cancel : null,
              ),
          ],
        ),
      ],
      if (billing.plans.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 8, left: 6),
          child: Row(
            children: [
              Expanded(
                child: Text('Plans', style: TextStyle(color: p.textDim, fontSize: 14)),
              ),
              if (yearlyOffered)
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: false, label: Text('Monthly')),
                    ButtonSegment(value: true, label: Text('Yearly')),
                  ],
                  selected: {_yearly},
                  onSelectionChanged: (s) => setState(() => _yearly = s.first),
                ),
            ],
          ),
        ),
        if (!billing.canChange)
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 10),
            child: Text(
              'Only owners and admins can change the plan.',
              style: TextStyle(color: p.textFaint, fontSize: 13.5),
            ),
          ),
        for (final plan in billing.plans)
          _PlanCard(
            plan: plan,
            yearly: _yearly,
            current: plan.id == billing.plan?.id,
            canChoose: billing.canChange && _busy == null,
            busy: _busy == plan.id,
            onChoose: () => _choose(plan),
          ),
      ],
      if (billing.payments.isNotEmpty) ...[
        const SectionLabel('Payments'),
        RowGroup(children: [for (final pay in billing.payments) _PaymentRow(payment: pay)]),
      ],
      if (billing.soldBy != null)
        Padding(
          padding: const EdgeInsets.only(top: 24),
          child: Text(
            'Sold by ${billing.soldBy}',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textFaint, fontSize: 13),
          ),
        ),
    ];
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) =>
      const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2));
}

/// The plan the organization is on, what it costs and where its subscription stands.
class _CurrentPlan extends StatelessWidget {
  const _CurrentPlan({required this.billing});
  final BillingView billing;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final plan = billing.plan;
    final sub = billing.subscription;
    final yearly = sub?.interval == 'year' && (plan?.yearlyPriceCents ?? 0) > 0;
    final price = plan == null
        ? null
        : plan.free
        ? 'Free'
        : yearly
        ? '${formatMoney(plan.yearlyPriceCents, plan.currency)} / year'
        : '${formatMoney(plan.priceCents, plan.currency)} / month';
    final (String? state, bool warn) = _status(sub);
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: glassCard(p, face: sheetCardColor(p)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text('Current plan', style: TextStyle(color: p.textDim, fontSize: 13.5)),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  plan?.name ?? 'No plan',
                  style: TextStyle(
                    color: p.text,
                    fontSize: 24,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.4,
                  ),
                ),
              ),
              if (price != null) Text(price, style: TextStyle(color: p.textDim, fontSize: 16)),
            ],
          ),
          if (state != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _Chip(text: state, warn: warn),
            ),
        ],
      ),
    );
  }

  static (String?, bool) _status(Subscription? sub) {
    if (sub == null) return (null, false);
    final end = sub.currentPeriodEnd;
    if (sub.cancelAtPeriodEnd && end != null) return ('Cancels on ${formatDate(end)}', true);
    return switch (sub.status) {
      'trialing' => (end == null ? 'Trial' : 'Trial until ${formatDate(end)}', false),
      'past_due' => ('Payment past due — update your card', true),
      'pending' => ('Waiting for payment', true),
      'canceled' => ('Canceled', true),
      'expired' => ('Expired', true),
      _ => (end == null ? 'Active' : 'Renews on ${formatDate(end)}', false),
    };
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text, this.warn = false});
  final String text;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final color = warn ? p.danger : p.textDim;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
      child: Text(
        text,
        style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w500),
      ),
    );
  }
}

/// Agents, people and AI spend this month against the plan's limits.
class _UsageCard extends StatelessWidget {
  const _UsageCard({required this.usage});
  final Usage usage;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final l = usage.limits;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: glassCard(p, face: sheetCardColor(p)),
      child: Column(
        spacing: 16,
        children: [
          _UsageBar(label: 'Agents', used: usage.agents, limit: l.maxAgents, format: (n) => '$n'),
          _UsageBar(label: 'People', used: usage.members, limit: l.maxMembers, format: (n) => '$n'),
          _UsageBar(
            label: 'AI spend',
            used: usage.aiCents,
            limit: l.monthlyAiCents,
            format: (n) => formatMoney(n, 'usd'),
            note: usage.ownKeys.isEmpty
                ? null
                : 'Not counting your own keys (${usage.ownKeys.join(', ')})',
          ),
        ],
      ),
    );
  }
}

class _UsageBar extends StatelessWidget {
  const _UsageBar({
    required this.label,
    required this.used,
    required this.limit,
    required this.format,
    this.note,
  });
  final String label;
  final int used;
  final int? limit;
  final String Function(int) format;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final limit = this.limit;
    final share = limit == null ? null : (limit == 0 ? 1.0 : (used / limit).clamp(0.0, 1.0));
    final full = limit != null && used >= limit;
    return Semantics(
      label: '$label: ${format(used)} of ${limit == null ? 'unlimited' : format(limit)}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label, style: TextStyle(color: p.text, fontSize: 15.5)),
              ),
              Text(
                limit == null
                    ? '${format(used)} · Unlimited'
                    : '${format(used)} of ${format(limit)}',
                style: TextStyle(
                  color: full ? p.danger : p.textDim,
                  fontSize: 14.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.pill),
            child: LinearProgressIndicator(
              value: share ?? 0,
              minHeight: 6,
              backgroundColor: p.line,
              color: full ? p.danger : p.accent,
            ),
          ),
          if (note != null) Text(note!, style: TextStyle(color: p.textFaint, fontSize: 12.5)),
        ],
      ),
    );
  }
}

/// A plan to choose: its price for the chosen period, what it gives, and Choose.
class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.yearly,
    required this.current,
    required this.canChoose,
    required this.busy,
    required this.onChoose,
  });
  final Plan plan;
  final bool yearly;
  final bool current;
  final bool canChoose;
  final bool busy;
  final VoidCallback onChoose;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final byYear = yearly && plan.yearlyPriceCents > 0;
    final String price;
    final String? per;
    if (plan.free) {
      price = 'Free';
      per = null;
    } else if (byYear) {
      price = formatMoney(plan.yearlyPriceCents, plan.currency);
      per = '/ year';
    } else {
      price = formatMoney(plan.priceCents, plan.currency);
      per = yearly ? '/ month · monthly only' : '/ month';
    }
    final saving = byYear && plan.priceCents > 0
        ? 1 - plan.yearlyPriceCents / (plan.priceCents * 12)
        : 0.0;
    final gives = [
      if (plan.hasLimits) ...[
        _limit(plan.limits.maxAgents, 'agent', 'agents'),
        _limit(plan.limits.maxMembers, 'person', 'people'),
        plan.limits.monthlyAiCents == null
            ? 'Unlimited AI'
            : '${formatMoney(plan.limits.monthlyAiCents!, 'usd')} of AI a month',
        if (plan.limits.byok) 'Your own AI keys',
      ],
      ...plan.features,
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: glassCard(p, strong: current, face: current ? null : sheetCardColor(p)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  plan.name,
                  style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
              if (current) const _Chip(text: 'Current'),
            ],
          ),
          const SizedBox(height: 6),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: price,
                  style: TextStyle(color: p.text, fontSize: 22, fontWeight: FontWeight.w600),
                ),
                if (per != null)
                  TextSpan(
                    text: ' $per',
                    style: TextStyle(color: p.textDim, fontSize: 14),
                  ),
              ],
            ),
          ),
          if (saving >= 0.01 || plan.trialDays > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                [
                  if (saving >= 0.01) 'Save ${(saving * 100).round()}%',
                  if (plan.trialDays > 0 && !plan.free) '${plan.trialDays}-day free trial',
                ].join(' · '),
                style: TextStyle(color: p.signal, fontSize: 13.5, fontWeight: FontWeight.w500),
              ),
            ),
          if (plan.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                plan.description,
                style: TextStyle(color: p.textDim, fontSize: 14.5, height: 1.4),
              ),
            ),
          if (gives.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final line in gives)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2, right: 8),
                      child: Icon(Ic.check, size: 16, color: p.textDim),
                    ),
                    Expanded(
                      child: Text(line, style: TextStyle(color: p.text, fontSize: 14.5)),
                    ),
                  ],
                ),
              ),
          ],
          if (!current && canChoose || busy) ...[
            const SizedBox(height: 10),
            PillButton(
              label: 'Choose ${plan.name}',
              busy: busy,
              kind: plan.free ? ButtonKind.secondary : ButtonKind.primary,
              onPressed: canChoose ? onChoose : null,
            ),
          ],
        ],
      ),
    );
  }

  static String _limit(int? n, String one, String many) =>
      n == null ? 'Unlimited $many' : '$n ${n == 1 ? one : many}';
}

class _PaymentRow extends StatelessWidget {
  const _PaymentRow({required this.payment});
  final Payment payment;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final pay = payment;
    final failed = pay.status != 'paid' && pay.status != 'succeeded' && pay.status != 'captured';
    return ListTile(
      minTileHeight: 58,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18),
      title: Text(
        pay.description.isEmpty ? _providerLabel(pay.provider) : pay.description,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.text, fontSize: 15.5),
      ),
      subtitle: Text(
        [
          if (pay.occurredAt != null) formatDate(pay.occurredAt!),
          if (failed && pay.status.isNotEmpty) _capital(pay.status.replaceAll('_', ' ')),
        ].join(' · '),
        style: TextStyle(color: failed ? p.danger : p.textFaint, fontSize: 13),
      ),
      trailing: Text(
        formatMoney(pay.amountCents, pay.currency),
        style: TextStyle(
          color: p.text,
          fontSize: 15.5,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

String _capital(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

String _providerLabel(String name) => switch (name) {
  'stripe' => 'Card (Stripe)',
  'razorpay' => 'Razorpay — UPI, cards, net banking',
  'revenuecat' => 'App store',
  'manual' => 'Arranged with us',
  _ => _capital(name),
};

const _symbols = {
  'usd': r'$',
  'eur': '€',
  'gbp': '£',
  'inr': '₹',
  'jpy': '¥',
  'aud': r'A$',
  'cad': r'CA$',
  'sgd': r'S$',
};

/// `$12.50`, `₹1,999` — cents in a currency, as a person reads it; whole amounts without
/// their cents.
String formatMoney(int cents, String currency) {
  final code = currency.toLowerCase();
  final negative = cents < 0;
  final abs = cents.abs();
  final whole = abs ~/ 100;
  final rest = abs % 100;
  final digits = whole.toString();
  final grouped = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) grouped.write(',');
    grouped.write(digits[i]);
  }
  final amount = rest == 0 ? '$grouped' : '$grouped.${rest.toString().padLeft(2, '0')}';
  final symbol = _symbols[code];
  final text = symbol == null ? '$amount ${code.toUpperCase()}' : '$symbol$amount';
  return negative ? '-$text' : text;
}

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// `9 Dec 2026`, in the phone's time zone.
String formatDate(DateTime when) {
  final d = when.toLocal();
  return '${d.day} ${_months[d.month - 1]} ${d.year}';
}

/// A plan's limit was reached (a 402): what it was, and a way to the plans.
Future<void> showPlanLimit(BuildContext context, String message) async {
  final upgrade = await showGlassDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Your plan’s limit'),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Upgrade', style: TextStyle(fontWeight: FontWeight.w700)),
        ),
      ],
    ),
  );
  if (upgrade == true && context.mounted) await BillingScreen.open(context);
}

/// The hosted service's rows in Settings: Billing and AI providers for owners and
/// admins, and the platform's or a reseller's web panel for whoever runs one. Nothing
/// on a server from before plans, or when there is nothing to show.
class AccountRows extends StatefulWidget {
  const AccountRows({super.key});

  @override
  State<AccountRows> createState() => _AccountRowsState();
}

class _AccountRowsState extends State<AccountRows> {
  PlatformAccess? _access;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final access = await SessionScope.read(context).api.platformAccess();
      if (mounted) setState(() => _access = access);
    } on ApiError {
      // An older server: it has no plans, no keys of its own, nothing to link to.
    } catch (_) {
      // Not an answer we understand; the rows just stay away.
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final access = _access;
    if (access == null || access.edition.isEmpty) return const SizedBox.shrink();
    final me = session.me;
    // Without members there is one person, and they run everything.
    final admin = me == null || me.role == 'owner' || me.role == 'admin';
    void open(String path) => launchUrl(
      Uri.parse('${session.server}$path'),
      mode: kIsWeb ? LaunchMode.platformDefault : LaunchMode.externalApplication,
    );
    final rows = [
      if (admin && access.saas)
        NavRow(icon: billingIcon, label: 'Billing', onTap: () => BillingScreen.open(context)),
      if (admin)
        NavRow(icon: aiKeysIcon, label: 'AI providers', onTap: () => AIKeysScreen.open(context)),
      // The panels are web pages: they are for a desk, not a phone.
      if (access.saas && access.platformAdmin)
        NavRow(
          icon: platformIcon,
          label: 'Platform admin',
          trailing: Icon(Ic.openInNew, size: 18, color: Palette.of(context).textFaint),
          onTap: () => open('/platform'),
        ),
      for (final r in access.resellers)
        NavRow(
          icon: resellerIcon,
          label: 'Reseller panel',
          value: access.resellers.length > 1 ? r.name : null,
          detail: access.resellers.length > 1 ? null : r.name,
          trailing: access.resellers.length > 1
              ? null
              : Icon(Ic.openInNew, size: 18, color: Palette.of(context).textFaint),
          onTap: () => open('/reseller/${Uri.encodeComponent(r.id)}'),
        ),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: RowGroup(children: rows),
    );
  }
}
