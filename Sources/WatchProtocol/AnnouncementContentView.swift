import SwiftUI

/// Renders an announcement's content blocks with the app's own SwiftUI views: text, headings, bullets, quotes,
/// dividers, https images and https links (opened in the browser). Nothing from the manifest is executed.
public struct AnnouncementContentView: View {
    let blocks: [ContentBlock]
    var design: Font.Design

    public init(blocks: [ContentBlock], design: Font.Design = .default) {
        self.blocks = blocks
        self.design = design
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                block(b)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder private func block(_ b: ContentBlock) -> some View {
        switch b.type {
        case .heading:
            Text(Self.inline(b.text)).font(.system(.title2, design: design).weight(.semibold))
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        case .subheading:
            Text(Self.inline(b.text)).font(.system(.headline, design: design))
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
        case .text:
            Text(Self.inline(b.text)).font(.system(.body, design: design))
                .fixedSize(horizontal: false, vertical: true)
        case .bullet:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.tint)
                Text(Self.inline(b.text)).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(.body, design: design))
        case .quote:
            Text(Self.inline(b.text)).font(.system(.body, design: design)).italic()
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(.tint).frame(width: 2) }
        case .divider:
            Divider().padding(.vertical, 2)
        case .image:
            if let url = b.safeURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if phase.error != nil {
                        EmptyView()
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary).frame(height: 120)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityLabel(b.text ?? "Image")
            }
        case .link:
            if let url = b.safeURL {
                Link(destination: url) {
                    Label(b.text ?? url.host ?? url.absoluteString, systemImage: "arrow.up.right.square")
                }
                .font(.system(.body, design: design))
            } else if let t = b.text {
                Text(t).font(.system(.body, design: design))
            }
        }
    }

    /// Inline markdown (bold, italics, code, links). Links that aren't https are shown as plain text.
    public static func inline(_ s: String?) -> AttributedString {
        let s = s ?? ""
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        let unsafe = a.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let link = run.link else { return nil }
            return link.scheme?.lowercased() == "https" ? nil : run.range
        }
        for r in unsafe { a[r].link = nil }
        return a
    }
}
