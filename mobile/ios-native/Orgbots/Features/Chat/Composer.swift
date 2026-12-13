import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Where a message is written (Flutter's `Composer`): one rounded surface of Liquid Glass
/// floating over the conversation. At rest a single capsule — attach, the words, and one
/// round button (the microphone while nothing is typed, stop while the bot works, else
/// send); while you write it opens, as Claude's does, into the words on top and a row of
/// controls under them — attach, the model the chat runs on, the microphone, and send.
/// The microphone dictates: what you say is written into the message, to read and send.
struct Composer: View {
    @Environment(Session.self) private var session
    var bot: Bot
    @Binding var text: String
    var working: Bool
    /// The model's name, for the chip shown while writing; no chip without it.
    var modelLabel: String?
    /// The model's effort, quieter beside its name.
    var modelEffort: String? = nil
    /// Instead of "Message {bot}".
    var hint: String? = nil
    var onModel: () -> Void
    var onStop: () async -> Void
    /// Sends; returns whether it went, so the text is kept when it did not.
    var onSend: (String, [Attachment]) async -> Bool

    @State private var attachments: [Attachment] = []
    @State private var uploading = 0
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var camera = false
    @State private var sending = false
    @State private var dictation = Dictation()
    @FocusState private var focused: Bool

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canSend: Bool { (hasText || !attachments.isEmpty) && uploading == 0 && !sending }
    private var showStop: Bool { working && !hasText && attachments.isEmpty }
    /// Open while typing (or holding text or attachments): the field over a row of controls.
    /// Kept as state, set as focus changes, so the change animates rather than jumps.
    @State private var opened = false
    private var open: Bool { opened || hasText || !attachments.isEmpty }

    var body: some View {
        let open = open
        VStack(alignment: .leading, spacing: 0) {
            if !attachments.isEmpty || uploading > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(attachments) { a in
                            ComposerChip(icon: chatIcon(forMediaType: a.mediaType), label: a.name) {
                                withAnimation(.smooth) { attachments.removeAll { $0.id == a.id } }
                            }
                            .transition(.scale.combined(with: .opacity))
                        }
                        if uploading > 0 { ComposerChip(icon: nil, label: "Uploading…") }
                    }
                    .padding(.leading, 6).padding(.vertical, 4)
                }
                .frame(height: 40)
            }
            // The field keeps its place in the tree as the composer opens and closes
            // round it, so it keeps its text, selection and focus.
            HStack(alignment: .bottom, spacing: 0) {
                if !open { attach }
                field(open: open)
                if !open {
                    swap(dictation.active || (!showStop && attachments.isEmpty && !hasText) ? AnyView(mic(quiet: false))
                        : showStop ? AnyView(stop) : AnyView(send))
                }
            }
            if open {
                HStack(spacing: 4) {
                    attach
                    if let modelLabel { ComposerModelChip(name: modelLabel, effort: modelEffort, onTap: onModel) }
                    Spacer(minLength: 0)
                    mic(quiet: true)
                    swap(showStop ? AnyView(stop) : AnyView(send))
                }
                .transition(.opacity)
            }
        }
        .padding(5)
        // A light frosted capsule with a hairline rim: the conversation blurs behind it.
        .glassEffect(.regular.tint(Palette.bg.opacity(0.55)).interactive(), in: .rect(cornerRadius: open ? 28 : 32, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: open ? 28 : 32, style: .continuous)
                .strokeBorder(Palette.lineStrong.opacity(0.7), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .contentShape(.rect(cornerRadius: 32))
        // A tap anywhere on the composer is a tap on its field.
        .onTapGesture { if !focused { focused = true } }
        .onDisappear { dictation.stop() }
        // Typing takes over from dictating.
        .onChange(of: focused) { _, now in if now { dictation.stop() } }
        .onChange(of: focused) { _, now in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { opened = now }
        }
        .animation(.smooth(duration: 0.25), value: open)
        .animation(.smooth(duration: 0.25), value: attachments.map(\.id))
        .animation(.smooth(duration: 0.25), value: uploading > 0)
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 10, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task { await upload(await Self.load(items)) }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await upload(Self.read(urls)) }
        }
        .fullScreenCover(isPresented: $camera) {
            CameraPicker { image in
                camera = false
                if let image, let data = image.jpegData(compressionQuality: 0.85) {
                    Task { await upload([Upload(name: "Photo \(Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))).jpg", mediaType: "image/jpeg", data: data)]) }
                }
            }
            .ignoresSafeArea()
        }
    }

    private func field(open: Bool) -> some View {
        TextField(text: $text, axis: .vertical) {
            Text(dictation.active ? "Listening…" : (hint ?? "Message \(bot.name)")).foregroundStyle(Palette.textFaint)
        }
        .font(.system(size: 17)).lineSpacing(3)
        .foregroundStyle(Palette.text)
        .lineLimit(1...6)
        .textInputAutocapitalization(.sentences)
        .submitLabel(.send)
        .focused($focused)
        .padding(.top, open ? 12 : 14).padding(.bottom, open ? 8 : 14)
        .padding(.horizontal, open ? 14 : 8)
        .frame(minHeight: 48)
        // Return sends and puts the keyboard away; long messages still wrap.
        .onChange(of: text) { old, new in
            guard new.count == old.count + 1, new.hasSuffix("\n") else { return }
            text = old
            focused = false
            Task { await send() }
        }
    }

    private var attach: some View {
        Menu {
            Button { pickingPhotos = true } label: { Label { Text("Photo library") } icon: { Icon(.photoLibraryOutlined) } }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { camera = true } label: { Label { Text("Take a photo") } icon: { Icon(.photoCameraOutlined) } }
            }
            Button { pickingFiles = true } label: { Label { Text("Files") } icon: { Icon(.attachFile) } }
        } label: {
            ComposerRound(fill: ChatColors.quiet) { Icon(.add, size: 21).foregroundStyle(Palette.text) }
        }
        .simultaneousGesture(TapGesture().onEnded { Haptic.tap() })
        .accessibilityLabel("Attach a photo or file")
    }

    /// Dictate: a tap starts listening and the button shows the voice's bars; a tap on
    /// those stops, leaving the words in the message to read and send.
    private func mic(quiet: Bool) -> some View {
        Button {
            Haptic.tap()
            if dictation.active {
                dictation.stop()
            } else {
                focused = false
                let base = text.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    await dictation.start { words in
                        text = base.isEmpty ? words : base + " " + words
                    }
                    if let error = dictation.error { session.say(error) }
                }
            }
        } label: {
            ComposerRound(fill: quiet && !dictation.active ? ChatColors.quiet : Palette.accent) {
                if dictation.active {
                    DictationBars(level: dictation.level, color: Palette.onAccent)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                } else {
                    Icon(.voice, size: 20).foregroundStyle(quiet ? Palette.text : Palette.onAccent)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.3, bounce: 0.2), value: dictation.active)
        }
        .buttonStyle(PressScale(scale: 0.88))
        .accessibilityLabel(dictation.active ? "Stop dictating" : "Dictate")
    }

    private var stop: some View {
        Button {
            Haptic.tap()
            Task { await onStop() }
        } label: {
            ComposerRound(fill: Palette.accent) {
                RoundedRectangle(cornerRadius: 3).fill(Palette.onAccent).frame(width: 12, height: 12)
            }
        }
        .buttonStyle(PressScale(scale: 0.88))
        .accessibilityLabel("Stop \(bot.name)")
    }

    private var send: some View {
        Button {
            Task { await send() }
        } label: {
            ComposerRound(fill: canSend ? Palette.accent : ChatColors.quiet) {
                if sending {
                    ProgressView().tint(Palette.onAccent).controlSize(.small)
                } else {
                    Icon(.arrowUpward, size: 20).foregroundStyle(canSend ? Palette.onAccent : Palette.textFaint)
                }
            }
        }
        .buttonStyle(PressScale(scale: 0.88))
        .disabled(!canSend)
        .accessibilityLabel("Send")
    }

    /// Voice, Stop and Send trade places with a small pop rather than a jump.
    private func swap(_ view: AnyView) -> some View {
        view
            .id(dictation.active && !open ? "mic" : showStop ? "stop" : (canSend || hasText || !attachments.isEmpty || open ? "send" : "mic"))
            .transition(.scale(scale: 0.6).combined(with: .opacity))
            .animation(.spring(duration: 0.25, bounce: 0.3), value: showStop)
    }

    private func send() async {
        guard canSend else { return }
        dictation.stop()
        Haptic.tap()
        sending = true
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent = attachments
        if await onSend(body, sent) {
            text = ""
            attachments = []
        }
        sending = false
    }

    private func upload(_ files: [Upload]) async {
        guard !files.isEmpty else { return }
        uploading += files.count
        defer { uploading -= files.count }
        do {
            let stored = try await session.api.uploadFiles(bot.id, files)
            withAnimation(.smooth) { attachments += stored }
        } catch {
            session.say("Couldn’t attach: \(error.localizedDescription)")
        }
    }

    static func load(_ items: [PhotosPickerItem]) async -> [Upload] {
        var out: [Upload] = []
        for (i, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let type = item.supportedContentTypes.first ?? .jpeg
            let ext = type.preferredFilenameExtension ?? "jpg"
            out.append(Upload(name: "Photo \(i + 1).\(ext)", mediaType: type.preferredMIMEType ?? "image/jpeg", data: data))
        }
        return out
    }

    static func read(_ urls: [URL]) -> [Upload] {
        urls.compactMap { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            let type = UTType(filenameExtension: url.pathExtension)
            return Upload(name: url.lastPathComponent, mediaType: type?.preferredMIMEType ?? "application/octet-stream", data: data)
        }
    }
}

