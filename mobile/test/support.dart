import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/bot3d/snapshots.dart';
import 'package:orgbots/src/session.dart';
import 'package:orgbots/src/theme.dart';
import 'package:orgbots/src/web_views.dart';

/// The screens against a fake Orgbots server that answers the way the real one does,
/// recording every write the app makes.
String ago(Duration d) => DateTime.now().subtract(d).toIso8601String();

Map<String, dynamic> message(
  int seq,
  String role,
  String content, [
  Map<String, dynamic>? payload,
]) => {
  'id': 'm$seq',
  'seq': seq,
  'bot_id': 'b1',
  'role': role,
  'content': content,
  'payload': payload ?? {},
  'created_at': ago(const Duration(minutes: 5)),
  'reactions': <String>[],
};

final bots = [
  {
    'id': 'b1',
    'name': 'Price Tracker',
    'label': 'Shopping',
    'appearance': <String, dynamic>{},
    'brief': {'mission': 'Find the best price.'},
    'pinned': false,
    'working': false,
    'needs_attention': false,
    'unread': false,
    'updated_at': ago(const Duration(minutes: 5)),
    'last_message': message(9, 'bot', 'The cheapest is **£23.21**'),
  },
  {
    'id': 'b2',
    'name': 'Researcher',
    'label': 'Web research',
    'appearance': <String, dynamic>{},
    'brief': <String, dynamic>{},
    'pinned': false,
    'working': true,
    'needs_attention': true,
    'unread': true,
    'updated_at': ago(const Duration(hours: 2)),
    'last_message': null,
  },
];

final transcript = [
  message(1, 'user', 'Find the cheapest travel book'),
  message(2, 'activity', '', {
    'action': {'type': 'navigate', 'url': 'https://books.toscrape.com'},
    'ok': true,
  }),
  message(3, 'activity', '', {
    'action': {'type': 'click', 'element': 3, 'element_label': 'Travel'},
    'ok': false,
    'error': '504',
  }),
  message(4, 'bot', 'The cheapest is **The Road to Little Dribbling** at £23.21.'),
  message(5, 'approval', 'This places an order.', {
    'pending_id': 'p1',
    'action': {
      'type': 'click',
      'element': 7,
      'element_label': 'Buy now',
      'page_url': 'https://books.toscrape.com/x',
    },
  }),
  message(6, 'credentials', 'The store wants me to sign in.', {
    'credential_request_id': 'c1',
    'host': 'books.toscrape.com',
    'purpose': 'sign_in',
    'fields': [
      {'key': 'email', 'kind': 'email', 'label': 'Email'},
      {'key': 'pw', 'kind': 'password', 'label': 'Password'},
    ],
    'saved': <dynamic>[],
  }),
  message(7, 'activity', 'Researcher knows the travel shelves better.', {
    'action': {'type': 'ask_bot', 'bot': 'Researcher', 'text': 'Check two other shops'},
    'ok': true,
    'helper_id': 'b2',
  }),
  message(8, 'activity', 'Both shops are dearer than £23.21.', {
    'action': {'type': 'bot_answer', 'bot': 'Researcher'},
    'ok': true,
    'helper_id': 'b2',
  }),
];

/// A conversation another bot wrote into.
final peerTranscript = [
  message(1, 'user', 'I found a cheaper copy at another shop.', {
    'from_bot_id': 'b2',
    'from_bot_name': 'Researcher',
    'peer': true,
  }),
  message(2, 'bot', 'Thanks — I will pass it on.'),
];

/// A bot built to break layouts: a very long name, label and mission, a long URL with
/// no spaces, a reply with long lines, code and lists, and every kind of card.
const longName = 'Quarterly Competitive Intelligence and Market Research Assistant';

const longUrl =
    'https://www.example-marketplace.com/catalogue/category/books/travel_2/index.html?utm_source=orgbots&utm_medium=bot&session=abcdefghijklmnopqrstuvwxyz0123456789';

final awkwardBot = {
  'id': 'b3',
  'name': longName,
  'label': 'Market research, pricing analysis and weekly competitor summaries for the team',
  'appearance': <String, dynamic>{},
  'brief': {
    'mission': 'Track every competitor price change across twelve marketplaces, summarise what moved and why, and flag anything that needs a decision from me before Friday.',
    'duties': [
      'Watch competitor pricing pages daily and record every change with a screenshot',
      'Summarise the week',
      'Draft the Friday report',
    ],
  },
  'pinned': true,
  'working': true,
  'needs_attention': false,
  'unread': true,
  'visibility': 'team',
  'parent_bot_id': 'b1',
  'updated_at': ago(const Duration(days: 3)),
  'last_message': message(
    3,
    'bot',
    'A very long last message that should be truncated to one line in the list without overflowing anything at all',
  ),
};

