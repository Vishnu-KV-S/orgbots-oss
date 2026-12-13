import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orgbots/src/widgets/icons.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/screens/file_view.dart';
import 'package:orgbots/src/screens/files.dart';
import 'package:orgbots/src/widgets/composer.dart';
import 'package:orgbots/src/widgets/pick_files.dart';

import 'layout_test.dart' show checkLayouts;
import 'support.dart';

/// Refuses every save, as the server does when a bot saved the file first.
class _ChangedMeanwhile extends FakeServer {
  late final _refusing = MockClient((request) async {
    if (request.method == 'PATCH') {
      writes.add((request.method, request.url.path, null));
      return http.Response('{"detail":"the file changed since version 3"}', 409);
    }
    return super.client.get(request.url, headers: request.headers);
  });

  @override
  MockClient get client => _refusing;
}

/// Takes uploads (raw bytes, which [FakeServer] would read as JSON) and serves a PDF,
/// `tf9`; everything else as [FakeServer] answers it.
class _Uploads extends FakeServer {
  final uploads = <Uri>[];

  late final _client = MockClient((request) async {
    if (request.url.path.endsWith('/upload-raw')) {
      uploads.add(request.url);
      final name = request.url.queryParameters['name']!;
      return http.Response(
        jsonEncode({
          'files': [
            {
              'id': 'up${uploads.length}',
              'name': name,
              'media_type': request.headers['content-type'],
            },
          ],
        }),
        201,
      );
    }
    if (request.url.path.endsWith('/files/tf9')) {
      return http.Response(
        jsonEncode({
          ...teamFile('tf9', '/reports/q3-board-pack.pdf', kind: 'PDF'),
          'media_type': 'application/pdf',
          'content': 'Board pack, third quarter.',
        }),
        200,
      );
    }
    final forward = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..body = request.body;
    return http.Response.fromStream(await super.client.send(forward));
  });

  @override
  MockClient get client => _client;
}

Picked _pdf() => (
  name: 'q3-board-pack.pdf',
  mediaType: mediaTypeFor('q3-board-pack.pdf'),
  bytes: Uint8List.fromList([37, 80, 68, 70]),
);

final _bot = Bot.fromJson(bots.first);
TeamFile _listed(String id) => TeamFile.fromJson(
  (teamFiles['files']! as List).cast<Map<String, dynamic>>().firstWhere((f) => f['id'] == id),
);

