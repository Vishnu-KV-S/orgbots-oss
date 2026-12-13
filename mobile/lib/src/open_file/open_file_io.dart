import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';

/// False when it couldn't be downloaded, or nothing on the device could open it.
Future<bool> openRemoteFile(Uri url, Map<String, String> headers, String name) async {
  try {
    final response = await http.get(url, headers: headers);
    if (response.statusCode >= 400) return false;
    // A folder per download, so two files with the same name never overwrite.
    final dir = await Directory(
      '${(await getTemporaryDirectory()).path}/files/${DateTime.now().microsecondsSinceEpoch}',
    ).create(recursive: true);
    final safe = name.replaceAll(RegExp(r'[/\\]'), '_');
    final file = await File('${dir.path}/$safe').writeAsBytes(response.bodyBytes, flush: true);
    // Through the platform's own file sharing (a FileProvider on Android, a document
    // preview on iOS): another app can't read a plain file:// path from ours.
    return (await OpenFilex.open(file.path)).type == ResultType.done;
  } catch (_) {
    return false;
  }
}
