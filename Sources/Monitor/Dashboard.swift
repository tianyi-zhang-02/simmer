import SwiftUI
import Charts
import WidgetCore

final class MonitorModel: ObservableObject {
    let downloads = Downloads()
    @Published var sample = Snapshot()
    @Published var points = [Point]()
    @Published var issues = [Issue]()
    @Published var historyError = false
    @Published var hours = 24
    @Published var notifications = UserDefaults.standard.bool(forKey: "notifications")
    @Published var notice = ""
    @Published var presentation = 0
    @Published var page = 0
    @Published var active = false
    @Published var resourceTab = 0
    var trackPID: Int32?
    var toggle: () -> Void = {}
    @Published var appearance = Config()
    @Published var settingsOpen = false
    @Published var historyRun:Experiment?
    // Which reading Overview's chart shows. The machine tiles can change it.
    @Published var historyMetric = 0
    @Published var comparing = false
    // What the action beside a page's title asks of that page, which holds the sheet for it.
    enum PageAction { case trackRun, importLogs, cloud, addFolder }
    @Published var pageAction: PageAction?
    // A run to show in Experiments with its line open. Going to a run opens nothing over the page.
    @Published var focusRun: String?
    // A run whose training curves are asked for, from whichever page.
    @Published var curvesRun: Experiment?
    // The pet opened into the full card.
    @Published var petOpen = false
    var saveAppearance: (Config, Config) throws -> Void = { _,_ in throw ResourceError("Settings are unavailable in preview mode.") }
    var edit: () -> Void = {}
}

private func percent(_ value: Double?) -> String {
    value.map { String(format: "%.1f%%", $0) } ?? "—"
}
private func memory(_ bytes: UInt64?) -> String {
    bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .decimal) } ?? "—"
}

