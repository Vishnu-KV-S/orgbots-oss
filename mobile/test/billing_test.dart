import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/bot3d/snapshots.dart';
import 'package:orgbots/src/screens/ai_keys.dart';
import 'package:orgbots/src/screens/billing.dart';
import 'package:orgbots/src/session.dart';
import 'package:orgbots/src/theme.dart';
import 'package:orgbots/src/web_views.dart';

/// Billing and AI providers against a fake hosted server.
final _plans = [
  {
    'id': 'free',
    'code': 'free',
    'name': 'Free',
    'description': 'To try it out',
    'price_cents': 0,
    'yearly_price_cents': 0,
    'currency': 'usd',
    'trial_days': 0,
    'limits': {'max_agents': 2, 'max_members': 1, 'monthly_ai_cents': 500, 'byok': false},
    'features': <String>[],
    'position': 0,
  },
  {
    'id': 'team',
    'code': 'team',
    'name': 'Team',
    'description': 'For a small team',
    'price_cents': 2900,
    'yearly_price_cents': 29000,
    'currency': 'usd',
    'trial_days': 14,
    'limits': {'max_agents': 20, 'max_members': 10, 'monthly_ai_cents': null, 'byok': true},
    'features': ['Priority support'],
    'position': 1,
  },
];

Map<String, dynamic> _billing({bool canChange = true, bool suspended = false}) => {
  'edition': 'saas',
  'plan': _plans[1],
  'subscription': {
    'id': 's1',
    'plan_id': 'team',
    'plan': 'Team',
    'status': 'active',
    'interval': 'month',
    'provider': 'stripe',
    'current_period_end': '2027-01-09T00:00:00Z',
    'cancel_at_period_end': true,
    'created_at': '2026-12-09T00:00:00Z',
  },
  'plans': _plans,
  'providers': ['stripe', 'razorpay'],
  'usage': {
    'agents': 3,
    'members': 2,
    'ai_cents': 1250,
    'ai_cents_all_keys': 1250,
    'own_keys': <String>[],
    'limits': _plans[1]['limits'],
    'month_start': '2026-12-01',
  },
  'payments': [
    {
      'id': 'pay1',
      'organization_id': 'o',
      'reseller_id': null,
      'provider': 'stripe',
      'amount_cents': 2900,
      'currency': 'usd',
      'status': 'paid',
      'commission_cents': 0,
      'description': 'Team, monthly',
      'occurred_at': '2026-12-09T10:00:00Z',
    },
  ],
  'can_manage': true,
  'can_change': canChange,
  'status': suspended ? 'suspended' : 'active',
  'suspended_reason': suspended ? 'payment failed' : '',
  'sold_by': 'Acme Cloud',
  'app_store': {'ios_key': '', 'android_key': '', 'products': <String, dynamic>{}},
};

Map<String, dynamic> _keys({bool byok = true}) => {
  'byok': byok,
  'providers': [
    {
      'name': 'anthropic',
      'label': 'Anthropic',
      'signup_url': 'https://console.anthropic.com',
      'key_hint': 'sk-ant-…',
      'needs_key': true,
      'custom_url': false,
      'default_url': '',
      'set': true,
      'hint': '1a2b',
      'base_url': '',
      'included': true,
    },
    {
      'name': 'openai',
      'label': 'OpenAI',
      'signup_url': 'https://platform.openai.com',
      'key_hint': 'sk-…',
      'needs_key': true,
      'custom_url': false,
      'default_url': '',
      'set': false,
      'hint': '',
      'base_url': '',
      'included': true,
    },
    {
      'name': 'custom',
      'label': 'Your own server',
      'signup_url': '',
      'key_hint': '',
      'needs_key': true,
      'custom_url': true,
      'default_url': '',
      'set': false,
      'hint': '',
      'base_url': '',
      'included': false,
    },
  ],
};

