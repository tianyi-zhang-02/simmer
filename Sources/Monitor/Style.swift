import SwiftUI
import WidgetCore

extension Color {
    static let slate = Color(red: 0.38, green: 0.52, blue: 0.67)
    static let sage = Color(red: 0.49, green: 0.62, blue: 0.44)
    static let sand = Color(red: 0.78, green: 0.64, blue: 0.46)
}

struct Drive: Identifiable {
    let name: String
    let url: URL
    let total: Int64
    let free: Int64
    var id: String { url.path }
    var store: URL { url == FileManager.default.homeDirectoryForCurrentUser ? url : url.appendingPathComponent("Bench") }
    var destination: ModelDisk {
        ModelDisk(name: name, root: id, cache: store.appendingPathComponent(".cache/huggingface/hub").path,
                  total: total, free: free, writable: FileManager.default.isWritableFile(atPath: id),
                  device: (try? url.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString) ?? id)
    }
    static func list() -> [Drive] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.volumeNameKey,.volumeIsLocalKey,.volumeIsReadOnlyKey]
        let home = fm.homeDirectoryForCurrentUser
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
        return ([home] + volumes.filter { $0.path.hasPrefix("/Volumes/") }).compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys), v.volumeIsLocal == true, v.volumeIsReadOnly != true,
                  let stats = try? fm.attributesOfFileSystem(forPath: url.path),
                  let size = stats[.systemSize] as? NSNumber, let available = stats[.systemFreeSize] as? NSNumber else { return nil }
            return Drive(name: v.volumeName ?? url.lastPathComponent, url: url, total: size.int64Value, free: available.int64Value)
        }
    }
}

struct BenchButton: ButtonStyle {
    var icon = false
    var primary = false
    var quiet = false
    var accent: Color?
    func makeBody(configuration: Configuration) -> some View {
        Face(config:configuration,style:self)
    }
    private struct Face: View {
        let config: ButtonStyleConfiguration
        let style: BenchButton
        @State private var hover = false
        @Environment(\.isEnabled) var enabled
        @Environment(\.accessibilityReduceMotion) var reduced
        var body: some View {
            let ink = style.accent ?? Color.primary
            let resting = style.icon || style.quiet ? 0.0 : 0.075
            let fill = style.primary ? Color.primary : ink.opacity(resting + (hover && enabled ? 0.085 : 0))
            let shape = RoundedRectangle(cornerRadius:style.icon ? 16 : 9,style:.continuous)
            config.label.font(.system(size:style.icon ? 13 : 12,weight:.semibold))
                .foregroundStyle(style.primary ? Color(nsColor:.windowBackgroundColor) : ink)
                .padding(.horizontal,style.icon ? 0 : 13)
                .frame(width:style.icon ? 32 : nil,height:32)
                .background(fill,in:shape).contentShape(shape)
                .opacity(!enabled ? 0.42 : config.isPressed ? 0.65 : hover && style.primary ? 0.85 : 1)
                .scaleEffect(config.isPressed && !reduced ? 0.95 : 1)
                .animation(reduced ? nil : .easeOut(duration:0.13),value:config.isPressed)
                .animation(reduced ? nil : .easeOut(duration:0.14),value:hover)
                .onHover { hover = $0 }
        }
    }
}

// A single native button spans the full visual label, including the chevron.
private struct MenuHitArea: NSViewRepresentable {
    let title: String
    let value: String
    let items: [String]
    let select: (Int) -> Void

