import SwiftUI
import AppKit
import CoreText

// The app's mark: the fire, drawn by the pet's own code (PetArt.swift), so the mark and the pet can
// never drift apart. Inside the app it is the fire alone, in the color the pet burns. The icon the
// Dock and Finder show sets the same fire on a light tile, the paper of the window, with its chip.
// It is drawn in a square of 1024 and fills whatever frame it is given.
struct FireMark: View {
    enum Cut { case full, close, tiny }     // with its chip, the face from close by, the fire only
    var tile = false
    var cut = Cut.close
    var fuel = PetFuel()
    var dark = false
    // Points left free all round for the light the fire throws, which reaches past the fire itself.
    var room = 0.0

    private func paint(_ hex: Int, _ opacity: Double = 1) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255).opacity(opacity)
    }

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: room, y: room)
            context.scaleBy(x: (size.width - room * 2) / 1024, y: (size.height - room * 2) / 1024)
            let edge = Path(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerRadius: 186, style: .continuous)
            let close = cut == .close, tiny = cut == .tiny
            if tile {
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 14))
                    layer.fill(edge.applying(CGAffineTransform(translationX: 0, y: 12)), with: .color(.black.opacity(0.17)))
                }
                context.fill(edge, with: .linearGradient(Gradient(colors: [paint(0xFCF8F0), paint(0xECE3D2)]),
                                                         startPoint: CGPoint(x: 512, y: 100), endPoint: CGPoint(x: 512, y: 924)))
            }
            // Without a tile to cut it off, the fire is drawn whole and a little larger.
            let scale: Double = tile ? (tiny ? 13.2 : close ? 13.4 : 8.9) : (cut == .full ? 10.4 : 14.6)
            let foot: Double = tile ? (tiny ? 884 : close ? 930 : 754) : (cut == .full ? 900 : 968)
            context.drawLayer { inside in
                if tile {
                    inside.clip(to: edge)
                    // The light the fire throws on the wall behind it.
                    let light = Gradient(stops: [.init(color: paint(0xFF9A4A, 0.23), location: 0), .init(color: paint(0xFF9A4A, 0.1), location: 0.5),
                                                 .init(color: paint(0xFF9A4A, 0), location: 1)])
                    inside.fill(Path(CGRect(x: 0, y: 0, width: 1024, height: 1024)),
                                with: .radialGradient(light, center: CGPoint(x: 512, y: foot - 150), startRadius: 0, endRadius: 520))
                }
                var pet = inside
                pet.translateBy(x: 512 - 48 * scale, y: foot - 83.4 * scale)
                pet.scaleBy(x: scale, y: scale)
                var pose = PetPose(mood: .training, form: PetForm(size: 1, tall: close ? 0.84 : 1, heat: 1.12, cool: 0), level: 0.72, gauge: paint(0x4C8DF6))
                pose.activity = tiny ? 0 : 0.55
                pose.time = tiny ? 2.86 : 3.17
                pose.near = 0.5
                pose.look = CGSize(width: 0.12, height: 0.14)
                pose.dark = dark && !tile
                pose.bare = close || tiny
                pose.plain = tiny
                pose.fuel = fuel
                PetArt.draw(&pet, pose)
            }
            if tile {
                // A hairline all round, and a thin light along the top edge, as if the tile had some thickness.
                context.stroke(edge, with: .color(.black.opacity(0.09)), lineWidth: 3)
                context.stroke(edge.applying(CGAffineTransform(translationX: 0, y: 3)),
                               with: .linearGradient(Gradient(colors: [Color.white.opacity(0.85), Color.white.opacity(0)]),
                                                     startPoint: CGPoint(x: 512, y: 100), endPoint: CGPoint(x: 512, y: 380)), lineWidth: 4)
            }
        }
    }
}

// The app's name beside its fire: rounded and heavy, like the fire itself, and the dot of the i is
// a small flame. The flame burns the color the pet burns, so the name tells the load too.
struct Wordmark: View {
    var name = "Simmer"
    var size = 21.0
    var fuel = PetFuel()
    @Environment(\.colorScheme) private var scheme

