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
        let now = Date()
        if dashboard || background || widgetRemote || watchingExperiments, !selected.isEmpty, now >= due, !loading.contains(selected) {
            let requested = selected
            due = now.addingTimeInterval(15)
            Task { if selected == requested { await fetch(requested) } }
        }
        // Every other connected machine is read once a minute while the window is open or a run
        // on it is followed. With the window closed and no run on a machine, nobody is looking and
        // it is left alone. One that does not answer is asked less and less often, down to once
        // in ten minutes, so a machine that is off costs next to nothing.
        guard !checking else { return }
        for host in machines.prefix(Self.most) where host != selected {
            guard dashboard || follows(host), now >= (dues[host] ?? .distantPast), !loading.contains(host) else { continue }
            dues[host] = now.addingTimeInterval(Remote.pause(afterFailures:misses[host] ?? 0))
            Task { await fetch(host) }
        }
    }
    // The most machines that are read. The command line's capacity board has the same limit.
    static let most = 16
    private var dues = [String:Date]()
    private var misses = [String:Int]()
    // A run on this machine is being followed, so the machine is read with the window closed too.
    func follows(_ host:String) -> Bool {
        runs.contains { $0.monitoring && $0.remoteHost == host && !endedRuns.contains($0.historyKey) }
    }
    // A reading stands for its machine for a while: the selected one is read every 15 seconds, the
    // others once a minute.
    func fresh(_ host:String,now:Date = Date()) -> Bool {
        guard !host.isEmpty, let reading = latest[host], failures[host] == nil else { return false }
        if Self.demo { return true }
        return now.timeIntervalSince1970 - reading.timestamp < (host == selected ? 60 : 200)
    }
    func reading(_ host:String) -> RemoteSnapshot? { latest[host] }
    // Hosts that turned up in ~/.ssh/config since it was last looked at. They are offered on
    // Overview and announced once. None is read until its owner connects it: which machines an app
    // may log in to is not the app's to decide.
    @Published private(set) var found = [String]()
    private var lookDue = Date.distantPast
    // Entries that are in an SSH configuration for other things than a machine to watch.
    private static let elsewhere = ["github","gitlab","bitbucket","gitee","codeberg","sourcehut","git."]
    func lookForMachines(now:Date = Date()) {
        guard !checking, now >= lookDue else { return }
        lookDue = now.addingTimeInterval(30)
        let current = Remote.aliases()
        if current != aliases { aliases = current }
        let defaults = UserDefaults.standard
        guard let known = defaults.stringArray(forKey:"knownSSH") else {
            // The first look. Everything already there is known, and nothing is announced.
            defaults.set(current,forKey:"knownSSH")
            return
        }
        let new = current.filter { host in
            !known.contains(host) && !saved.contains(host) && !Self.elsewhere.contains { host.lowercased().contains($0) }
        }
        for host in new where !found.contains(host) {
            Events.shared.add(host,"New host in ~/.ssh/config. Connect it on Overview to follow its GPU and runs.")
        }
        if new != found { found = new }
    }
    // The owner has seen a host that turned up, and connected it or let it be.
    func dismiss(_ host:String) {
        found.removeAll { $0 == host }
        guard !checking else { return }
        var known = UserDefaults.standard.stringArray(forKey:"knownSSH") ?? []
        if !known.contains(host) { known.append(host); UserDefaults.standard.set(known,forKey:"knownSSH") }
    }
    // How hard a machine is working, for the color of its fire: its busiest GPU, its fullest
    // GPU memory, its CPU.
    nonisolated static func load(_ reading:RemoteSnapshot) -> Workload {
        let full = reading.gpus.compactMap { card -> Double? in
            guard let used = card.used, let total = card.total, total > 0 else { return nil }
            return Double(used)/Double(total)
        }.max()
        return Workload(gpu:reading.gpus.compactMap(\.utilization).max().map { Double($0)/100 },cpu:reading.cpu.map { $0/100 },memory:full)
    }
    // Stops reading a machine and takes it off the list. Its saved history stays.
    func forget(_ host:String) {
        saved.removeAll { $0 == host }
        if !checking { UserDefaults.standard.set(saved,forKey:"savedSSH") }
        if selected == host { select("") }
        latest[host] = nil; failures[host] = nil; dues[host] = nil; misses[host] = nil
        MachineFires.shared.forget(host)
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
            aliases = Demo.hosts
            saved = Demo.hosts
            latest = Demo.readings()
            for (host,reading) in latest { MachineFires.shared.read(host,Self.load(reading)) }
            if args.contains("--check-found") { found = ["render-node-7"] }
            // Their last hour too, which in a capture is kept in memory only.
            for host in Demo.hosts {
                for reading in Demo.remoteHistory(host) {
                    RemoteRecorder.shared.record(reading,host:host)
                    if host == Demo.hosts[0] { RemoteRecorder.shared.record(reading,host:"windows:"+host) }
                }
            }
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
    var available: Bool { fresh(selected) }
    func select(_ name: String) {
        if !name.isEmpty && !saved.contains(name) {
            saved.append(name)
            UserDefaults.standard.set(saved, forKey: "savedSSH")
        }
        if selected != name { windowsSearch = ""; background = false; due = .distantPast }
        if found.contains(name) { dismiss(name) }
        if name.isEmpty { widgetRemote = false }
        selected = name
        UserDefaults.standard.set(name, forKey: "selectedSSH")
    }
    func fetch() async { await fetch(selected) }
    // One reading of one connected machine, whichever it is. What follows from a reading is the
    // same for all of them: the runs on it are confirmed, its alerts are raised, its history kept.
    func fetch(_ host:String) async {
        // A capture meant to be shared shows stand-in machines, and nothing is read for it.
        guard !Self.demo, !host.isEmpty, aliases.contains(host), loading.insert(host).inserted else { return }
        defer { loading.remove(host) }
        if host == selected { due = Date().addingTimeInterval(15) }
        let wsl = latest[host]?.hardware?.system.hasPrefix("WSL") == true
            || (!checking && UserDefaults.standard.object(forKey:"windowsView."+host) != nil)
        do {
            let hardware = fresh(host) ? latest[host]?.hardware : nil
            let tracked = runs.filter { $0.monitoring && $0.remoteHost == host && !$0.windows }.compactMap(\.remotePID)
            let info = try await Task.detached(priority: .utility) { try Remote.read(host,cached:hardware,tracked:tracked) }.value
            guard machines.contains(host) else { return }
            remoteRuns(host:host,info:info)
            Events.shared.resource(host,info)
            let received = Date()
            RemoteRecorder.shared.record(DeviceReading(info,received:received),host:host)
            if let win = info.windowsSnapshot {
                RemoteRecorder.shared.record(DeviceReading(win,received:received),host:"windows:"+host)
            } else if latest[host]?.windows != nil {
                RemoteRecorder.shared.record(DeviceReading(gap:received),host:"windows:"+host)
            }
            latest[host] = info
            MachineFires.shared.read(host,Self.load(info),now:received)
            if host == selected && hasWSL && preferences[host] == nil && info.windows != nil { scope(windows) }
            failures[host] = nil
            misses[host] = nil
        } catch {
            guard machines.contains(host) else { return }
            if failures[host] == nil {
                let gap = DeviceReading(gap:Date())
                RemoteRecorder.shared.record(gap,host:host)
                if wsl { RemoteRecorder.shared.record(gap,host:"windows:"+host) }
            }
            failures[host] = error.localizedDescription.trimmingCharacters(in:.whitespacesAndNewlines)
            misses[host,default:0] += 1
            remoteRuns(host:host,info:nil)
            Events.shared.connection(host,false)
        }
    }
    // Where there is room, for the runs that wait for a machine. Nil while nothing waits.
    @Published private(set) var board: Capacity?
    // It is made from the readings every connected machine already has. A machine that was never
    // connected here is not read because a plan names it.
    func refreshBoard(_ estimates:[String:Forecast],now:Date = Date()) {
        let waiting = Capacity.order(runs)
        guard !waiting.isEmpty else {
            if board != nil { board = nil }
            return
        }
        if Self.demo {
            if board == nil { board = Demo.board(runs,latest,now:now) }
            return
        }
        let anywhere = waiting.contains { $0.plan?.host == nil }
        let named = Set(waiting.compactMap { $0.plan?.host })
        let hosts = machines.filter { anywhere || named.contains($0) }
        var readings = [Capacity.Reading]()
        for host in hosts.prefix(Self.most) {
            readings.append(Capacity.Reading(host:host,snapshot:fresh(host,now:now) ? latest[host] : nil,
                                             error:failures[host].map { String($0.prefix(160)) } ?? "no reading yet"))
        }
        var forecasts = [String:Forecast]()
        for run in runs where run.state == "running" { forecasts[run.id] = estimates[run.historyKey] }
        let fresh = Capacity.board(readings,runs:runs,forecasts:forecasts,now:now)
        if board?.machines != fresh.machines || board?.queue != fresh.queue { board = fresh }
    }
    func job(_ run: Experiment) -> RemoteSnapshot.Job? {
        guard let host = run.remoteHost, fresh(host) else { return nil }
        let jobs = run.remoteIdentity?.hasPrefix("windows:") == true ? latest[host]?.windows?.jobs : latest[host]?.jobs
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
            if runs.isEmpty {
                runs = Demo.runs
                var made = [String:Forecast]()
                for run in runs { made[run.historyKey] = Demo.forecast(run) }
                RunForecasts.shared.show(made)
            }
            refreshBoard([:])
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

    // Every connected machine is listed. Past six the list scrolls, so the rest of the sidebar stays put.
    private var hosts: [String] { Array(remote.machines.prefix(Connections.most)) }
    private func machine(_ host:String) -> some View {
        let current = remote.selected == host
        let known = remote.reading(host) != nil || remote.failures[host] != nil
        return SidebarRow(title:host,symbol:"server.rack",active:current && model.page == 5,
                          status:known ? remote.fresh(host) : nil) {
            if !current { remote.select(host) }
            navigate(5,0)
        }.help(remote.failures[host] ?? host)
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
                BrandMark(height:39,remote:remote)
                BrandWord(remote:remote)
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
            if hosts.count > 6 {
                ScrollView { VStack(alignment:.leading,spacing:3) { ForEach(hosts,id:\.self) { machine($0) } } }.frame(height:6*39-3)
            } else {
                ForEach(hosts,id:\.self) { machine($0) }
            }
            SidebarRow(title:"Add Remote",symbol:"plus") {
                if !Connections.demo { remote.aliases = Remote.aliases() }
                remote.choosing = true
            }
            .popover(isPresented: $remote.choosing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Connect a machine").font(.headline)
                    Text("These are the hosts in ~/.ssh/config. Simmer only reads from a host: it needs Linux with Python 3 and a host key you have already accepted.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ResourceSearch(prompt:"Filter hosts",query:$remote.hostSearch)
                    // Every host is offered, the ones used before first. Nobody should have to
                    // remember an alias to find it.
                    let known = remote.machines
                    let every = known + remote.aliases.filter { !known.contains($0) }
                    let names = remote.hostSearch.isEmpty ? every : every.filter { $0.localizedCaseInsensitiveContains(remote.hostSearch) }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            if names.isEmpty {
                                Text(every.isEmpty ? "No host in ~/.ssh/config yet. Add one there and it shows up here." : "No host matches.")
                                    .font(.callout).foregroundStyle(.secondary).padding(.vertical,6)
                            }
                            ForEach(names, id: \.self) { name in
                                HStack(spacing:4) {
                                    Button { remote.select(name); remote.choosing = false; navigate(5, 0) } label: {
                                        HStack(spacing:8) {
                                            Image(systemName:"server.rack").foregroundStyle(.secondary).frame(width:18)
                                            Text(name).lineLimit(1).truncationMode(.middle)
                                            Spacer(minLength:4)
                                            if known.contains(name) { Text("connected").font(.caption).foregroundStyle(.secondary) }
                                        }.padding(.horizontal,7).frame(height:28).contentShape(Rectangle())
                                    }.buttonStyle(RowButton(reach:0))
                                    // A connected machine is read in the background. Taking it off the list stops that.
                                    if known.contains(name) {
                                        Button {
                                            model.downloads.disconnect(name)
                                            if model.downloads.machine == name { model.downloads.machine = "" }
                                            let shown = remote.selected == name
                                            remote.forget(name)
                                            if shown { remote.choosing = false; navigate(0, 0) }
                                        } label: { Image(systemName:"xmark").font(.caption.weight(.semibold)).frame(width:22,height:28).contentShape(Rectangle()) }
                                            .buttonStyle(RowButton(reach:0)).help("Disconnect " + name + ". Simmer stops reading it.")
                                            .accessibilityLabel("Disconnect " + name)
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: min(168, max(30, CGFloat(names.count) * 29)))
                    Text("Every connected machine is read about once a minute while this window is open or a run is on it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(18).frame(width: 320).onDisappear { remote.hostSearch = "" }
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
                                model.resourceTab = 0; model.page = 3; model.focusRun = run.historyKey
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
                        MachineList(model:model,remote:remote).enter(model.presentation)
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

struct RemoteDetail: View {
    @Environment(\.benchPalette) private var palette
    @ObservedObject var remote: Connections
    @State private var search = ""
    @State private var trackingError = ""
    // What the chart draws, in the chart's own order: GPU, GPU memory, CPU, memory.
    @State private var metric = 0

    // A reading is also the chart's switch, as on this Mac's page.
    private func tile(_ name:String,_ value:Double?,_ note:String,_ index:Int) -> some View {
        let picked = metric == index
        return Button { metric = index } label: {
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:6) {
                    Circle().fill(picked ? palette.remote : Color.primary.opacity(0.14)).frame(width:7,height:7)
                    Text(name).foregroundStyle(picked ? Color.primary : Color.secondary).lineLimit(1)
                }
                Text(value.map { String(format:"%.0f%%",$0) } ?? "—").font(.title.weight(.medium)).monospacedDigit()
                Text(note).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(7).contentShape(Rectangle())
        }.buttonStyle(RowButton(reach:0)).padding(6).benchSurface()
            .help("Show " + name + " in the chart").accessibilityAddTraits(picked ? .isSelected : [])
    }
    // What the machine is, in one quiet line.
    private func facts(_ snap:RemoteSnapshot) -> String {
        var parts = [snap.host]
        if let info = snap.hardware {
            if let processor = info.processor { parts.append(processor) }
            parts.append(info.system)
            if let installed = info.installed { parts.append(String(format:"%.0f GiB installed",Double(installed)/1073741824)) }
            if let driver = info.driver { parts.append("NVIDIA driver " + driver) }
        }
        let drive = remote.windows ? (remote.snapshot?.windows?.drive ?? "Drive") : "Home disk"
        parts.append(drive + " " + bytesText(snap.diskFree) + " free of " + bytesText(snap.disk))
        return parts.joined(separator:"  ·  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let failure = remote.failures[remote.selected] { Text(failure).foregroundStyle(.orange).lineLimit(2) }
            if remote.windowsMissing {
                Text("Windows counters unavailable. Retrying automatically. WSL is still connected.").foregroundStyle(.secondary)
                Spacer()
            } else if remote.live, let snap = remote.displayed {
                let gpu = snap.gpus.first
                let ram:Double? = snap.ram > 0 ? Double(snap.ramUsed)/Double(snap.ram)*100 : nil
                let held:Double? = gpu.flatMap { card in card.total.flatMap { all in all > 0 ? card.used.map { Double($0)/Double(all)*100 } : nil } }
                let room = gpu.flatMap { card in card.used.flatMap { used in card.total.map { String(format:"%.1f / %.1f GiB",Double(used)/1024,Double($0)/1024) } } }
                // The chart follows the first GPU, so with several the readings say which one they are.
                let card = snap.gpus.count > 1 ? "GPU 0" : "GPU"
                HStack(spacing:14) {
                    tile("CPU",snap.cpu,snap.hardware?.threads.map { "\($0) logical CPUs" } ?? " ",2)
                    tile(snap.ramLabel,ram,snap.ramLine,3)
                    tile(card,gpu?.utilization.map(Double.init),gpu?.temperature.map { "\($0) °C" } ?? (gpu == nil ? "none found" : " "),0)
                    tile(card + " memory",held,room ?? "not read",1)
                }
                DeviceHistory(points:[],remote:remote,metric:$metric,solo:true).frame(height:168)
                    .padding(.horizontal,17).padding(.vertical,12).benchSurface()
                HStack(spacing:10) {
                    Text(facts(snap)).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(snap.hardware?.kernel ?? "")
                    Spacer(minLength:6)
                    Text("Read \(Date(timeIntervalSince1970: snap.timestamp), style: .time)")
                }.font(.callout).foregroundStyle(.secondary)
                if snap.gpus.count > 1 {
                    // Every GPU on one line, since the readings above are the first one's.
                    VStack(spacing:0) {
                        ForEach(snap.gpus.indices,id:\.self) { index in
                            let each = snap.gpus[index]
                            HStack(spacing:12) {
                                Text("GPU \(index)").fontWeight(.medium).frame(width:52,alignment:.leading)
                                Text(each.name).foregroundStyle(.secondary).lineLimit(1)
                                Spacer(minLength:6)
                                Text(each.utilization.map { "\($0)%" } ?? "—").frame(width:50,alignment:.trailing)
                                Text(each.used.flatMap { used in each.total.map { String(format:"%.1f / %.1f GiB",Double(used)/1024,Double($0)/1024) } } ?? "—")
                                    .frame(width:130,alignment:.trailing)
                                Text(each.temperature.map { "\($0) °C" } ?? "—").frame(width:54,alignment:.trailing)
                            }.font(.callout).monospacedDigit().frame(height:30)
                            if index != snap.gpus.count-1 { Divider() }
                        }
                    }.padding(.horizontal,17).padding(.vertical,4).benchSurface()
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

// The app's name beside its mark, with the small flame on its i in the same color.
struct BrandWord: View {
    var size = 21.0
    @ObservedObject var remote: Connections
    @ObservedObject private var fire = PetFire.shared
    @ObservedObject private var forecasts = RunForecasts.shared
    var body: some View { Wordmark(size: size, fuel: BrandMark.fuel(remote)) }
}

// The mark beside the app's name, and wherever else the app names itself: the fire alone, with no
// tile under it, in the color the pet burns while a run is followed.
struct BrandMark: View {
    var height = 39.0
    @ObservedObject var remote: Connections
    @ObservedObject private var fire = PetFire.shared
    @ObservedObject private var forecasts = RunForecasts.shared
    @Environment(\.colorScheme) private var scheme
    // The color of the load, or the plain fire while nothing is followed.
    @MainActor static func fuel(_ remote: Connections) -> PetFuel {
        RunForecasts.shared.rows(remote).isEmpty ? PetFuel() : PetFire.burning(PetFire.shared.fuel, .training)
    }
    var body: some View {
        let room = height * 0.3
        FireMark(fuel: Self.fuel(remote), dark: scheme == .dark, room: room)
            .frame(width: height + room * 2, height: height + room * 2).padding(-room)
            .accessibilityHidden(true)
    }
}
