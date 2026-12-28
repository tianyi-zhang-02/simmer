import SwiftUI
import WidgetCore

private func sizeText(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
}

// The parts of one page, as a row of titles with a line under the one that is shown.
struct PageTabs: View {
    let titles: [String]
    @Binding var page: Int
    @Namespace private var indicator
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var animated: Bool { !reduced && !checkReducedMotion }

    var body: some View {
        HStack(spacing:12) {
            ForEach(titles.indices,id:\.self) { index in
                let selected = page == index
                Button {
                    if !selected { page = index }
                } label: {
                    Text(titles[index]).font(.system(size:14,weight:.semibold))
                        .foregroundStyle(Color.primary.opacity(selected || hovered == index ? 1 : 0.6))
                        .frame(height:40)
                        .overlay(alignment:.bottom) {
                            if selected {
                                Capsule().fill(Color.primary).frame(height:2.5)
                                    .matchedGeometryEffect(id:"activeTab",in:indicator)
                            }
                        }
                        .padding(.horizontal,8).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onHover { inside in
                    if inside { hovered = index } else if hovered == index { hovered = nil }
                }
                .transition(animated ? .opacity : .identity)
            }
        }.fixedSize()
        .animation(animated ? .benchNavigation : nil,value:page)
        .animation(animated ? .easeOut(duration:0.17) : nil,value:titles.count)
        .animation(animated ? .easeOut(duration:0.12) : nil,value:hovered)
    }
}

// One checked port: whether a model server answers on it and what it serves.
private struct ServerRow: View {
    let port: Int
    let service: ModelService?
    let checked: Bool
    let remove: () -> Void
    @State private var hovered = false
    // Where these servers listen unless told otherwise. It is a hint beside the port, never the finding.
    private static let usual = [11434: "Ollama", 1234: "LM Studio", 8080: "llama.cpp", 8000: "vLLM"]

