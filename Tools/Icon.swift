import AppKit
import SwiftUI

// The app's icon: the pet at home, on a light tile. The drawing is the app's own mark
// (Monitor/Mark.swift), which is the pet's own drawing (PetArt.swift). Where the icon is shown small
// (the site, the icon's own small sizes) the chip would only be a smudge, so there it is the face
// from close by. At sixteen pixels a face is a smudge too, and it is the fire alone.
@main struct IconTool {
    // Small sizes are drawn four times too large and brought down, which keeps the fire's clean
    // edges from breaking up into single pixels.
    @MainActor static func png(_ pixels: Int, _ cut: FireMark.Cut) throws -> Data {
        let drawn = pixels < 256 ? pixels * 4 : pixels
        let renderer = ImageRenderer(content: FireMark(tile: true, cut: cut).frame(width: 1024, height: 1024))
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

    // A drawing with nothing behind it.
    @MainActor static func cutout<Drawing: View>(_ drawing: Drawing, scale: Double) throws -> Data {
        let renderer = ImageRenderer(content: drawing)
        renderer.scale = scale
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    @MainActor static func main() throws {
        // With a folder named, only the site's copies are written there. All are shown small.
        if CommandLine.arguments.count > 1 {
            let folder = URL(fileURLWithPath: CommandLine.arguments[1])
            try png(64, .close).write(to: folder.appendingPathComponent("favicon.png"))
            // The site is dark, and its header shows the mark the way the app's sidebar does: the
            // fire alone with the light it throws, and the name beside it.
            try cutout(FireMark(dark: true, room: 60).frame(width: 420, height: 420), scale: 4.0 / 7)
                .write(to: folder.appendingPathComponent("fire.png"))
            try cutout(Wordmark(size: 44).environment(\.colorScheme, .dark).padding(4), scale: 2)
                .write(to: folder.appendingPathComponent("wordmark.png"))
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
    }
}