final awkwardTranscript = [
  message(
    1,
    'user',
    'Compare these: $longUrl and tell me which is cheaper, with the full breakdown please.',
    {
      'attachments': [
        {
          'id': 'f1',
          'name': 'a-very-long-screenshot-file-name-from-the-phone-camera-roll-2026-10-09.jpg',
          'media_type': 'image/jpeg',
        },
        {'id': 'f2', 'name': 'notes.pdf', 'media_type': 'application/pdf'},
      ],
      'from': {'member_id': 'u', 'name': 'Sam Example-Longsurname'},
    },
  ),
  for (var i = 0; i < 9; i++)
    message(2 + i, 'activity', 'Looking at $longUrl to read the price table', {
      'action': {
        'type': i.isEven ? 'navigate' : 'type',
        'url': longUrl,
        'text': 'search terms that go on and on',
        'element_label': 'Search the entire catalogue by keyword or ISBN',
      },
      'ok': i != 3,
      'error': 'net::ERR_TIMED_OUT while loading $longUrl',
    }),
  message(
    11,
    'bot',
    '## Summary of every marketplace\n\n'
        'The cheapest is **The Road to Little Dribbling: Adventures of an American in Britain '
        '(Notes From a Small Island #2)** at £23.21, see $longUrl for the listing.\n\n'
        '- First option with a long explanation that wraps onto several lines on a small phone\n'
        '- `a_really_long_identifier_without_any_spaces_that_must_wrap_somewhere_sensible`\n'
        '1. Numbered item one\n'
        '2. Numbered item two',
  ),
  message(
    12,
    'error',
    'The run stopped: the model provider returned an error after three retries ($longUrl).',
  ),
  message(13, 'system', 'Sam Example-Longsurname took control of the screen and handed it back.'),
  message(
    14,
    'approval',
    'Submitting this form places an order of £23.21 on your saved card, which cannot be undone once the store confirms it.',
    {
      'pending_id': 'p3',
      'action': {
        'type': 'type',
        'element': 7,
        'element_label': 'Card number field on the checkout page with a long label',
        'text': 'a long piece of text the bot wants to type into the field',
        'url': longUrl,
        'page_url': longUrl,
      },
    },
  ),
  message(
    15,
    'credentials',
    'The marketplace with the cheapest copy wants me to sign in before it shows the basket.',
    {
      'credential_request_id': 'c3',
      'host': 'accounts.example-marketplace-with-a-long-domain.com',
      'purpose': 'sign_up',
      'retry': true,
      'fields': [
        {'key': 'name', 'kind': 'name', 'label': 'Your full name as it appears on your card'},
        {'key': 'email', 'kind': 'email', 'label': 'Email'},
        {'key': 'pw', 'kind': 'new_password', 'label': 'Choose a password'},
        {'key': 'otp', 'kind': 'otp', 'label': 'Code'},
      ],
      'saved': [
        {'id': 's1', 'label': 'sam.example-longsurname@example-company-domain.com'},
      ],
    },
  ),
];

/// The server's template gallery: two cards, one of them a team.
final galleryCards = [
  {
    'key': 'researcher',
    'category': 'research',
    'blurb': 'Find and compare information, with sources',
    'mood': 'browsing',
    'featured': true,
    'name': 'Researcher',
    'label': 'Web research',
    'description': 'Finds, reads and compares sources on the web.',
    'avatar': '',
    'appearance': {'shape': 'circle', 'body': '#e2762a', 'trim': '#c4c9d2', 'screen': '#e8f2ff'},
    'kit': {'skills': 2, 'routines': 0, 'rules': 1, 'apps': 1},
    'team': <Map<String, dynamic>>[],
  },
  {
    'key': 'content-studio',
    'category': 'teams',
    'blurb': 'Writer, SEO and social, led by an editor with a very long blurb to wrap',
    'mood': 'delegating',
    'featured': false,
    'name': 'Content studio',
    'label': 'Editor-in-chief',
    'description': 'Leads a writer, an SEO editor and a social editor.',
    'avatar': '',
    'appearance': {'shape': 'hexagon', 'body': '#d9558f', 'trim': '#2a2c31', 'screen': '#e8f2ff'},
    'kit': {'skills': 0, 'routines': 0, 'rules': 1, 'apps': 0},
    'team': [
      {'name': 'Writer', 'label': 'Drafts', 'appearance': null},
      {'name': 'SEO editor', 'label': 'Search', 'appearance': null},
    ],
  },
];

/// A template someone published, waiting for an admin's approval.
final pendingCard = <String, dynamic>{
  ...galleryCards.first,
  'key': 'deal-finder',
  'name': 'Deal finder',
  'blurb': 'Watches prices and tells you when one drops',
  'status': 'pending',
  'built_in': false,
  'published_by_name': 'Sam',
};

