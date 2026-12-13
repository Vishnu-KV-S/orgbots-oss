import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Attachment pickers: the phone's photo library, its camera, or any file
//
// The port of the Flutter app's `widgets/pick_files.dart`. Everything a picker returns
// is read into memory as `[Upload]`, ready for `api.uploadFiles(botId, uploads, folder:)`.
// A cancelled picker returns nothing (`onPicked` isn't called). A file over
// `AttachSource.maxUploadBytes`, or one that can't be read, is refused with a toast
// (`session.say`), so callers only ever see good uploads. Needs `Session` in the
// environment, as every screen of the app has.
//
// API:
//
//   - `AttachSource` — `.photos`, `.camera`, `.files`, each with a `title` and the
//     Flutter app's Lucide `icon` for menus ("Photo library", "Take a photo", "Files").
//     (`systemImage` remains for callers that still want an SF Symbol.)
//
//   - `view.attachmentPickers(isPresented: $attaching, photoLimit: 10) { uploads in … }`
//     When `isPresented` turns true, asks where from (a confirmation dialog with the
//     three sources), then opens that picker. The chat composer's paperclip uses this.
//
//   - `view.attachmentPicker(source: $source, photoLimit: 10) { uploads in … }`
//     Opens one picker directly when `source` is set (it is set back to nil at once).
//     Use it when the source is chosen elsewhere: a `Menu` built from
//     `AttachSourceButtons { source = $0 }`, or a sheet that also asks something else
//     (set the source in the sheet's `onDismiss`, so the picker opens once it's gone).
//
//   - `AttachSourceButtons(action:)` — the three sources as buttons, for a `Menu`,
//     a `List` section or a dialog.
//
//   - `AttachSource.mediaType(forName:)` — a media type from a file name's extension.
//   - `AttachSource.icon(forMediaType:)` — the Lucide icon for an attachment's type
//     (Flutter's `iconForMediaType`); `symbol(forMediaType:)` is its SF Symbol twin.
//   - `AttachSource.maxUploadBytes` — the runtime's default largest file (200 MB).
//
// Photos come as JPEG (85% quality, as the Flutter app picks them; a GIF stays a GIF),
// up to `photoLimit` at a time. The camera takes one photo. Files may be several.

/// Where a file comes from: the photo library, the camera, or anywhere on the phone.
enum AttachSource: String, CaseIterable, Identifiable {
    case photos, camera, files

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: "Photo library"
        case .camera: "Take a photo"
        case .files: "Files"
        }
    }

    /// The Flutter app's icon for it (`pickSourceRows`).
    var icon: Ic {
        switch self {
        case .photos: .photoLibraryOutlined
        case .camera: .photoCameraOutlined
        case .files: .attachFile
        }
    }

    var systemImage: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .camera: "camera"
        case .files: "paperclip"
        }
    }

    /// The runtime's default largest file. An organization can set its own (Settings →
    /// General); the runtime refuses a file over it with a message that says so.
    static let maxUploadBytes = 200 * 1024 * 1024

    private static let types: [String: String] = [
        "pdf": "application/pdf",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "csv": "text/csv",
        "txt": "text/plain",
        "md": "text/markdown",
        "json": "application/json",
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "heic": "image/heic",
        "mp4": "video/mp4",
        "mov": "video/quicktime",
        "mp3": "audio/mpeg",
        "m4a": "audio/mp4",
        "zip": "application/zip",
    ]

    /// A media type from the name's extension; the runtime decides from the bytes anyway
    /// whether it is text.
    static func mediaType(forName name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { return "application/octet-stream" }
        if let known = types[ext] { return known }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// An icon for an attachment or a file, by its media type (Flutter's `iconForMediaType`).
    static func icon(forMediaType mediaType: String) -> Ic {
        if mediaType.hasPrefix("image/") { return .imageOutlined }
        if mediaType.hasPrefix("video/") { return .movieOutlined }
        if mediaType.hasPrefix("audio/") { return .audiotrackOutlined }
        if mediaType == "application/pdf" { return .pictureAsPdfOutlined }
        if mediaType.contains("spreadsheet") || mediaType == "text/csv" { return .tableChartOutlined }
        if mediaType.contains("presentation") { return .slideshowOutlined }
        if mediaType.hasPrefix("text/") || mediaType.contains("word") { return .descriptionOutlined }
        return .insertDriveFileOutlined
    }

    /// An SF Symbol for an attachment or a file, by its media type.
    static func symbol(forMediaType mediaType: String) -> String {
        if mediaType.hasPrefix("image/") { return "photo" }
        if mediaType.hasPrefix("video/") { return "film" }
        if mediaType.hasPrefix("audio/") { return "waveform" }
        if mediaType == "application/pdf" { return "doc.richtext" }
        if mediaType.contains("spreadsheet") || mediaType == "text/csv" { return "tablecells" }
        if mediaType.contains("presentation") { return "rectangle.on.rectangle.angled" }
        if mediaType.hasPrefix("text/") || mediaType.contains("word") { return "doc.text" }
        return "doc"
    }

    static func tooBig(_ name: String) -> String { "\(name) is over \(maxUploadBytes / (1024 * 1024)) MB" }
}

/// The three sources as buttons: for a `Menu`, a list section or a dialog.
struct AttachSourceButtons: View {
    var action: (AttachSource) -> Void