// The range a history is read over, as a row of small pills.
struct RangePills: View {
    @Binding var minutes: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var marker
    private let ranges = [15, 60, 1440, 10080]
    private let captions = ["15m", "1h", "24h", "7d"]
    private let spoken = ["15 minutes", "1 hour", "24 hours", "7 days"]
    var body: some View {
        HStack(spacing: 2) {
            ForEach(ranges.indices, id: \.self) { i in
                Button { minutes = ranges[i] } label: {
                    Text(captions[i]).font(.system(size: 12, weight: .medium)).frame(width: 39, height: 25)
                        .background {
                            if minutes == ranges[i] {
                                RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.1)).matchedGeometryEffect(id: "period", in: marker)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(spoken[i]).accessibilityAddTraits(minutes == ranges[i] ? .isSelected : [])
            }
        }.animation(reduced || checkReducedMotion ? nil : .benchNavigation, value: minutes)
    }
}

private struct Trend: View {
    let points: [Point]
    let app: String?
    var presentation = 0
    // The machine's page picks the reading with its tiles and sets the range in its own heading.
    // Anywhere else the chart carries both switches itself.
    var chosen: Binding<Int>? = nil
    var range: Binding<Int>? = nil
    @State private var ownMinutes = 60
    @State private var ownMetric = 0
    @State private var hover: Date?
    @Environment(\.benchPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var marker
    private var minutes: Int { range?.wrappedValue ?? ownMinutes }
    // GPU and swap belong to the machine. For one application the chart falls back to its CPU.
    private var metric: Int {
        let picked = chosen?.wrappedValue ?? ownMetric
        return app != nil && picked > 1 ? 0 : picked
    }
    static func color(_ metric: Int, _ palette: BenchPalette) -> Color { [palette.local, palette.remote, palette.accent, .orange][metric] }
    private var color: Color { Self.color(metric, palette) }
    private var gb: Bool { metric == 3 || (metric == 1 && app != nil) }

    private func value(_ point: Point) -> Double? {
        let row = app.map { point.apps[$0] } ?? point.system
        switch metric {
        case 0: return row?.cpu
        case 1: return row?.memory
        case 2: return point.gpu
        default: return point.swap
        }
    }
    private func format(_ number: Double) -> String {
        gb ? String(format: "%.2f GB", number) : percent(number)
    }

    var body: some View {
        let cutoff = Date().addingTimeInterval(-Double(minutes * 60))
        let rows = points.filter { $0.date >= cutoff && value($0) != nil }
        var segment = 0
        let segments = rows.indices.map { i -> Int in
            if i > 0 && rows[i].date.timeIntervalSince(rows[i-1].date) > 125 { segment += 1 }
            return segment
        }
        let peak = rows.compactMap(value).max() ?? 0
        let selected = hover.flatMap { date in rows.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) } } ?? rows.last
        VStack(alignment: .leading, spacing: 12) {
            if chosen == nil || range == nil {
                HStack(spacing: 17) {
                    if chosen == nil {
                        ForEach(app == nil ? [0, 1, 2, 3] : [0, 1], id: \.self) { i in
                            Button { ownMetric = i } label: {
                                Text(["CPU", "Memory", "GPU", "Swap"][i]).font(.system(size: 13, weight: .semibold)).frame(height: 30)
                                    .foregroundStyle(metric == i ? Color.primary : Color.secondary)
                                    .overlay(alignment: .bottom) {
                                        if metric == i { Capsule().frame(height: 2).matchedGeometryEffect(id: "metric", in: marker) }
                                    }
                            }.buttonStyle(.plain).accessibilityAddTraits(metric == i ? .isSelected : [])
                        }
                    }
                    Spacer()
                    if range == nil { RangePills(minutes: $ownMinutes) }
                }.animation(reduced || checkReducedMotion ? nil : .benchNavigation, value: metric)
            }
            if let selected, let current = value(selected) {
                HStack {
                    Text(format(current)).font(.title2.weight(.semibold)).monospacedDigit()
                    Text(selected.date, format: .dateTime.month().day().hour().minute().second()).foregroundStyle(.secondary)
                    Spacer()
                    Text("Peak  " + format(peak)).foregroundStyle(.secondary)
                }
                Chart(Array(rows.enumerated()), id: \.element.date) { index, row in
                    if let n = value(row) {
                        LineMark(x: .value("Time", row.date), y: .value("Usage", n), series: .value("Segment", segments[index]))
                            .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2))
                        if row.date == selected.date || rows.count <= 60 {
                            PointMark(x: .value("Time", row.date), y: .value("Usage", n)).foregroundStyle(color).symbolSize(row.date == selected.date ? 38 : 10)
                        }
                    }
                }
                .chartYScale(domain: 0...max(gb ? 0.1 : 100, peak * 1.05))
                .chartXScale(domain: cutoff...Date(), range: .plotDimension(startPadding: 36, endPadding: 36))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) {
                        AxisGridLine()
                        AxisValueLabel(anchor: .top, collisionResolution: .greedy,
                                       horizontalSpacing: 6)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    if #available(macOS 14, *) {
                                        guard let frame = proxy.plotFrame else { return }
                                        hover = proxy.value(atX: location.x - geometry[frame].minX)
                                    } else {
                                        hover = proxy.value(atX: location.x - geometry[proxy.plotAreaFrame].minX)
                                    }
                                case .ended: hover = nil
                                }
                            }
                    }
                }.frame(minHeight: 95)
                    .enter("\(presentation)-\(metric)-\(minutes)-\(app ?? "")", after: 0.06, wipe: true)
            } else {
                Text("Waiting for a reading in this range…").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct Row: Identifiable {
    let id: String
    let name: String
    let detail: String
    let cpu: Double?
    let bytes: UInt64?
    let path: String?
    let pid: Int32?
}

// A table that sits on the app's own surface without the system's white and its striped rows.
private struct PlainTable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled)
        } else {
            content.scrollContentBackground(.hidden)
        }
    }
}

struct UsageCell: View {
    let text:String
    let share:Double
    let color:Color
    var body:some View {
        Text(text).monospacedDigit().lineLimit(1).frame(maxWidth:.infinity,alignment:.trailing)
            .padding(.horizontal,6).padding(.vertical,3)
            .background {
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius:4,style:.continuous)
                        .fill(color.opacity(0.18))
                        .frame(width:geo.size.width * min(1,max(0,share)))
                }
            }
    }
}

struct Dashboard: View {
    @ObservedObject var model: MonitorModel
    @State private var historyApp = ""
    @State private var machineMetric = 0
    @State private var machineMinutes = 60
    @State private var query = ""
    @State private var order = 0
    @State private var selection: String?
    @State private var quitTarget: NSRunningApplication?
    @State private var failure = false
    private var apps: Bool { model.page == 1 }

