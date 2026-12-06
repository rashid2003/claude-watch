import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WatchProtocol

// Attach photos and files to a new chat. To host it in NewChatView:
//
//   @State private var attachments: [PickedAttachment] = []
//
//   // in promptSection, under the prompt field (only Macs that take attachments give a limit):
//   if let max = store.attachmentLimit(profileId: choice?.id) {
//       AttachmentPicker(items: $attachments, maxBytes: max).padding(.top, 8)
//   }
//
//   // in start(), after `starting = true` and before `store.perform(.newChat(…))`:
//   guard let ids = await store.upload(attachments, profileId: c.id) else { return }
//   // pass `attachments: ids` to `.newChat(…)`, and on success clear them with the prompt: `attachments = []`
//
// The Mac lists the files' paths under the prompt; the prompt itself is still required (except "Start in Terminal").

/// A photo or file picked for a new chat, ready to upload: the bytes, the name the Mac keeps, its MIME type.
struct PickedAttachment: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var data: Data
    var contentType: String
    /// Photos and images: a small preview for the chip.
    var thumbnail: UIImage?
    var size: Int { data.count }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// An "attach" menu (Photos, Files) and the picked items as chips with a remove button. Photos are downscaled to
/// `AttachmentImages.maxSide` and sent as JPEG; files go as they are, up to `maxBytes`.
struct AttachmentPicker: View {
    @Binding var items: [PickedAttachment]
    /// Per file, from the Mac (`NewChatSupport.attachmentMaxBytes`).
    let maxBytes: Int
    var maxCount = NewChatAttachments.maxCount

    @State private var photos: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var loading = 0
    @State private var problem: String?

    private var remaining: Int { max(0, maxCount - items.count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Menu {
                    Button { showPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
                    Button { showFiles = true } label: { Label("Files", systemImage: "folder") }
                } label: {
                    Label("attach", systemImage: "paperclip")
                        .font(Theme.monoSmall)
                        .foregroundStyle(remaining == 0 ? Color.secondary : Theme.clay)
                }
                .disabled(remaining == 0 || loading > 0)
                .accessibilityLabel("Attach photos or files")
                if loading > 0 { ProgressView().controlSize(.small) }
                Spacer()
                if !items.isEmpty {
                    Text("\(items.count)/\(maxCount) · \(Self.size(items.reduce(0) { $0 + $1.size }))")
                        .font(Theme.monoSmall)
                        .foregroundStyle(.secondary)
                }
            }
            if !items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(items) { chip($0) } }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
            if let problem { StatusLine(ok: false, text: problem, warn: true) }
        }
        .animation(.snappy, value: items)
        .photosPicker(isPresented: $showPhotos, selection: $photos, maxSelectionCount: max(1, remaining),
                      matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: photos) { _, picked in
            guard !picked.isEmpty else { return }
            photos = []
            Task { await addPhotos(picked) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await addFiles(urls) }
            case .failure(let e): problem = e.localizedDescription.lowercased()
            }
        }
    }

    private func chip(_ item: PickedAttachment) -> some View {
        HStack(spacing: 6) {
            if let t = item.thumbnail {
                Image(uiImage: t).resizable().scaledToFill().frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(systemName: "doc").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(Self.size(item.size)).foregroundStyle(.secondary)
            }
            .font(Theme.monoTiny)
            .frame(maxWidth: 140, alignment: .leading)
            Button {
                items.removeAll { $0.id == item.id }
                problem = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.name)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.code))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline))
    }

    // MARK: Loading

    private func addPhotos(_ picked: [PhotosPickerItem]) async {
        loading += 1
        defer { loading -= 1 }
        var skipped: [String] = []
        for p in picked.prefix(remaining) {
            guard let raw = try? await p.loadTransferable(type: Data.self) else { skipped.append("a photo couldn't be read"); continue }
            let limit = maxBytes
            guard let img = await Task.detached(priority: .userInitiated, operation: { AttachmentImages.prepare(raw, maxBytes: limit) }).value
            else { skipped.append("a photo couldn't be read"); continue }
            let n = items.filter { $0.name.hasPrefix("photo ") }.count + 1
            items.append(PickedAttachment(name: "photo \(n).\(img.ext)", data: img.data, contentType: img.mime, thumbnail: img.thumbnail))
        }
        problem = skipped.isEmpty ? nil : skipped.joined(separator: " · ")
    }

    private func addFiles(_ urls: [URL]) async {
        loading += 1
        defer { loading -= 1 }
        var skipped: [String] = []
        for url in urls {
            guard remaining > 0 else { skipped.append("up to \(maxCount) files"); break }
            let limit = maxBytes
            switch await Task.detached(priority: .userInitiated, operation: { AttachmentFiles.read(url, maxBytes: limit) }).value {
            case .success(let item): items.append(item)
            case .failure(let why): skipped.append(why.message)
            }
        }
        problem = skipped.isEmpty ? nil : skipped.joined(separator: " · ")
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file).lowercased()
    }
}