    final class Control: NSButton {
        var select: ((Int) -> Void)?
        var choices = NSMenu()
        override func draw(_ dirtyRect:NSRect) {}
        @objc func showChoices() {
            choices.popUp(positioning:nil,at:NSPoint(x:0,y:bounds.maxY + 3),in:self)
        }
        @objc func pick(_ sender:NSMenuItem) { select?(sender.tag) }
    }
    func makeNSView(context:Context) -> Control {
        let control = Control()
        control.isBordered = false
        control.title = ""
        control.target = control
        control.action = #selector(Control.showChoices)
        control.setContentHuggingPriority(.defaultLow,for:.horizontal)
        control.setContentHuggingPriority(.defaultLow,for:.vertical)
        return control
    }
    func updateNSView(_ control:Control,context:Context) {
        control.select = select
        control.setAccessibilityLabel(title + ", " + value)
        control.toolTip = title + " · " + value
        let menu = control.choices
        if menu.items.map(\.title) != items {
            menu.removeAllItems()
            for (index,text) in items.enumerated() {
                let item = menu.addItem(withTitle:text,action:#selector(Control.pick(_:)),keyEquivalent:"")
                item.target = control
                item.tag = index
            }
        }
        for item in menu.items { item.state = item.title == value ? .on : .off }
    }
}

struct BenchMenu: View {
    let title: String
    let value: String
    let symbol: String
    let width: CGFloat
    let items: [String]
    // The page's main action, in the same solid look as a main button.
    var primary = false
    let select: (Int) -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let ink = primary ? Color(nsColor:.windowBackgroundColor) : Color.primary
        HStack(spacing:9) {
            Image(systemName:symbol).frame(width:17)
            Text(value).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:0)
            Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold)).foregroundStyle(primary ? ink.opacity(0.75) : Color.secondary)
        }
        .font(.system(size:13,weight:.medium)).foregroundStyle(ink)
        .padding(.horizontal,12).frame(width:width,height:34)
        .background(primary ? Color.primary.opacity(hovered ? 0.85 : 1) : Color.primary.opacity(hovered ? 0.105 : 0.058),
                    in:RoundedRectangle(cornerRadius:10,style:.continuous))
        .accessibilityHidden(true)
        .overlay { MenuHitArea(title:title,value:value,items:items,select:select).frame(width:width,height:34) }
        .onHover { hovered = $0 }
        .animation(reduced ? nil : .easeOut(duration:0.14),value:hovered)
    }
}

