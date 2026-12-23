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
    @Published var comparing = false
    var saveAppearance: (Config, Theme, [String], Int) throws -> Void = { _,_,_,_ in throw ResourceError("Settings are unavailable in preview mode.") }
    var edit: () -> Void = {}
}

private func percent(_ value: Double?) -> String {
    value.map { String(format: "%.1f%%", $0) } ?? "—"
}
private func memory(_ bytes: UInt64?) -> String {
    bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .decimal) } ?? "—"
}

private struct Trend: View {
    let points: [Point]
    let app: String?
    var presentation = 0
    @State private var minutes = 60
    @State private var metric = 0
    @State private var hover: Date?
    @Environment(\.benchPalette) private var palette
    private var color: Color { [palette.local, palette.remote, palette.accent, .orange][metric] }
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
            HStack {
                Picker("Metric", selection: $metric) {
                    Text("CPU").tag(0)
                    Text("Memory").tag(1)
                    if app == nil {
                        Text("GPU").tag(2)
                        Text("Swap").tag(3)
                    }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: app == nil ? 310 : 180)
                Spacer()
                Picker("Range", selection: $minutes) {
                    Text("15 min").tag(15)
                    Text("1 hour").tag(60)
                    Text("24 hours").tag(1440)
                    Text("7 days").tag(10080)
                }.labelsHidden().frame(width: 114)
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
        case 1: return "Applications"
        case 2: return "Processes"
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
            Divider()
            VStack(spacing: 14) {
                HStack(spacing: 15) {
                    Text(title).font(.system(size: 25, weight: .semibold))
                    Spacer()
                    if model.page == 0 || model.page == 5 {
                        if remote.hasWSL { ScopeSwitch(remote:remote) }
                        if remote.loading.contains(remote.selected) { ProgressView().controlSize(.small) }
                        Button {
                            remote.loadRuns()
                            Task { await remote.fetch() }
                        } label: { Image(systemName: "arrow.clockwise") }.help("Refresh")
                    }
                    if model.page == 3 && model.resourceTab == 1 {
                        Button { model.downloads.present() } label: {
                            Label("Download", systemImage: "arrow.down.to.line").font(.body.weight(.medium))
                        }.buttonStyle(BenchButton(primary:true))
                    }
                    EventButton(remote:remote)
                    Button(action: model.toggle) {
                        Image(systemName: model.notifications ? "bell.fill" : "bell")
                    }.help(model.notifications ? "Disable alerts" : "Enable alerts")
                }.buttonStyle(BenchButton(icon:true)).font(.title3)
                if !model.notice.isEmpty { Text(model.notice).foregroundStyle(.secondary) }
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
                if model.page != 3 {
                    Divider()
                    HStack {
                        Text(model.historyError ? "History unavailable" : model.hours == 0 ? "Live only" : "Local history · \(model.hours) h · 1 min samples")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.page == 0 && remote.live, let snap = remote.displayed {
                            Label("SSH · " + Date(timeIntervalSince1970:snap.timestamp).formatted(date:.omitted,time:.standard),systemImage:"clock")
                                .foregroundStyle(.secondary).help("Last remote reading")
                        } else if model.page == 5 { Text(remote.windows ? "Windows · RAM working set · CPU across all cores" : "Read-only SSH · up to 100 tasks").foregroundStyle(.secondary) }
                        else {
                            Button("Open Activity Monitor") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                            }.buttonStyle(BenchButton())
                        }
                    }
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background {
                    scheme == .dark ? Color(white:0.125) : Color(white:0.988)
                    palette.accent.opacity(scheme == .dark ? 0.047 : 0.025)
                }
        }.frame(minWidth: 950, minHeight: 685).tint(palette.accent)
        .environment(\.benchPalette,palette)
        .sheet(item:$model.historyRun) { run in
            ExperimentCharts(run:run,remote:remote,model:model).environment(\.benchPalette,palette)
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
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                let metrics: [Metric] = [.cpu, .memory, .gpu, .swap]
                ForEach(metrics.indices, id: \.self) { index in
                    let metric = metrics[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(metric.label).foregroundStyle(.secondary)
                        Text(model.sample.display(metric)).rolling(model.sample.display(metric)).font(.title.weight(.medium)).monospacedDigit()
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
                        .benchSurface()
                        .enter(model.presentation, after: Double(index) * 0.06)
                }
            }
            HStack {
                Text("History").font(.headline)
                Spacer()
                Picker("Source", selection: $historyApp) {
                    Text("Entire Mac").tag("")
                    Divider()
                    ForEach(historyNames, id: \.self) { name in
                        Text((name as NSString).deletingPathExtension).tag(name)
                    }
                }.labelsHidden().frame(width: 220)
            }
            Trend(points: model.points, app: historyApp.isEmpty ? nil : historyApp, presentation: model.presentation).id(historyApp)
                .enter(model.presentation, after: 0.12)
            Divider()
            if model.issues.isEmpty {
                Label("No active resource alerts", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            ForEach(model.issues, id: \.self) { issue in
                Button { model.page = issue == .pressure ? 1 : 2; order = issue == .pressure ? 0 : 1 } label: {
                    Label(issue.advice, systemImage: "exclamationmark.triangle.fill")
                }.buttonStyle(.link)
            }
        }
    }

    private var tasks: some View {
        let list = rows
        let palette = BenchPalette(model.appearance.palette,dark:scheme == .dark)
        let ram = max(1,Double(list.compactMap(\.bytes).max() ?? 0))
        let cpu = max(1,list.compactMap(\.cpu).max() ?? 0)
        return VStack(spacing: 10) {
            HStack {
                TextField(apps ? "Search applications" : "Search processes, apps or PID", text: $query)
                    .textFieldStyle(.roundedBorder)
                Picker("Sort by", selection: $order) {
                    Text("Memory").tag(0)
                    Text("CPU").tag(1)
                    Text("Name").tag(2)
                }.frame(width: 175)
                Text("\(list.count)").monospacedDigit().foregroundStyle(.secondary)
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
            }.id(model.page).frame(minHeight: 150)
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
                }
                if apps {
                    Trend(points: model.points, app: (row.id as NSString).lastPathComponent).frame(height: 178).enter(row.id)
                }
            }
            Text("Bars compare each column’s values. 100% CPU = one core. A dash indicates unavailable data.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