Map<String, dynamic> galleryKit(String key) => {
  ...[...galleryCards, pendingCard].firstWhere((c) => c['key'] == key),
  'template': {
    'name': key,
    'brief': {
      'mission': 'Answer my research questions with well-sourced, current information.',
      'duties': ['Find and read primary sources'],
      'boundaries': ['Never pay for access'],
      'style': '',
      'escalation': '',
      'notes': 'Done when: every claim links to a page you read.',
    },
  },
  'plan': {
    'rules': <Object>[],
    'allows': <Object>[],
    'routines': <Object>[],
    'skills': key == 'researcher'
        ? [
            {'name': 'research-brief', 'status': 'ready'},
            {'name': 'source-check', 'status': 'ready'},
          ]
        : <Object>[],
    'apps': <Object>[],
  },
  'helpers': key == 'content-studio' ? <Object>[{}, {}] : <Object>[],
};

final memories = [
  {
    'id': 'mem1',
    'handle': 'a1b2c3',
    'kind': 'preference',
    'content': 'Prefers paperbacks under £25, delivered to the office.',
    'importance': 4,
    'pinned': true,
    'source_kind': 'person',
    'source_name': 'Sam',
    'recall_count': 7,
    'updated_at': ago(const Duration(days: 1)),
  },
  {
    'id': 'mem2',
    'handle': 'd4e5f6',
    'kind': 'fact',
    'content': 'books.toscrape.com lists prices including VAT; $longUrl has the full catalogue.',
    'importance': 2,
    'pinned': false,
    'source_kind': 'self',
    'source_name': 'Price Tracker',
    'recall_count': 0,
    'updated_at': ago(const Duration(hours: 3)),
  },
];

final rules = [
  {'id': 'r1', 'action_type': 'click', 'host': 'books.toscrape.com', 'decision': 'allow'},
  {
    'id': 'r2',
    'action_type': 'type',
    'host': 'accounts.example-marketplace-with-a-long-domain.com',
    'decision': 'deny',
  },
];

final revisions = [
  {
    'rev': 2,
    'brief': {'mission': 'Find the best price.'},
    'editor_kind': 'person',
    'editor_name': 'Sam',
    'reason': '',
    'changed': ['mission'],
    'created_at': ago(const Duration(hours: 1)),
  },
  {
    'rev': 1,
    'brief': {'mission': 'Find prices.'},
    'editor_kind': 'self',
    'editor_name': 'Price Tracker',
    'reason': 'Learned the person wants the cheapest, not any price',
    'changed': ['mission', 'duties'],
    'created_at': ago(const Duration(days: 2)),
  },
];

Map<String, dynamic> teamFile(
  String id,
  String path, {
  String kind = 'text',
  bool deleted = false,
}) => {
  'id': id,
  'path': path,
  'name': path.split('/').last,
  'folder': path.substring(0, path.lastIndexOf('/') + 1),
  'chars': 120,
  'version': 3,
  'locked': id == 'tf2',
  'created_by_kind': 'bot',
  'created_by_name': 'Price Tracker',
  'updated_by_kind': 'bot',
  'updated_by_bot_id': 'b1',
  'updated_by_name': 'Price Tracker',
  'created_at': ago(const Duration(days: 3)),
  'updated_at': ago(const Duration(hours: 2)),
  'deleted_at': deleted ? ago(const Duration(hours: 1)) : null,
  'media_type': kind == 'image' ? 'image/png' : 'text/markdown',
  'bytes': 2048,
  'binary': kind != 'text',
  'kind': kind,
};

final teamFiles = {
  'team': {
    'id': 't1',
    'members': [
      {'id': 'b1', 'name': 'Price Tracker', 'label': 'Shopping', 'parent_bot_id': null},
    ],
  },
  'files': [
    teamFile('tf1', '/reports/weekly-prices.md'),
    teamFile('tf2', '/notes.md'),
    teamFile(
      'tf3',
      '/attachments/2026-12-07/a-very-long-screenshot-file-name-from-the-phone-camera-roll.png',
      kind: 'image',
    ),
  ],
  'trash': [teamFile('tf4', '/old/draft.md', deleted: true)],
};

final routines = [
  {
    'id': 'rt1',
    'bot_id': 'b1',
    'name': 'Morning price check',
    'instruction': 'Check the prices of every book on my list and tell me what dropped.',
    'kind': 'schedule',
    'cron': '0 8 * * 1-5',
    'timezone': 'Asia/Kolkata',
    'schedule': 'Weekdays at 08:00',
    'source': null,
    'match': <String, dynamic>{},
    'hook_url': null,
    'has_secret': false,
    'needs_secret': false,
    'inputs': '',
    'output': '',
    'approval': 'default',
    'when_missing': '',
    'active': true,
    'created_by_kind': 'person',
    'next_fire_at': DateTime.now().add(const Duration(hours: 10)).toIso8601String(),
    'last_fired_at': ago(const Duration(hours: 14)),
    'fire_count': 12,
    'last_run': {
      'id': 'run1',
      'trigger': 'schedule',
      'status': 'started',
      'detail': '',
      'created_at': ago(const Duration(hours: 14)),
    },
  },
  {
    'id': 'rt2',
    'bot_id': 'b1',
    'name': 'When a new issue is opened on the marketplace integration repository',
    'instruction': 'Triage it.',
    'kind': 'event',
    'cron': null,
    'timezone': 'UTC',
    'schedule': '',
    'source': 'github',
    'match': <String, dynamic>{},
    'hook_url': longUrl,
    'has_secret': false,
    'needs_secret': true,
    'inputs': '',
    'output': '',
    'approval': 'drafts',
    'when_missing': '',
    'active': false,
    'created_by_kind': 'bot',
    'next_fire_at': null,
    'last_fired_at': null,
    'fire_count': 0,
    'last_run': null,
  },
];