    private var rows: [Row] {
        var list: [Row]
        if apps {
            list = model.sample.apps.map { app in
                let name = URL(fileURLWithPath: app.id).deletingPathExtension().lastPathComponent
                return Row(id: app.id, name: name, detail: String(app.count), cpu: app.cpu,
                           bytes: app.bytes, path: app.id, pid: nil)
            }
        } else {
            list = model.sample.processes.map { task in
                Row(id: task.id, name: task.name, detail: String(task.pid), cpu: task.cpu,
                    bytes: task.bytes, path: task.app, pid: task.pid)
            }
        }
        if !query.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.detail == query ||
                ($0.path as NSString?)?.lastPathComponent.localizedCaseInsensitiveContains(query) == true }
        }
        return list.sorted { a, b in
            if order == 0 && a.bytes != b.bytes { return (a.bytes ?? 0) > (b.bytes ?? 0) }
            if order == 1 && a.cpu != b.cpu { return (a.cpu ?? -1) > (b.cpu ?? -1) }
            return a.name == b.name ? a.id < b.id : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    @Environment(\.colorScheme) private var scheme
    @ObservedObject var remote: Connections
    private var title: String {
        switch model.page {
        case 0: return "Overview"
        case 1, 2: return "This Mac"
        case 3: return ["Experiments","Models","Storage"][model.resourceTab]
        case 4: return "This Mac"
        default: return remote.selected
        }
    }
    private var watching: String {
        (model.active || remote.background) ? remote.selected : ""
    }

    var body: some View {
        let palette = BenchPalette(model.appearance.palette,dark:scheme == .dark)
        HStack(spacing: 0) {
            Sidebar(model: model, remote: remote) { page, sub in
                selection = nil
                query = ""
                model.resourceTab = sub
                model.page = page
            }
            // The edge is see-through by night, so it is laid on the paper and not on the bare window.
            Rectangle().fill(Hearth(scheme).line).background(Hearth(scheme).paper).frame(width:1)
            // The page's title has a bar of its own, with a line under it, so it is never read as
            // the first thing on the page below.
            VStack(spacing: 0) {
                HStack(spacing: 15) {
                    Text(title).font(.system(size: 22, weight: .semibold))
                    Spacer()
                    if model.page == 0 || model.page == 5 {
                        if remote.loading.contains(remote.selected) { ProgressView().controlSize(.small) }
                        Button {
                            remote.loadRuns()
                            Task { await remote.fetch() }
                        } label: { Image(systemName: "arrow.clockwise") }.help("Refresh")
                    }
                    // One main action beside the title, where the page has one.
                    if model.page == 3 && model.resourceTab == 0 {
                        // The ways a run gets here are one menu, and so is the tool an agent reports with.
                        let ways = ["Track a process…","Import logs…","W&B Cloud…","Copy CLI path"]
                        BenchMenu(title:"Add a run",value:"Add run",symbol:"plus",width:148,items:ways,primary:true) { index in
                            if index == 3 {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/monitorctl").path, forType: .string)
                            } else {
                                model.pageAction = [.trackRun,.importLogs,.cloud][index]
                            }
                        }.help("Track a process, import a training log, sync W&B, or copy the path of monitorctl for a run or an agent to report with")
                    }
                    if model.page == 3 && model.resourceTab == 1 {
                        Button { model.downloads.present() } label: {
                            Label("Download", systemImage: "arrow.down.to.line").font(.body.weight(.medium))
                        }.buttonStyle(BenchButton(primary:true))
                    }
                    if model.page == 3 && model.resourceTab == 2 && model.downloads.machine.isEmpty {
                        Button { model.pageAction = .addFolder } label: {
                            Label("Add Folder", systemImage: "folder.badge.plus").font(.body.weight(.medium))
                        }.buttonStyle(BenchButton(primary:true))
                    }
                    EventButton(remote:remote)
                    Button(action: model.toggle) {
                        Image(systemName: model.notifications ? "bell.fill" : "bell")
                    }.help(model.notifications ? "Alerts are on: you are told when a run nears its end and when it ends. Click to turn them off."
                           : "Alerts are off. Click to be told when a run nears its end and when it ends.")
                }.buttonStyle(BenchButton(icon:true)).font(.title3)
                    .padding(.horizontal, 20).frame(height: 58).background(Hearth(scheme).head)
                Rectangle().fill(Hearth(scheme).line).frame(height: 1)
                VStack(spacing: 14) {
                if !model.notice.isEmpty { Text(model.notice).foregroundStyle(.secondary) }
                if [1,2,4].contains(model.page) {
                    // This Mac's own pages: its load, and what is running on it.
                    HStack {
                        PageTabs(titles:["Summary","Applications","Processes"],page:Binding(get:{ model.page == 4 ? 0 : model.page },set:{ part in
                            selection = nil
                            query = ""
                            model.page = part == 0 ? 4 : part
                        }))
                        Spacer()
                    }.background(alignment:.bottom) { Divider() }.padding(.top,-10)
                }
                if model.page == 5 && remote.hasWSL {
                    // One PC with two systems on it. They are the two parts of that machine's page,
                    // and not a setting of the whole window.
                    HStack {
                        PageTabs(titles:["Windows",remote.snapshot?.hardware?.system ?? "WSL"],
                                 page:Binding(get:{ remote.windows ? 0 : 1 },set:{ remote.scope($0 == 0) }))
                        Spacer()
                    }.background(alignment:.bottom) { Divider() }.padding(.top,-10)
                }
                switch model.page {
                case 0: WorkspaceOverview(openApp: { id in
                    query = ""
                    order = 0
                    selection = id
                    model.page = 1
                }, model: model, remote: remote)
                case 3: ResourcesView(model: model, remote: remote, downloads: model.downloads)
                case 4: overview
                case 5: RemoteDetail(remote: remote)
                default: tasks.enter("\(model.presentation)-\(model.page)")
                }
                // What a machine's readings are made of is said on that machine's pages only.
                if model.page != 3 && model.page != 0 {
                    Divider()
                    HStack {
                        // A connected machine keeps its own history, on its own terms.
                        let kept = RemoteRecorder.shared.days
                        Text(model.page == 5 ? (kept == 0 ? "History of this session only" : "History kept for \(kept) days") + " · read every 15 seconds while it is selected"
                             : model.historyError ? "History unavailable" : model.hours == 0 ? "No history is kept" : "History kept for \(model.hours) h · one reading a minute")
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        if model.page == 0 && remote.live, let snap = remote.displayed {
                            Label("SSH · " + Date(timeIntervalSince1970:snap.timestamp).formatted(date:.omitted,time:.standard),systemImage:"clock")
                                .foregroundStyle(.secondary).help("Last remote reading")
                        } else if model.page == 5 { Text(remote.windows ? "Windows · memory is the working set · CPU is across all cores" : "Read over SSH, nothing on the host is changed · up to 100 processes").foregroundStyle(.secondary) }
                        else {
                            Button("Open Activity Monitor") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                            }.buttonStyle(BenchButton())
                        }
                    }
                }
                }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Hearth(scheme).paper)
        }.frame(minWidth: 950, minHeight: 685).tint(palette.accent)
        .environment(\.benchPalette,palette)
        .sheet(item:$model.historyRun) { run in
            ExperimentCharts(run:run,remote:remote,model:model).environment(\.benchPalette,palette)
        }
        .sheet(item:$model.curvesRun) { run in
            CompareRuns(runs:[run],training:true,remote:remote).environment(\.benchPalette,palette)
        }
        .sheet(isPresented:$model.settingsOpen) { AppearanceSheet(model:model) }
        .task(id: watching) {
            remote.loadRuns()
            guard !watching.isEmpty else { return }
            remote.pollIfNeeded(dashboard:model.active)
        }
        .task(id: model.active && model.page == 0) {
            guard model.active && model.page == 0 else { return }
            while !Task.isCancelled {
                remote.loadRuns()
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            }
        }
        .alert("Quit \(quitTarget?.localizedName ?? "application")?", isPresented: Binding(
            get: { quitTarget != nil }, set: { if !$0 { quitTarget = nil } }
        ), presenting: quitTarget) { target in
            Button("Cancel", role: .cancel) {}
            Button("Request Quit", role: .destructive) {
                if !target.isTerminated && !target.terminate() { failure = true }
            }
        } message: { _ in Text("Save your work first. The app may ask for confirmation.") }
        .alert("The app did not accept the quit request.", isPresented: $failure) { Button("OK") {} }
    }

    private var historyNames: [String] {
        var names = Set<String>()
        if !historyApp.isEmpty { names.insert(historyApp) }
        for row in model.points { names.formUnion(row.apps.keys) }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var overview: some View {
        let palette = BenchPalette(model.appearance.palette,dark:scheme == .dark)
        let names = historyNames
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                let metrics: [Metric] = [.cpu, .memory, .gpu, .swap]
                ForEach(metrics.indices, id: \.self) { index in
                    let metric = metrics[index], picked = machineMetric == index
                    // A tile is also the chart's switch: the reading it shows is the one drawn below,
                    // in the color of its dot.
                    Button {
                        machineMetric = index
                        if index > 1 { historyApp = "" }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Circle().fill(picked ? Trend.color(index, palette) : Color.primary.opacity(0.14)).frame(width: 7, height: 7)
                                Text(metric.label).foregroundStyle(picked ? Color.primary : Color.secondary)
                            }
                            Text(model.sample.display(metric)).font(.title.weight(.medium)).monospacedDigit()
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(7).contentShape(Rectangle())
                    }.buttonStyle(RowButton(reach: 0)).padding(6)
                        .benchSurface()
                        .help("Show " + metric.label + " in the chart").accessibilityAddTraits(picked ? .isSelected : [])
                        .enter(model.presentation, after: Double(index) * 0.06)
                }
            }
            // The history is a sheet of its own, as on Overview: its heading, a line, the chart.
            VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("History").font(.headline)
                BenchMenu(title: "Source", value: historyApp.isEmpty ? "Entire Mac" : (historyApp as NSString).deletingPathExtension,
                          symbol: "square.stack.3d.up", width: 220,
                          items: ["Entire Mac"] + names.map { ($0 as NSString).deletingPathExtension }) { index in
                    historyApp = index == 0 ? "" : names[index - 1]
                    // One application has no GPU or swap reading of its own.
                    if index != 0 && machineMetric > 1 { machineMetric = 0 }
                }
                Spacer()
                RangePills(minutes: $machineMinutes)
            }
            SheetRule()
            Trend(points: model.points, app: historyApp.isEmpty ? nil : historyApp, presentation: model.presentation,
                  chosen: $machineMetric, range: $machineMinutes).id(historyApp)
            }.padding(.horizontal, 17).padding(.vertical, 12).benchSurface()
                .enter(model.presentation, after: 0.12)
            if model.issues.isEmpty {
                Label { Text("No active resource alerts").foregroundStyle(.secondary) }
                    icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.sage) }
            }
            ForEach(model.issues, id: \.self) { issue in
                Button { model.page = issue == .pressure ? 1 : 2; order = issue == .pressure ? 0 : 1 } label: {
                    Label(issue.advice, systemImage: "exclamationmark.triangle.fill")
                }.buttonStyle(BenchButton(quiet: true, accent: .orange)).padding(.leading, -13)
            }
        }
    }

    private var tasks: some View {
        let list = rows
        let palette = BenchPalette(model.appearance.palette,dark:scheme == .dark)
        let ram = max(1,Double(list.compactMap(\.bytes).max() ?? 0))
        let cpu = max(1,list.compactMap(\.cpu).max() ?? 0)
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                ResourceSearch(prompt: apps ? "Search applications" : "Search processes, apps or PID", query: $query)
                let orders = ["Memory", "CPU", "Name"]
                BenchMenu(title: "Sort by", value: orders[order], symbol: "arrow.up.arrow.down", width: 140, items: orders) { order = $0 }
                Text("\(list.count)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 28, alignment: .trailing)
            }
            Table(list, selection: $selection) {
                TableColumn(apps ? "Application" : "Process") { row in
                    HStack {
                        if apps, let path = row.path {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 22, height: 22)
                        }
                        Text(row.name).lineLimit(1)
                    }
                }
                TableColumn(apps ? "Processes" : "PID") { Text($0.detail) }.width(80)
                TableColumn("CPU") { row in
                    UsageCell(text:percent(row.cpu),share:(row.cpu ?? 0)/cpu,color:palette.accent)
                        .help("100% is one core. Bars compare CPU usage with the highest value in this list.")
                }.width(105)
                TableColumn("Memory") { row in
                    UsageCell(text:memory(row.bytes),share:Double(row.bytes ?? 0)/ram,color:palette.local)
                        .help("Bars compare memory with the highest value in this list.")
                }.width(125)
            }.id(model.page).modifier(PlainTable()).frame(minHeight: 150).padding(.horizontal, 3).benchSurface()
            if let row = list.first(where: { $0.id == selection }) {
                HStack {
                    Text(row.name).font(.headline).lineLimit(1)
                    Spacer()
                    if let pid = row.pid, row.bytes != nil, pid > 1, pid != getpid() {
                        Button("Track Run…") {
                            model.trackPID = pid
                            model.resourceTab = 0
                            model.page = 3
                        }
                    }
                    if let path = row.path {
                        if let target = NSWorkspace.shared.runningApplications.first(where: {
                            $0.bundleURL?.path == path && $0.activationPolicy == .regular
                        }) {
                            Button("Show App") { target.activate(options: [.activateAllWindows]) }
                            Button("Quit App…") { quitTarget = target }
                        }
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                    }
                }.buttonStyle(BenchButton())
                if apps {
                    Trend(points: model.points, app: (row.id as NSString).lastPathComponent).frame(height: 178).enter(row.id)
                }
            }
            Text("Bars compare each column’s values. 100% CPU = one core. A dash indicates unavailable data.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
