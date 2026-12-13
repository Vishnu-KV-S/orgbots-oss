import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../theme.dart';
import 'icons.dart';

/// The runtime's default largest file. An organization can set its own (Settings →
/// General); the runtime refuses a file over it with a message that says so.
const maxUploadBytes = 200 * 1024 * 1024;

/// A file picked on the phone, in memory and ready to upload.
typedef Picked = ({String name, String mediaType, Uint8List bytes});

/// Where a file comes from: the photo library, the camera, or anywhere on the phone
/// (Files on iOS, the document picker on Android).
enum PickSource { photos, camera, files }

/// Opens the picker for [source]. Empty when the person cancels. Tests pass their own.
typedef FilePick = Future<List<Picked>> Function(PickSource source);

class TooBig implements Exception {
  TooBig(this.name);
  final String name;

  @override
  String toString() => '$name is over ${maxUploadBytes ~/ (1024 * 1024)} MB';
}

const _types = {
  'pdf': 'application/pdf',
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'csv': 'text/csv',
  'txt': 'text/plain',
  'md': 'text/markdown',
  'json': 'application/json',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'heic': 'image/heic',
  'mp4': 'video/mp4',
  'mov': 'video/quicktime',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'zip': 'application/zip',
};

/// A media type from the name's extension; the runtime decides from the bytes anyway
/// whether it is text.
String mediaTypeFor(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return 'application/octet-stream';
  return _types[name.substring(dot + 1).toLowerCase()] ?? 'application/octet-stream';
}

/// The real pickers. Throws [TooBig] for a file over the limit, before reading it.
Future<List<Picked>> pickFiles(PickSource source, {int photoLimit = 10}) async {
  if (source == PickSource.files) {
    final picked = await FilePicker.pickFiles();
    final out = <Picked>[];
    for (final f in picked) {
      if ((await f.length() ?? 0) > maxUploadBytes) throw TooBig(f.name);
      out.add((name: f.name, mediaType: mediaTypeFor(f.name), bytes: await f.readAsBytes()));
    }
    return out;
  }
  final images = ImagePicker();
  final List<XFile> picked = source == PickSource.camera
      ? [?await images.pickImage(source: ImageSource.camera, imageQuality: 85)]
      : await images.pickMultiImage(imageQuality: 85, limit: photoLimit);
  final out = <Picked>[];
  for (final f in picked) {
    if (await f.length() > maxUploadBytes) throw TooBig(f.name);
    out.add((
      name: f.name,
      mediaType: f.mimeType ?? mediaTypeFor(f.name),
      bytes: await f.readAsBytes(),
    ));
  }
  return out;
}

/// The three places a file can come from, as rows for a bottom sheet. A row pops
/// with its [PickSource], or calls [onPick] instead when given one.
List<Widget> pickSourceRows(BuildContext context, {ValueChanged<PickSource>? onPick}) => [
  for (final (source, icon, label) in [
    (PickSource.photos, Ic.photoLibraryOutlined, 'Photo library'),
    (PickSource.camera, Ic.photoCameraOutlined, 'Take a photo'),
    (PickSource.files, Ic.attachFile, 'Files'),
  ])
    ListTile(
      leading: Icon(icon, color: Palette.of(context).text),
      title: Text(label),
      onTap: () => onPick != null ? onPick(source) : Navigator.pop(context, source),
    ),
];

/// An icon for an attachment or a file, by its media type.
IconData iconForMediaType(String mediaType) {
  if (mediaType.startsWith('image/')) return Ic.imageOutlined;
  if (mediaType.startsWith('video/')) return Ic.movieOutlined;
  if (mediaType.startsWith('audio/')) return Ic.audiotrackOutlined;
  if (mediaType == 'application/pdf') return Ic.pictureAsPdfOutlined;
  if (mediaType.contains('spreadsheet') || mediaType == 'text/csv') {
    return Ic.tableChartOutlined;
  }
  if (mediaType.contains('presentation')) return Ic.slideshowOutlined;
  if (mediaType.startsWith('text/') || mediaType.contains('word')) {
    return Ic.descriptionOutlined;
  }
  return Ic.insertDriveFileOutlined;
}

/// An attachment's icon.
IconData iconForAttachment(Attachment a) => iconForMediaType(a.mediaType);