final skills = [
  {
    'id': 'sk1',
    'name': 'weekly-report',
    'title': 'Write the weekly price report',
    'when': 'Every Friday, or when asked for a summary',
    'inputs': 'The prices recorded this week',
    'steps': ['Collect the week’s changes', 'Group by marketplace', 'Write it up'],
    'checks': 'Every price has a source link',
    'output': 'A markdown report in /reports',
    'approvals': '',
    'status': 'ready',
    'source': 'person',
    'use_count': 4,
    'updated_by_name': 'Sam',
    'updated_at': ago(const Duration(days: 4)),
  },
  {
    'id': 'sk2',
    'name': 'checkout-with-a-saved-card-on-every-marketplace-we-use',
    'bot_ids': ['b1'],
    'title': 'Check out with the saved card on any of the marketplaces the team buys from',
    'when': '',
    'inputs': '',
    'steps': <String>[],
    'checks': '',
    'output': '',
    'approvals': 'Always ask before paying',
    'status': 'draft',
    'source': 'demonstration',
    'use_count': 0,
    'updated_by_name': 'Price Tracker',
    'updated_at': ago(const Duration(hours: 5)),
  },
];

final marketplace = [
  {
    'key': 'summarize-page',
    'name': 'summarize-page',
    'title': 'Summarise a web page',
    'category': 'Research',
    'blurb': 'Read a page and pull out what matters.',
    'installed': false,
  },
  {
    'key': 'weekly-report',
    'name': 'weekly-report',
    'title': 'Weekly report',
    'category': 'Writing',
    'blurb': 'Turn the week’s work into a report.',
    'installed': true,
  },
];

final vault = [
  {
    'id': 'v1',
    'host': 'books.toscrape.com',
    'label': 'sam@example.com',
    'kinds': ['email', 'password'],
    'auto_use': true,
    'use_count': 3,
    'last_used_at': ago(const Duration(days: 1)),
    'created_at': ago(const Duration(days: 9)),
    'updated_at': ago(const Duration(days: 1)),
  },
  {
    'id': 'v2',
    'host': 'accounts.example-marketplace-with-a-long-domain.com',
    'label': 'sam.example-longsurname@example-company-domain.com',
    'kinds': ['email', 'password', 'otp'],
    'auto_use': false,
    'use_count': 0,
    'last_used_at': null,
    'created_at': ago(const Duration(days: 2)),
    'updated_at': ago(const Duration(days: 2)),
  },
];

Map<String, dynamic> groupMessage(
  int seq,
  String kind,
  String name,
  String content, {
  String? bot,
  String? thread,
}) => {
  'id': 'gm$seq',
  'seq': seq,
  'group_id': 'g1',
  'author_kind': kind,
  'author_bot_id': bot,
  'author_name': name,
  'content': content,
  'payload': <String, dynamic>{},
  'thread_root': thread,
  'run_id': null,
  'created_at': ago(const Duration(minutes: 3)),
  'reactions': <String>[],
};

final groupTranscript = [
  groupMessage(
    1,
    'person',
    'You',
    '@Researcher find three reviews, then @Price Tracker price them',
  ),
  groupMessage(
    2,
    'bot',
    'Researcher',
    'Found three: **The Road**, **Notes** and **Neither Here**.',
    bot: 'b2',
  ),
  groupMessage(
    3,
    'bot',
    'Price Tracker',
    'Cheapest is The Road at £23.21 — see $longUrl',
    bot: 'b1',
  ),
  groupMessage(4, 'system', '', 'Researcher joined'),
];