    private var face: NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: .heavy)
        return plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
    }
    // The name with its i left without a dot, set once: the line, and where the stem of the i stands.
    private func line(_ ink: NSColor) -> (CTLine, Double?) {
        let shown = name.replacingOccurrences(of: "i", with: "\u{0131}")
        let text = NSAttributedString(string: shown, attributes: [.font: face, .foregroundColor: ink, .kern: -0.2 * size / 21])
        let line = CTLineCreateWithAttributedString(text)
        guard let at = shown.firstIndex(of: "\u{0131}") else { return (line, nil) }
        let index = shown.distance(from: shown.startIndex, to: at)
        return (line, (CTLineGetOffsetForStringIndex(line, index, nil) + CTLineGetOffsetForStringIndex(line, index + 1, nil)) / 2 + 0.1 * size / 21)
    }
    // Outside, inside and heart of the small flame, for what the pet burns.
    private var tones: (Color, Color, Color) {
        func paint(_ hex: Int) -> Color { Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255) }
        let most = max(fuel.red, fuel.blue, fuel.white, fuel.green, fuel.violet)
        if most < 0.5 { return (paint(0xFF6A1A), paint(0xFFB82E), paint(0xFFEE9E)) }
        if most == fuel.red { return (paint(0xC8321E), paint(0xF0603A), paint(0xFFC9A8)) }
        if most == fuel.blue { return (paint(0x2E6FE8), paint(0x6FB2FF), paint(0xE6F2FF)) }
        if most == fuel.green { return (paint(0x1F9A58), paint(0x5FD08A), paint(0xE4FBEA)) }
        if most == fuel.violet { return (paint(0x7A45D6), paint(0xB08AF5), paint(0xF0E6FF)) }
        return (paint(0xE9B95A), paint(0xFFF3D0), paint(0xFFFFFF))
    }

    var body: some View {
        let ink = scheme == .dark ? NSColor(white: 0.93, alpha: 1) : NSColor(red: 0.114, green: 0.114, blue: 0.106, alpha: 1)
        let (set, stem) = line(ink)
        let width = CTLineGetTypographicBounds(set, nil, nil, nil)
        let height = size * 1.36
        let face = face, tones = tones
        Canvas { context, _ in
            // The font says where the dot of its i sits: the i with its dot against the i without.
            var glyphs = [CGGlyph](repeating: 0, count: 2), letters: [UniChar] = Array("i\u{0131}".utf16)
            CTFontGetGlyphsForCharacters(face, &letters, &glyphs, 2)
            var boxes = [CGRect](repeating: .zero, count: 2)
            CTFontGetBoundingRectsForGlyphs(face, .horizontal, &glyphs, &boxes, 2)
            let baseline = height / 2 + size * 0.34
            context.withCGContext { drawing in
                // Text is set with its baseline below it. The canvas counts downward.
                drawing.translateBy(x: 0, y: baseline)
                drawing.scaleBy(x: 1, y: -1)
                drawing.textPosition = CGPoint(x: 1, y: 0)
                CTLineDraw(set, drawing)
            }
            guard let stem else { return }
            let dot = max(2.6, (boxes[0].maxY - boxes[1].maxY) * 0.62)
            let w = dot * 1.42, h = w * 1.45
            let x = 1 + stem, top = baseline - boxes[0].maxY - h * 0.16
            // A drop with its tip leaning, wider below.
            var flame = Path()
            flame.move(to: CGPoint(x: x + w * 0.10, y: top))
            flame.addCurve(to: CGPoint(x: x + w * 0.5, y: top + h * 0.64), control1: CGPoint(x: x + w * 0.16, y: top + h * 0.26), control2: CGPoint(x: x + w * 0.5, y: top + h * 0.38))
            flame.addCurve(to: CGPoint(x: x, y: top + h), control1: CGPoint(x: x + w * 0.5, y: top + h * 0.86), control2: CGPoint(x: x + w * 0.28, y: top + h))
            flame.addCurve(to: CGPoint(x: x - w * 0.5, y: top + h * 0.64), control1: CGPoint(x: x - w * 0.28, y: top + h), control2: CGPoint(x: x - w * 0.5, y: top + h * 0.86))
            flame.addCurve(to: CGPoint(x: x + w * 0.10, y: top), control1: CGPoint(x: x - w * 0.5, y: top + h * 0.40), control2: CGPoint(x: x - w * 0.12, y: top + h * 0.30))
            flame.closeSubpath()
            context.fill(flame, with: .linearGradient(Gradient(colors: [tones.0, tones.1]), startPoint: CGPoint(x: x, y: top), endPoint: CGPoint(x: x, y: top + h)))
            context.fill(Path(ellipseIn: CGRect(x: x - w * 0.2, y: top + h * 0.54, width: w * 0.4, height: h * 0.36)), with: .color(tones.2.opacity(0.95)))
        }.frame(width: ceil(width) + 3, height: height)
            .accessibilityElement().accessibilityLabel(name).accessibilityAddTraits(.isHeader)
    }
}
