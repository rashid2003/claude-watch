import CoreGraphics
import CoreText
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// What the buddy's art is filled with.
public enum BuddyInk {
    case color(Color)
    case gradient([Color], start: CGPoint, end: CGPoint)

    static func linearGradient(_ g: Gradient, startPoint: CGPoint, endPoint: CGPoint) -> BuddyInk {
        .gradient(g.stops.map(\.color), start: startPoint, end: endPoint)
    }
}

/// Where `BuddyArt` draws: a SwiftUI `GraphicsContext` (the iPhone banner, settings previews) or
/// Core Graphics (`CGBuddyCanvas`: the Mac's screen pet, Dock tile and menu bar item, which redraw
/// many times a second and must not run SwiftUI for every frame). A copy keeps its own transform
/// and opacity, like `GraphicsContext`.
public protocol BuddyCanvas {
    var opacity: Double { get set }
    mutating func translateBy(x: CGFloat, y: CGFloat)
    mutating func scaleBy(x: CGFloat, y: CGFloat)
    mutating func rotate(by angle: Angle)
    func paint(_ path: Path, with ink: BuddyInk)
    func outline(_ path: Path, with ink: BuddyInk, style: StrokeStyle)
    /// A short label in the rounded system font, centered on `at`.
    func drawText(_ s: String, size: CGFloat, weight: Font.Weight, color: Color, at: CGPoint)
}

extension BuddyCanvas {
    func outline(_ path: Path, with ink: BuddyInk, lineWidth: CGFloat) {
        outline(path, with: ink, style: StrokeStyle(lineWidth: lineWidth))
    }
}

extension GraphicsContext: BuddyCanvas {
    private func shading(_ ink: BuddyInk) -> Shading {
        switch ink {
        case .color(let c): .color(c)
        case .gradient(let colors, let a, let b): .linearGradient(Gradient(colors: colors), startPoint: a, endPoint: b)
        }
    }
    public func paint(_ path: Path, with ink: BuddyInk) { fill(path, with: shading(ink)) }
    public func outline(_ path: Path, with ink: BuddyInk, style: StrokeStyle) { stroke(path, with: shading(ink), style: style) }
    public func drawText(_ s: String, size: CGFloat, weight: Font.Weight, color: Color, at p: CGPoint) {
        draw(Text(s).font(.system(size: size, weight: weight, design: .rounded)).foregroundColor(color), at: p)
    }
}

/// `BuddyArt` on a Core Graphics context whose y axis points down (a flipped view, or an image drawn
/// flipped). Each call sets the context up from this value's transform and opacity, then restores it.
public struct CGBuddyCanvas: BuddyCanvas {
    public let cg: CGContext
    public var ctm: CGAffineTransform = .identity
    public var opacity: Double = 1

    public init(_ cg: CGContext) { self.cg = cg }

    public mutating func translateBy(x: CGFloat, y: CGFloat) { ctm = ctm.translatedBy(x: x, y: y) }
    public mutating func scaleBy(x: CGFloat, y: CGFloat) { ctm = ctm.scaledBy(x: x, y: y) }
    public mutating func rotate(by angle: Angle) { ctm = ctm.rotated(by: CGFloat(angle.radians)) }

    private func with(_ body: () -> Void) {
        cg.saveGState()
        cg.concatenate(ctm)
        cg.setAlpha(CGFloat(opacity))
        body()
        cg.restoreGState()
    }

    private func gradientFill(_ colors: [Color], _ a: CGPoint, _ b: CGPoint) {
        cg.clip()
        if let g = Self.gradient(colors) {
            cg.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    public func paint(_ path: Path, with ink: BuddyInk) {
        with {
            cg.addPath(path.cgPath)
            switch ink {
            case .color(let c):
                cg.setFillColor(Self.cgColor(c))
                cg.fillPath()
            case .gradient(let colors, let a, let b):
                gradientFill(colors, a, b)
            }
        }
    }

    public func outline(_ path: Path, with ink: BuddyInk, style: StrokeStyle) {
        with {
            cg.addPath(path.cgPath)
            cg.setLineWidth(style.lineWidth)
            cg.setLineCap(style.lineCap)
            cg.setLineJoin(style.lineJoin)
            cg.setMiterLimit(style.miterLimit)
            if !style.dash.isEmpty { cg.setLineDash(phase: style.dashPhase, lengths: style.dash) }
            switch ink {
            case .color(let c):
                cg.setStrokeColor(Self.cgColor(c))
                cg.strokePath()
            case .gradient(let colors, let a, let b):
                cg.replacePathWithStrokedPath()
                gradientFill(colors, a, b)
            }
        }
    }

    public func drawText(_ s: String, size: CGFloat, weight: Font.Weight, color: Color, at p: CGPoint) {
        let line = Self.line(s, size: size, weight: weight)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        with {
            cg.setFillColor(Self.cgColor(color))
            // Glyphs are drawn y up; this context is y down.
            cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            cg.textPosition = CGPoint(x: p.x - width / 2, y: p.y + (ascent - descent) / 2)
            CTLineDraw(line, cg)
        }
    }

    // MARK: Caches (resolving a Color or laying out text every frame is the costly part)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var colors: [Color: CGColor] = [:]
    nonisolated(unsafe) private static var gradients: [[Color]: CGGradient] = [:]
    nonisolated(unsafe) private static var lines: [String: CTLine] = [:]

    static func cgColor(_ c: Color) -> CGColor {
        if let hit = lock.withLock({ colors[c] }) { return hit }
        let resolved = c.resolve(in: EnvironmentValues()).cgColor
        lock.withLock { if colors.count > 256 { colors.removeAll() }; colors[c] = resolved }
        return resolved
    }

    static func gradient(_ cs: [Color]) -> CGGradient? {
        if let hit = lock.withLock({ gradients[cs] }) { return hit }
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: cs.map(cgColor) as CFArray, locations: nil) else { return nil }
        lock.withLock { if gradients.count > 64 { gradients.removeAll() }; gradients[cs] = g }
        return g
    }

    /// The text in the rounded system font, colored by the context's fill color.
    static func line(_ s: String, size: CGFloat, weight: Font.Weight) -> CTLine {
        let key = "\(s)|\(size)|\(weight)"
        if let hit = lock.withLock({ lines[key] }) { return hit }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: roundedFont(size: size, weight: weight),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        lock.withLock { if lines.count > 64 { lines.removeAll() }; lines[key] = line }
        return line
    }

    private static func roundedFont(size: CGFloat, weight: Font.Weight) -> CTFont {
        #if canImport(AppKit)
        let w: NSFont.Weight = weight == .black ? .black : weight == .heavy ? .heavy : weight == .bold ? .bold : .regular
        let base = NSFont.systemFont(ofSize: size, weight: w)
        return (NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: size) ?? base) as CTFont
        #else
        let w: UIFont.Weight = weight == .black ? .black : weight == .heavy ? .heavy : weight == .bold ? .bold : .regular
        let base = UIFont.systemFont(ofSize: size, weight: w)
        return UIFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: size) as CTFont
        #endif
    }
}