final groups = [
  {
    'id': 'g1',
    'name': 'Book buying',
    'lead_bot_id': 'b1',
    'members': [
      {'id': 'b1', 'name': 'Price Tracker', 'label': 'Shopping', 'working': false},
      {'id': 'b2', 'name': 'Researcher', 'label': 'Web research', 'working': true},
    ],
    'unread': true,
    'created_at': ago(const Duration(days: 1)),
    'updated_at': ago(const Duration(minutes: 3)),
    'last_message': groupTranscript[2],
  },
  {
    'id': 'g2',
    'name': 'The quarterly competitive intelligence and market research working group',
    'lead_bot_id': null,
    'members': [
      {'id': 'b3', 'name': longName, 'label': '', 'working': false},
      {'id': 'b1', 'name': 'Price Tracker', 'label': 'Shopping', 'working': false},
      {'id': 'b2', 'name': 'Researcher', 'label': 'Web research', 'working': false},
    ],
    'unread': false,
    'created_at': ago(const Duration(days: 5)),
    'updated_at': ago(const Duration(days: 5)),
    'last_message': null,
  },
];

/// A project of the first two bots, `p1`.
final projectJson = <String, dynamic>{
  'id': 'p1',
  'name': 'Launch',
  'description': '',
  'instructions': '',
  'pinned': false,
  'bots': [
    for (final b in bots.take(2))
      {
        'id': b['id'],
        'name': b['name'],
        'label': '',
        'parent_bot_id': null,
        'team_id': b['id'],
        'appearance': <String, dynamic>{},
        'unread': false,
        'needs_attention': false,
        'working': false,
        'role': b['id'] == 'b1' ? 'lead' : 'member',
      },
  ],
  'groups': <String>[],
  'permissions': {
    'lead': ['assign_tasks', 'create_tasks', 'hire_agents'],
    'member': ['create_tasks'],
    'reviewer': ['create_tasks', 'review_tasks'],
  },
  'permission_names': {
    'assign_tasks': 'give a task to any agent',
    'create_tasks': 'add tasks to the board',
    'hire_agents': 'hire new agents into the project',
    'review_tasks': 'pass a task in review',
  },
  'roles': {'lead': 'runs the project', 'member': 'does the work', 'reviewer': 'signs it off'},
  'tasks_open': 2,
  'created_at': ago(const Duration(days: 1)),
  'updated_at': ago(const Duration(days: 1)),
  'last_active': ago(const Duration(days: 1)),
};

final projectTasks = [
  {
    'id': 't1',
    'number': 1,
    'title': 'Draft the launch post',
    'detail': 'Under 300 words',
    'status': 'review',
    'owner_bot_id': 'b2',
    'owner_name': 'Researcher',
    'created_by': 'Price Tracker',
    'notes': 'Researcher: Draft in /post.md',
    'due_at': null,
    'created_at': ago(const Duration(hours: 3)),
    'updated_at': ago(const Duration(hours: 1)),
    'done_at': null,
  },
  {
    'id': 't2',
    'number': 2,
    'title': 'Pick the images',
    'detail': '',
    'status': 'blocked',
    'owner_bot_id': null,
    'owner_name': null,
    'created_by': 'you',
    'notes': '',
    'due_at': null,
    'created_at': ago(const Duration(hours: 2)),
    'updated_at': ago(const Duration(hours: 2)),
    'done_at': null,
  },
];

/// This week on the calendar: a stand-up every weekday at 10:00 (in the test's own
/// time zone), with an agent attending.
Map<String, dynamic> calendarPage() {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day, 10);
  final event = {
    'id': 'e1',
    'project_id': null,
    'title': 'Stand-up',
    'start': today.toUtc().toIso8601String(),
    'end': today.add(const Duration(minutes: 15)).toUtc().toIso8601String(),
    'timezone': 'UTC',
    'all_day': false,
    'repeat': 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR',
    'repeat_text': 'every weekday',
    'skipped': <String>[],
    'location': 'Room 2',
    'notes': 'Numbers first.',
    'attendees': [
      {'kind': 'agent', 'name': 'Price Tracker', 'id': 'b1', 'email': ''},
    ],
    'reminders': [10],
    'color': '',
    'created_by': 'Price Tracker',
    'updated_by': 'Price Tracker',
    'updated_at': ago(const Duration(hours: 1)),
  };
  return {
    'space': {'project_id': null, 'label': 'main'},
    'events': {'e1': event},
    'occurrences': [
      {'event_id': 'e1', 'start': event['start'], 'end': event['end']},
    ],
  };
}

final connectors = [
  {
    'id': 'c1',
    'name': 'gmail',
    'title': 'Gmail',
    'url': 'native://gmail',
    'status': 'ok',
    'last_error': '',
    'enabled': true,
    'has_token': true,
    'catalog_key': 'gmail',
    'built_in': true,
    'connect': 'oauth',
    'icon': {'mark': 'M0 0h24v24H0z', 'color': '#EA4335', 'letter': 'G'},
    'tools': [
      {'name': 'search_mail', 'description': 'Find messages.', 'read_only': true},
      {'name': 'send_mail', 'description': 'Send an email.', 'read_only': false},
    ],
  },
];

