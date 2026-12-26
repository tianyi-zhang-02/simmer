import SwiftUI
import Charts
import WidgetCore

@MainActor final class Connections: ObservableObject {
    @Published var autoDiscover = UserDefaults.standard.object(forKey:"discoverTraining") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoDiscover,forKey:"discoverTraining")
            discoveryDue.removeAll()
            discoveryStatus.removeAll()
        }
    }
    var discoveryDue = [String:Date]()
    @Published var discoveryStatus = [String:String]()
    @Published var discovering = Set<String>()
    @Published var aliases = Remote.aliases()
    @Published var background = false
    @Published private(set) var widgetRemote = false
    private var due = Date.distantPast
    var machines:[String] {
        aliases.filter { saved.contains($0) || selected == $0 }
    }
    var widgetHost:String { selected.isEmpty ? machines.first ?? "" : selected }
    func showWidget(_ host:String) {
        guard host.isEmpty || aliases.contains(host) else { return }
        if !host.isEmpty && host != selected { select(host) }
        widgetRemote = !host.isEmpty
        pollIfNeeded(dashboard:false)
    }
    func pollIfNeeded(dashboard:Bool) {
        guard dashboard || background || widgetRemote || watchingExperiments, !selected.isEmpty,
              Date() >= due, !loading.contains(selected) else { return }
        let requested = selected
        due = Date().addingTimeInterval(15)
        Task { if selected == requested { await fetch() } }
    }
    @Published var choosing = false
    @Published var windowsSearch = ""
    @Published var hostSearch = ""
    @Published var selected = ""
    @Published var saved = UserDefaults.standard.stringArray(forKey: "savedSSH") ?? []
    init() {
        let args = CommandLine.arguments
        if Self.demo {
            // Screenshots meant for the public never carry real SSH aliases.
            aliases = ["gpu-box"]
            saved = ["gpu-box"]
            return
        }
        if let i = args.firstIndex(of: "--connect"), i + 1 < args.count, aliases.contains(args[i+1]) {
            selected = args[i+1]
            if !args.contains("--check") { select(selected) }
        } else if !args.contains("--check"), let last = UserDefaults.standard.string(forKey: "selectedSSH"), aliases.contains(last) {
            selected = last
        }
    }
    static let demo = CommandLine.arguments.contains("--check") && CommandLine.arguments.contains("--check-demo")
    @Published private var latest = [String: RemoteSnapshot]()
    @Published var failures: [String: String] = [:]
    @Published var loading = Set<String>()
    @Published var runs: [Experiment] = []
    @Published var registryError: String?
    var registryDue = Date.distantPast
    var missingCounts = [String:Int]()
    var saveRunMetrics = true
    @Published var endedRuns = Set<String>()
    var snapshot: RemoteSnapshot? { latest[selected] }
    private let checking = CommandLine.arguments.contains("--check")
    @Published private var preferences = [String:Bool]()
    var hasWSL:Bool {
        guard !selected.isEmpty else { return false }
        if let system = snapshot?.hardware?.system { return system.hasPrefix("WSL") }
        return !checking && UserDefaults.standard.object(forKey:"windowsView."+selected) != nil
    }
    var windows:Bool {
        guard hasWSL else { return false }
        if let preference = preferences[selected] { return preference }
        if !checking, let saved = UserDefaults.standard.object(forKey:"windowsView."+selected) as? Bool { return saved }
        return snapshot?.windows != nil
    }
    func scope(_ value:Bool) {
        guard hasWSL else { return }
        preferences[selected] = value
        if !checking { UserDefaults.standard.set(value,forKey:"windowsView."+selected) }
    }
    var historyHost:String { windows ? "windows:" + selected : selected }
    var scopeName:String { windows ? "Windows" : snapshot?.hardware?.system ?? "WSL" }
    var displayed:RemoteSnapshot? { windows ? snapshot?.windowsSnapshot : snapshot }
    var live:Bool { available && (!windows || snapshot?.windows != nil) }
    var windowsMissing:Bool { windows && available && snapshot?.windows == nil }
    var available: Bool { snapshot != nil && failures[selected] == nil && Date().timeIntervalSince1970 - (snapshot?.timestamp ?? 0) < 60 }
    func select(_ name: String) {
        if !name.isEmpty && !saved.contains(name) {
            saved.append(name)
            UserDefaults.standard.set(saved, forKey: "savedSSH")
        }
        if selected != name { windowsSearch = ""; background = false; due = .distantPast }
        if name.isEmpty { widgetRemote = false }
        selected = name
        UserDefaults.standard.set(name, forKey: "selectedSSH")
    }
    func fetch() async {
        let host = selected
        guard !host.isEmpty, aliases.contains(host), loading.insert(host).inserted else { return }
        defer { loading.remove(host) }
        due = Date().addingTimeInterval(15)
        do {
            let hardware = available ? snapshot?.hardware : nil
            let tracked = runs.filter { $0.monitoring && $0.remoteHost == host && !$0.windows }.compactMap(\.remotePID)
            let info = try await Task.detached(priority: .utility) { try Remote.read(host,cached:hardware,tracked:tracked) }.value
            guard selected == host else { return }
            remoteRuns(host:host,info:info)
            Events.shared.resource(host,info)
            let received = Date()
            RemoteRecorder.shared.record(DeviceReading(info,received:received),host:host)
            if let win = info.windowsSnapshot {
                RemoteRecorder.shared.record(DeviceReading(win,received:received),host:"windows:"+host)
            } else if snapshot?.windows != nil {
                RemoteRecorder.shared.record(DeviceReading(gap:received),host:"windows:"+host)
            }
            latest[host] = info
            if hasWSL && preferences[host] == nil && info.windows != nil { scope(windows) }
            failures[host] = nil
        } catch {
            guard selected == host else { return }
            if failures[host] == nil {
                let gap = DeviceReading(gap:Date())
                RemoteRecorder.shared.record(gap,host:host)
                if hasWSL { RemoteRecorder.shared.record(gap,host:"windows:"+host) }
            }
            failures[host] = error.localizedDescription
            remoteRuns(host:host,info:nil)
            Events.shared.connection(host,false)
        }
    }
    func job(_ run: Experiment) -> RemoteSnapshot.Job? {
        guard let host = run.remoteHost, host == selected, available else { return nil }
        let jobs = run.remoteIdentity?.hasPrefix("windows:") == true ? snapshot?.windows?.jobs : snapshot?.jobs
        return jobs?.first { $0.pid == run.remotePID && $0.identity == run.remoteIdentity && $0.trackable }
    }
    func status(_ run: Experiment) -> String {
        if run.monitoring && endedRuns.contains(run.historyKey) { return "ended" }
        guard run.remoteIdentity != nil, run.monitoring else { return run.status }
        return job(run) != nil ? run.state : "unverified"
    }
    func loadRuns() {
        // The finish-estimate preview keeps its fixtures instead of the real registry.
        if checking && CommandLine.arguments.contains("--check-forecast") { return }
        // A capture meant to be shared lists made-up runs.
        if Self.demo {
            if runs.isEmpty { runs = Demo.runs }
            return
        }
        do {
            let latest = try Registry.shared.experiments()
            if latest.count != runs.count || zip(latest,runs).contains(where:{ $0.id != $1.id || $0.updated != $1.updated }) { runs = latest }
            if registryError != nil { registryError = nil }
        }
        catch { registryError = error.localizedDescription }
    }
}

