import 'package:flutter/material.dart';

import 'api.dart';
import 'widgets/icons.dart';

/// One action, the way a person would say it. Mirrors `ui/features/bots/lib/text.tsx`.
String describeAction(Json action) {
  String s(String k) => action[k] is String ? action[k] as String : '';
  final label = s('element_label');
  final target = label.isNotEmpty
      ? '“$label”'
      : action['element'] != null
      ? '[${action['element']}]'
      : '';
  switch (s('type')) {
    case 'navigate':
      return 'Open ${s('url')}';
    case 'click':
      return 'Click $target';
    case 'type':
      final text = action['secret'] == true ? '••••••' : '“${s('text')}”';
      return 'Type $text into $target${action['submit'] == true ? ' and press Enter' : ''}';
    case 'press':
      return 'Press ${s('key')}';
    case 'select':
      return 'Choose “${s('option')}” in $target';
    case 'scroll':
      return 'Scroll ${s('direction').isEmpty ? 'down' : s('direction')}';
    case 'hover':
      return 'Hover over $target';
    case 'back':
      return 'Go back';
    case 'forward':
      return 'Go forward';
    case 'reload':
      return 'Reload the page';
    case 'wait':
      return 'Wait ${action['seconds'] ?? 1}s';
    case 'upload':
      return 'Upload a file';
    case 'copy':
      return s('text').isNotEmpty
          ? 'Copy “${s('text')}”'
          : s('find').isNotEmpty
          ? 'Copy the text around “${s('find')}”'
          : action['element'] != null
          ? 'Copy $target'
          : 'Copy the selection';
    case 'paste':
      return 'Paste into $target';
    case 'download':
      return action['element'] != null ? 'Download $target' : 'Download ${s('url')}';
    case 'point':
    case 'desktop_click':
      return 'Click “${s('aim')}” on the screen'
          '${s('text').isNotEmpty ? ', type “${s('text')}”' : ''}'
          '${s('key').isNotEmpty ? ', press ${s('key')}' : ''}';
    case 'attach':
      return 'Attach files';
    case 'remember':
      return s('bot').isNotEmpty ? 'Teach ${s('bot')}' : 'Save to memory';
    case 'forget':
      return 'Forget a memory';
    case 'recall':
      return 'Recall “${s('text')}”';
    case 'update_brief':
      return s('bot').isNotEmpty ? 'Update ${s('bot')}’s brief' : 'Update own brief';
    case 'create_bot':
      return 'Create helper “${s('bot')}”';
    case 'ask_bot':
      return 'Ask ${s('bot').isEmpty ? 'helper' : s('bot')}: ${s('text')}';
    case 'bot_answer':
      return '${s('bot').isEmpty ? 'Helper' : s('bot')} answered';
    case 'observe':
      return 'Look at the page';
    case 'plan':
      return 'Plan';
    case 'request':
      return 'Your request, as I read it';
    case 'look':
      return 'Look at the screen: “${s('text')}”';
    case 'sign_in':
      return 'Sign in to ${s('host').isEmpty ? 'the site' : s('host')}';
    case 'list_files':
      return s('text').isNotEmpty
          ? 'Search team files for “${s('text')}”'
          : 'Look in the team files';
    case 'read_file':
      return 'Read ${s('path')}';
    case 'write_file':
      return 'Write ${s('path')}';
    case 'append_file':
      return 'Add to ${s('path')}';
    case 'edit_file':
      return 'Edit ${s('path')}';
    case 'move_file':
      return 'Move ${s('path')} to ${s('to')}';
    case 'copy_file':
      return 'Copy ${s('path')} to ${s('to')}';
    case 'delete_file':
      return 'Delete ${s('path')}';
    case 'use_connector':
      return 'Use ${s('text').isEmpty ? 'a connected app' : s('text')}';
    case 'review':
      final v = s('verdict');
      return 'Auto Review: ${v == 'allow'
          ? 'allowed'
          : v == 'deny'
          ? 'refused'
          : 'asked you'} — ${s('text')}';
    case 'run_command':
      return 'Run a command: ${s('text')}';
    case 'save_skill':
      return 'Save skill /${s('name')}';
    case 'use_skill':
      return 'Use skill /${s('name')}';
    case 'save_routine':
      return 'Save routine “${s('name')}”';
    case 'delete_routine':
      return 'Delete routine “${s('name')}”';
    case 'check_back':
      final n = action['in_minutes'] is num ? (action['in_minutes'] as num).round() : 0;
      if (n < 90) return 'Check back in $n minute${n == 1 ? '' : 's'}';
      final h = (n / 60).round();
      return 'Check back in $h hour${h == 1 ? '' : 's'}';
    case 'cancel_check':
      return 'Stop checking back';
    case 'create_project':
      return 'Create project “${s('project')}”';
    case 'update_project':
      return 'Update project “${s('project')}”';
    case 'add_to_project':
      return 'Move ${s('bot')} into “${s('project')}”';
    case 'delete_project':
      return 'Delete project “${s('project')}”';
    case 'delete_bot':
      return 'Delete agent ${s('bot')}';
    case 'assign_role':
      return 'Make ${s('bot')} the ${s('role').isEmpty ? 'project' : s('role')}';
    case 'create_task':
      return 'Add task “${s('title')}”';
    case 'update_task':
      return 'Update task #${action['number'] ?? ''}'
          '${s('status').isNotEmpty ? ' → ${s('status')}' : ''}';
    case 'calculate':
      return 'Calculate ${s('text')}';
    case 'list_sheets':
      return 'Look at the sheets';
    case 'read_sheet':
      return 'Read sheet “${s('sheet')}”';
    case 'write_sheet':
      return '${action['created'] == true ? 'Make' : 'Write to'} sheet “${s('sheet')}”';
    case 'list_events':
      return 'Look at the calendar';
    case 'create_event':
      return 'Add event “${s('title')}”${s('when').isNotEmpty ? ' · ${s('when')}' : ''}';
    case 'update_event':
      return 'Change event “${s('title')}”';
    case 'cancel_event':
      return 'Cancel ${s('occurrence').isNotEmpty ? 'one' : 'event'} “${s('title')}”';
    default:
      return s('type');
  }
}

