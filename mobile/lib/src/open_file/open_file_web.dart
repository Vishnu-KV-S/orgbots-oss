import 'package:url_launcher/url_launcher.dart';

/// False when nothing on the device could open it.
Future<bool> openRemoteFile(Uri url, Map<String, String> headers, String name) =>
    launchUrl(url, webOnlyWindowName: '_blank');