final marketConnectors = [
  {
    'key': 'mail',
    'title': 'Mail (any mailbox)',
    'category': 'Communication',
    'blurb': 'Read, search and send email over IMAP and SMTP.',
    'connect': 'login',
    'built_in': true,
    'key_help': '',
    'needs_token': false,
    'fields': [
      {
        'key': 'email',
        'label': 'Email address',
        'secret': false,
        'optional': false,
        'placeholder': '',
        'help': '',
      },
      {
        'key': 'password',
        'label': 'App password',
        'secret': true,
        'optional': false,
        'placeholder': '',
        'help': 'An app password.',
      },
      {
        'key': 'imap_host',
        'label': 'IMAP server',
        'secret': false,
        'optional': true,
        'placeholder': '',
        'help': '',
      },
    ],
    'ready': true,
    'setup': '',
    'installed': false,
  },
  {
    'key': 'outlook-mail',
    'title': 'Outlook Mail',
    'category': 'Microsoft 365',
    'blurb': 'Search, read and send Outlook mail.',
    'connect': 'oauth',
    'built_in': true,
    'key_help': '',
    'needs_token': false,
    'fields': <Object>[],
    'ready': false,
    'setup': 'Signing in to Outlook Mail isn’t turned on for this server yet. Ask your admin.',
    'icon': {'mark': null, 'color': '#0078D4', 'letter': 'O'},
    'installed': false,
  },
  {
    'key': 'gmail',
    'title': 'Gmail',
    'category': 'Google Workspace',
    'blurb': 'Search, read, draft and send Gmail.',
    'connect': 'oauth',
    'built_in': true,
    'key_help': '',
    'needs_token': false,
    'fields': <Object>[],
    'ready': true,
    'setup': '',
    'installed': true,
  },
];

class FakeServer {
  FakeServer({
    this.failMessages = false,
    this.noBots = false,
    this.down = false,
    this.noGallery = false,
    this.reviewer = false,
    this.echo = false,
  });

  /// A message sent to a bot comes back on the next poll, as the server's does.
  final bool echo;
  final _echoed = <String, List<Map<String, dynamic>>>{};

  /// An older server, from before the template gallery moved to it.
  final bool noGallery;

  /// The person is an owner or admin: they see a template waiting for approval, and
  /// may approve, hide and remove gallery templates.
  final bool reviewer;

  /// A new server: nobody has made a bot yet.
  final bool noBots;

  /// Every request fails, as when the server is unreachable.
  final bool down;

  /// Every message poll fails, as when the server goes away mid-conversation.
  bool failMessages;
  final writes = <(String, String, Object?)>[];

  /// Every address asked for, query included.
  final requests = <Uri>[];

