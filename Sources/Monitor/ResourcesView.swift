import SwiftUI
import WidgetCore

private func sizeText(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
}

private struct ModelTabs: View {
    @Binding var page: Int
    let local: Bool
    @Namespace private var indicator
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let titles = ["Library","Transfers","Servers"]
    private var animated: Bool { !reduced && !checkReducedMotion }

    var body: some View {
        HStack(spacing:12) {
            ForEach(0..<(local ? 3 : 2),id:\.self) { index in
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
        .animation(animated ? .easeOut(duration:0.17) : nil,value:local)
        .animation(animated ? .easeOut(duration:0.12) : nil,value:hovered)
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
    @State private var free: Int64 = 0
    @State private var drive = ""
    @State private var drives = [Drive]()
    @State private var storageOrder = 0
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
    @State private var allRuns = false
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
    @State private var trainingRun:Experiment?
    @State private var name = ""
    @State private var pid = ""
    @State private var folder = ""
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
                    ModelTabs(page:$downloads.page,local:local)
                } else if tab == 2 && local {
                    BenchMenu(title:"Drive",value:drives.first { $0.id == drive }?.name ?? "Select drive",
                              symbol:"internaldrive",width:190,items:drives.map(\.name)) { [drives] index in
                        drive = drives[index].id
                    }
                } else if tab == 0 { Text("Run registry").font(.headline) }
                Spacer()
                if tab == 1 && downloads.page == 1 { EmptyView() }
                else if tab == 0 {
                    Button { showCloud = true } label: {
                        Label(cloud.busy ? "Syncing…" : (cloud.pending == nil ? "W&B Cloud" : "W&B waiting"),systemImage:"cloud")
                    }.help(cloud.message.isEmpty ? "Sync project history" : cloud.message)
                    Button("Import logs…") { importingLog = true }
                    Button("Track Run…") { editing = true }
                } else if !local {
                    Button { reload += 1 } label: { Label("Refresh",systemImage:"arrow.clockwise") }.buttonStyle(BenchButton(quiet:true))
                } else if tab == 1 {
                    Button { Task { await probe() } } label: { Label("Refresh",systemImage:"arrow.clockwise") }.buttonStyle(BenchButton(quiet:true))
                } else {
                    Button("Add Folder…") { choose { path in change { $0.folders.append(path) } } }
                    Button("Rescan") { scan() }.disabled(scanning)
                }
            }.buttonStyle(BenchButton())
            .background(alignment:.bottom) { if tab == 1 { Divider() } }
            if tab == 0 {
                HStack(spacing:12) {
                    Toggle("Auto-discover",isOn:$remote.autoDiscover).toggleStyle(.switch).controlSize(.small)
                        .help("Match TensorBoard, W&B and training logs to active processes every 45 seconds. Manual links take priority.")
                    if remote.autoDiscover {
                        ForEach(remote.selected.isEmpty ? [""] : ["",remote.selected],id:\.self) { host in
                            Text((host.isEmpty ? "This Mac" : host) + " · " +
                                 (remote.discovering.contains(host) ? "Scanning…" : remote.discoveryStatus[host] ?? "Waiting for sample"))
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }.font(.callout)
            }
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
                    case 0: LibraryView(downloads: downloads, library: library, services: services, disks:Drive.list().map(\.destination))
                    default: models
                    }
                default: storage
                }
                }
            }.enter([String(tab),tab == 1 ? String(downloads.page) : "",tab == 0 ? "" : downloads.machine])
            if tab == 1 {
                HStack {
                    if local { Label("Home disk · " + diskSize(free) + " free", systemImage: "internaldrive") }
                    else { Label(downloads.machine,systemImage:"desktopcomputer") }
                    Spacer()
                    Button { model.resourceTab = 2 } label: { Label("Manage storage",systemImage:"internaldrive") }.buttonStyle(BenchButton(quiet:true))
                }.foregroundStyle(.secondary)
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
        }.sheet(item:$trainingRun) { run in
            CompareRuns(runs:[run],training:true,remote:remote).environment(\.benchPalette,palette)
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
            VStack(alignment: .leading, spacing: 14) {
                Text("Track a local experiment").font(.headline)
                TextField("Run name", text: $name)
                TextField("Running process ID", text: $pid)
                Button(folder.isEmpty ? "Select output folder…" : folder) { choose { folder = $0 } }
                HStack {
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Track") {
                        do {
                            try registry.report(UUID().uuidString, name: name, state: "running",
                                                folder: folder.isEmpty ? nil : folder, pid: Int32(pid))
                            name = ""; pid = ""; folder = ""; error = ""
                            refresh()
                        } catch { self.error = error.localizedDescription }
                        editing = false
                    }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || Int32(pid) == nil)
                }
            }.padding(24).frame(width: 430)
        }.alert("Change experiment process?", isPresented: Binding(get: { confirming != nil },
            set: { if !$0 { confirming = nil } }), presenting: confirming) { run in
                Button("Cancel", role: .cancel) {}
                Button(run.state == "paused" ? "Resume" : "Pause") {
                    do {
                        try registry.control(run.id, resume: run.state == "paused", expected: run.start)
                        refresh()
                    } catch { self.error = error.localizedDescription }
                }
        } message: { run in Text("\(run.name) · PID \(run.pid ?? 0). Only this process will be affected. Pausing may hold memory and locks.") }
    }

    private var experiments: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tracked runs").font(.title3.bold())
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
                Spacer()
                if !model.notifications {
                    Button("Enable alerts",action:model.toggle).buttonStyle(BenchButton())
                }
                Button("Copy CLI Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/monitorctl").path, forType: .string)
                }
            }
            if runs.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "waveform.path.ecg.rectangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No experiments tracked").font(.headline)
                    Text(remote.autoDiscover ? "Watching for TensorBoard, W&B and step-based training logs." : "Track a process or import a training log.").foregroundStyle(.secondary)
                    Button("Browse Processes") { model.page = 2 }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(listed) { run in
                    let task = model.sample.processes.first { $0.pid == run.pid && $0.start == run.start }
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Toggle(isOn:Binding(get:{ selectedKeys.contains(run.historyKey) },set:{ enabled in
                                if enabled && selectedKeys.count < 4 { selectedKeys.append(run.historyKey) }
                                else { selectedKeys.removeAll { $0 == run.historyKey } }
                            })) { Text("Compare " + run.name) }
                                .toggleStyle(.checkbox).labelsHidden().disabled(selectedKeys.count >= 4 && !selectedKeys.contains(run.historyKey))
                                .help("Select up to four runs")
                            Text(run.name).font(.headline).lineLimit(1).truncationMode(.middle)
                            TaskBadge(state:remote.status(run))
                            Button("Training") { trainingRun = run }.buttonStyle(BenchButton(quiet:true))
                            if run.cloud?.id != run.id {
                                Button { model.historyRun = run } label: {
                                    Label("History",systemImage:"chart.xyaxis.line")
                                }.buttonStyle(BenchButton(quiet:true))
                            }
                            Spacer()
                            if run.remoteIdentity?.hasPrefix("windows:") == true && remote.selected == run.remoteHost {
                                Button("Show process") {
                                    remote.windowsSearch = run.remotePID.map(String.init) ?? ""
                                    remote.scope(true)
                                    model.page = 5
                                }.disabled(remote.job(run) == nil)
                            }
                            if let path = run.folder { reveal(path) }
                            if task != nil && ["running","paused"].contains(run.state) {
                                Button(run.state == "paused" ? "Resume…" : "Pause…") { confirming = run }
                            }
                        }
                        if let forecast = forecasts.estimates[run.historyKey] {
                            // One line carries the conclusion. Its basis opens on demand.
                            let now = Date(), alive = RunForecasts.alive(run,remote,now), open = forecastDetail == run.historyKey
                            HStack {
                                StateBar(value:forecast.fraction,tone:RunTone(forecast,alive:alive,now:now)).frame(width:220)
                                Button { forecastDetail = open ? nil : run.historyKey } label: {
                                    HStack(spacing:6) {
                                        Text(forecast.line(now:now,alive:alive,fields:model.appearance.runLine)).monospacedDigit()
                                            .foregroundStyle(alive ? Color.primary : Color.orange)
                                        Image(systemName:open ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.secondary)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).help("Show what this estimate is based on")
                                Spacer(minLength:0)
                            }
                            if open {
                                Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:4) {
                                    ForEach(forecast.details(now:now,alive:alive,alerts:model.notifications),id:\.0) { label,value in
                                        GridRow {
                                            Text(label).foregroundStyle(.secondary)
                                            Text(value).monospacedDigit()
                                        }
                                    }
                                }.font(.callout).padding(.vertical,2)
                            }
                        } else if let progress = run.progress {
                            HStack { ProgressView(value: Double(progress), total: 100); Text("\(progress)%") }
                        }
                        HStack {
                            if run.cloud?.id != run.id && (run.cloud != nil || !cloud.projects.isEmpty) {
                                Button { linkCloud = run } label: { Image(systemName:"link") }
                                    .buttonStyle(.plain).help("Link or unlink W&B run")
                            }
                            if let row = run.cloud {
                                Label(row.path,systemImage:"cloud").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            } else { Text(run.id).textSelection(.enabled) }
                            if let host = run.remoteHost, let pid = run.remotePID {
                                Text("\(host) · PID \(pid)")
                                if let job = remote.job(run) {
                                    if job.windows {
                                        Text("Windows")
                                    } else if let gpu = job.gpuMiB { Text("\(gpu) MiB VRAM") }
                                }
                            }
                            if let pid = run.pid { Text("PID \(pid)") }
                            if let cpu = task?.cpu { Text(String(format: "%.1f%% CPU", cpu)) }
                            if let bytes = task?.bytes { Text(sizeText(Int64(bytes))) }
                            Spacer()
                            (Text("updated ") + Text(run.updated, style: .relative) + Text(" ago")).help("Last change to this run's record")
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
                        if let note = run.note { Text(note).lineLimit(2).textSelection(.enabled) }
                    }.padding(.vertical, 6)
                }
            }
            Text("Reported runs rely on agent updates. An unavailable PID does not prove success.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("127.0.0.1").font(.headline)
                Text(settings.ports.map(String.init).joined(separator: ", ")).foregroundStyle(.secondary)
                Spacer()
                TextField("Port", text: $port).frame(width: 64)
                Button("Add") {
                    if let n = Int(port), (1...65535).contains(n), settings.ports.count < 16 {
                        change { $0.ports.append(n) }; port = ""
                        Task { await probe() }
                    } else { error = "Enter a port from 1 to 65535. Up to 16 ports." }
                }
            }
            if services.isEmpty {
                Text(checked == nil ? "Checking local servers…" : "No compatible model list found on these ports.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(services) { service in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(service.kind) · :\(service.port)").font(.headline)
                        Text(service.state).foregroundStyle(.secondary)
                        if service.models.isEmpty && service.kind == "Ollama" { Text("No models loaded") }
                        ForEach(service.models, id: \.self) { Text($0).textSelection(.enabled) }
                    }.padding(.vertical, 5)
                }
            }
            if let checked { Text("Checked \(checked, style: .time) · An advertised model may not be loaded.").font(.caption) }
        }
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let disk = drives.first(where: { $0.id == drive }) {
                DriveSummary(disk:disk.destination) {
                    Button("Open Drive") { NSWorkspace.shared.open(disk.url) }
                }
            }
            StorageStrip(title:"Indexed folders · all drives",parts:storageParts)
            HStack {
                ResourceSearch(prompt:"Filter folders or files",query:$filter)
                let sorts = ["Largest","Oldest change","Weights"]
                BenchMenu(title:"Order",value:sorts[storageOrder],symbol:"arrow.up.arrow.down",width:150,items:sorts) { storageOrder = $0 }
                Toggle("Review (\(candidates.count))", isOn: $review).toggleStyle(.button).buttonStyle(BenchButton(primary:review))
                Menu("Folders (\(inventory.roots.count))") {
                    ForEach(inventory.roots, id: \.self) { path in
                        Button(path) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                        if settings.folders.contains(path) {
                            Button("Stop watching " + (path as NSString).lastPathComponent) {
                                change { $0.folders.removeAll { $0 == path } }
                            }
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize()
            }
            if inventory.incomplete { Text("Partial scan · review disabled. Check permissions or select a smaller folder.").foregroundStyle(.orange) }
            List(visibleItems) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.path.hasSuffix("/blobs") ? (item.path.contains("/.ollama/") ? "Ollama · shared blobs" : "Shared blobs") : (item.path as NSString).lastPathComponent).font(.headline).lineLimit(1)
                        Text((item.path as NSString).deletingLastPathComponent).font(.caption).truncationMode(.middle).lineLimit(1)
                            .foregroundStyle(.secondary).help(item.path)
                        HStack {
                            Text("\(item.files) files")
                            if let date = item.latest { Text(date, style: .date) }
                            if let reason = item.reason { Text(reason).foregroundStyle(.orange) }
                            if item.protected { Label("Protected", systemImage: "lock") }
                        }.font(.caption)
                        if !item.runs.isEmpty { Text("Runs · " + item.runs.joined(separator: ", ")).font(.caption).lineLimit(1) }
                        HStack {
                            if item.checkpointBytes > 0 { Text("Weights " + sizeText(item.checkpointBytes)) }
                            if item.archiveBytes > 0 { Text("Archives " + sizeText(item.archiveBytes)) }
                            if item.logBytes > 0 { Text("Logs " + sizeText(item.logBytes)) }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(sizeText(item.bytes)).monospacedDigit()
                    Button(settings.keep.contains(item.path) ? "Unpin" : "Keep") {
                        change { settings in
                            if settings.keep.contains(item.path) { settings.keep.removeAll { $0 == item.path } }
                            else { settings.keep.append(item.path) }
                        }
                    }.disabled(scanning)
                    reveal(item.path)
                }.padding(.vertical, 6).buttonStyle(BenchButton()).listRowBackground(Color.clear)
            }.listStyle(.plain).scrollContentBackground(.hidden).padding(.horizontal,8).benchSurface()
            .overlay { if visibleItems.isEmpty && !scanning { Text("No matching items").foregroundStyle(.secondary) } }
            HStack {
                if scanning { ProgressView().controlSize(.small) }
                if let scanned { Text("Scanned \(scanned, style: .time)") }
                Text("· \(sizeText(inventory.items.reduce(0) { $0 + $1.bytes })) indexed · Age alone does not establish disuse.")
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
            settings = try registry.preferences()
            runs = try registry.combinedExperiments()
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
        library = await Task.detached(priority: .utility) { ModelLibrary.scan(extra:Drive.list().dropFirst().map(\.store)) }.value
        free = Drive.list().first?.free ?? 0
        let result = await ModelService.discover(settings.ports)
        if !Task.isCancelled { services = result; checked = Date() }
    }
    private func scan() {
        guard !scanning else { return }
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