struct BenchPalette {
    let accent: Color
    let local: Color
    let remote: Color
    static func raw(_ hex:String) -> Color {
        let n = Int(hex,radix:16) ?? 0
        return Color(.sRGB,red:Double(n >> 16)/255,green:Double(n >> 8 & 255)/255,blue:Double(n & 255)/255)
    }
    static func hex(_ color:Color) -> String {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return [rgb.redComponent,rgb.greenComponent,rgb.blueComponent].map {
            String(format:"%02X",Int((min(1,max(0,$0))*255).rounded()))
        }.joined()
    }
    static func ink(_ hex:String, dark:Bool) -> Color {
        let n = Int(hex,radix:16) ?? 0
        var rgb = [n >> 16,n >> 8 & 255,n & 255].map { Double($0)/255 }
        // Preserve hue while keeping text and thin lines legible on either surface.
        for _ in 0..<16 {
            let linear = rgb.map { $0 <= 0.04045 ? $0/12.92 : pow(($0+0.055)/1.055,2.4) }
            let light = 0.2126*linear[0]+0.7152*linear[1]+0.0722*linear[2]
            if dark ? light >= 0.41 : light <= 0.145 { break }
            rgb = rgb.map { dark ? $0*0.9+0.1 : $0*0.93 }
        }
        return Color(.sRGB,red:rgb[0],green:rgb[1],blue:rgb[2])
    }
    init(_ palette:[String], dark:Bool) {
        let colors = palette.count == 3 ? palette : Config().palette
        accent = Self.ink(colors[0],dark:dark)
        local = Self.ink(colors[1],dark:dark)
        remote = Self.ink(colors[2],dark:dark)
    }
}
private enum PaletteKey: EnvironmentKey {
    static let defaultValue = BenchPalette(Config().palette,dark:false)
}
extension EnvironmentValues {
    var benchPalette: BenchPalette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

struct TaskBadge: View {
    let state: String
    @Environment(\.colorScheme) private var scheme
    private var style: (String,String) {
        switch state.lowercased() {
        case "running","downloading","transferring": return ("play.fill","148265")
        case "finished","completed","done","succeeded": return ("checkmark","148265")
        case "paused","pausing": return ("pause.fill","986011")
        case "failed","error","crashed": return ("exclamationmark.circle.fill","C33F43")
        case "unverified","waiting for connection","review move","stale": return ("exclamationmark.triangle.fill","A85C16")
        case "queued": return ("clock","527292")
        default: return ("circle","707479")
        }
    }
    // A run's state as the registry names it is for the code. On the page it is said in plain
    // words, and the pointer gets a sentence on what it means.
    private static let plain: [String:(String,String)] = [
        "running": ("Running","Its process is running."),
        "reported": ("Self-reported","The run reports its own progress. Simmer cannot see its process."),
        "unverified": ("Unconfirmed","Simmer cannot see this run's process right now. That does not mean it ended."),
        "stale": ("Gone quiet","The run has not reported for over an hour."),
        "ended": ("Exited","The process is gone. Whether it succeeded was not reported."),
        "queued": ("Queued","Waiting for its turn."),
        "paused": ("Paused","Suspended. It keeps its memory and can be resumed."),
        "completed": ("Completed","The run reported that it finished."),
        "failed": ("Failed","The run reported a failure."),
        "cancelled": ("Cancelled","The run was stopped before it finished."),
    ]
    var body: some View {
        let ink = BenchPalette.ink(style.1,dark:scheme == .dark)
        let known = Self.plain[state.lowercased()]
        HStack(spacing:5) {
            Image(systemName:style.0).font(.system(size:9,weight:.semibold)).accessibilityHidden(true)
            Text(known?.0 ?? state.prefix(1).uppercased()+state.dropFirst()).font(.system(size:11,weight:.semibold)).lineLimit(2)
        }.foregroundStyle(ink).padding(.horizontal,8).padding(.vertical,4)
            .background(ink.opacity(0.11),in:RoundedRectangle(cornerRadius:7,style:.continuous))
            .help(known?.1 ?? "")
    }
}

// The look of the app's own surfaces. Both appearances are flat and nearly without a hue of their
// own, and every part of the window is told from the next by its ground: the sidebar is the
// darkest, the bar with the page's title the lightest, the page between them, and a sheet lies on
// the page with an edge and the faintest shadow. The fire's color appears once, on the symbol of
// the place one is in, so that what is on the page stays the thing to read.
// The corner of a sheet, and of anything drawn to sit on one.
let BenchRadius: CGFloat = 10

struct Hearth {
    let paper: Color    // the page, behind its sheets
    let sheet: Color    // a card
    let side: Color     // the sidebar
    let head: Color     // the bar with the page's title
    let hair: Color     // the edge of a sheet, and a line inside one
    let line: Color     // the edge between two parts of the window
    let gold: Color     // the mark of what is selected
    let pick: Color     // the patch behind what is selected
    let shade: Color    // what a sheet casts on the page
    init(_ scheme:ColorScheme) {
        let dark = scheme == .dark
        // Cool and neutral, so that the only color on a page is the color of a load.
        paper = BenchPalette.raw(dark ? "111113" : "F4F4F6")
        sheet = BenchPalette.raw(dark ? "1C1C1F" : "FFFFFF")
        side = BenchPalette.raw(dark ? "0A0A0C" : "EAEAED")
        head = BenchPalette.raw(dark ? "17171A" : "FBFBFC")
        hair = dark ? Color.white.opacity(0.09) : Color.black.opacity(0.1)
        line = dark ? Color.white.opacity(0.11) : Color.black.opacity(0.14)
        gold = BenchPalette.raw(dark ? "FFFFFF" : "1C1C1E")
        pick = dark ? Color.white.opacity(0.09) : Color.black.opacity(0.075)
        shade = Color.black.opacity(dark ? 0.3 : 0.06)
    }
}

// The paper behind a window or a sheet.
struct Paper: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { Hearth(scheme).paper }
}