private func bytesText(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
}

private struct SidebarSelection: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    var active = false
    var status: Bool?
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.benchPalette) private var palette
    @State private var hovered = false

    var body: some View {
        Button(action:action) {
            HStack(spacing:11) {
                // The selected row's symbol is the one thing in the fire's color.
                let look = Hearth(scheme)
                Image(systemName:symbol)
                    .font(.system(size:14,weight:active ? .semibold : .medium))
                    .foregroundStyle(active ? look.gold : Color.primary.opacity(hovered ? 0.92 : 0.65))
                    .frame(width:18)
                Text(title).font(.system(size:13,weight:active ? .semibold : .regular))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                if let status {
                    Circle().fill(status ? Color.green : Color.secondary)
                        .frame(width:7,height:7)
                        .accessibilityLabel(status ? "Connected" : "Unavailable")
                }
            }
            .padding(.horizontal,12).frame(height:36)
            .background(Color.primary.opacity(hovered && !active ? 0.052 : 0),
                        in:RoundedRectangle(cornerRadius:10,style:.continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .anchorPreference(key:SidebarSelection.self,value:.bounds) { active ? $0 : nil }
        .onHover { hovered = $0 }
        .animation(reduced || checkReducedMotion ? nil : .easeOut(duration:0.12),value:hovered)
        .animation(reduced || checkReducedMotion ? nil : .easeOut(duration:0.16),value:active)
    }
}

struct Sidebar: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var remote: Connections
    let navigate: (Int, Int) -> Void
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    @Environment(\.benchPalette) private var palette
    private var dark: Bool { scheme == .dark }

    private var hosts: [String] {
        var visible = Array(remote.machines.prefix(4))
        if !remote.selected.isEmpty && !visible.contains(remote.selected) {
            if visible.count == 4 { visible.removeLast() }
            visible.append(remote.selected)
        }
        return visible
    }

    private func link(_ name:String,_ symbol:String,_ page:Int,_ sub:Int = 0) -> some View {
        let active = model.page == page && (page != 3 || model.resourceTab == sub)
        return SidebarRow(title:name,symbol:symbol,active:active) { navigate(page,sub) }
    }

    private func heading(_ title:String) -> some View {
        Text(title).font(.system(size:10,weight:.semibold)).tracking(0.6)
            .foregroundStyle(.secondary).padding(.leading,12).padding(.bottom,4)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:8) {
                Image(nsImage:Brand.face).resizable().interpolation(.high).frame(width:39,height:39)
                Text("Bench").font(.system(size:21,weight:.bold,design:.serif))
            }.padding(.leading,6).padding(.bottom,18)
            // Three groups by what one comes here to do: follow runs, look after what is on disk,
            // and look at a machine. What belongs to one machine is on that machine's page.
            heading("RUNS")
            link("Overview","house",0)
            link("Experiments","flask",3,0)
            heading("LIBRARY").padding(.top,18)
            link("Models","cube",3,1)
            link("Storage","externaldrive",3,2)
            heading("MACHINES").padding(.top,18)
            SidebarRow(title:"This Mac",symbol:"laptopcomputer",active:[1,2,4].contains(model.page)) { navigate(4,0) }
            ForEach(hosts,id:\.self) { host in
                let current = remote.selected == host
                SidebarRow(title:host,symbol:"server.rack",active:current && model.page == 5,
                           status:current ? remote.available : nil) {
                    if !current { remote.select(host) }
                    navigate(5,0)
                }.help(host)
            }
            SidebarRow(title:"Add Remote",symbol:"plus") {
                if !Connections.demo { remote.aliases = Remote.aliases() }
                remote.choosing = true
            }
            .popover(isPresented: $remote.choosing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Connect via SSH").font(.headline)
                    Text("Search ~/.ssh/config for a Linux host with Python 3 and a verified host key.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ResourceSearch(prompt:"Find SSH alias",query:$remote.hostSearch)
                    let names = remote.hostSearch.isEmpty ? remote.machines : remote.aliases.filter { $0.localizedCaseInsensitiveContains(remote.hostSearch) }
                    ScrollView {
                        VStack(alignment: .leading) {
                            if names.isEmpty { Text(remote.hostSearch.isEmpty ? "Search to add a machine" : "No matching host").foregroundStyle(.secondary) }
                            ForEach(names, id: \.self) { name in
                                Button(name) { remote.select(name); remote.choosing = false; navigate(5, 0) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 140)
                    if !remote.selected.isEmpty {
                        Button("Disconnect") { model.downloads.disconnect(remote.selected); model.downloads.machine = ""; remote.select(""); remote.choosing = false; navigate(0, 0) }
                    }
                }.padding(18).frame(width: 290).onDisappear { remote.hostSearch = "" }
            }
            Spacer()
            SidebarRow(title:"Settings",symbol:"gearshape") { model.settingsOpen = true }.keyboardShortcut(",",modifiers:.command)
        }
        // One persistent highlight follows the selected row's actual layout.
        // Only its position animates, so data refreshes cannot replay the slide.
        .backgroundPreferenceValue(SidebarSelection.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let rect = proxy[anchor]
                    let look = Hearth(scheme), shape = RoundedRectangle(cornerRadius:10,style:.continuous)
                    shape.fill(look.pick)
                        .frame(width:rect.width,height:rect.height)
                        .offset(x:rect.minX,y:rect.minY)
                        .animation(reduced || checkReducedMotion ? nil : .benchNavigation,value:rect.minY)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .padding(.horizontal,12).padding(.vertical,20).frame(width:192)
            .background(Hearth(scheme).side)
            // Command-1 to Command-6 follow the sidebar from top to bottom. The sixth is the
            // connected machine, when there is one.
            .background {
                let pages = [(0,0),(3,0),(3,1),(3,2),(4,0),(5,0)]
                ForEach(pages.indices,id:\.self) { i in
                    Button("") { if pages[i].0 != 5 || !remote.selected.isEmpty { navigate(pages[i].0,pages[i].1) } }
                        .keyboardShortcut(KeyEquivalent(Character(String(i+1))),modifiers:.command)
                }.opacity(0).accessibilityHidden(true)
            }
    }
}

private struct Block<Content: View>: View {
    let name: String
    let icon: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(name, systemImage: icon).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Divider()
            content()
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .benchSurface()
    }
}

private struct DeviceTile: View {
    let title:String
    let symbol:String
    let detail:String
    let state:String
    let warning:Bool
    let color:Color
    var memoryTitle = "Memory"
    let readings:[Double?]
    let footer:String
    // Which of the three readings the chart below is showing, and how to ask it for another.
    var charted:Int?
    var chart:((Int)->Void)?
    let open:()->Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    private func measurement(_ index:Int) -> some View {
        let value = readings[index]
        let display = value.map { String(format:"%.0f%%",$0) } ?? "—"
        let ink = (value ?? 0) >= 95 ? Color.sand : color
        return VStack(alignment:.leading,spacing:5) {
            Text(["CPU",memoryTitle,"GPU"][index]).font(.callout.weight(.medium))
                .foregroundStyle(charted == index ? Color.primary : Color.secondary)
            // A reading that changes on the timer changes at once. Rolling its digits redrew the
            // window for most of a second at every sample, which cost a tenth of a core.
            Text(display).font(.system(size:25,weight:.semibold)).monospacedDigit()
            GeometryReader { geo in
                Capsule().fill(ink.opacity(0.13)).overlay(alignment:.leading) {
                    Capsule().fill(ink).frame(width:geo.size.width*min(1,max(0,(value ?? 0)/100)))
                }
            }.frame(height:4)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    // The tile opens its machine. Where Overview has a chart, each reading is a button of its own
    // that puts that reading in the chart.
    var body: some View {
        let names = ["CPU",memoryTitle,"GPU"]
        VStack(alignment:.leading,spacing:0) {
            Button(action:open) {
                VStack(alignment:.leading,spacing:0) {
                    HStack(spacing:8) {
                        Image(systemName:symbol).foregroundStyle(color).font(.system(size:16,weight:.medium))
                        Text(title).font(.system(size:16,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength:4)
                        Circle().fill(warning ? Color.sand : color).frame(width:6,height:6)
                        Text(state).font(.callout.weight(.medium)).lineLimit(1)
                        Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(hovered ? .primary : .secondary)
                            .offset(x:hovered && !reduced && !checkReducedMotion ? 2 : 0)
                    }
                    Text(detail).font(.callout).foregroundStyle(.secondary).padding(.top,4).lineLimit(1)
                }.padding([.horizontal,.top],16).padding(.bottom,11).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            SheetRule(margin:0)
            if let chart {
                HStack(spacing:18) {
                    ForEach(0..<3,id:\.self) { index in
                        Button { chart(index) } label: { measurement(index).padding(.vertical,8).contentShape(Rectangle()) }
                            .buttonStyle(RowButton(reach:7)).help("Show " + names[index] + " in the chart")
                            .accessibilityLabel(names[index]).accessibilityAddTraits(charted == index ? .isSelected : [])
                    }
                }.padding(.horizontal,16).padding(.top,5)
            }
            Button(action:open) {
                VStack(alignment:.leading,spacing:0) {
                    if chart == nil { HStack(spacing:18) { ForEach(0..<3,id:\.self) { measurement($0) } }.padding(.vertical,13) }
                    Text(footer).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.82)
                }.padding([.horizontal,.bottom],16).padding(.top,chart == nil ? 0 : 5).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        // By night the tile carries no tint of its own until the pointer is on it.
        .background(LinearGradient(colors:[color.opacity(hovered ? 0.1 : 0),.clear],startPoint:.topLeading,endPoint:.bottomTrailing))
        .benchSurface().onHover { hovered = $0 }
        .animation(reduced || checkReducedMotion ? nil : .easeOut(duration:0.14),value:hovered)
    }
}

private struct ActivitySummary:View {
    @ObservedObject var model:MonitorModel
    @ObservedObject var remote:Connections
    @ObservedObject var downloads:Downloads
    @ObservedObject private var forecasts = RunForecasts.shared
    let openApp:(String)->Void
    // Overview already lists running experiments in their own block.
    var runsShown = false
    @State private var filter = 0
    @Environment(\.benchPalette) private var palette
    private var runs:[Experiment] {
        remote.runs.filter { (["running","queued","paused"].contains($0.state) && !remote.endedRuns.contains($0.historyKey)) ||
            ($0.state == "failed" && Date().timeIntervalSince($0.updated) < 86400) }
    }
    private var jobs:[Transfer] {
        downloads.jobs.filter { $0.active || $0.state == "Failed" || $0.state == "Review move" }
    }
    private func chip(_ label:String,_ index:Int) -> some View {
        Button { filter = index } label: {
            Text(label).font(.system(size:12,weight:.medium))
                .foregroundStyle(filter == index ? Color.primary : Color.secondary)
                .padding(.horizontal,9).frame(height:26)
                .background(Color.primary.opacity(filter == index ? 0.075 : 0),in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(filter == index ? .isSelected : [])
    }
    private func row(_ icon:String,_ name:String,_ source:String,_ value:String,_ state:String,share:Double? = nil,open:@escaping ()->Void) -> some View {
        Button(action:open) {
            HStack(spacing:10) {
                if share != nil {
                    Image(nsImage:NSWorkspace.shared.icon(forFile:icon)).resizable().frame(width:23,height:23)
                } else { Image(systemName:icon).frame(width:23).foregroundStyle(palette.accent) }
                Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:2)
                Text(source).frame(width:126,alignment:.leading).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Text(value).monospacedDigit().font(.callout).lineLimit(1).frame(width:176,alignment:.trailing)
                Group {
                    if let share {
                        Capsule().fill(palette.local.opacity(0.12)).frame(width:104,height:5)
                            .overlay(alignment:.leading) {
                                Capsule().fill(palette.local).frame(width:104*min(1,share),height:5)
                            }.help("Memory relative to the largest app")
                    }
                    else { TaskBadge(state:state) }
                }.frame(width:115,alignment:.trailing)
                Image(systemName:"chevron.right").foregroundStyle(.tertiary).font(.caption)
            }.padding(.horizontal,7).frame(height:31).contentShape(Rectangle())
        }.buttonStyle(RowButton(reach:0))
    }
    var body:some View {
        let experiments = runs
        let queue = jobs
        VStack(spacing:8) {
            HStack(spacing:3) {
                Text("Activity").font(.system(size:16,weight:.semibold))
                Spacer()
                chip("All",0)
                chip("Experiments  \(experiments.count)",1)
                chip("Transfers  \(queue.count)",2)
                chip("Apps",3)
            }
            SheetRule().padding(.top,3)
            if let error = remote.registryError { Text(error).font(.caption).foregroundStyle(.orange) }
            ScrollView {
                VStack(spacing:2) {
                    if (filter == 0 && !runsShown) || filter == 1 {
                        ForEach(experiments) { run in
                            let now = Date()
                            let estimate = forecasts.estimates[run.historyKey]?.brief(now:now,alive:RunForecasts.alive(run,remote,now))
                            row("flask",run.name,run.remoteHost ?? (run.pid == nil ? "Reported" : "This Mac"),
                                estimate ?? run.progress.map { "\($0)%" } ?? run.updated.formatted(.relative(presentation:.numeric)),remote.status(run)) {
                                model.resourceTab = 0; model.page = 3; model.historyRun = run
                            }
                        }
                        if filter == 1 && experiments.isEmpty {
                            Button("Track a run…") { model.resourceTab = 0; model.page = 3 }.buttonStyle(BenchButton()).padding(.top,18)
                        }
                    }
                    if filter == 0 || filter == 2 {
                        ForEach(queue) { job in
                            row(job.origin == nil ? "arrow.down.to.line" : "arrow.left.arrow.right",job.name,job.peer.isEmpty ? "This Mac" : job.peer,
                                job.bytes.map { diskSize($0.done)+" / "+diskSize($0.total) } ?? "—",
                                job.state == "Downloading" && job.origin != nil ? "Transferring" : job.state) {
                                downloads.expandedTask = job.id; downloads.page = 1; model.resourceTab = 1; model.page = 3
                            }
                        }
                        if filter == 2 && queue.isEmpty {
                            Button("Open transfers") { downloads.page = 1; model.resourceTab = 1; model.page = 3 }.buttonStyle(BenchButton()).padding(.top,18)
                        }
                    }
                    if filter == 0 || filter == 3 {
                        ForEach(model.sample.apps.prefix(5)) { app in
                            row(app.id,URL(fileURLWithPath:app.id).deletingPathExtension().lastPathComponent,
                                "This Mac",diskSize(Int64(app.bytes)) + " memory","",
                                share:Double(app.bytes)/max(1,Double(model.sample.apps.first?.bytes ?? 0))) { openApp(app.id) }
                        }
                    }
                }
            }.frame(height:97).padding(.horizontal,-7)   // a row's light under the pointer reaches past its text
        }.padding(.horizontal,17).padding(.vertical,13).benchSurface()
    }
}

struct WorkspaceOverview:View {
    let openApp:(String)->Void
    @ObservedObject var model:MonitorModel
    @ObservedObject var remote:Connections
    @Environment(\.benchPalette) private var palette
    // The tiles list CPU, memory and GPU. The chart lists memory first.
    // A tile shows CPU, memory and GPU. These are their places among the chart's tabs.
    private static let tabs = [2,3,0]
    private var charted:Int? { model.appearance.overview.contains(.history) ? Self.tabs.firstIndex(of:model.historyMetric) : nil }
    private var chart:((Int)->Void)? {
        guard model.appearance.overview.contains(.history) else { return nil }
        return { index in model.historyMetric = Self.tabs[index] }
    }
    private var localTile:some View {
        let machine = ProcessInfo.processInfo
        // A capture meant to be shared describes a stand-in machine.
        let installed = Connections.demo ? Demo.memory : machine.physicalMemory, cores = Connections.demo ? Demo.cores : machine.processorCount
        let ram = ByteCountFormatter.string(fromByteCount:Int64(installed),countStyle:.memory)
        let values = [Metric.cpu,.memory,.gpu].map { metric in model.sample.values[metric].map { $0*100 } }
        let memory = model.sample.values[.memory].map { String(format:"%.1f GiB",$0*Double(installed)/1073741824) } ?? "—"
        return DeviceTile(title:"This Mac",symbol:"laptopcomputer",detail:"\(cores) cores  ·  \(ram) memory",
                          state:model.issues.first?.label ?? "Details",warning:!model.issues.isEmpty,color:palette.local,
                          readings:values,footer:"RAM  \(memory) used     ·     Swap  \(model.sample.display(.swap))",
                          charted:charted,chart:chart) { model.page = 4 }
    }
    private var remoteTile:some View {
        let snap = remote.live ? remote.displayed : nil
        let gpu = snap?.gpus.first
        let ram:Double? = snap.flatMap { $0.ram > 0 ? Double($0.ramUsed)/Double($0.ram)*100 : nil }
        let values:[Double?] = [snap?.cpu,ram,gpu?.utilization.map(Double.init)]
        let state = remote.selected.isEmpty ? "Add remote" : remote.live ? remote.scopeName : remote.windowsMissing ? "Unavailable" : remote.loading.contains(remote.selected) ? "Connecting" : "Offline"
        let device = gpu?.name ?? snap?.host ?? (remote.selected.isEmpty ? "Choose a saved SSH host" : "Waiting for a fresh reading")
        let detail = device + (snap?.hardware?.installed.map { String(format:"  ·  %.0f GiB host",Double($0)/1073741824) } ?? "")
        var footer = "No live reading"
        if let used = gpu?.used, let total = gpu?.total, total > 0 {
            footer = String(format:"VRAM  %.1f / %.0f GiB",Double(used)/1024,Double(total)/1024)
            if let t = gpu?.temperature { footer += "     ·     \(t) °C" }
        } else if let snap { footer = "RAM  " + bytesText(snap.ramUsed) + " / " + bytesText(snap.ram) }
        return DeviceTile(title:remote.selected.isEmpty ? "Remote" : remote.selected,symbol:"server.rack",
                          detail:detail,state:state,warning:!remote.live,color:palette.remote,
                          memoryTitle:snap?.ramLabel ?? "Memory",readings:values,footer:footer,charted:charted,chart:chart) {
            if remote.selected.isEmpty { remote.choosing = true } else { model.page = 5 }
        }
    }
    // With no remote machine there is nothing to read out. Its place is a short invitation, and not
    // a tile of dashes as wide as the one that has readings.
    private var connect:some View {
        Button { remote.choosing = true } label: {
            VStack(alignment:.leading,spacing:7) {
                Image(systemName:"server.rack").font(.title3).foregroundStyle(.secondary)
                Text("No remote machine").font(.system(size:15,weight:.semibold))
                Text("Connect an SSH host to follow its GPU and the runs on it.").font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:4)
                Label("Add remote",systemImage:"plus").font(.system(size:12,weight:.semibold))
            }.padding(9).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).contentShape(Rectangle())
        }.buttonStyle(RowButton(reach:0)).padding(7).benchSurface().help("Connect a machine over SSH")
    }
    // The owner chooses the blocks and their order. The page scrolls when they do not all fit.
    var body:some View {
        let panels = model.appearance.overview
        ScrollView {
            VStack(spacing:14) {
                ForEach(panels,id:\.self) { panel in
                    switch panel {
                    case .runs:
                        RunsPanel(model:model,remote:remote).enter(model.presentation)
                    case .machines:
                        HStack(spacing:14) {
                            localTile.enter(model.presentation)
                            if remote.selected.isEmpty { connect.frame(width:232).enter(model.presentation,after:0.045) }
                            else { remoteTile.enter(model.presentation,after:0.045) }
                        }.fixedSize(horizontal:false,vertical:true)
                    case .history:
                        DeviceHistory(points:model.points,remote:remote,metric:$model.historyMetric)
                            .padding(.horizontal,17).padding(.vertical,12).benchSurface()
                    case .activity:
                        ActivitySummary(model:model,remote:remote,downloads:model.downloads,openApp:openApp,runsShown:panels.contains(.runs))
                            .frame(height:panels.count == 1 ? 420 : 186).enter(model.presentation,after:0.1)
                    }
                }
            }.padding(.bottom,2)
        }
    }
}

extension RemoteSnapshot {
    var ramLabel:String {
        guard let system = hardware?.system, system.hasPrefix("WSL") else { return "Memory" }
        return system + " RAM"
    }
    var ramLine:String { String(format:"%.1f / %.1f GiB",Double(ramUsed)/1073741824,Double(ram)/1073741824) }
}

private struct HardwarePanel: View {
    let info:RemoteSnapshot.Hardware
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Label(info.processor ?? "Processor unavailable",systemImage:"cpu").font(.headline)
                Spacer()
                if let threads = info.threads { Text("\(threads) logical CPUs") }
            }
            HStack(spacing:12) {
                Label(info.system,systemImage:"terminal").help(info.kernel)
                if let installed = info.installed {
                    Divider().frame(height:14)
                    let sizes = (info.modules ?? []).map { String(format:"%.0f",Double($0)/1073741824) }
                    Text(String(format:"Host RAM  %.0f GiB",Double(installed)/1073741824))
                        .help(sizes.joined(separator:" + ") + " GiB installed on Windows")
                } else if info.system.hasPrefix("WSL") { Text("Host RAM unavailable") }
                if let driver = info.driver { Divider().frame(height:14); Text("NVIDIA driver  " + driver) }
            }.foregroundStyle(.secondary)
        }.padding(15).benchSurface()
    }
}

struct ScopeSwitch:View {
    @ObservedObject var remote:Connections
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body:some View {
        HStack(spacing:2) {
            ForEach([true,false],id:\.self) { win in
                let active = remote.windows == win
                Button { remote.scope(win) } label: {
                    Text(win ? "Windows" : remote.snapshot?.hardware?.system ?? "WSL").font(.system(size:12,weight:.semibold))
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        .frame(width:79,height:27)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius:8,style:.continuous)
                                    .fill(Color.white.opacity(scheme == .dark ? 0.14 : 0.97))
                                    .shadow(color:.black.opacity(0.08),radius:2,y:1)
                                    .matchedGeometryEffect(id:"scope",in:indicator)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(3).background(Color.primary.opacity(0.067),in:RoundedRectangle(cornerRadius:11))
            .animation(reduced || checkReducedMotion ? nil : .benchNavigation,value:remote.windows)
            .help("Switch overview, history and desktop widget together")
    }
}

struct RemoteDetail: View {
    @Environment(\.benchPalette) private var palette
    @ObservedObject var remote: Connections
    @State private var search = ""
    @State private var trackingError = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let failure = remote.failures[remote.selected] { Text(failure).foregroundStyle(.orange) }
            if remote.windowsMissing {
                Text("Windows counters unavailable. Retrying automatically. WSL is still connected.").foregroundStyle(.secondary)
                Spacer()
            } else if remote.live, let snap = remote.displayed {
                HStack {
                    Text(snap.host).font(.headline)
                    Spacer()
                    Text("Last reading \(Date(timeIntervalSince1970: snap.timestamp), style: .time)").foregroundStyle(.secondary)
                }
                if let info = snap.hardware { HardwarePanel(info:info) }
                HStack {
                    Block(name: "CPU", icon: "cpu") { Text(snap.cpu.map { String(format:"%.1f%%",$0) } ?? "—") }
                    Block(name: snap.ramLabel, icon: "memorychip") { Text(snap.ramLine) }
                    Block(name: remote.windows ? (remote.snapshot?.windows?.drive ?? "") + " free" : "Home disk free", icon: "externaldrive") { Text(bytesText(snap.diskFree) + " / " + bytesText(snap.disk)) }
                }
                ForEach(snap.gpus.indices, id: \.self) { index in
                    let gpu = snap.gpus[index]
                    Block(name: gpu.name + (remote.hasWSL ? " · Whole GPU" : ""), icon: "display") {
                        HStack {
                            if let usage = gpu.utilization { Text("GPU \(usage)%") }
                            if let used = gpu.used, let total = gpu.total { Text(String(format:"VRAM %.1f / %.1f GiB",Double(used)/1024,Double(total)/1024)) }
                            if let temp = gpu.temperature { Text("\(temp) °C") }
                        }
                    }
                }
                if remote.windows, let data = remote.snapshot?.windows {
                    WindowsJobs(remote:remote,data:data).id(remote.historyHost)
                } else {
                    if !trackingError.isEmpty { Text(trackingError).foregroundStyle(.orange) }
                    HStack {
                        ResourceSearch(prompt:"Search remote processes or PID",query:$search)
                        Text("\(snap.jobs.count) processes").foregroundStyle(.secondary)
                    }
                    let jobs = snap.jobs.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || String($0.pid) == search }
                    let peakRAM = max(1,Double(jobs.map(\.memory).max() ?? 0))
                    Table(jobs) {
                        TableColumn("Process") { Text($0.name).lineLimit(1).help($0.name) }.width(min:155,ideal:220)
                        TableColumn("PID") { Text(String($0.pid)) }.width(68)
                        TableColumn("RAM") { job in
                            UsageCell(text:bytesText(job.memory),share:Double(job.memory)/peakRAM,color:palette.remote).help("Relative to the largest RAM usage in the list")
                        }
                        TableColumn("VRAM") { Text($0.gpuMiB.map { "\($0) MiB" } ?? "—") }
                        TableColumn("Experiment") { job in
                            let tracked = remote.runs.contains { $0.remoteHost == remote.selected && $0.remotePID == job.pid && $0.remoteIdentity == job.identity }
                            Button(tracked ? "Tracked" : "Track") {
                                do {
                                    try Registry.shared.report(UUID().uuidString, name: job.name, state: "running",
                                                               remote: (remote.selected, job),sampledAt:Date(timeIntervalSince1970:snap.timestamp))
                                    remote.loadRuns()
                                    trackingError = ""
                                } catch { trackingError = error.localizedDescription }
                            }.disabled(tracked || !remote.available)
                        }
                        TableColumn("Elapsed") { Text(Duration.seconds($0.elapsed).formatted(.time(pattern: .hourMinuteSecond))) }
                    }.id(remote.historyHost)
                }
            } else {
                Text(remote.selected.isEmpty ? "Choose Add Remote to connect." : "Waiting for remote data…")
                Spacer()
            }
        }.task(id:remote.historyHost) { search = ""; trackingError = "" }
    }
}

struct EventButton: View {
    @Environment(\.benchPalette) private var palette
    @ObservedObject var events = Events.shared
    @ObservedObject var remote: Connections
    @State private var open = false
    var body: some View {
        Button { open = true; events.unread = false } label: {
            Image(systemName:"clock.arrow.circlepath").overlay(alignment:.topTrailing) {
                if events.unread { Circle().fill(palette.accent).frame(width:7,height:7) }
            }
        }.help("Events: what happened to transfers, connections and alerts, and when").popover(isPresented:$open) {
            VStack(alignment:.leading,spacing:12) {
                Text("Events").font(.headline)
                if !remote.selected.isEmpty {
                    Toggle("Monitor " + remote.selected + " when the window is closed",isOn:$remote.background)
                        .font(.callout)
                }
                Text("This session · up to 100 events").font(.caption).foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    if events.entries.isEmpty { Text("No events yet").foregroundStyle(.secondary).padding() }
                    ForEach(events.entries) { entry in
                        HStack(alignment:.top) {
                            Circle().fill(entry.warning ? Color.sand : Color.sage).frame(width:8,height:8).padding(.top,4)
                            VStack(alignment:.leading,spacing:4) {
                                Text(entry.text).font(.body)
                                Text(entry.machine).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(entry.time,style:.time).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical,5)
                    }
                }
            }.padding(18).frame(width:400,height:340)
        }
    }
}

// The logo beside the app's name. It is shown small, so it is the pet's face from close by and not
// the whole icon with its chip.
enum Brand {
    static let face: NSImage = Bundle.main.url(forResource:"BenchFace",withExtension:"png").flatMap { NSImage(contentsOf:$0) } ?? NSApp.applicationIconImage
}