  late final client = MockClient((request) async {
    final path = request.url.path.replaceFirst('/rt/v1', '');
    requests.add(request.url);
    if (request.method != 'GET') {
      writes.add((request.method, path, request.body.isEmpty ? null : jsonDecode(request.body)));
      if (echo && request.method == 'POST') {
        final to = RegExp(r'^/bots/(\w+)/messages$').firstMatch(path)?[1];
        if (to != null) {
          final sent = (_echoed[to] ??= []);
          final text = (jsonDecode(request.body) as Map)['text'] as String;
          sent.add({...message(1000 + sent.length, 'user', text), 'bot_id': to});
        }
      }
    }
    if (down) return http.Response('{"detail":"runtime API unreachable"}', 502);
    final all = noBots ? <Map<String, dynamic>>[] : [...bots, awkwardBot];
    final bot = RegExp(r'^/bots/(\w+)$').firstMatch(path);
    final messages = RegExp(r'^/bots/(\w+)/messages$').firstMatch(path);
    final groupMessages = RegExp(r'^/groups/(\w+)/messages$').firstMatch(path);
    final file = RegExp(r'^/bots/\w+/files/(\w+)$').firstMatch(path);
    final get = request.method == 'GET';
    Object body;
    final kit = RegExp(r'^/templates/catalogue/([\w-]+)$').firstMatch(path);
    if (noGallery && path.startsWith('/templates/catalogue')) {
      return http.Response('{"detail":"Not Found"}', 404);
    }
    final review = RegExp(r'^/templates/catalogue/([\w-]+)/review$').firstMatch(path);
    if (path == '/templates/catalogue') {
      body = {
        'categories': <Object>[],
        'templates': [...galleryCards, if (reviewer) pendingCard],
        'can_review': reviewer,
      };
    } else if (review != null) {
      final status = (jsonDecode(request.body) as Map)['status'];
      body = {...pendingCard, 'status': status};
    } else if (RegExp(r'^/bots/\w+/publish$').hasMatch(path)) {
      body = {...galleryCards.first, 'key': 'mine', 'status': reviewer ? 'published' : 'pending'};
    } else if (RegExp(r'^/bots/\w+/conversations$').hasMatch(path) && get) {
      // Two chats with the person, and what other agents said to the bot.
      body = {
        'current': 'c2',
        'conversations': [
          {
            'id': 'c2',
            'kind': 'chat',
            'title': 'Compare book prices',
            'messages': 4,
            'last': 'Cheapest is The Road',
            'current': true,
            'updated_at': ago(const Duration(minutes: 3)),
          },
          {
            'id': 'c1',
            'kind': 'chat',
            'title': 'Plan the trip',
            'messages': 2,
            'last': 'Booked.',
            'current': false,
            'updated_at': ago(const Duration(days: 2)),
          },
        ],
        'peers': [
          {
            'id': 'cp',
            'kind': 'peer',
            'title': 'With Chief',
            'peer_name': 'Chief',
            'messages': 2,
            'last': '',
            'current': false,
            'updated_at': ago(const Duration(hours: 1)),
          },
        ],
        'inner': {
          'id': 'ci',
          'kind': 'inner',
          'title': 'Agents',
          'messages': 3,
          'last': '',
          'current': false,
          'updated_at': ago(const Duration(hours: 1)),
        },
      };
    } else if (RegExp(r'^/bots/\w+/conversations(/\w+/open)?$').hasMatch(path)) {
      body = {'current': true};
    } else if (kit != null) {
      body = galleryKit(kit[1]!);
    } else if (path == '/main' && get) {
      // The person's main bot: one with no conversation yet.
      body = {...bots[1], 'id': 'main', 'name': 'Orgbots', 'kind': 'main', 'last_message': null};
    } else if (path == '/projects/p1/knowledge' && get) {
      body = {
        'facts': [
          {
            'id': 'k1',
            'about': 'Hill Country Hotel',
            'aspect': 'first delivery',
            'content': 'Earliest first delivery Thu 24 Dec',
            'author': 'Omar',
            'current': true,
            'created_at': DateTime.now().toUtc().toIso8601String(),
          },
        ],
      };
    } else if (path == '/projects/p1/tasks' && get) {
      body = {'tasks': projectTasks};
    } else if (path == '/projects/p1/tasks' || path.startsWith('/projects/p1/tasks/')) {
      body = {...projectTasks.first, 'status': 'done'};
    } else if (path == '/projects/p1/files' && get) {
      body = {'teams': <Object>[]};
    } else if (path == '/projects/p1') {
      body = projectJson;
    } else if (path == '/projects' && get) {
      body = {'projects': <Object>[]};
    } else if (path == '/models' && get) {
      body = {'models': models, 'can_manage': true};
    } else if (path == '/models/manage' && get) {
      body = {'models': models};
    } else if (path == '/templates/import' || (path == '/bots' && !get)) {
      // A new bot: the fake hands back one it already has.
      body = bots.first;
    } else if (path == '/bots' && request.url.queryParameters['level'] == 'main') {
      // The main agents: the person's first, as `/main` makes it.
      body = {
        'organization_id': 'o',
        'bots': [
          {...bots[1], 'id': 'main', 'name': 'Orgbots', 'kind': 'main', 'last_message': null},
        ],
      };
    } else if (path == '/bots') {
      body = {'organization_id': 'o', 'bots': all};
    } else if (path == '/bots/search') {
      final q = (request.url.queryParameters['q'] ?? '').toLowerCase();
      body = {
        'bots': all.where((b) => (b['name'] as String).toLowerCase().contains(q)).toList(),
        'messages': [
          for (final m in transcript)
            if ((m['content'] as String).toLowerCase().contains(q))
              {...m, 'bot_name': 'Price Tracker'},
        ],
      };
    } else if (path.endsWith('/memories') && get) {
      body = {'memories': memories};
    } else if (path.endsWith('/rules') && get) {
      body = {'rules': rules};
    } else if (path.endsWith('/brief/revisions') && get) {
      body = {'revisions': revisions};
    } else if (path.endsWith('/files') && get) {
      body = request.url.queryParameters['q'] == null
          ? teamFiles
          : {
              ...teamFiles,
              'matches': [(teamFiles['files']! as List).first],
            };
    } else if (file != null && get) {
      final all = [...teamFiles['files']! as List, ...teamFiles['trash']! as List];
      body = {
        ...(all.firstWhere((f) => f['id'] == file[1]) as Map<String, dynamic>),
        'content': '# Weekly prices\n\n- The Road: **£23.21**\n- Notes: £18.00',
      };
    } else if (path.endsWith('/routines') && get) {
      body = {'routines': routines};
    } else if (path.endsWith('/runs') && get) {
      body = {
        'runs': [(routines.first['last_run'])],
      };
    } else if (path == '/skills' && get) {
      body = {'skills': skills};
    } else if (path == '/marketplace' && get) {
      body = {'skills': marketplace};
    } else if (path == '/vault' && get) {
      body = {'entries': vault};
    } else if (path == '/calendar/events' && get) {
      body = calendarPage();
    } else if (path.startsWith('/calendar/events')) {
      body = (calendarPage()['events'] as Map).values.first as Object;
    } else if (path == '/connectors' && get) {
      body = {'connectors': connectors};
    } else if (path == '/marketplace/connectors' && get) {
      body = {'connectors': marketConnectors};
    } else if (path.startsWith('/marketplace/connectors/') || path.startsWith('/connectors')) {
      body = connectors.first;
    } else if (path == '/groups' && get) {
      body = {'groups': noBots ? <Object>[] : groups};
    } else if (groupMessages != null && get) {
      final after = int.parse(request.url.queryParameters['after'] ?? '0');
      body = {
        'messages': groupMessages[1] == 'g1'
            ? groupTranscript.where((m) => (m['seq'] as int) > after).toList()
            : <Object>[],
        'working': groupMessages[1] == 'g1' ? ['b2'] : <String>[],
      };
    } else if (path == '/groups' || RegExp(r'^/groups/\w+$').hasMatch(path)) {
      body = groups.first;
    } else if (path.endsWith('/routines') || RegExp(r'/routines/\w+$').hasMatch(path)) {
      body = routines.first;
    } else if (path == '/skills' ||
        RegExp(r'^/skills/\w+$').hasMatch(path) ||
        path.startsWith('/marketplace/')) {
      body = skills.first;
    } else if (path.endsWith('/duplicate') || path.contains('/brief/revisions/')) {
      body = bots.first;
    } else if (path.endsWith('/files') || file != null) {
      body = {'file': (teamFiles['files']! as List).first, 'op': 'write'};
    } else if (path.endsWith('/reactions')) {
      body = {
        'message_id': 'm',
        'reactions': ['👍'],
      };
    } else if (bot != null && get) {
      body = all.firstWhere((b) => b['id'] == bot[1]);
    } else if (messages != null && request.method == 'GET') {
      if (failMessages) return http.Response('{"detail":"upstream unavailable"}', 502);
      final id = messages[1];
      final after = int.parse(request.url.queryParameters['after'] ?? '0');
      final list = switch (id) {
        'b1' => transcript,
        'b3' => awkwardTranscript,
        'b9' => peerTranscript,
        _ => <Map<String, dynamic>>[],
      };
      body = {
        'messages': [...list, ...?_echoed[id]].where((m) => (m['seq'] as int) > after).toList(),
        'pending': ['p1', 'p3'],
        'credential_requests': ['c1', 'c3'],
        'working': id == 'b3',
        'run_status': null,
      };
    } else {
      body = {'ok': true, 'admitted': true, 'run_id': 'r', 'refusal_reason': null};
    }
    return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
  });
}