void main() {
  testWidgets('the drive lists files by folder, with who changed them', (tester) async {
    await pump(tester, FilesScreen(bot: _bot));
    await settle(tester);
    expect(find.text('weekly-prices.md'), findsOneWidget);
    expect(find.text('notes.md'), findsOneWidget);
    expect(find.text('reports'), findsOneWidget);
    expect(find.text('Top level'), findsOneWidget);
    expect(find.text('Price Tracker · 2h ago'), findsWidgets);
    expect(find.byIcon(Ic.lockOutline), findsOneWidget);

    // The trash is folded away until asked for.
    expect(find.text('draft.md'), findsNothing);
    await tester.tap(find.text('Recently deleted (1)'));
    await settle(tester);
    expect(find.text('draft.md'), findsOneWidget);
  });

  testWidgets('restoring from the trash posts a restore', (tester) async {
    final (_, server) = await pump(tester, FilesScreen(bot: _bot));
    await settle(tester);
    await tester.tap(find.text('Recently deleted (1)'));
    await settle(tester);
    await tester.tap(find.text('Restore'));
    await settle(tester);
    expect(server.writes.map((w) => w.$2), contains('/bots/b1/files/tf4/restore'));
  });

  testWidgets('search asks the server and shows the snippet', (tester) async {
    await pump(tester, FilesScreen(bot: _bot));
    await settle(tester);
    // The fake answers any `q` with its `matches`: only the first file.
    await tester.enterText(find.byType(TextField), 'prices');
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('1 found'), findsOneWidget);
    expect(find.text('weekly-prices.md'), findsOneWidget);
    expect(find.text('notes.md'), findsNothing);
  });

  testWidgets('opening a text file shows its contents', (tester) async {
    await pump(tester, FileScreen(bot: _bot, file: _listed('tf1')));
    await settle(tester);
    expect(find.text('/reports/weekly-prices.md'), findsOneWidget);
    expect(find.textContaining('Weekly prices', findRichText: true), findsWidgets);
    expect(find.textContaining('£23.21', findRichText: true), findsWidgets);
  });

  testWidgets('saving names the version that was opened', (tester) async {
    final (_, server) = await pump(tester, FileScreen(bot: _bot, file: _listed('tf1')));
    await settle(tester);
    await tester.tap(find.byTooltip('Edit'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '# New prices');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(
      server.writes,
      contains(
        predicate<(String, String, Object?)>(
          (w) =>
              w.$1 == 'PATCH' &&
              w.$2 == '/bots/b1/files/tf1' &&
              (w.$3 as Map)['content'] == '# New prices' &&
              (w.$3 as Map)['base_version'] == 3,
        ),
      ),
    );
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('a save over a newer change is refused and says so', (tester) async {
    await pumpAt(
      tester,
      FileScreen(bot: _bot, file: _listed('tf1')),
      size: const Size(390, 1600),
      server: _ChangedMeanwhile(),
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Edit'));
    await settle(tester);
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.textContaining('Someone changed this file'), findsOneWidget);
    await tester.tap(find.text('Reload'));
    await settle(tester);
    expect(find.byTooltip('Edit'), findsOneWidget);
  });

  testWidgets('deleting sends a DELETE after asking', (tester) async {
    final (_, server) = await pump(tester, FileScreen(bot: _bot, file: _listed('tf1')));
    await settle(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete weekly-prices.md?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await settle(tester);
    expect(
      server.writes.where((w) => w.$1 == 'DELETE').map((w) => w.$2),
      contains('/bots/b1/files/tf1'),
    );
  });

  testWidgets('locking patches the lock', (tester) async {
    final (_, server) = await pump(tester, FileScreen(bot: _bot, file: _listed('tf1')));
    await settle(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lock'));
    await settle(tester);
    expect(
      server.writes,
      contains(
        predicate<(String, String, Object?)>(
          (w) => w.$1 == 'PATCH' && (w.$3 as Map?)?['locked'] == true,
        ),
      ),
    );
  });

  testWidgets('any file uploads into the folder chosen for it', (tester) async {
    final server = _Uploads();
    final asked = <PickSource>[];
    await pumpAt(
      tester,
      FilesScreen(
        bot: _bot,
        pick: (source) async {
          asked.add(source);
          return [_pdf()];
        },
      ),
      server: server,
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Upload'));
    await tester.pumpAndSettle();
    expect(find.text('Today’s attachments'), findsOneWidget);
    await tester.tap(find.text('reports').last);
    await tester.pump();
    await tester.tap(find.widgetWithText(ListTile, 'Files'));
    await tester.pumpAndSettle();
    expect(asked, [PickSource.files]);
    expect(server.uploads.single.queryParameters, {
      'name': 'q3-board-pack.pdf',
      'folder': '/reports/',
    });
    expect(find.text('Uploaded q3-board-pack.pdf'), findsOneWidget);
  });

  testWidgets('by default an upload goes to today’s attachments', (tester) async {
    final server = _Uploads();
    await pumpAt(
      tester,
      FilesScreen(bot: _bot, pick: (_) async => [_pdf()]),
      server: server,
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Upload'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photo library'));
    await tester.pumpAndSettle();
    // No folder: the server picks /attachments/<today>, as for the web app.
    expect(server.uploads.single.queryParameters.containsKey('folder'), isFalse);
  });

  testWidgets('a file over the limit is refused before it is sent', (tester) async {
    final server = _Uploads();
    await pumpAt(
      tester,
      FilesScreen(bot: _bot, pick: (_) async => throw TooBig('film.mov')),
      server: server,
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Upload'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Files'));
    await tester.pumpAndSettle();
    expect(find.text('film.mov is over 200 MB'), findsOneWidget);
    expect(server.uploads, isEmpty);
  });

  testWidgets('the upload sheet fits a small phone at large text', (tester) async {
    await pumpAt(
      tester,
      FilesScreen(bot: _bot),
      size: const Size(320, 568),
      textScale: 2,
      server: _Uploads(),
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Upload'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.widgetWithText(ListTile, 'Files'), findsOneWidget);
  });

  testWidgets('a document can be opened in the phone’s own viewer', (tester) async {
    await pumpAt(
      tester,
      FileScreen(bot: _bot, file: _listed('tf1')),
      server: _Uploads(),
    );
    await settle(tester);
    // A text file is read here; only a document gets Open.
    expect(find.text('Open'), findsNothing);
  });

  testWidgets('a PDF shows its text and Open', (tester) async {
    await pumpAt(tester, _pdfScreen(), server: _Uploads());
    await settle(tester);
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Board pack, third quarter.', findRichText: true), findsWidgets);
  });

  testWidgets('the composer attaches any file, with a chip for its kind', (tester) async {
    final server = _Uploads();
    final text = TextEditingController();
    addTearDown(text.dispose);
    await pumpAt(
      tester,
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: Composer(
            controller: text,
            botId: 'b1',
            botName: 'Price Tracker',
            working: false,
            onSend: (_, _) async => true,
            onStop: () {},
            pick: (_) async => [_pdf()],
          ),
        ),
      ),
      server: server,
    );
    await tester.tap(find.byTooltip('Attach a photo or file'));
    await tester.pumpAndSettle();
    expect(find.text('Take a photo'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Files'));
    await tester.pumpAndSettle();
    expect(server.uploads.single.queryParameters, {'name': 'q3-board-pack.pdf'});
    expect(find.text('q3-board-pack.pdf'), findsOneWidget);
    expect(find.byIcon(Ic.pictureAsPdfOutlined), findsOneWidget);
  });

  test('media types come from the extension', () {
    expect(mediaTypeFor('Report.PDF'), 'application/pdf');
    expect(mediaTypeFor('sheet.xlsx'), contains('spreadsheetml'));
    expect(mediaTypeFor('clip.mov'), 'video/quicktime');
    expect(mediaTypeFor('README'), 'application/octet-stream');
    expect(iconForMediaType('text/csv'), Ic.tableChartOutlined);
  });

  final screens = <String, Widget Function()>{
    'files': () => FilesScreen(bot: _bot),
    'open file': () => FileScreen(bot: _bot, file: _listed('tf1')),
    'open locked file': () => FileScreen(bot: _bot, file: _listed('tf2')),
    'open PDF': _pdfScreen,
  };
  checkLayouts(screens, servers: {'open PDF': _Uploads.new});
}

Widget _pdfScreen() => FileScreen(
  bot: _bot,
  file: TeamFile.fromJson(teamFile('tf9', '/reports/q3-board-pack.pdf', kind: 'PDF')),
);
