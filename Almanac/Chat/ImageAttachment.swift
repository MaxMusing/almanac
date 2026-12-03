import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// What was dropped or pasted on the composer: photos for the model, and documents, which go to
/// My files (`ComposerFiles`).
enum ComposerDrop {
    enum Pasted: Equatable {
        case files(images: [URL], documents: [URL])
        case image(Data)
    }

    /// Image bytes a paste can carry (a screenshot, an image copied in a browser or Preview).
    static var imageTypes: [NSPasteboard.PasteboardType] {
        [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier)]
    }

    /// Splits dropped files into images and documents by their type. Folders and web links are
    /// neither, but an RTFD (a folder on disk) is a document.
    static func classify(_ urls: [URL]) -> (images: [URL], documents: [URL]) {
        var images: [URL] = []
        var documents: [URL] = []
        for url in urls where url.isFileURL && (!url.hasDirectoryPath || url.pathExtension.lowercased() == "rtfd") {
            if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
                images.append(url)
            } else {
                documents.append(url)
            }
        }
        return (images, documents)
    }

    /// The files or image on the pasteboard. Nil when it holds text to type in instead: copied
    /// files come first (Finder also puts their names on it as text), then text, then image bytes.
    static func pasted(from pasteboard: NSPasteboard) -> Pasted? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            let (images, documents) = classify(urls)
            return .files(images: images, documents: documents)
        }
        if pasteboard.string(forType: .string) != nil { return nil }
        for type in imageTypes {
            if let data = pasteboard.data(forType: type), !data.isEmpty { return .image(data) }
        }
        return nil
    }
}

extension ChatController {
    /// Picks photos with the open panel.
    func pickImages() {
        guard imageInput != nil else {
            showNotice(ImageHistory.cantReadMessage)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        attachFiles(panel.urls)
    }

    /// Photos among `urls` go with the next message; documents go to My files.
    func attachFiles(_ urls: [URL]) {
        let (images, documents) = ComposerDrop.classify(urls)
        for url in images {
            attachImage { spec in try ImagePreparer.prepare(url: url, spec: spec) }
        }
        if !documents.isEmpty { addToMyFiles(documents) }
    }

    /// Adds documents to My files, shows a chip for each in the composer, and has the next question
    /// point the model at them. Kinds My files can't read get one calm line.
    func addToMyFiles(_ documents: [URL]) {
        let (readable, unreadable) = ComposerFiles.split(documents)
        guard !readable.isEmpty else {
            if let notice = ComposerFiles.notice(unreadable: unreadable, outcomes: []) { showNotice(notice) }
            return
        }
        let composer = composer
        Task {
            let outcomes = await MyFiles.add(urls: readable)
            // The composer says what wasn't added; the Library's shelf needn't repeat it.
            MyFiles.shared.clearNotices()
            composer.files = ComposerFiles.added(outcomes, to: composer.files)
            if let notice = ComposerFiles.notice(unreadable: unreadable, outcomes: outcomes) { showNotice(notice) }
            composer.focusToken += 1
        }
    }

    func attachImageData(_ data: Data) {
        attachImage { spec in try ImagePreparer.prepare(data: data, spec: spec) }
    }

    /// ⌘V or a drop on the text field. Returns false to let the text field paste text as usual.
    /// Copied or dropped documents go to My files rather than being typed in as their names.
    func attach(from pasteboard: NSPasteboard, dropped: Bool) -> Bool {
        switch ComposerDrop.pasted(from: pasteboard) {
        case .files(let images, let documents):
            if images.isEmpty && documents.isEmpty { return false }
            attachFiles(images + documents)
            return true
        case .image(let data):
            attachImageData(data)
            return true
        case nil:
            return false
        }
    }

    /// A drop on the conversation.
    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in self.attachFiles([url]) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in self.attachImageData(data) }
                }
            }
        }
        return accepted
    }

    func removeComposerImage(_ image: MessageImage) {
        composer.images.removeAll { $0.id == image.id }
        AttachmentStore.remove(image)
    }

    /// The photos of a message as the engine gets them; files that are gone are left out.
    func engineImages(for message: ChatMessage) -> [EngineImage] {
        message.images.compactMap { image in
            AttachmentStore.url(for: image).map { EngineImage(url: $0, width: image.width, height: image.height) }
        }
    }

    /// Shows a short line under the composer for a few seconds, and reads it to VoiceOver.
    func showNotice(_ text: String) {
        composer.notice = text
        AccessibilityNotification.Announcement(text).post()
        noticeReset?.cancel()
        noticeReset = Task { [weak self] in
            do { try await ActiveClock.sleep(5) } catch { return }
            self?.composer.notice = nil
        }
    }

    /// Downscales and saves a photo off the main thread, then adds it to the composer.
    private func attachImage(_ prepare: @escaping @Sendable (ImageInputSpec) throws -> ImagePreparer.Prepared) {
        guard let spec = imageInput else {
            showNotice(ImageHistory.cantReadMessage)
            return
        }
        guard let threadID = selectedThreadID else { return }
        let composer = composer
        guard composer.images.count + composer.preparing < ImageHistory.maxImagesPerMessage else {
            showNotice("A message can have up to \(ImageHistory.maxImagesPerMessage) images.")
            return
        }
        composer.preparing += 1
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try AttachmentStore.save(try prepare(spec), threadID: threadID) }
            }.value
            composer.preparing -= 1
            switch result {
            case .success(let image):
                composer.images.append(image)
                composer.focusToken += 1
            case .failure(let error):
                showNotice(error.localizedDescription)
            }
        }
    }
}