/// A phone-width screen tall enough to lay out a whole test conversation at once.
Future<(Session, FakeServer)> pump(WidgetTester tester, Widget screen, {FakeServer? server}) =>
    pumpAt(tester, screen, size: const Size(390, 3000), server: server);

/// [screen] at a logical [size], [textScale] and [palette], against a fake server.
Future<(Session, FakeServer)> pumpAt(
  WidgetTester tester,
  Widget screen, {
  Size size = const Size(390, 844),
  double textScale = 1,
  Palette palette = Palette.dark,
  FakeServer? server,
}) async {
  BotSnapshots.instance.enabled = false;
  WebViews.enabled = false;
  server ??= FakeServer();
  final session = Session(api: Api(client: server.client))
    ..api.server = 'https://bots.example.com'
    ..status = Status.ready;
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SessionScope(
      session: session,
      child: MaterialApp(
        theme: themeFor(palette),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: screen,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  return (session, server);
}

/// The real Roboto, from the Flutter SDK, so text in tests measures as it does on a
/// phone (the default test font draws every character as a full square).
Future<void> loadRealFonts() async {
  // `flutter test` sets FLUTTER_ROOT; Roboto ships with every SDK.
  final dir = Directory(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts',
  );
  final roboto = FontLoader('Roboto');
  for (final weight in ['Regular', 'Medium', 'Bold']) {
    final file = File('${dir.path}/Roboto-$weight.ttf');
    if (!file.existsSync()) {
      throw StateError('Roboto not found at ${file.path}; run the tests with `flutter test`');
    }
    roboto.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await roboto.load();
}

/// Half a second of frames: enough for a screen's first fetches to land and render.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The organisation's model catalog, as `/models` returns it.
final models = [
  {
    'id': 'm1',
    'name': 'Pro 4',
    'description': 'For complex work and everyday tasks',
    'provider': 'deepseek',
    'model': 'deepseek-v4-pro',
    'efforts': ['low', 'medium', 'high', 'max'],
    'default_effort': 'high',
    'is_default': true,
    'enabled': true,
  },
  {
    'id': 'm2',
    'name': 'Flash 4',
    'description': 'Fastest for quick answers',
    'provider': 'deepseek',
    'model': 'deepseek-v4-flash',
    'efforts': ['low', 'high'],
    'default_effort': 'low',
    'is_default': false,
    'enabled': true,
  },
];