    var body: some View {
        ForEach(AttachSource.allCases) { source in
            Button { action(source) } label: { Label { Text(source.title) } icon: { Icon(source.icon) } }
        }
    }
}

extension View {
    /// Asks where from (photos, camera, files) when `isPresented` turns true, then opens
    /// that picker and hands back what was picked, read into memory.
    func attachmentPickers(isPresented: Binding<Bool>, photoLimit: Int = 10, onPicked: @escaping ([Upload]) -> Void) -> some View {
        modifier(AttachChooserModifier(isPresented: isPresented, photoLimit: photoLimit, onPicked: onPicked))
    }

    /// Opens the picker for `source` as soon as it is set, then sets it back to nil.
    func attachmentPicker(source: Binding<AttachSource?>, photoLimit: Int = 10, onPicked: @escaping ([Upload]) -> Void) -> some View {
        modifier(AttachPickerModifier(source: source, photoLimit: photoLimit, onPicked: onPicked))
    }
}

private struct AttachChooserModifier: ViewModifier {
    @Binding var isPresented: Bool
    var photoLimit: Int
    var onPicked: ([Upload]) -> Void
    @State private var source: AttachSource?

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Attach", isPresented: $isPresented) {
                AttachSourceButtons { source = $0 }
            }
            .attachmentPicker(source: $source, photoLimit: photoLimit, onPicked: onPicked)
    }
}

private struct AttachPickerModifier: ViewModifier {
    @Environment(Session.self) private var session
    @Binding var source: AttachSource?
    var photoLimit: Int
    var onPicked: ([Upload]) -> Void

    @State private var photos = false
    @State private var camera = false
    @State private var files = false
    @State private var photoItems: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .onChange(of: source, initial: true) { _, chosen in
                guard let chosen else { return }
                source = nil
                switch chosen {
                case .photos: photos = true
                case .camera:
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        camera = true
                    } else {
                        session.say("Couldn’t open photos: this device has no camera")
                    }
                case .files: files = true
                }
            }
            .photosPicker(isPresented: $photos, selection: $photoItems, maxSelectionCount: max(1, photoLimit),
                          selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .compatible)
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { await loadPhotos(items) }
            }
            .fullScreenCover(isPresented: $camera) {
                AttachCameraPicker { image in
                    camera = false
                    guard let image else { return }
                    takePhoto(image)
                }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    guard !urls.isEmpty else { return }
                    Task { await loadFiles(urls) }
                case .failure(let error):
                    session.say("Couldn’t open files: \(error.localizedDescription)")
                }
            }
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: .now)
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        var out: [Upload] = []
        let stamp = Self.stamp()
        do {
            for (i, item) in items.enumerated() {
                guard let data = try await item.loadTransferable(type: Data.self) else { continue }
                let type = item.supportedContentTypes.first
                let base = "IMG_\(stamp)\(items.count > 1 ? "-\(i + 1)" : "")"
                let upload: Upload
                if type?.conforms(to: .gif) == true {
                    upload = Upload(name: "\(base).gif", mediaType: "image/gif", data: data)
                } else if let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.85) {
                    upload = Upload(name: "\(base).jpg", mediaType: "image/jpeg", data: jpeg)
                } else {
                    let ext = type?.preferredFilenameExtension ?? "jpg"
                    upload = Upload(name: "\(base).\(ext)", mediaType: type?.preferredMIMEType ?? AttachSource.mediaType(forName: "x.\(ext)"), data: data)
                }
                if upload.data.count > AttachSource.maxUploadBytes { return session.say(AttachSource.tooBig(upload.name)) }
                out.append(upload)
            }
        } catch {
            return session.say("Couldn’t open photos: \(error.localizedDescription)")
        }
        if !out.isEmpty { onPicked(out) }
    }

    private func takePhoto(_ image: UIImage) {
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else {
            return session.say("Couldn’t open photos: the photo couldn’t be read")
        }
        let upload = Upload(name: "IMG_\(Self.stamp()).jpg", mediaType: "image/jpeg", data: jpeg)
        if jpeg.count > AttachSource.maxUploadBytes { return session.say(AttachSource.tooBig(upload.name)) }
        onPicked([upload])
    }

    private func loadFiles(_ urls: [URL]) async {
        var out: [Upload] = []
        let limit = AttachSource.maxUploadBytes
        for url in urls {
            let name = url.lastPathComponent
            do {
                let data = try await Task.detached { () throws -> Data? in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    // Refused before reading it, as the Flutter picker does.
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    if size > limit { return nil }
                    return try Data(contentsOf: url)
                }.value
                guard let data, data.count <= AttachSource.maxUploadBytes else { return session.say(AttachSource.tooBig(name)) }
                out.append(Upload(name: name, mediaType: AttachSource.mediaType(forName: name), data: data))
            } catch {
                return session.say("Couldn’t open files: \(error.localizedDescription)")
            }
        }
        if !out.isEmpty { onPicked(out) }
    }
}

/// The system camera, for one photo. Hands back nil when the person cancels.
struct AttachCameraPicker: UIViewControllerRepresentable {
    var onDone: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onDone: (UIImage?) -> Void
        init(onDone: @escaping (UIImage?) -> Void) { self.onDone = onDone }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onDone(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}