    private var title: String {
        let hint = Self.usual[port].map { "the usual port of " + $0 }
        guard let service else { return hint.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Custom port" }
        return service.kind == "Ollama" || hint == nil ? service.kind : service.kind + " · " + hint!
    }
    private var finding: String {
        guard let service else { return checked ? "Nothing answered" : "Checking…" }
        switch service.state {
        case "Loaded": return service.models.isEmpty ? "Running, no model loaded" : "\(service.models.count) loaded"
        case "Advertised": return service.models.isEmpty ? "Answering, no models listed" : "\(service.models.count) offered"
        default: return service.state
        }
    }
    var body: some View {
        let answering = service != nil && service?.state != "Authentication required"
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(answering ? Color.sage : service != nil ? Color.sand : Color.gray.opacity(0.45))
                .frame(width: 8, height: 8).padding(.top, 6)
            Text(verbatim: ":\(port)").font(.body.weight(.semibold)).monospacedDigit().frame(width: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).foregroundStyle(service == nil ? Color.secondary : Color.primary)
                if let service {
                    ForEach(service.models.prefix(8), id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                    if service.models.count > 8 { Text("and \(service.models.count - 8) more").font(.caption).foregroundStyle(.secondary) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(finding).foregroundStyle(service == nil ? Color.secondary : Color.primary).monospacedDigit()
            Button(action: remove) {
                Image(systemName: "minus.circle").foregroundStyle(.secondary).frame(width: 24, height: 20).contentShape(Rectangle())
            }.buttonStyle(RowButton(reach: 2)).opacity(hovered ? 1 : 0)
                .help("Stop checking port \(port)").accessibilityLabel("Stop checking port \(port)")
        }.padding(.vertical, 9).contentShape(Rectangle()).onHover { hovered = $0 }
            .accessibilityElement(children: .contain)
    }
}

struct ResourcesView: View {
    @Environment(\.benchPalette) private var palette
    @ObservedObject var model: MonitorModel
    @ObservedObject var remote: Connections
    private var tab: Int { model.resourceTab }
    @ObservedObject var downloads: Downloads
    @State private var snapshot: MachineLibrary?
    @State private var fetched = ""
    @State private var failure = ""
    @State private var reload = 0
    private var local: Bool { downloads.machine.isEmpty }
    @State private var library = ModelLibrary()
    @State private var drive = ""
    @State private var drives = [Drive]()
    @State private var storageOrder = 0
    @State private var openItem: String?
    @State private var runs = [Experiment]()
    @State private var selectedKeys = [String]()
    private var selection:[Experiment] {
        selectedKeys.compactMap { key in runs.first { $0.historyKey == key } }
    }
    @State private var services = [ModelService]()
    @State private var settings = Registry.Settings()
    @State private var inventory = Inventory()
    @State private var scanned: Date?
    @State private var checked: Date?
    @State private var scanning = false
    @State private var error = ""
    @State private var filter = ""
    @State private var review = false
    @State private var port = ""
    @State private var editing = false
    @State private var showCloud = false
    @State private var linkCloud:Experiment?
    @ObservedObject private var cloud = WandbSync.shared
    @ObservedObject private var forecasts = RunForecasts.shared
    // Every run is listed unless the owner narrows it. Hiding the finished ones whenever one is
    // running made them look gone.
    @State private var allRuns = true
    // Still going, as far as Bench knows. A lost connection does not take a run off this list.
    private func active(_ run:Experiment) -> Bool {
        ["running","queued","paused"].contains(run.state) && remote.status(run) != "ended"
    }
    private var listed:[Experiment] {
        let live = runs.filter(active)
        return allRuns || live.isEmpty ? runs : live
    }
    private func scope(_ label:String,all:Bool,enabled:Bool = true) -> some View {
        let on = (allRuns || !runs.contains(where:active)) == all
        return Button { allRuns = all } label: {
            Text(label).font(.system(size:12,weight:.medium)).foregroundStyle(on ? Color.primary : Color.secondary)
                .padding(.horizontal,9).frame(height:26)
                .background(Color.primary.opacity(on ? 0.075 : 0),in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).accessibilityAddTraits(on ? .isSelected : [])
    }
    @State private var forecastDetail:String? = CommandLine.arguments.contains("--check-forecast")
        && CommandLine.arguments.contains("--check") ? forecastFixtures()[1].historyKey : nil
    @State private var importingLog = false
    @State private var name = ""
    @State private var pid = ""
    @State private var folder = ""
    @State private var processQuery = ""
    // The processes offered for tracking: what was searched for, or else what looks like a run
    // (an interpreter or a trainer), the busiest first.
    private var trackable: [ProcessUsage] {
        let all = model.sample.processes
        let wanted = processQuery.trimmingCharacters(in:.whitespaces)
        let likely = ["python","torch","train","accelerate","jupyter","mlx","llama","ollama","node","julia","ray"]
        let pool = wanted.isEmpty ? all.filter { task in likely.contains { task.name.lowercased().contains($0) } }
            : all.filter { $0.name.localizedCaseInsensitiveContains(wanted) || String($0.pid) == wanted }
        let ranked = (pool.isEmpty && wanted.isEmpty ? all : pool).sorted {
            ($0.cpu ?? 0) != ($1.cpu ?? 0) ? ($0.cpu ?? 0) > ($1.cpu ?? 0) : ($0.bytes ?? 0) > ($1.bytes ?? 0)
        }
        return Array(ranked.prefix(6))
    }
    @State private var confirming: Experiment?
    private let registry = Registry.shared
    private var candidates: [InventoryItem] { inventory.items.filter { $0.reason != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing:18) {
                if tab != 0 {
                    let machines = ["This Mac"] + remote.machines
                    BenchMenu(title:"Machine",value:local ? "This Mac" : downloads.machine,
                              symbol:local ? "laptopcomputer" : "server.rack",width:172,items:machines) { index in
                        downloads.selectMachine(index == 0 ? "" : machines[index])
                    }
                }
                if tab == 1 {
                    PageTabs(titles:local ? ["Library","Transfers","Servers"] : ["Library","Transfers"],page:$downloads.page)
                } else if tab == 2 && local {
                    BenchMenu(title:"Drive",value:drives.first { $0.id == drive }?.name ?? "Select drive",
                              symbol:"internaldrive",width:190,items:drives.map(\.name)) { [drives] index in
                        drive = drives[index].id
                    }
                } else if tab == 0 {
                    // The page is named above. This row is what can be done with the runs on it.
                    if !runs.isEmpty {
                        let live = runs.filter(active).count
                        HStack(spacing:3) {
                            scope("Active  \(live)",all:false,enabled:live > 0)
                            scope("All  \(runs.count)",all:true)
                        }
                    }
                    Button {
                        model.comparing = true
                    } label: {
                        Label(selection.isEmpty ? "Compare" : "Compare (\(selection.count))",systemImage:"chart.xyaxis.line")
                    }.buttonStyle(BenchButton(primary:selection.count >= 2))
                        .disabled(selection.count < 2).help("Select two to four experiments")
                    if !selection.isEmpty {
                        Button("Clear") { selectedKeys = [] }.buttonStyle(BenchButton(quiet:true))
                    }
                }
                Spacer(minLength:8)
                // What is beside the scope is secondary. The page's main action is beside its title.
                if tab == 0 {
                    if cloud.busy || cloud.pending != nil {
                        Button { showCloud = true } label: { Label(cloud.busy ? "W&B syncing…" : "W&B waiting",systemImage:"cloud") }
                            .buttonStyle(BenchButton(quiet:true)).help(cloud.message.isEmpty ? "Sync project history" : cloud.message)
                    }
                    if remote.autoDiscover {
                        // What the search is doing shows while it has something to say. Waiting for
                        // the first reading is not news.
                        let found = (remote.selected.isEmpty ? [""] : ["",remote.selected]).compactMap { host -> String? in
                            let name = host.isEmpty ? "This Mac" : host
                            if remote.discovering.contains(host) { return "Looking on " + name + "…" }
                            return remote.discoveryStatus[host].map { name + " · " + $0 }
                        }.joined(separator:"   ")
                        if !found.isEmpty {
                            Text(found).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).layoutPriority(-1).help(found)
                        }
                    }
                    Toggle("Find runs automatically",isOn:$remote.autoDiscover).toggleStyle(BenchSwitch(small:true)).font(.callout)
                        .help("Looks for TensorBoard, W&B and training logs of running processes every 45 seconds and adds them here. A link made by hand takes priority.")
                    if !model.notifications {
                        Button("Enable alerts",action:model.toggle).buttonStyle(BenchButton())
                    }
                } else if tab == 1 && downloads.page == 1 { EmptyView() }
                else if !local {
                    if tab == 1 { Button { model.resourceTab = 2 } label: { Label("Manage storage",systemImage:"internaldrive") }.buttonStyle(BenchButton(quiet:true)) }
                    Button { reload += 1 } label: { Label("Refresh",systemImage:"arrow.clockwise") }.buttonStyle(BenchButton(quiet:true))
                } else if tab == 1 {
                    // How much room there is belongs to Storage. This is the way there.
                    if downloads.page == 0 {
                        Button { model.resourceTab = 2 } label: { Label("Manage storage",systemImage:"internaldrive") }.buttonStyle(BenchButton(quiet:true))
                    }
                    Button { Task { await probe() } } label: { Label("Refresh",systemImage:"arrow.clockwise") }.buttonStyle(BenchButton(quiet:true))
                } else {
                    Button { scan() } label: { Label("Rescan",systemImage:"arrow.clockwise") }.buttonStyle(BenchButton(quiet:true)).disabled(scanning)
                }
            }.buttonStyle(BenchButton())
            .background(alignment:.bottom) { if tab == 1 { Divider() } }
            if !error.isEmpty && (local || tab == 0) { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            Group {
                if tab == 1 && downloads.page == 1 {
                    TransfersView(downloads:downloads)
                } else if !local && tab != 0 {
                    if fetched == downloads.machine, let snapshot {
                        if tab == 1 { LibraryView(downloads:downloads,library:snapshot.library,services:[],disks:snapshot.drives) }
                        else { RemoteStorage(snapshot:snapshot,downloads:downloads).id(fetched) }
                    } else if fetched == downloads.machine && !failure.isEmpty {
                        Text(failure).foregroundStyle(.orange).textSelection(.enabled)
                    } else { ProgressView("Reading " + downloads.machine + "…").frame(maxWidth:.infinity,maxHeight:.infinity) }
                } else {
                switch tab {
                case 0: experiments
                case 1:
                    switch downloads.page {
                    case 0: LibraryView(downloads: downloads, library: library, services: services, disks:Drive.shown().map(\.destination))
                    default: models
                    }
                default: storage
                }
                }
            }.enter([String(tab),tab == 1 ? String(downloads.page) : "",tab == 0 ? "" : downloads.machine])
        }.onReceive(model.$focusRun.compactMap { $0 }) { key in
            // Sent here from another page: that run's line is the open one.
            model.focusRun = nil
            allRuns = true
            forecastDetail = key
        }.onReceive(model.$pageAction.compactMap { $0 }) { action in
            // The action beside the page's title lands here, where the sheets are.
            model.pageAction = nil
            switch action {
            case .trackRun: editing = true
            case .importLogs: importingLog = true
            case .cloud: showCloud = true
            case .addFolder: choose { path in change { $0.folders.append(path) } }
            }
        }.task(id: model.active) {
            guard model.active else { return }
            if tab == 0 && CommandLine.arguments.contains("--check") && CommandLine.arguments.contains("--check-cloud") { showCloud = true }
            if let selected = model.trackPID {
                pid = String(selected)
                name = model.sample.processes.first { $0.pid == selected }?.name ?? ""
                model.trackPID = nil
                editing = true
            }
            while !Task.isCancelled {
                refresh()
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            }
        }.sheet(item:$linkCloud,onDismiss:refresh) { run in
            WandbLinkSheet(run:run)
        }.sheet(isPresented:$showCloud,onDismiss:refresh) {
            WandbSheet(host:remote.selected,sync:cloud)
        }.sheet(isPresented:$importingLog) {
            LogImporter(run:nil,hosts:remote.machines) { refresh(); remote.loadRuns() }
        }.sheet(isPresented:$model.comparing) {
            CompareRuns(runs:selection,remote:remote).environment(\.benchPalette,palette)
        }.sheet(isPresented: $downloads.presenting) {
            if let origin = downloads.relocating {
                RelocateSheet(downloads:downloads,hosts:remote.machines,origin:origin)
            } else { DownloadSheet(downloads: downloads, hosts:remote.machines) }
        }.onReceive(downloads.$jobs.map { $0.count }.removeDuplicates().dropFirst()) { _ in if tab == 2 { model.resourceTab = 1 } }
        .task(id: "\(model.active)-\(tab)-\(downloads.revision)-\(downloads.machine)-\(reload)") {
            guard model.active else { return }
            if !local && tab != 0 {
                let host = downloads.machine
                fetched = ""; snapshot = nil; failure = ""
                while !Task.isCancelled {
                do {
                    let result = try await Task.detached(priority:.utility) { try MachineLibrary.scan(host) }.value
                    guard !Task.isCancelled, downloads.machine == host else { return }
                    snapshot = result
                    failure = ""
                    Events.shared.storage(host,result.drives)
                    Events.shared.state(host,"scan",false,"","Library sync restored")
                } catch {
                    guard !Task.isCancelled, downloads.machine == host else { return }
                    failure = error.localizedDescription
                    snapshot = nil
                    Events.shared.state(host,"scan",true,"Library refresh failed · retrying","")
                }
                fetched = host
                do { try await Task.sleep(nanoseconds:30_000_000_000) } catch { return }
                }
                return
            }
            if tab == 1 {
                while !Task.isCancelled {
                    await probe()
                    do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                }
            }
            while tab == 2 && !Task.isCancelled {
                scan()
                do { try await Task.sleep(nanoseconds:30_000_000_000) } catch { return }
            }
        }.sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Track a running process").font(.title3.weight(.semibold))
                Text("Pick the process of your run. Simmer follows it, estimates when it will finish and tells you when it ends.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                // What is running on this Mac, the likely ones first, so nobody has to go and look
                // a process number up.
                ResourceSearch(prompt:"Search by name or process ID",query:$processQuery)
                let found = trackable
                VStack(spacing:0) {
                    if found.isEmpty {
                        Text(model.sample.processes.isEmpty ? "Reading the processes on this Mac…" : "No process matches.")
                            .font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,9).padding(.horizontal,10)
                    }
                    ForEach(found) { task in
                        let picked = pid == String(task.pid)
                        Button {
                            pid = String(task.pid)
                            if name.isEmpty || trackable.contains(where: { $0.name == name }) { name = task.name }
                        } label: {
                            HStack(spacing:10) {
                                Image(systemName:picked ? "largecircle.fill.circle" : "circle").foregroundStyle(picked ? Color.primary : Color.secondary)
                                Text(task.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength:6)
                                Text("PID " + String(task.pid)).foregroundStyle(.secondary)
                                Text(task.cpu.map { String(format:"%.0f%% CPU",$0) } ?? "—").frame(width:74,alignment:.trailing)
                                Text(task.bytes.map { sizeText(Int64($0)) } ?? "—").frame(width:74,alignment:.trailing)
                            }.font(.callout).monospacedDigit().padding(.horizontal,10).frame(height:30).contentShape(Rectangle())
                        }.buttonStyle(RowButton(reach:0)).accessibilityAddTraits(picked ? .isSelected : [])
                    }
                }.padding(.vertical,3).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:10,style:.continuous))
                HStack(spacing:10) {
                    Text("Name").frame(width:92,alignment:.leading).foregroundStyle(.secondary)
                    TextField("What to call this run", text: $name).textFieldStyle(.plain)
                        .padding(.horizontal,10).frame(height:30).background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:8,style:.continuous))
                }
                HStack(spacing:10) {
                    Text("Process ID").frame(width:92,alignment:.leading).foregroundStyle(.secondary)
                    TextField("Filled in when you pick a process", text: $pid).textFieldStyle(.plain)
                        .padding(.horizontal,10).frame(height:30).background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:8,style:.continuous))
                }
                HStack(spacing:10) {
                    Text("Output folder").frame(width:92,alignment:.leading).foregroundStyle(.secondary)
                    Button(folder.isEmpty ? "Choose…" : (folder as NSString).abbreviatingWithTildeInPath) { choose { folder = $0 } }
                        .buttonStyle(BenchButton()).help(folder.isEmpty ? "Optional" : folder)
                    Text("Optional. Its logs give the progress.").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction).buttonStyle(BenchButton(quiet:true))
                    Button("Track") {
                        do {
                            try registry.report(UUID().uuidString, name: name, state: "running",
                                                folder: folder.isEmpty ? nil : folder, pid: Int32(pid))
                            name = ""; pid = ""; folder = ""; error = ""
                            refresh()
                        } catch { self.error = error.localizedDescription }
                        editing = false
                    }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || Int32(pid) == nil).buttonStyle(BenchButton(primary:true))
                }
            }.padding(22).frame(width: 520).background(Paper()).onDisappear { processQuery = "" }
        }.alert("Change experiment process?", isPresented: Binding(get: { confirming != nil },
            set: { if !$0 { confirming = nil } }), presenting: confirming) { run in
                Button("Cancel", role: .cancel) {}
                Button(run.state == "paused" ? "Resume" : "Pause") {
                    do {
                        try registry.control(run.id, resume: run.state == "paused", expected: run.start)
                        refresh()
                    } catch { self.error = error.localizedDescription }
                }
        } message: { run in Text(run.name + " · PID " + String(run.pid ?? 0) + ". Only this process will be affected. Pausing may hold memory and locks.") }
    }

    // One run on one line: what it is, how far it has got or how it ended, and when it last
    // changed. The line opens, as a run's line does on Overview.
    private func runRow(_ run: Experiment) -> some View {
        let now = Date()
        let status = remote.status(run), going = active(run)
        let forecast = going ? forecasts.estimates[run.historyKey] : nil
        let alive = RunForecasts.alive(run,remote,now)
        let tone: RunTone = forecast == nil ? .live : RunTone(forecast,alive:alive,now:now)
        let open = forecastDetail == run.historyKey
        let marked = selectedKeys.contains(run.historyKey)
        let dot: Color = status == "failed" ? Color(red:0.78,green:0.27,blue:0.27) : status == "completed" ? Color.sage
            : going && run.state != "queued" ? tone.color(palette) : Color.secondary.opacity(0.55)
        var said = [String]()
        if run.state == "queued" {
            said.append((run.plan ?? RunPlan(registered:run.updated)).line)
        } else if going {
            if let forecast { said.append(forecast.line(now:now,alive:alive,fields:model.appearance.runLine,compact:true)) }
            else {
                if let progress = run.progress { said.append("\(progress)%") }
                said.append("no estimate yet")
            }
        } else {
            if let began = run.startedAt, let ended = run.finishedAt, ended > began { said.append("took " + Forecast.span(ended.timeIntervalSince(began))) }
            if status != "completed", let progress = run.progress { said.append("stopped at \(progress)%") }
            if status == "failed", let note = run.note { said.append(note) }
        }
        let fraction: Double? = going ? forecast?.fraction ?? run.progress.map { Double($0)/100 } : nil
        return VStack(alignment:.leading,spacing:0) {
            HStack(spacing:8) {
                Button {
                    if !marked && selectedKeys.count < 4 { selectedKeys.append(run.historyKey) }
                    else { selectedKeys.removeAll { $0 == run.historyKey } }
                } label: {
                    Image(systemName:marked ? "checkmark.square.fill" : "square").font(.system(size:15))
                        .foregroundStyle(marked ? Color.primary : Color.secondary.opacity(0.7)).frame(width:22,height:38).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(selectedKeys.count >= 4 && !marked)
                    .help("Select up to four runs to compare").accessibilityLabel("Compare " + run.name)
                    .accessibilityAddTraits(marked ? .isSelected : [])
                Button {
                    forecastDetail = open ? nil : run.historyKey
                } label: {
                    HStack(spacing:10) {
                        Circle().fill(dot).frame(width:8,height:8)
                        Text(run.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).frame(width:188,alignment:.leading)
                        // The bar keeps its place on every line, so what follows it lines up.
                        ZStack { if let fraction { StateBar(value:fraction,tone:tone) } }.frame(width:100)
                        Text(said.joined(separator:" · ")).monospacedDigit().lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(going ? (tone == .unconfirmed ? Color.orange : Color.primary) : Color.secondary)
                        Spacer(minLength:6)
                        // A run that is simply running needs no label. Anything else is said in a
                        // word and not by a color alone, and the word is never the part cut short.
                        if !["running","reported"].contains(status) { TaskBadge(state:status).fixedSize() }
                        let since: Double = max(0,now.timeIntervalSince(run.updated))
                        let ago: String = since < 60 ? "now" : since < 3600 ? "\(Int(since/60))m ago" : since < 86400 ? "\(Int(since/3600))h ago" : "\(Int(since/86400))d ago"
                        Text(ago).font(.callout).monospacedDigit().lineLimit(1)
                            .foregroundStyle(.secondary).frame(width:64,alignment:.trailing).help("Last change to this run's record")
                        Image(systemName:"chevron.down").rotationEffect(.degrees(open ? 180 : 0)).font(.caption).foregroundStyle(.tertiary)
                    }.frame(height:38).contentShape(Rectangle())
                }.buttonStyle(RowButton(reach:6)).help(open ? "Hide the details" : "Show the details and what can be done with this run")
                    .accessibilityValue(open ? "Details shown" : "Details hidden")
            }
            if open { runDetail(run,forecast:forecast,alive:alive,now:now,color:dot) }
        }
    }

    // Under a run's line: where it is in time and what that rests on, its note, where it comes
    // from, and what can be done with it.
    private func runDetail(_ run: Experiment, forecast: Forecast?, alive: Bool, now: Date, color: Color) -> some View {
        let task = model.sample.processes.first { $0.pid == run.pid && $0.start == run.start }
        return VStack(alignment:.leading,spacing:11) {
            // Where a waiting run stands, first: whether there is room for it now, or what it waits for.
            if run.state == "queued", let entry = remote.board?.queue.first(where: { $0.run == run.id }) {
                HStack(spacing:8) {
                    Text(entry.position == 1 ? "First in line" : "Number \(entry.position) in line").fontWeight(.medium)
                    Text(entry.line).foregroundStyle(entry.fits != nil ? Color.primary : Color.secondary).lineLimit(2)
                }.font(.callout)
            }
            RunDetails(run:run,forecast:forecast,alive:alive,now:now,alerts:model.notifications,color:color,note:false,ended:!active(run))
            if let note = run.note { Text(note).font(.callout).lineLimit(3).textSelection(.enabled) }
            HStack(spacing:10) {
                if let row = run.cloud {
                    Label(row.path,systemImage:"cloud").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                } else { Text("ID " + run.id).textSelection(.enabled) }
                if let host = run.remoteHost, let pid = run.remotePID {
                    // A process number is a name, not a quantity: no thousands separator.
                    Text(host + " · PID " + String(pid))
                    if let job = remote.job(run) {
                        if job.windows {
                            Text("Windows")
                        } else if let gpu = job.gpuMiB { Text("\(gpu) MiB VRAM") }
                    }
                }
                if let pid = run.pid { Text("PID " + String(pid)) }
                if let cpu = task?.cpu { Text(String(format: "%.1f%% CPU", cpu)) }
                if let bytes = task?.bytes { Text(sizeText(Int64(bytes))) }
            }.font(.caption).foregroundStyle(.secondary)
            if let job = remote.job(run), job.windows {
                HStack(spacing:13) {
                    Text("RAM  " + diskSize(job.memory))
                    Text("GPU  " + job.gpuText)
                    if let engine = job.engine { Text(engine) }
                    Text("VRAM allocated  " + job.vramText)
                    Text("Local  " + job.localText)
                }.font(.callout).monospacedDigit()
            }
            // A run that has not started has no curves or history yet, and Bench does not start it.
            if run.state == "queued" {
                Text("Simmer starts nothing. Whoever registered this run starts it when there is room, and can change or withdraw it until then.")
                    .font(.caption).foregroundStyle(.secondary)
            } else { HStack(spacing:8) {
                Button("Training curves") { model.curvesRun = run }
                if run.cloud?.id != run.id {
                    Button { model.historyRun = run } label: { Label("Resource history",systemImage:"chart.xyaxis.line") }
                }
                if run.cloud?.id != run.id && (run.cloud != nil || !cloud.projects.isEmpty) {
                    Button { linkCloud = run } label: { Label("W&B link…",systemImage:"link") }.help("Link or unlink W&B run")
                }
                if let path = run.folder { reveal(path) }
                if run.remoteIdentity?.hasPrefix("windows:") == true && remote.selected == run.remoteHost {
                    Button("Show process") {
                        remote.windowsSearch = run.remotePID.map(String.init) ?? ""
                        remote.scope(true)
                        model.page = 5
                    }.disabled(remote.job(run) == nil)
                }
                if task != nil && ["running","paused"].contains(run.state) {
                    Button(run.state == "paused" ? "Resume…" : "Pause…") { confirming = run }
                }
            }.buttonStyle(BenchButton()) }
        }.padding(.leading,42).padding(.trailing,30).padding(.top,6).padding(.bottom,13)
    }

    private var experiments: some View {
        VStack(alignment: .leading, spacing: 10) {
            if runs.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "waveform.path.ecg.rectangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No experiments tracked").font(.headline)
                    Text(remote.autoDiscover ? "Watching for TensorBoard, W&B and step-based training logs." : "Track a process or import a training log.").foregroundStyle(.secondary)
                    Button("Browse Processes") { model.page = 2 }.buttonStyle(BenchButton())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // One line for each run, all of them the same height. What a run is made of and
                // what can be done with it opens under its line.
                VStack(spacing:0) {
                    // What each column is, in the places the lines under it keep.
                    HStack(spacing:8) {
                        Color.clear.frame(width:22,height:1)
                        HStack(spacing:10) {
                            Color.clear.frame(width:8,height:1)
                            Text("RUN").frame(width:188,alignment:.leading)
                            Text("PROGRESS").frame(width:100,alignment:.leading)
                            Text("TIME LEFT OR OUTCOME")
                            Spacer(minLength:6)
                            Text("UPDATED").frame(width:64,alignment:.trailing)
                            Color.clear.frame(width:9,height:1)
                        }
                    }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal,12).frame(height:34)
                    SheetRule(margin:0)
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(listed) { run in
                                runRow(run)
                                if run.id != listed.last?.id { Divider().padding(.leading,42) }
                            }
                        }.padding(.horizontal,12).padding(.vertical,4)
                    }
                }.benchSurface()
            }
            Text("A run that reports its own progress is only as current as its last report. A process that is gone has ended, which does not mean it succeeded.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addPort() {
        if let n = Int(port), (1...65535).contains(n), settings.ports.count < 16 {
            change { $0.ports.append(n) }; port = ""
            Task { await probe() }
        } else { error = "Enter a port from 1 to 65535. Up to 16 ports." }
    }
    // Model servers on this Mac. Every port that is asked has its own line whether or not something
    // answers, so an empty result still says what was looked at.
    private var models: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Model servers on this Mac").font(.headline)
                    Text("Each port on 127.0.0.1 is asked which models it serves.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                TextField("Port", text: $port).textFieldStyle(.plain).onSubmit(addPort)
                    .padding(.horizontal, 11).frame(width: 86, height: 32)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityLabel("Port to check")
                Button("Add Port", action: addPort).buttonStyle(BenchButton())
            }
            ScrollView {
                VStack(spacing: 0) {
                    if settings.ports.isEmpty {
                        Text("No port is checked. Add the one your server listens on.").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    }
                    ForEach(settings.ports, id: \.self) { number in
                        ServerRow(port: number, service: services.first { $0.port == number }, checked: checked != nil) {
                            change { $0.ports.removeAll { $0 == number } }
                            services.removeAll { $0.port == number }
                        }
                        if number != settings.ports.last { Divider().padding(.leading, 21) }
                    }
                }.padding(.horizontal, 15).padding(.vertical, 5).benchSurface()
            }
            if let checked {
                Text("Checked \(checked, style: .time) · An advertised model may not be loaded.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let disk = drives.first(where: { $0.id == drive }) {
                DriveSummary(disk:disk.destination) {
                    Button("Open Drive") { NSWorkspace.shared.open(disk.url) }
                }
            }
            StorageStrip(title:"In the folders Simmer watches · all drives",parts:storageParts)
                .help("Model caches, the output folders of tracked runs and the folders you added. Simmer only reads them.")
            HStack {
                ResourceSearch(prompt:"Filter folders or files",query:$filter)
                let sorts = ["Largest","Oldest change","Weights"]
                BenchMenu(title:"Order",value:sorts[storageOrder],symbol:"arrow.up.arrow.down",width:150,items:sorts) { storageOrder = $0 }
                Toggle("Old and large (\(candidates.count))", isOn: $review).toggleStyle(.button).buttonStyle(BenchButton(primary:review))
                    .help("Only folders of 1 GB or more that have not changed for 30 days. Simmer never deletes anything.")
                let folders: [(String,() -> Void)] = inventory.roots.flatMap { path -> [(String,() -> Void)] in
                    var list: [(String,() -> Void)] = [("Open " + path,{ NSWorkspace.shared.open(URL(fileURLWithPath: path)) })]
                    if settings.folders.contains(path) {
                        list.append(("Stop watching " + (path as NSString).lastPathComponent,{ change { $0.folders.removeAll { $0 == path } } }))
                    }
                    return list
                }
                BenchMenu(title:"Watched folders",value:"Watched folders (\(inventory.roots.count))",symbol:"folder",width:226,
                          items:folders.map(\.0)) { folders[$0].1() }
            }
            if inventory.incomplete { Text("Partial scan · review disabled. Check permissions or select a smaller folder.").foregroundStyle(.orange) }
            // One folder on one line, as a run or a model is, under a row that names the columns.
            // What else there is to say about it, and what can be done with it, opens under the line.
            let items = visibleItems
            VStack(spacing:0) {
                HStack(spacing:10) {
                    Text("FOLDER")
                    Spacer(minLength:6)
                    Text("CONTAINS").frame(width:190,alignment:.leading)
                    Text("LAST CHANGE").frame(width:84,alignment:.trailing)
                    Text("SIZE").frame(width:80,alignment:.trailing)
                    Color.clear.frame(width:9,height:1)
                }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal,22).frame(height:34)
                SheetRule(margin:0)
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(items) { item in
                            folderRow(item,first:item.id == items.first?.id)
                            if item.id != items.last?.id { Divider().padding(.leading,10) }
                        }
                    }.padding(.horizontal,12).padding(.vertical,4)
                }
            }.benchSurface()
            .overlay { if items.isEmpty && !scanning { Text(review ? "Nothing old and large." : "No matching folders").foregroundStyle(.secondary) } }
            HStack {
                if scanning { ProgressView().controlSize(.small) }
                if let scanned { Text("Scanned \(scanned, style: .time)") }
                Text("· \(sizeText(inventory.items.reduce(0) { $0 + $1.bytes })) in watched folders · A folder that has not changed may still be in use.")
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private var visibleItems: [InventoryItem] {
        let list = (review ? candidates : inventory.items).filter { filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter) }
        if storageOrder == 1 { return list.sorted { ($0.latest ?? .distantFuture) < ($1.latest ?? .distantFuture) } }
        if storageOrder == 2 { return list.sorted { $0.checkpointBytes > $1.checkpointBytes } }
        return list
    }
    private var storageParts: [StorageStrip.Part] {
        var models: Int64 = 0, weights: Int64 = 0, archives: Int64 = 0, logs: Int64 = 0, other: Int64 = 0
        for item in inventory.items {
            if item.path.contains("/.ollama/models/") || item.path.contains("/.cache/huggingface/hub/models--") ||
                item.path.contains("/.cache/huggingface/hub/blobs") || item.path.contains("/.lmstudio/models/") {
                models += item.bytes
            } else {
                weights += item.checkpointBytes
                archives += item.archiveBytes
                logs += item.logBytes
                other += item.bytes - item.checkpointBytes - item.archiveBytes - item.logBytes
            }
        }
        let parts: [StorageStrip.Part] = [.init(name:"Model caches",bytes:models,color:palette.accent),
            .init(name:"Weights",bytes:weights,color:.slate),.init(name:"Archives",bytes:archives,color:.sage),
            .init(name:"Logs",bytes:logs,color:.sand),.init(name:"Other",bytes:other,color:.gray)]
        return parts.filter { $0.bytes > 0 }
    }

    private func mark(_ word: String, _ symbol: String, _ color: Color) -> some View {
        Label(word,systemImage:symbol).labelStyle(.titleAndIcon).font(.caption.weight(.medium)).foregroundStyle(color).fixedSize()
    }
    private func folderRow(_ item: InventoryItem, first: Bool) -> some View {
        let name = item.path.hasSuffix("/blobs") ? (item.path.contains("/.ollama/") ? "Ollama · shared blobs" : "Shared blobs")
            : (item.path as NSString).lastPathComponent
        let parent = ((item.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        let kept = settings.keep.contains(item.path)
        let open = openItem == item.path || (checkDetails && openItem == nil && first)
        var holds = [String]()
        if item.checkpointBytes > 0 { holds.append("Weights " + sizeText(item.checkpointBytes)) }
        if item.archiveBytes > 0 { holds.append("Archives " + sizeText(item.archiveBytes)) }
        if item.logBytes > 0 { holds.append("Logs " + sizeText(item.logBytes)) }
        if holds.isEmpty { holds.append("\(item.files) files") }
        let since: Double? = item.latest.map { max(0,Date().timeIntervalSince($0)) }
        let ago: String = since.map { $0 < 86400 ? "today" : "\(Int($0/86400))d ago" } ?? "—"
        return VStack(alignment:.leading,spacing:0) {
            Button { openItem = open ? nil : item.path } label: {
                HStack(spacing:10) {
                    Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    Text(parent).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:6)
                    // A state is said in a word, and only when there is one.
                    if item.reason != nil { mark("Old and large","clock",.orange) }
                    else if item.protected { mark("In use","lock",.secondary) }
                    if kept { mark("Kept","pin.fill",.secondary) }
                    Text(holds.joined(separator:" · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .frame(width:190,alignment:.leading)
                    Text(ago).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).frame(width:84,alignment:.trailing)
                    Text(sizeText(item.bytes)).monospacedDigit().lineLimit(1).frame(width:80,alignment:.trailing)
                    Image(systemName:"chevron.down").rotationEffect(.degrees(open ? 180 : 0)).font(.caption).foregroundStyle(.tertiary)
                }.padding(.horizontal,10).frame(height:38).contentShape(Rectangle())
            }.buttonStyle(RowButton(reach:0)).help(open ? "Hide the details" : item.path)
                .accessibilityValue(open ? "Details shown" : "Details hidden")
            if open {
                VStack(alignment:.leading,spacing:9) {
                    Text(item.path).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    HStack(spacing:6) {
                        Text("\(item.files) files")
                        if let date = item.latest { Text("· last changed"); Text(date,style:.date) }
                        if !item.runs.isEmpty { Text("· runs: " + item.runs.joined(separator:", ")).lineLimit(1).truncationMode(.tail) }
                    }.font(.callout)
                    if let reason = item.reason {
                        Text(reason + ". Simmer never deletes anything. Reveal it and decide in Finder.").font(.callout).foregroundStyle(.orange)
                    } else if item.protected {
                        Text("In use: a run that is still going writes here, or several models share it. It is never listed under Old and large.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    HStack(spacing:8) {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.path)]) } label: {
                            Label("Reveal in Finder",systemImage:"folder")
                        }
                        Button(kept ? "Stop keeping" : "Keep out of Old and large") { keep(item.path) }.disabled(scanning)
                            .help(kept ? "Let this folder be listed under Old and large again" : "Never list this folder under Old and large")
                    }.buttonStyle(BenchButton())
                }.padding(.horizontal,10).padding(.top,2).padding(.bottom,12)
            }
        }.contextMenu {
            Button(kept ? "Stop keeping" : "Keep out of Old and large") { keep(item.path) }.disabled(scanning)
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
        }
    }
    private func keep(_ path: String) {
        change { settings in
            if settings.keep.contains(path) { settings.keep.removeAll { $0 == path } }
            else { settings.keep.append(path) }
        }
    }
    private func reveal(_ path: String) -> some View {
        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }
    private func choose(_ accept: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let path = panel.url?.path { accept(path) }
    }
    private func refresh() {
        do {
            if Connections.demo {
                // A capture meant to be shared lists made-up runs and the default ports.
                settings = Registry.Settings()
                runs = Demo.runs
            } else {
                settings = try registry.preferences()
                runs = try registry.combinedExperiments()
            }
            selectedKeys = selection.map(\.historyKey)
            if CommandLine.arguments.contains("--check-compare") && CommandLine.arguments.contains("--check") {
                runs = comparisonFixtures()
                selectedKeys = runs.map(\.historyKey)
            }
            if CommandLine.arguments.contains("--check-forecast") && CommandLine.arguments.contains("--check") {
                runs = forecastFixtures()
                selectedKeys = []
            }
        }
        catch { self.error = error.localizedDescription }
    }
    private func change(_ edit: (inout Registry.Settings) -> Void) {
        if Connections.demo {
            // A check never writes the owner's settings.
            var value = settings
            edit(&value)
            settings = value
            return
        }
        do {
            var value = try registry.preferences()
            edit(&value)
            value.folders = Set(value.folders).sorted()
            value.ports = Set(value.ports).sorted()
            try registry.save(value)
            settings = value
            error = ""
            if tab == 2 { scan() }
        } catch { self.error = error.localizedDescription }
    }
    private func probe() async {
        refresh()
        if Connections.demo {
            library = Demo.library
            services = Demo.services
            checked = Date()
            return
        }
        library = await Task.detached(priority: .utility) { ModelLibrary.scan(extra:Drive.list().dropFirst().map(\.store)) }.value
        let result = await ModelService.discover(settings.ports)
        if !Task.isCancelled { services = result; checked = Date() }
    }
    private func scan() {
        guard !scanning else { return }
        if Connections.demo {
            drives = Demo.drives
            drive = drives[0].id
            inventory = Demo.inventory
            scanned = Date()
            return
        }
        drives = Drive.list()
        Events.shared.storage("",drives.map(\.destination))
        if !drives.contains(where: { $0.id == drive }) { drive = drives.first?.id ?? "" }
        scanning = true
        Task {
            defer { scanning = false }
            do {
                inventory = try await Task.detached(priority: .utility) { try Inventory.scan() }.value
                scanned = Date()
            } catch { self.error = error.localizedDescription }
        }
    }
}