/// Photos decoded at the size they're shown, kept while Almanac runs.
@MainActor
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for image: MessageImage, maxPixel: Int) -> NSImage? {
        let key = "\(image.path)@\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let url = AttachmentStore.url(for: image),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let thumbnail = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        cache.setObject(thumbnail, forKey: key)
        return thumbnail
    }
}

/// A saved photo, filling its frame; a quiet fill if its file is gone.
struct AttachmentImage: View {
    let image: MessageImage
    let maxPixel: Int

    var body: some View {
        if let thumbnail = Thumbnails.image(for: image, maxPixel: maxPixel) {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFill()
        } else {
            DS.Color.bubble
        }
    }
}

/// The photos waiting to be sent, and any notice about them, above the composer's text.
struct ComposerImageBar: View {
    @ObservedObject var composer: ComposerModel
    let onOpen: (MessageImage) -> Void
    let onRemove: (MessageImage) -> Void

    private static let tile: CGFloat = 56

    var body: some View {
        let showsTiles = !composer.images.isEmpty || composer.preparing > 0
        if showsTiles || composer.notice != nil {
            VStack(alignment: .leading, spacing: 8) {
                if showsTiles {
                    HStack(spacing: 10) {
                        ForEach(Array(composer.images.enumerated()), id: \.element.id) { index, image in
                            tile(image, index: index)
                        }
                        ForEach(0..<composer.preparing, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                                .fill(DS.Color.bubble)
                                .frame(width: Self.tile, height: Self.tile)
                                .shimmer()
                                .accessibilityLabel("Adding image")
                        }
                    }
                }
                if let notice = composer.notice {
                    Text(notice)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            .padding(.horizontal, 16)
            .padding(.bottom, -4)
        }
    }

    private func tile(_ image: MessageImage, index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        let name = composer.images.count == 1 ? "Attached image" : "Attached image \(index + 1)"
        return Button {
            onOpen(image)
        } label: {
            AttachmentImage(image: image, maxPixel: Int(Self.tile) * 2)
                .frame(width: Self.tile, height: Self.tile)
                .clipShape(shape)
                .overlay(shape.strokeBorder(DS.Color.borderLight, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(PressableButtonStyle(scale: DS.Motion.cardPressScale))
        .help("Open image")
        .accessibilityLabel(name)
        .accessibilityHint("Opens it larger")
        .overlay(alignment: .topTrailing) {
            Button {
                DS.Motion.snap { onRemove(image) }
            } label: {
                Icon(.x, size: 10, weight: .bold)
                    .foregroundStyle(DS.Color.textSecondary)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(DS.Color.composer))
                    .overlay(Circle().strokeBorder(DS.Color.border, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle(scale: DS.Motion.iconPressScale))
            .help("Remove image")
            .accessibilityLabel("Remove \(name.lowercased())")
            .offset(x: 6, y: -6)
        }
    }
}

/// The photos of a sent question, above its text. Each opens larger.
struct MessageImageStrip: View {
    let images: [MessageImage]
    let onOpen: (MessageImage) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                let size = Self.displaySize(width: image.width, height: image.height, count: images.count)
                let shape = RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous)
                Button {
                    onOpen(image)
                } label: {
                    AttachmentImage(image: image, maxPixel: Int(max(size.width, size.height) * 2))
                        .frame(width: size.width, height: size.height)
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(DS.Color.borderLight, lineWidth: 1))
                        .contentShape(shape)
                }
                .buttonStyle(PressableButtonStyle(scale: DS.Motion.cardPressScale))
                .help("Open image")
                .accessibilityLabel(images.count == 1 ? "Image" : "Image \(index + 1) of \(images.count)")
                .accessibilityHint("Opens it larger")
            }
        }
    }

    /// One photo keeps its shape, up to 240 points on its long side; several share a row as
    /// squares. Nothing is shown thinner than 48 points.
    nonisolated static func displaySize(width: Int, height: Int, count: Int) -> CGSize {
        if count > 1 { return CGSize(width: 112, height: 112) }
        let w = CGFloat(max(width, 1))
        let h = CGFloat(max(height, 1))
        let scale = min(240 / max(w, h), 1)
        return CGSize(width: max(48, (w * scale).rounded()), height: max(48, (h * scale).rounded()))
    }
}

/// A photo shown large over the conversation. Esc, the close button or a click outside closes it.
struct ImagePreviewOverlay: View {
    let image: MessageImage
    let close: () -> Void

    var body: some View {
        ZStack {
            DS.Color.scrim
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            if let url = AttachmentStore.url(for: image), let full = NSImage(contentsOf: url) {
                // Clipped before the frame, so the corners follow the photo, not the space around it.
                Image(nsImage: full)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
                    .frame(maxWidth: CGFloat(image.width), maxHeight: CGFloat(image.height))
                    .padding(DS.Space.huge)
                    .accessibilityLabel("Image")
                    .accessibilityAddTraits(.isImage)
            }
        }
        .overlay(alignment: .topTrailing) {
            IconButton(icon: .x, help: "Close (Esc)", size: 28, iconSize: DS.IconSize.s) { close() }
                .keyboardShortcut(.cancelAction)
                .padding(DS.Space.l)
        }
        .accessibilityAddTraits(.isModal)
    }
}