const actionIcons = <String, IconData>{
  'navigate': Ic.public,
  'click': Ic.adsClick,
  'type': Ic.keyboardOutlined,
  'press': Ic.keyboardReturn,
  'select': Ic.unfoldMore,
  'scroll': Ic.swapVert,
  'hover': Ic.nearMeOutlined,
  'back': Ic.arrowBack,
  'forward': Ic.arrowForward,
  'reload': Ic.refresh,
  'wait': Ic.pauseCircleOutline,
  'upload': Ic.uploadOutlined,
  'copy': Ic.contentCopy,
  'paste': Ic.contentPaste,
  'download': Ic.downloadOutlined,
  'point': Ic.adsClick,
  'desktop_click': Ic.adsClick,
  'attach': Ic.attachFile,
  'remember': Ic.bookmarkAddOutlined,
  'forget': Ic.bookmarkRemoveOutlined,
  'recall': Ic.menuBookOutlined,
  'update_brief': Ic.assignmentOutlined,
  'create_bot': Ic.personAddAlt,
  'ask_bot': Ic.forumOutlined,
  'bot_answer': Ic.chatBubbleOutline,
  'observe': Ic.centerFocusWeak,
  'plan': Ic.formatListBulleted,
  'request': Ic.assignmentTurnedInOutlined,
  'look': Ic.visibilityOutlined,
  'sign_in': Ic.keyOutlined,
  'list_files': Ic.folderOpenOutlined,
  'read_file': Ic.descriptionOutlined,
  'write_file': Ic.noteAddOutlined,
  'append_file': Ic.postAdd,
  'edit_file': Ic.editNote,
  'move_file': Ic.driveFileMoveOutline,
  'copy_file': Ic.fileCopyOutlined,
  'delete_file': Ic.deleteOutline,
  'review': Ic.verifiedUserOutlined,
  'use_connector': Ic.apps,
  'run_command': Ic.terminal,
  'save_skill': Ic.layers,
  'use_skill': Ic.layers,
  'save_routine': Ic.schedule,
  'delete_routine': Ic.schedule,
  'check_back': Ic.update,
  'cancel_check': Ic.alarmOff,
  'create_project': Ic.projects,
  'update_project': Ic.projects,
  'add_to_project': Ic.driveFileMoveOutline,
  'delete_project': Ic.deleteOutline,
  'delete_bot': Ic.deleteOutline,
  'assign_role': Ic.badgeOutlined,
  'create_task': Ic.assignmentOutlined,
  'update_task': Ic.assignmentTurnedInOutlined,
  'calculate': Ic.calculator,
  'list_sheets': Ic.sheets,
  'read_sheet': Ic.sheets,
  'write_sheet': Ic.sheets,
  'list_events': Ic.calendar,
  'create_event': Ic.calendar,
  'update_event': Ic.calendar,
  'cancel_event': Ic.calendar,
};

/// A step with no icon of its own: plain work, not a flourish.
const IconData stepIcon = Ic.activity;

String timeAgo(DateTime when) {
  final seconds = DateTime.now().difference(when).inSeconds;
  if (seconds < 45) return 'now';
  if (seconds < 3600) return '${(seconds / 60).round()}m';
  if (seconds < 86400) return '${(seconds / 3600).round()}h';
  return '${(seconds / 86400).round()}d';
}