Future<List<(String, String, Object?)>> _pump(
  WidgetTester tester,
  Widget screen, {
  Map<String, dynamic>? billing,
  Map<String, dynamic>? keys,
}) async {
  BotSnapshots.instance.enabled = false;
  WebViews.enabled = false;
  final writes = <(String, String, Object?)>[];
  final client = MockClient((request) async {
    final path = request.url.path.replaceFirst('/rt/v1', '');
    if (request.method != 'GET') {
      writes.add((request.method, path, request.body.isEmpty ? null : jsonDecode(request.body)));
    }
    final Object body = switch (path) {
      '/billing' => billing ?? _billing(),
      '/ai-keys/openai/test' => {
        'ok': true,
        'error': '',
        'models': ['gpt-a', 'gpt-b'],
      },
      _ when path.startsWith('/ai-keys') => keys ?? _keys(),
      _ => {'ok': true},
    };
    return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
  });
  final session = Session(api: Api(client: client))
    ..api.server = 'https://bots.example.com'
    ..status = Status.ready;
  tester.view.physicalSize = const Size(390, 2400) * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SessionScope(
      session: session,
      child: MaterialApp(theme: themeFor(Palette.dark), home: screen),
    ),
  );
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return writes;
}

void main() {
  test('money reads as a person writes it', () {
    expect(formatMoney(2900, 'usd'), r'$29');
    expect(formatMoney(1250, 'usd'), r'$12.50');
    expect(formatMoney(199900, 'inr'), '₹1,999');
    expect(formatMoney(123456789, 'chf'), '1,234,567.89 CHF');
  });

  testWidgets('billing shows the plan, its usage, the plans and payments', (tester) async {
    await _pump(tester, const BillingScreen());

    expect(find.text('Current plan'), findsOneWidget);
    expect(find.text(r'$29 / month', findRichText: true), findsNWidgets(2));
    expect(find.textContaining('Cancels on'), findsOneWidget);

    // Usage against the plan's limits; no limit is Unlimited.
    expect(find.text('3 of 20'), findsOneWidget);
    expect(find.text('2 of 10'), findsOneWidget);
    expect(find.text(r'$12.50 · Unlimited'), findsOneWidget);

    // The plans, the current one marked, the others to choose.
    expect(find.text('Current'), findsOneWidget);
    expect(find.text('Choose Free'), findsOneWidget);
    expect(find.text('Choose Team'), findsNothing);
    expect(find.text('Payment method & invoices'), findsOneWidget);
    // Already cancelling: nothing more to cancel.
    expect(find.text('Cancel plan'), findsNothing);

    // Yearly prices, with what they save.
    await tester.tap(find.text('Yearly'));
    await tester.pump();
    expect(find.text('Save 17% · 14-day free trial'), findsOneWidget);

    expect(find.text('Team, monthly'), findsOneWidget);
    expect(find.text('Sold by Acme Cloud'), findsOneWidget);
  });

  testWidgets('billing is read-only for a member, and says when suspended', (tester) async {
    await _pump(
      tester,
      const BillingScreen(),
      billing: _billing(canChange: false, suspended: true),
    );
    expect(find.text('Only owners and admins can change the plan.'), findsOneWidget);
    expect(find.textContaining('Choose'), findsNothing);
    expect(find.text('Payment method & invoices'), findsNothing);
    expect(find.text('Your workspace is suspended: payment failed'), findsOneWidget);
  });

  testWidgets('AI providers: included, own key, and test a pasted one', (tester) async {
    final writes = await _pump(tester, const AIKeysScreen());

    expect(find.text('Your key •••• 1a2b'), findsOneWidget);
    expect(find.text('Included in your plan'), findsOneWidget);
    expect(find.text('Not set up'), findsOneWidget);

    await tester.tap(find.text('OpenAI'));
    await tester.pump();
    expect(find.text('Get a OpenAI key'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'sk-test');
    await tester.pump();
    await tester.tap(find.text('Test'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('It works — 2 models'), findsOneWidget);
    expect(writes.last.$2, '/ai-keys/openai/test');
    expect(writes.last.$3, {'api_key': 'sk-test'});
  });

  testWidgets('AI providers without own keys on the plan point to the plans', (tester) async {
    await _pump(tester, const AIKeysScreen(), keys: _keys(byok: false));
    expect(
      find.text('Your plan doesn’t include your own AI keys. Upgrade to add one.'),
      findsOneWidget,
    );
    expect(find.text('See plans'), findsOneWidget);
  });
}
