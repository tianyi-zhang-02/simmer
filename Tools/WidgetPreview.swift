import AppKit
import SwiftUI
import WidgetKit

// Renders the desktop widget's own views to PNG files. The system draws real widgets in a process
// a script cannot capture, so this is how the widget gets looked at during development.
// The backdrop here is a stand-in for the one the system supplies.
@main struct WidgetPreview {
    @MainActor static func main() {
        let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build")
        let now = Date()
        func run(_ name: String, _ fraction: Double?, _ minutes: Double?, alive: Bool = true, seen: Double = 40) -> WidgetStatus.Run {
            WidgetStatus.Run(name: name, host: "gpu-box", fraction: fraction, finish: minutes.map { now.addingTimeInterval($0 * 60) },
                             observed: now.addingTimeInterval(-seen), alive: alive)
        }
        func status(_ runs: [WidgetStatus.Run], last: String? = nil) -> WidgetStatus {
            WidgetStatus(written: now, runs: runs, last: last, lastAt: last == nil ? nil : now.addingTimeInterval(-3 * 3600),
                         remote: runs.isEmpty ? nil : "gpu-box", remoteLive: runs.contains { $0.alive },
                         palette: ["305B93", "526ECB", "14857D"])
        }
        let cases: [(String, WidgetStatus?)] = [
            ("Three runs", status([run("Policy tuning", 0.62, 56), run("Reward model", 0.24, 235), run("Adapter sweep", 0.08, 610)])),
            ("One run", status([run("Policy tuning", 0.93, 8)])),
            ("Not confirmed", status([run("Reward model", 0.31, 37, alive: false, seen: 1500), run("Policy tuning", 0.62, 91)])),
            ("Past its estimate", status([run("Adapter sweep", 0.99, -6)])),
            ("Log gone quiet", status([run("Policy tuning", 0.48, 64, seen: 1500)])),
            ("No estimate yet", status([run("Tokenizer check", nil, nil)])),
            ("Nothing running", status([], last: "Adapter sweep · Completed")),
            ("No status from Bench", nil),
        ]
        func tile(_ status: WidgetStatus?, _ family: WidgetFamily, _ dark: Bool, fullColor: Bool = true) -> some View {
            RunsView(entry: RunsEntry(date: now, status: status), family: family, fullColor: fullColor)
                .padding(16).frame(width: family == .systemSmall ? 170 : 364, height: 170)
                .background(dark ? Color(white: 0.17) : Color.white, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        for dark in [false, true] {
            let sheet = VStack(alignment: .leading, spacing: 18) {
                ForEach(cases.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(cases[i].0).font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            tile(cases[i].1, .systemSmall, dark)
                            tile(cases[i].1, .systemMedium, dark)
                            // The same widget when the system tints it, as on a desktop that is not in focus.
                            if i < 3 { tile(cases[i].1, .systemSmall, dark, fullColor: false).saturation(0).opacity(0.75) }
                        }
                    }
                }
            }.padding(24).background(dark ? Color(white: 0.09) : Color(white: 0.9)).environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
            let file = folder.appendingPathComponent(dark ? "widget-preview-dark.png" : "widget-preview-light.png")
            do { try png.write(to: file) } catch { exit(1) }
            print(file.path)
        }
    }
}