// A sheet of the interface: flat, with a thin edge, so the tables and charts on it stay the thing
// to read.
private struct BenchSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let look = Hearth(scheme)
        let shape = RoundedRectangle(cornerRadius:BenchRadius,style:.continuous)
        // A sheet is told from the page by its ground and a hairline. It casts no shadow.
        content.background(look.sheet)
            .clipShape(shape)
            .overlay(shape.strokeBorder(look.hair,lineWidth:1).allowsHitTesting(false))
    }
}

// The line under the heading of a sheet. It runs from edge to edge of the sheet, whatever the
// sheet's own margin is, so the heading reads as a heading and not as the first line of what
// follows it.
struct SheetRule: View {
    var margin = 17.0
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(Hearth(scheme).hair).frame(height:1).padding(.horizontal,-margin)
    }
}

// A row that can be clicked says so under the pointer: it lights up a little, and a little more
// while it is pressed. The light reaches past the row's own edges, so what is in it stays in line
// with what is above and below.
struct RowButton: ButtonStyle {
    var reach = 7.0
    func makeBody(configuration: Configuration) -> some View { Face(config:configuration,reach:reach) }
    private struct Face: View {
        let config: ButtonStyleConfiguration
        let reach: Double
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        var body: some View {
            config.label
                .background(RoundedRectangle(cornerRadius:8,style:.continuous)
                    .fill(Color.primary.opacity(!enabled ? 0 : config.isPressed ? 0.1 : hover ? 0.055 : 0)).padding(.horizontal,-reach))
                .onHover { hover = $0 }
                .animation(reduced ? nil : .easeOut(duration:0.12),value:hover)
        }
    }
}
// The app's own switch. The system's takes the system accent and turns gray whenever its window
// is not in front, so the same page would look different from one moment to the next.
struct BenchSwitch: ToggleStyle {
    var small = false
    func makeBody(configuration: Configuration) -> some View { Face(config:configuration,small:small) }
    private struct Face: View {
        let config: ToggleStyleConfiguration
        let small: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        var body: some View {
            let wide = small ? 30.0 : 36.0, tall = small ? 18.0 : 21.0
            Button { config.isOn.toggle() } label: {
                HStack(spacing:9) {
                    config.label
                    Capsule().fill(config.isOn ? Color.sage : Color.primary.opacity(0.2)).frame(width:wide,height:tall)
                        .overlay(alignment:config.isOn ? .trailing : .leading) {
                            Circle().fill(Color.white).shadow(color:.black.opacity(0.2),radius:1,y:0.5).padding(2)
                        }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
                .animation(reduced ? nil : .easeOut(duration:0.14),value:config.isOn)
                .accessibilityValue(config.isOn ? "On" : "Off")
        }
    }
}

// A short choice in the app's own look, where the system's control would bring its own blue. The
// chosen one sits on a pill that slides to the next.
struct BenchSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value,String)]
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var marker
    init(_ title:String,selection:Binding<Value>,options:[(Value,String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }
    var body: some View {
        HStack(spacing:2) {
            ForEach(options.indices,id:\.self) { index in
                let on = options[index].0 == selection
                Button { selection = options[index].0 } label: {
                    Text(options[index].1).font(.system(size:12,weight:.medium)).lineLimit(1)
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .padding(.horizontal,8).frame(maxWidth:.infinity).frame(height:25)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius:7,style:.continuous).fill(Color.primary.opacity(0.11))
                                    .matchedGeometryEffect(id:"choice",in:marker)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }.padding(2).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9,style:.continuous))
            .opacity(enabled ? 1 : 0.45)
            .animation(reduced ? nil : .easeOut(duration:0.16),value:selection)
            .accessibilityElement(children:.contain).accessibilityLabel(title)
    }
}
extension View {
    func benchSurface() -> some View { modifier(BenchSurface()) }
}
