import AppKit
import SwiftUI

// The app's icon: the pet at home. A dark tile with the fire's light on it, and on it the same
// flame on the same chip that sits on the desktop, drawn by the same code (PetArt.swift), so the
// two can never drift apart. Where it is shown small (the logo inside the app, the site, the
// icon's own small sizes) the chip would only be a smudge, so there it is the face from close by.
// At sixteen pixels a face is a smudge too, and it is the fire alone.
struct Tile: View {
    enum Cut { case full, close, tiny }
    let cut: Cut

    private func paint(_ hex: Int, _ opacity: Double = 1) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255).opacity(opacity)
    }

    var body: some View {
        Canvas { context, _ in
            let tile = Path(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerRadius: 186, style: .continuous)
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 14))
                layer.fill(tile.applying(CGAffineTransform(translationX: 0, y: 12)), with: .color(.black.opacity(0.3)))
            }
            context.fill(tile, with: .linearGradient(Gradient(colors: [paint(0x322A47), paint(0x16121E)]),
                                                     startPoint: CGPoint(x: 512, y: 100), endPoint: CGPoint(x: 512, y: 924)))
            let close = cut == .close, tiny = cut == .tiny
            let scale: Double = tiny ? 13.2 : close ? 13.4 : 8.9, foot: Double = tiny ? 884 : close ? 930 : 754
            context.drawLayer { inside in
                inside.clip(to: tile)
                // The light the fire throws on the wall behind it.
                let light = Gradient(stops: [.init(color: paint(0xFF7A2A, 0.42), location: 0), .init(color: paint(0xFF7A2A, 0.19), location: 0.5),
                                             .init(color: paint(0xFF7A2A, 0), location: 1)])
                inside.fill(Path(CGRect(x: 0, y: 0, width: 1024, height: 1024)),
                            with: .radialGradient(light, center: CGPoint(x: 512, y: foot - 150), startRadius: 0, endRadius: 520))
                var pet = inside
                pet.translateBy(x: 512 - 48 * scale, y: foot - 83.4 * scale)
                pet.scaleBy(x: scale, y: scale)
                var pose = PetPose(mood: .training, form: PetForm(size: 1, tall: close ? 0.84 : 1, heat: 1.12, cool: 0), level: 0.72, gauge: paint(0x4C8DF6))
                pose.activity = tiny ? 0 : 0.55
                pose.time = tiny ? 2.86 : 3.17
                pose.near = 0.5
                pose.look = CGSize(width: 0.12, height: 0.14)
                pose.dark = true
                pose.bare = close || tiny
                pose.plain = tiny
                PetArt.draw(&pet, pose)
            }
            // A thin light along the top edge, as if the tile had some thickness.
            context.stroke(tile.applying(CGAffineTransform(translationX: 0, y: 2)),
                           with: .linearGradient(Gradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0)]),
                                                 startPoint: CGPoint(x: 512, y: 100), endPoint: CGPoint(x: 512, y: 420)), lineWidth: 4)
        }.frame(width: 1024, height: 1024)
    }
}

@main struct IconTool {
    // Small sizes are drawn four times too large and brought down, which keeps the fire's clean
    // edges from breaking up into single pixels.
    @MainActor static func png(_ pixels: Int, _ cut: Tile.Cut) throws -> Data {
        let drawn = pixels < 256 ? pixels * 4 : pixels
        let renderer = ImageRenderer(content: Tile(cut: cut))
        renderer.scale = Double(drawn) / 1024
        guard let image = renderer.cgImage,
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let result = context.makeImage(), let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    @MainActor static func main() throws {
        // With a folder named, only the site's two copies are written there. Both are shown small.
        if CommandLine.arguments.count > 1 {
            let folder = URL(fileURLWithPath: CommandLine.arguments[1])
            try png(256, .close).write(to: folder.appendingPathComponent("icon.png"))
            try png(64, .close).write(to: folder.appendingPathComponent("favicon.png"))
            return
        }
        func chunk(_ type: String, _ payload: Data) -> Data {
            let length = UInt32(payload.count + 8).bigEndian
            return Data(type.utf8) + withUnsafeBytes(of: length) { Data($0) } + payload
        }
        var contents = Data()
        for (size, standard, retina) in [(16, "icp4", "ic11"), (32, "icp5", "ic12"), (128, "ic07", "ic13"), (256, "ic08", "ic14"), (512, "ic09", "ic10")] {
            for (tag, suffix, pixels) in [(standard, "", size), (retina, "@2x", size * 2)] {
                let data = try png(pixels, pixels <= 16 ? .tiny : pixels <= 64 ? .close : .full)
                try data.write(to: URL(fileURLWithPath: ".build/Bench.iconset/icon_\(size)x\(size)\(suffix).png"))
                contents.append(chunk(tag, data))
            }
        }
        try chunk("icns", contents).write(to: URL(fileURLWithPath: "Bench.app/Contents/Resources/BenchFlat.icns"))
        // The logo the app shows beside its own name.
        try png(256, .close).write(to: URL(fileURLWithPath: "Bench.app/Contents/Resources/BenchFace.png"))
    }
}
