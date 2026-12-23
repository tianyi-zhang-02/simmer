import SwiftUI
import WidgetCore

struct AppearanceSheet: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.dismiss) private var dismiss
    @State private var days: Int
    @State private var confirmRetention = false
    @State private var mode: Theme
    @State private var colors: [String]
    @State private var error = ""
    @State private var original: Config
    @Namespace private var modeMarker
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var valid:Bool { colors.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isHexDigit) } }
    private let names = ["Mist","Ocean","Pine","Iris"]
    private let presets = [Config().palette,["277ACF","178A94","8963DC"],["258269","C58729","417ED0"],["8759C6","D55E76","168D87"]]
    init(model:MonitorModel) {
        self.model = model
        _original = State(initialValue:model.appearance)
        _days = State(initialValue:model.appearance.remoteHistoryDays)
        _mode = State(initialValue:model.appearance.theme)
        _colors = State(initialValue:model.appearance.palette)
    }
    private var dark: Bool { mode == .dark || (mode == .system && NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua) }
    private func preset(_ i:Int) -> some View {
        let selected = colors == presets[i]
        return Button { colors = presets[i] } label: {
            VStack(spacing:8) {
                HStack(spacing:-3) {
                    ForEach(0..<3,id:\.self) { j in
                        Circle().fill(BenchPalette.ink(presets[i][j],dark:dark)).frame(width:18,height:18)
                    }
                }
                Text(names[i]).font(.callout.weight(.medium))
            }.frame(maxWidth:.infinity).frame(height:68)
                .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(selected ? BenchPalette.ink(colors[0],dark:dark) : .clear,lineWidth:1.5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func colorRow(_ title:String,_ i:Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            HStack(spacing:3) {
                Text("#").foregroundStyle(.secondary)
                TextField("HEX",text:Binding(get:{ colors[i] },set:{ text in
                    colors[i] = String(text.uppercased().filter(\.isHexDigit).prefix(6))
                })).textFieldStyle(.plain).frame(width:56).accessibilityLabel(title + " hex")
            }.font(.system(.callout,design:.monospaced))
                .padding(.horizontal,8).frame(height:26)
                .background(Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:7))
            ColorPicker(title,selection:Binding(get:{ BenchPalette.raw(colors[i]) },set:{ colors[i] = BenchPalette.hex($0) }),supportsOpacity:false)
                .labelsHidden().frame(width:42,height:24)
                .overlay {
                    RoundedRectangle(cornerRadius:7).fill(BenchPalette.raw(colors[i]))
                        .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(Color.primary.opacity(0.12)))
                        .allowsHitTesting(false)
                }.clipShape(RoundedRectangle(cornerRadius:7)).help("Choose " + title.lowercased() + " color")
        }.frame(height:27)
    }
    private func period(_ n:Int) -> String {
        n == 0 ? "Session only" : n == 1 ? "1 day" : "\(n) days"
    }
    private func apply() {
        do { try model.saveAppearance(original,mode,colors,days); dismiss() }
        catch { self.error = error.localizedDescription }
    }
    private var retention: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("Remote history").font(.headline)
                Spacer()
                let options = Array(Set([0,1,3,7,14,30,original.remoteHistoryDays])).sorted()
                BenchMenu(title:"Keep remote history",value:period(days),symbol:"clock",width:166,
                          items:options.map(period)) { days = options[$0] }
            }
            Text(days == 0 ? "Keep readings in memory only until Bench quits." :
                    "Save CPU, memory, GPU and VRAM on this Mac for all SSH hosts.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }

    var body: some View {
        let palette = BenchPalette(colors,dark:dark)
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Settings").font(.title2.bold())
                Spacer()
                Button("Edit JSON…") { dismiss(); model.edit() }.buttonStyle(.link)
            }
            HStack {
                Text("Mode")
                Spacer()
                HStack(spacing:3) {
                    ForEach([Theme.system,.light,.dark],id:\.self) { choice in
                        Button {
                            withAnimation(reduced ? nil : .benchNavigation) { mode = choice }
                        } label: {
                            Text(choice.rawValue.capitalized).font(.callout.weight(.medium))
                                .frame(width:68,height:29)
                                .background {
                                    if mode == choice {
                                        RoundedRectangle(cornerRadius:8).fill(Color.primary.opacity(0.12))
                                            .matchedGeometryEffect(id:"mode",in:modeMarker)
                                    }
                                }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(mode == choice ? .isSelected : [])
                    }
                }.padding(3).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:10))

            }
            Divider()
            Text("Palette").font(.headline)
            HStack(spacing:10) { ForEach(0..<4,id:\.self) { preset($0) } }
            VStack(spacing:6) {
                colorRow("Accent",0)
                colorRow("This Mac",1)
                colorRow("Remote",2)
            }
            Text(valid ? "Bench adjusts contrast for light and dark surfaces." : "Enter six hexadecimal digits for each color.").font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Task states").font(.headline)
                Spacer()
                TaskBadge(state:"Running")
                TaskBadge(state:"Paused")
                TaskBadge(state:"Failed")
            }
            Divider()
            retention
            Text("Tracked experiments have separate archives. Clear them from each run’s History.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !error.isEmpty { Text(error).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Button("Reset colors") { mode = .system; colors = Config().palette }.buttonStyle(BenchButton(quiet:true))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(BenchButton())
                Button("Apply") {
                    if days < original.remoteHistoryDays { confirmRetention = true } else { apply() }
                }.keyboardShortcut(.defaultAction).buttonStyle(BenchButton(primary:true)).disabled(!valid)
            }.padding(.top,6)
        }.padding(22).frame(width:470)
            .alert("Shorten remote history?",isPresented:$confirmRetention) {
                Button("Cancel",role:.cancel) {}
                Button("Apply and clear",role:.destructive) { apply() }
            } message: {
                Text(days == 0 ? "All saved remote device readings will be deleted from this Mac. Local history is unchanged." :
                        "Saved readings older than " + period(days) + " will be deleted for all remote machines. Local history is unchanged.")
            }
            .background(ZStack { Color(nsColor:.windowBackgroundColor); palette.accent.opacity(0.035) })
            .tint(palette.accent).environment(\.colorScheme,dark ? .dark : .light)
    }
}