/// Photos for a chat: small enough to send quickly and for Claude to read (it scales big images down anyway).
enum AttachmentImages {
    /// Long side in pixels.
    static let maxSide = 2048
    static let quality: CGFloat = 0.8
    /// Small JPEGs and PNGs within `maxSide` go as they are.
    static let keepAsIs = 1_500_000

    struct Prepared: Sendable {
        var data: Data
        var ext: String
        var mime: String
        var thumbnail: UIImage?
    }

    /// The image as it should be sent, or nil when `data` isn't one. HEIC and anything large or wide become JPEG.
    static func prepare(_ data: Data, maxBytes: Int) -> Prepared? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        let type = (CGImageSourceGetType(src) as String?).flatMap(UTType.init)
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let thumb = scaled(src, maxSide: 120).map { UIImage(cgImage: $0) }
        if let type, type == .jpeg || type == .png, max(w, h) <= maxSide, data.count <= min(keepAsIs, maxBytes) {
            return Prepared(data: data, ext: type == .png ? "png" : "jpg", mime: type.preferredMIMEType ?? "image/jpeg", thumbnail: thumb)
        }
        guard let image = scaled(src, maxSide: maxSide) else { return nil }
        var q = quality
        while q > 0.2 {
            guard let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: q) else { return nil }
            if jpeg.count <= maxBytes { return Prepared(data: jpeg, ext: "jpg", mime: "image/jpeg", thumbnail: thumb) }
            q -= 0.2
        }
        return nil
    }

    /// Decoded at most `maxSide` on its long side, turned upright. Never decodes the full-size image.
    static func scaled(_ src: CGImageSource, maxSide: Int) -> CGImage? {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxSide]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

/// Files for a chat, from the Files picker.
enum AttachmentFiles {
    struct Skipped: Error { var message: String }

    /// The file's bytes and type; an image goes through `AttachmentImages` (HEIC, big photos). Too big → skipped.
    static func read(_ url: URL, maxBytes: Int) -> Result<PickedAttachment, Skipped> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let isImage = type?.conforms(to: .image) == true
        // Images are shrunk below, so only their source size is bounded (a 48 MP HEIC is fine; a 500 MB file isn't).
        if size > (isImage ? 8 * maxBytes : maxBytes) {
            return .failure(Skipped(message: "\(name) is over \(AttachmentPicker.size(maxBytes))"))
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
            return .failure(Skipped(message: "\(name) couldn't be read"))
        }
        if isImage, let img = AttachmentImages.prepare(data, maxBytes: maxBytes) {
            let stem = (name as NSString).deletingPathExtension
            return .success(PickedAttachment(name: stem + "." + img.ext, data: img.data, contentType: img.mime, thumbnail: img.thumbnail))
        }
        guard data.count <= maxBytes else { return .failure(Skipped(message: "\(name) is over \(AttachmentPicker.size(maxBytes))")) }
        return .success(PickedAttachment(name: name, data: data, contentType: type?.preferredMIMEType ?? "application/octet-stream"))
    }
}

#Preview {
    @Previewable @State var items = [
        PickedAttachment(name: "screenshot.png", data: Data(count: 412_000), contentType: "image/png"),
        PickedAttachment(name: "design spec final v3.pdf", data: Data(count: 2_300_000), contentType: "application/pdf"),
    ]
    AttachmentPicker(items: $items, maxBytes: NewChatAttachments.maxBytes)
        .padding()
}