/// A one-line preview of a message for the bots list.
String preview(String content) =>
    content.replaceAll(RegExp(r'\*\*|`'), '').replaceAll(RegExp(r'\s+'), ' ').trim();

/// Starters on an empty conversation, in the spirit of the web app's `/` prompts.
const starters = [
  ('Research a topic', 'Research the following and report the 5 most useful sources, with links: '),
  ('Compare options', 'Compare these options and recommend one, with the trade-offs: '),
  ('Summarize a page', 'Open this page and summarize the key points in a short list: '),
  ('Progress report', 'Where are you up to? Give me a short progress report.'),
];

/// Starters for the main bot, which answers from every project and bot.
const mainStarters = [
  ('What needs me?', 'Which of my agents are waiting on me, and for what?'),
  ('Catch me up', 'Catch me up: what has every project done since yesterday?'),
  ('Find a file', 'Find the file where '),
  ('Plan my day', 'Look across my projects and plan what I should do today.'),
];

/// Starting points for a new bot — the web app's templates.
final botTemplates =
    <
      ({
        String name,
        String label,
        String blurb,
        String avatar,
        String preset,
        String description,
        Json brief,
      })
    >[
      (
        name: 'Researcher',
        label: 'Web research',
        blurb: 'Find and compare information, with sources',
        avatar: '🔎',
        preset: 'Orbit',
        description: 'Finds, reads and compares sources on the web, and reports back with links.',
        brief: {
          'mission': 'Answer my research questions with well-sourced, current information.',
          'duties': [
            'Find and read primary sources',
            'Compare options with their trade-offs',
            'Report back with links for every claim',
          ],
          'boundaries': <String>[],
          'style': 'Short, table-like lists. Lead with the answer.',
          'escalation': 'Ask me when sources disagree on something that matters.',
          'notes': '',
        },
      ),
      (
        name: 'Shopper',
        label: 'Price hunter',
        blurb: 'Compare products and prices across stores',
        avatar: '🛒',
        preset: 'Cubey',
        description: 'Searches stores for products, compares prices and availability.',
        brief: {
          'mission': 'Find the best price for what I want to buy.',
          'duties': [
            'Search several stores',
            'Check availability and delivery',
            'Report the store, price and link',
          ],
          'boundaries': ['Never place an order or enter payment details without asking me first'],
          'style': '',
          'escalation': '',
          'notes': '',
        },
      ),
      (
        name: 'Inbox assistant',
        label: 'Email & messages',
        blurb: 'Triage and draft replies in web mail',
        avatar: '✉️',
        preset: 'Beacon',
        description: 'Reads and drafts messages in web mail once you have signed in for it.',
        brief: {
          'mission': 'Keep my inbox under control.',
          'duties': ['Triage new mail by urgency', 'Draft replies to what needs one'],
          'boundaries': ['Never send anything without my approval'],
          'style': 'Drafts are short and in my voice.',
          'escalation': '',
          'notes': '',
        },
      ),
      (
        name: 'Social manager',
        label: 'Social media',
        blurb: 'Watch mentions and draft posts',
        avatar: '📣',
        preset: 'Telly',
        description: 'Monitors mentions and drafts posts for your social accounts.',
        brief: {
          'mission': 'Look after my social media presence.',
          'duties': ['Watch mentions and replies', 'Draft posts for my approval'],
          'boundaries': ['Never post publicly without asking me first'],
          'style': '',
          'escalation': '',
          'notes': '',
        },
      ),
      (
        name: 'Assistant',
        label: '',
        blurb: 'A blank agent you shape yourself',
        avatar: '🤖',
        preset: 'Sprout',
        description: '',
        brief: {
          'mission': '',
          'duties': <String>[],
          'boundaries': <String>[],
          'style': '',
          'escalation': '',
          'notes': '',
        },
      ),
    ];

/// `https://www.example.com/a/b?x=1#y` → `example.com/a/b…`: an address the way a person
/// reads it, without the query string that makes sign-in links run to a screenful.
String shortUrl(String url, {int max = 60}) {
  final u = Uri.tryParse(url);
  if (u == null || u.host.isEmpty) {
    return url.length > max ? '${url.substring(0, max - 1)}…' : url;
  }
  final host = u.host.replaceFirst(RegExp(r'^www\.'), '');
  final path = u.path == '/' ? '' : u.path.replaceFirst(RegExp(r'/$'), '');
  final more = u.hasQuery || u.hasFragment ? '…' : '';
  final whole = '$host$path';
  if (whole.length + more.length <= max) return '$whole$more';
  final last = u.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
  return '$host/…/${last.length > 30 ? '${last.substring(0, 29)}…' : last}$more';
}
