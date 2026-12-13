/// Open a file from the team's drive in the phone's own viewer (a PDF, a document).
/// The raw bytes need the session, so the app downloads them first; the web build
/// opens the address, which the browser fetches with its own cookie.
library;

export 'open_file/open_file_io.dart' if (dart.library.js_interop) 'open_file/open_file_web.dart';