/// The camera, for a photo to send.
struct CameraPicker: UIViewControllerRepresentable {
    var onDone: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onDone: (UIImage?) -> Void
        init(_ onDone: @escaping (UIImage?) -> Void) { self.onDone = onDone }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onDone(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}

/// A 40-point circle to look at, a 48-point target to hit (Flutter's `_Round`).
private struct ComposerRound<Content: View>: View {
    var fill: Color
    @ViewBuilder var content: () -> Content
    var body: some View {
        Circle().fill(fill).frame(width: 44, height: 44)
            .overlay { content() }
            .frame(width: 52, height: 52)
            .contentShape(.circle)
    }
}

/// The model the chat runs on, and its effort, quieter: opens the model sheet.
private struct ComposerModelChip: View {
    var name: String
    var effort: String?
    var onTap: () -> Void
    var body: some View {
        let label = effort.map { $0.isEmpty ? name : "\(name) \($0)" } ?? name
        Button {
            Haptic.tap()
            onTap()
        } label: {
            (Text(name).foregroundStyle(Palette.text)
                + Text(effort.map { $0.isEmpty ? "" : "  \($0)" } ?? "").foregroundStyle(Palette.textFaint))
                .font(.system(size: 14.5)).tracking(-0.1).lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(ChatColors.quiet, in: .capsule)
                .frame(height: 48)
                .contentShape(.rect)
        }
        .buttonStyle(PressScale(scale: 0.94))
        .accessibilityLabel("Model: \(label)")
    }
}

/// An attachment waiting to be sent, or one still uploading.
private struct ComposerChip: View {
    var icon: Ic?
    var label: String
    var onRemove: (() -> Void)?
    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Icon(icon, size: 15).foregroundStyle(Palette.textDim)
            } else {
                ProgressView().controlSize(.mini).frame(width: 12, height: 12)
            }
            Text(label).font(.system(size: 13)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
            if let onRemove {
                Button(action: onRemove) {
                    Icon(.close, size: 15).foregroundStyle(Palette.textDim).padding(6).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(label)")
            }
        }
        .padding(.leading, 10).padding(.trailing, onRemove == nil ? 10 : 2)
        .frame(maxWidth: 220, minHeight: 32)
        .background(Palette.text.opacity(0.08), in: .rect(cornerRadius: 14))
    }
}
