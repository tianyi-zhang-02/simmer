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
    @State private var pane = CommandLine.arguments.contains("--check-display") ? 1 : 0
    @State private var panels: [OverviewBlock]
    @State private var hidden: Set<OverviewBlock>
    @State private var fields: Set<RunField>
    @State private var cardRuns: Int
    @State private var menuBar: Bool
    @State private var style: WidgetStyle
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
        let shown = model.appearance.overview
        _panels = State(initialValue:shown + OverviewBlock.allCases.filter { !shown.contains($0) })
        _hidden = State(initialValue:Set(OverviewBlock.allCases).subtracting(shown))
        _fields = State(initialValue:Set(model.appearance.runLine))
        _cardRuns = State(initialValue:model.appearance.widgetRuns)
        _menuBar = State(initialValue:model.appearance.menuBarRun)
        _style = State(initialValue:model.appearance.widgetStyle)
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
        var edited = original
        edited.theme = mode
        edited.palette = colors
        edited.remoteHistoryDays = days
        edited.overview = panels.filter { !hidden.contains($0) }
        edited.runLine = lineFields
        edited.widgetRuns = cardRuns
        edited.menuBarRun = menuBar
        edited.widgetStyle = style
        do { try model.saveAppearance(original,edited); dismiss() }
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
            Text(days == 0 ? "Keep readings in memory only until Simmer quits." :
                    "Save CPU, memory, GPU and VRAM on this Mac for all SSH hosts.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }

    @ViewBuilder private var looks: some View {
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
        Text(valid ? "Simmer adjusts contrast for light and dark surfaces." : "Enter six hexadecimal digits for each color.").font(.callout).foregroundStyle(.secondary)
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
    }

    private let panelNames:[OverviewBlock:(String,String)] = [.runs:("Running experiments","flask"),.machines:("Machines","server.rack"),
                                                     .history:("History chart","chart.xyaxis.line"),.activity:("Activity","list.bullet")]
    private let fieldNames:[RunField:String] = [.progress:"Progress",.left:"Time left",.finish:"Expected finish",.margin:"± Margin",.updated:"Age of last log"]
    // Fields keep the order they already have. A newly ticked one goes last.
    private var lineFields:[RunField] {
        original.runLine.filter(fields.contains) + RunField.allCases.filter { fields.contains($0) && !original.runLine.contains($0) }
    }
    // What is shown, and in what order. Nothing here changes what Bench records.
    @ViewBuilder private var display: some View {
        Text("Overview").font(.headline)
        VStack(spacing:2) {
            ForEach(panels.indices,id:\.self) { i in
                let panel = panels[i]
                HStack(spacing:8) {
                    Toggle(isOn:Binding(get:{ !hidden.contains(panel) },set:{ on in
                        if on { hidden.remove(panel) } else if panels.count - hidden.count > 1 { hidden.insert(panel) }
                    })) { Label(panelNames[panel]!.0,systemImage:panelNames[panel]!.1) }.toggleStyle(.checkbox)
                    Spacer()
                    Button { panels.swapAt(i,i-1) } label: { Image(systemName:"chevron.up") }
                        .disabled(i == 0).help("Move up").accessibilityLabel("Move " + panelNames[panel]!.0 + " up")
                    Button { panels.swapAt(i,i+1) } label: { Image(systemName:"chevron.down") }
                        .disabled(i == panels.count-1).help("Move down").accessibilityLabel("Move " + panelNames[panel]!.0 + " down")
                }.frame(height:30).buttonStyle(.borderless)
            }
        }
        Text("Blocks appear in this order. The page scrolls when they do not all fit.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Divider()
        Text("What a run's line shows").font(.headline)
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),alignment:.leading),count:3),alignment:.leading,spacing:8) {
            ForEach(RunField.allCases,id:\.self) { field in
                Toggle(fieldNames[field]!,isOn:Binding(get:{ fields.contains(field) },set:{ on in
                    if on { fields.insert(field) } else if fields.count > 1 { fields.remove(field) }
                })).toggleStyle(.checkbox)
            }
        }
        if let sample = Forecast.estimate([Forecast.Sample(0,0.31),Forecast.Sample(2400,0.62)],observed:Date().addingTimeInterval(-40),basis:"epochs") {
            Text(sample.line(now:Date(),alive:true,fields:lineFields)).monospacedDigit()
                .padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:30,alignment:.leading)
                .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:8))
        }
        Text("A warning, such as a lost connection or a run past its estimate, always shows in full.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Divider()
        HStack {
            Text("Floating widget").font(.headline)
            Spacer()
            let styles = ["Pet","Card"]
            BenchMenu(title:"Floating widget style",value:style == .pet ? "Pet" : "Card",symbol:style == .pet ? "flame" : "rectangle.portrait",
                      width:166,items:styles) { style = $0 == 0 ? .pet : .card }
        }
        Text(style == .pet ? "A small flame that grows as the run gets on. Click it for the details, double-click for the card."
             : "The card of gauges, always open.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        HStack {
            Text("Runs shown on the card").font(.headline)
            Spacer()
            let counts = ["No runs","1 run","2 runs","3 runs"]
            BenchMenu(title:"Runs on the desktop card",value:counts[cardRuns],symbol:"flask",width:166,items:counts) { cardRuns = $0 }
        }
        HStack {
            Text("Menu bar").font(.headline)
            Spacer()
            Toggle("Time left for the next run",isOn:$menuBar).toggleStyle(BenchSwitch())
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
            HStack(spacing:3) {
                ForEach(["Appearance","Display"].indices,id:\.self) { i in
                    Button { pane = i } label: {
                        Text(["Appearance","Display"][i]).font(.callout.weight(.medium)).frame(maxWidth:.infinity).frame(height:29)
                            .background(Color.primary.opacity(pane == i ? 0.12 : 0),in:RoundedRectangle(cornerRadius:8))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(pane == i ? .isSelected : [])
                }
            }.padding(3).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:10))
            if pane == 0 { looks } else { display }
            if !error.isEmpty { Text(error).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                if pane == 0 {
                    Button("Reset colors") { mode = .system; colors = Config().palette }.buttonStyle(BenchButton(quiet:true))
                } else {
                    Button("Reset display") {
                        let base = Config()
                        panels = base.overview
                        hidden = []
                        fields = Set(base.runLine)
                        cardRuns = base.widgetRuns
                        menuBar = base.menuBarRun
                        style = base.widgetStyle
                    }.buttonStyle(BenchButton(quiet:true))
                }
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
            .background(Paper())
            .tint(palette.accent).environment(\.colorScheme,dark ? .dark : .light)
    }
}
