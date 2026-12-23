import SwiftUI
import WidgetCore

struct Transfer: Identifiable, Codable {
    private(set) var id = UUID()
    let source: ModelSource
    let name: String
    var file: String?
    var revision: String?
    var host = ""
    var disk: ModelDisk?
    var origin: Origin?
    var move = false
    func matches(_ other:Transfer) -> Bool {
        guard name == other.name, source == other.source, file == other.file, revision == other.revision else { return false }
        guard host == other.host, disk?.root == other.disk?.root, origin?.host == other.origin?.host else { return false }
        return origin?.entry.path == other.origin?.entry.path
    }
    var target: String { (host.isEmpty ? "This Mac" : host) + " · " + (disk?.name ?? "Ollama") }
    var state = "Queued"
    var message = ""
    var percent: Double?
    var bytes: ByteProgress?
    var canPause: Bool {
        if state == "Queued" || state == "Waiting for connection" { return true }
        if state != "Downloading" { return false }
        return bytes == nil || bytes?.done != bytes?.total || bytes?.layer == true
    }
    var customMB: Int?
    var boosted: Bool?
    var retries = 0
    var peer: String { host.isEmpty ? origin?.host ?? "" : host }
    var active: Bool { ["Queued","Downloading","Stopping","Yielding","Waiting for connection","Paused","Pausing"].contains(state) }
}

final class Downloads: ObservableObject {
    @Published var machine = ""
    @Published var jobs = [Transfer]() { didSet { if !shuttingDown && !updatingMeter && journal != nil { persist() } } }
    @Published var revision = 0
    @Published var presenting = false
    @Published var page = 0
    @Published var expandedTask: UUID?
    var relocating: Origin?
    var initial: Transfer?
    private let runner: ((Transfer) -> (URL, [String]))?
    init(runner: ((Transfer) -> (URL, [String]))? = nil) { self.runner = runner }
    private var processes = [UUID:Process]()
    private var rates = [UUID:TransferRate]()
    @Published private(set) var limits = QueueLimits()
    func rate(for id: UUID) -> TransferRate { rates[id] ?? TransferRate() }
    var running: Int { jobs.filter { ["Downloading","Pausing","Yielding","Stopping"].contains($0.state) }.count }

    private var channels = [UUID:RateChannel]()
    private var startedAt = [UUID:Double]()
    @Published private(set) var allocations = [UUID:Int]()
    func setLimit(_ id:UUID, mb:Int?) {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.managed && $0.active }) else { return }
        jobs[i].customMB = mb.map { min(10000,max(0,$0)) }
        rebalance()
    }

    var priorityID: UUID? { jobs.first { $0.active && $0.boosted == true }?.id }
    private var observedPeak = 0
    private var pool = Set<UUID>()
    func rebalance(adaptive:Bool = false, now:Double = ProcessInfo.processInfo.systemUptime) {
        guard !shuttingDown else { return }
        let total = limits.aggregate*1_000_000
        let priority = priorityID.flatMap { channels[$0] == nil ? nil : $0 }
        if adaptive && (channels.count < 2 || (total == 0 && priority == nil)) { return }
        var ceilings = [UUID:Int](), usage = [UUID:Double]()
        for job in jobs where channels[job.id] != nil {
            ceilings[job.id] = limits.speed(for:job)*1_000_000
            if adaptive || (total == 0 && priority != nil), let start = startedAt[job.id], now-start > 4 {
                usage[job.id] = rates[job.id]?.speed(at:now) ?? 0
            }
        }
        // Without a configured pool, estimate capacity from concurrent traffic.
        // Leave the priority worker uncapped so that it can discover more capacity.
        let members = Set(channels.keys)
        if pool != members || priority == nil || total > 0 { observedPeak = 0 }
        pool = members
        var budget = total
        if total == 0, let id = priority, members.count > 1,
           usage.count == members.count, (usage[id] ?? 0) > 0 {
            observedPeak = max(observedPeak,Int(min(1e14,usage.values.reduce(0,+))))
            if observedPeak >= 1024 { budget = observedPeak }
        }
        var previous = allocations
        if total == 0, let id = priority, budget > 0 { previous[id] = budget * 7 / 10 }
        var next = Bandwidth.allocate(total:budget,ceilings:ceilings,previous:previous,
                                      usage:adaptive ? usage : [:],priority:priority)
        if total == 0, let id = priority { next[id] = ceilings[id] }
        guard next != allocations else { return }
        for (id,value) in next { channels[id]?.send(value) }
        allocations = next
    }

    func configure(_ value: QueueLimits) {
        limits = value.validated
        rebalance()
        startNext()
    }

    func pauseAll() {
        for i in jobs.indices where jobs[i].state == "Yielding" { jobs[i].state = "Pausing" }
        let ids = jobs.filter(\.canPause).map(\.id)
        for id in ids { pause(id) }
    }

    func resumeAll() {
        var updated = jobs
        for i in updated.indices where updated[i].state == "Paused" {
            updated[i].state = "Queued"
            updated[i].message = ""
        }
        jobs = updated
        startNext()
    }

    func reorder(_ visible: [UUID], from offsets: IndexSet, to destination: Int) {
        let ids = Set(visible)
        let indices = jobs.indices.filter { ids.contains(jobs[$0].id) && jobs[$0].reorderable }
        var sorted = indices.map { jobs[$0] }
        guard sorted.map(\.id) == visible, destination >= 0 && destination <= sorted.count,
              offsets.allSatisfy({ sorted.indices.contains($0) }) else { return }
        sorted.move(fromOffsets:offsets,toOffset:destination)
        var updated = jobs
        for (i,job) in zip(indices,sorted) { updated[i] = job }
        if sorted.first?.id != visible.first, let first = sorted.first,
           visible.first == jobs.first(where:{ $0.reorderable })?.id || destination == 0 {
            applyPriority(first.id,to:updated)
        } else {
            jobs = updated
        }
    }

    func prioritize(_ id: UUID?) {
        applyPriority(id,to:jobs)
    }

    private func applyPriority(_ id: UUID?, to ordered: [Transfer]) {
        var updated = ordered
        if let id {
            guard let i = updated.firstIndex(where:{ $0.id == id && $0.reorderable }) else { return }
            let first = updated.remove(at:i)
            updated.insert(first,at:0)
        }
        for i in updated.indices { updated[i].boosted = updated[i].id == id ? true : nil }
        jobs = updated
        rebalance()
        startNext()
    }

    private func yieldSlotIfNeeded() {
        guard let id = priorityID, let urgent = jobs.first(where:{ $0.id == id && $0.state == "Queued" }) else { return }
        let active = jobs.filter { processes[$0.id] != nil }
        guard active.allSatisfy({ $0.state == "Downloading" && !$0.conflicts(with:urgent) }) else { return }
        let copy = urgent.origin != nil
        let same = active.filter { ($0.origin != nil) == copy }
        let limit = copy ? limits.copies : limits.downloads
        guard active.count <= limits.parallel, same.count <= limit,
              active.count == limits.parallel || same.count == limit else { return }
        let candidates = same.count == limit ? same : active
        guard let victim = candidates.last(where:{ $0.managed && !$0.move && $0.canPause }),
              let i = jobs.firstIndex(where:{ $0.id == victim.id }),
              let process = processes[victim.id], process.isRunning else { return }
        jobs[i].state = "Yielding"
        process.terminate()
    }

    private var updatingMeter = false
    private var lastMeterSave = 0.0
    func updateMeter(_ value: ByteProgress, index: Int, now: Double = ProcessInfo.processInfo.systemUptime) {
        rates[jobs[index].id,default:TransferRate()].record(value,at:now)
        updatingMeter = true
        jobs[index].bytes = value
        updatingMeter = false
        if now-lastMeterSave >= 5 {
            lastMeterSave = now
            persist()
        }
    }
    private var journal: TransferJournal?
    private var shuttingDown = false
    private var inaccessible = false
    @Published private(set) var saveError = ""

    func restore(from directory: URL) {
        do {
            let storage = try TransferJournal(directory:directory)
            let pending = try storage.load()
            limits = storage.limits
            journal = storage
            jobs = pending
            if let first = jobs.first {
                machine = first.host
                page = 1
                if runner == nil { Events.shared.add(first.peer,"Restored \(pending.count) pending transfers",notify:false) }
            }
            startNext()
        } catch {
            inaccessible = true
            saveError = "Queue unavailable. " + error.localizedDescription
        }
    }

    @discardableResult private func persist() -> Bool {
        if inaccessible { return false }
        do {
            try journal?.save(jobs,limits:limits)
            if !saveError.isEmpty { saveError = "" }
            return true
        } catch {
            saveError = "Cannot save transfers. " + error.localizedDescription
            return false
        }
    }

    func suspendForExit() -> Bool {
        guard journal == nil || persist() else { return false }
        shuttingDown = true
        for process in processes.values where process.isRunning { process.terminate() }
        processes.removeAll()
        for channel in channels.values { channel.close() }
        channels.removeAll()
        return true
    }

    func dismiss(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.state == "Review move" }) else { return }
        jobs[i].state = "Cancelled"
        jobs[i].message = ""
    }

    func selectMachine(_ host: String) {
        guard host != machine else { return }
        if !host.isEmpty && page == 2 { page = 0 }
        machine = host
    }

    func present(_ transfer: Transfer? = nil) {
        relocating = transfer?.origin
        initial = transfer
        presenting = true
    }

    func enqueue(_ job: Transfer) {
        guard !inaccessible && !shuttingDown else { return }
        if let initial, initial.state == "Review move", presenting { dismiss(initial.id) }
        machine = job.host
        if !jobs.contains(where: { $0.active && $0.matches(job) }) {
            jobs.append(job)
        }
        page = 1
        startNext()
    }

    func pause(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.canPause }) else { return }
        jobs[i].message = ""
        if let process = processes[id] {
            jobs[i].state = "Pausing"
            if process.isRunning { process.terminate() }
        } else {
            jobs[i].state = "Paused"
        }
    }

    func resume(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.state == "Paused" }) else { return }
        jobs[i].state = "Queued"
        jobs[i].message = ""
        startNext()
    }

    func cancel(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.active }) else { return }
        if let process = processes[id] {
            jobs[i].state = "Stopping"
            if process.isRunning { process.terminate() }
        } else {
            jobs[i].state = "Cancelled"
            jobs[i].message = ""
        }
    }

    func reconnect(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id && $0.state == "Waiting for connection" }) else { return }
        jobs[index].state = "Queued"
        jobs[index].message = ""
        startNext()
    }

    func disconnect(_ host:String) {
        for job in jobs where job.active && job.state != "Paused" && job.state != "Pausing" && job.peer == host { cancel(job.id) }
    }

    private func waitForConnection(_ index: Int) {
        jobs[index].retries += 1
        let job = jobs[index]
        let delay = runner == nil ? min(60,5 << min(job.retries-1,4)) : 0
        jobs[index].state = "Waiting for connection"
        jobs[index].message = "Saved progress · automatic retry in up to " + String(delay) + "s"
        if runner == nil {
            Events.shared.state(job.peer,job.id.uuidString,true,"Transfer interrupted · " + job.name,"")
        }
        DispatchQueue.main.asyncAfter(deadline:.now() + (delay == 0 ? 0.1 : Double(delay))) { [weak self] in
            guard let self, self.jobs.first(where: { $0.id == job.id })?.retries == job.retries else { return }
            self.reconnect(job.id)
        }
    }

    private func startNext() {
        guard !shuttingDown, persist() else { return }
        yieldSlotIfNeeded()
        while processes.count < limits.parallel {
            let running = jobs.filter { processes[$0.id] != nil }
            let copies = running.filter { $0.origin != nil }.count
            guard let i = jobs.firstIndex(where: { job in
                guard job.state == "Queued" else { return false }
                if job.origin == nil && running.count-copies >= limits.downloads { return false }
                if job.origin != nil && copies >= limits.copies { return false }
                return !running.contains { job.conflicts(with:$0) }
            }) else { return }
            start(i)
        }
    }

    private func start(_ i: Int) {
        let job = jobs[i]
        let cap = limits.speed(for:job)
        do {
            let tool: Process
            var payload = Data()
            let channel = job.managed ? RateChannel() : nil
            var arguments = try job.origin != nil ? [] : job.source.arguments(job.name, file: job.file, revision: job.revision)
            if let fixture = runner?(job) {
                tool = Process()
                tool.executableURL = fixture.0
                tool.arguments = fixture.1
            } else if let origin = job.origin {
                let (process, data) = try origin.process(job,limitMB:cap,live:true)
                tool = process
                payload = data
            } else if !job.host.isEmpty {
                guard job.source == .huggingFace, let disk = job.disk else { throw ResourceError("Choose a remote drive") }
                tool = try Remote.process(job.host)
                let request = ["action":"download", "live":"1", "limitMB":String(cap), "job":job.id.uuidString, "name":job.name, "file":job.file ?? "", "revision":job.revision ?? "",
                               "cache":disk.cache, "device":disk.device]
                payload = RateChannel.bootstrap(tool,source:try MachineLibrary.script(request))
            } else {
                tool = Process()
                if job.source == .huggingFace {
                    guard let disk = job.disk, Drive.list().map({ $0.destination }).contains(where: {
                        $0.cache == disk.cache && $0.device == disk.device && $0.writable
                    }), URL(fileURLWithPath: disk.cache).resolvingSymlinksInPath().path == disk.cache else {
                        throw ResourceError("Drive changed. Select the destination again.")
                    }
                    arguments[arguments.count-1] = disk.cache
                }
                guard let executable = job.source.executable else { throw ResourceError("Install the \(job.source.tool) command first.") }
                LocalProvider.configure(tool,job:job,executable:executable,arguments:arguments)
                if job.managed && tool.executableURL == executable {
                    throw ResourceError("Rate limiting requires a Python-based hf installation.")
                }
            }
            var environment = ProcessInfo.processInfo.environment
            environment["BENCH_LIVE"] = job.managed ? "1" : "0"
            environment["BENCH_LIMIT_MB"] = String(cap)
            environment["OLLAMA_HOST"] = "127.0.0.1:11434"
            environment["HF_HUB_ENABLE_HF_TRANSFER"] = "0"
            environment["HF_HUB_DISABLE_XET"] = "1"
            environment["HF_HUB_DISABLE_TELEMETRY"] = "1"
            tool.environment = environment
            if let channel { tool.standardInput = channel.pipe } else { tool.standardInput = FileHandle.nullDevice }
            let pipe = Pipe()
            tool.standardOutput = pipe
            tool.standardError = pipe
            let reader = pipe.fileHandleForReading
            let diagnostics = TransferDiagnostics()
            let drained = DispatchGroup()
            drained.enter()
            tool.terminationHandler = { [weak self] task in
                let status = task.terminationStatus
                drained.notify(queue:.main) {
                    guard let self, self.processes[job.id] === task,
                          let i = self.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                    self.processes[job.id] = nil
                    self.channels.removeValue(forKey:job.id)?.close()
                    self.startedAt[job.id] = nil
                    self.rebalance()
                    self.rates[job.id] = nil
                    if self.jobs[i].state == "Yielding" && status != 0 {
                        self.jobs[i].state = "Queued"
                        self.startNext()
                        return
                    }
                    if self.jobs[i].state == "Pausing" && status != 0 {
                        self.jobs[i].state = "Paused"
                        self.startNext()
                        return
                    }
                    let cancelled = self.jobs[i].state == "Stopping"
                    let interrupted = status == 75 && (self.runner != nil || (job.origin != nil && job.origin?.host != job.host))
                    if !cancelled && (interrupted || diagnostics.retry(job,status:status)) {
                        self.waitForConnection(i)
                        self.startNext()
                        return
                    }
                    self.jobs[i].message = ""
                    self.jobs[i].state = cancelled ? "Cancelled" : status == 0 ? "Finished" : "Failed"
                    if status != 0 && !cancelled {
                        self.jobs[i].message = job.origin != nil ? "Check connection, source and destination. Existing folders cannot be overwritten." : !job.host.isEmpty ? "Check SSH, public repository access and destination space." : job.source == .ollama ?
                            "Check the model tag and local Ollama service (exit \(status))." :
                            "Check the repository, network and hf access (exit \(status))."
                    }
                    if self.runner == nil {
                        Events.shared.add(job.peer,"Transfer " + self.jobs[i].state.lowercased() + " · " + job.name,
                                          warning:status != 0 && !cancelled,notify:!cancelled)
                    }
                    self.revision += 1
                    self.startNext()
                }
            }
            try tool.run()
            if let channel {
                channels[job.id] = channel
                startedAt[job.id] = ProcessInfo.processInfo.systemUptime
                channel.begin(payload)
            }
            rates[job.id] = TransferRate()
            processes[job.id] = tool
            rebalance()
            jobs[i].state = "Downloading"
            if job.retries > 0 { jobs[i].message = "Reconnecting and verifying saved data…" }
            DispatchQueue.global(qos:.utility).async { [weak self] in
                defer { drained.leave() }
                var pending = Data()
                while true {
                    let bytes = reader.availableData
                    if bytes.isEmpty { break }
                    diagnostics.append(bytes)
                    pending.append(bytes)
                    var sample: ByteProgress?
                    while let end = pending.firstIndex(where:{ $0 == 10 || $0 == 13 }) {
                        let line = String(decoding:pending[..<end],as:UTF8.self)
                        pending.removeSubrange(...end)
                        if let value = ByteProgress(line) { sample = value }
                    }
                    if pending.count > 8192 { pending.removeAll() }
                    let fallback = String(decoding:bytes.suffix(2048),as:UTF8.self)
                    var percent: Double?
                    if let match = fallback.range(of:"[0-9]{1,3}%",options:[.regularExpression,.backwards]) {
                        percent = Double(fallback[match].dropLast())
                    }
                    guard sample != nil || percent != nil else { continue }
                    DispatchQueue.main.async { [weak self, sample, percent] in
                        guard let self, self.processes[job.id] === tool,
                              let i = self.jobs.firstIndex(where: { $0.id == job.id }),
                              self.jobs[i].state == "Downloading" else { return }
                        if job.retries > 0 && !self.jobs[i].message.isEmpty {
                            if self.runner == nil { Events.shared.state(job.peer,job.id.uuidString,false,"","Transfer resumed · " + job.name) }
                            self.jobs[i].message = ""
                        }
                        if let value = sample, self.jobs[i].bytes != value {
                            self.updateMeter(value,index:i)
                        } else if let n = percent, n <= 100, self.jobs[i].bytes == nil, self.jobs[i].percent != n {
                            self.jobs[i].percent = n
                        }
                    }
                }
            }

        } catch {
            jobs[i].state = "Failed"
            jobs[i].message = error.localizedDescription
            Events.shared.add(job.peer,"Transfer could not start · " + job.name,warning:true)
        }
    }
}

struct DownloadSheet: View {
    @ObservedObject var downloads: Downloads
    let hosts: [String]
    @State private var host = ""
    @State private var source = ModelSource.huggingFace
    @State private var name = ""
    @State private var file = ""
    @State private var revision: String?
    @State private var confirm = false
    @State private var disks = [ModelDisk]()
    @State private var root = ""
    @State private var issue = ""
    @State private var loadedHost: String?
    private var disk: ModelDisk? { disks.first { $0.root == root && $0.writable } }
    private var request: Transfer {
        Transfer(source:source, name:name, file:source == .ollama || file.isEmpty ? nil : file,
                 revision: revision, host:host, disk:source == .ollama ? nil : disk)
    }
    private var valid: Bool {
        (source == .ollama ? host.isEmpty : loadedHost == host && disk != nil) &&
        (!host.isEmpty || source.executable != nil) &&
        (try? source.arguments(name, file: request.file, revision: revision)) != nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(revision == nil ? "Download model" : "Repair missing file").font(.title2.bold())
            Picker("Machine", selection: $host) {
                Text("This Mac").tag("")
                ForEach(hosts, id: \.self) { Text($0).tag($0) }
            }.disabled(revision != nil)
            if host.isEmpty {
                Picker("Source", selection: $source) {
                    Text("Hugging Face").tag(ModelSource.huggingFace)
                    Text("Ollama").tag(ModelSource.ollama)
                }.pickerStyle(.segmented).disabled(revision != nil)
            }
            if source == .huggingFace {
                if loadedHost != host { ProgressView("Checking drives…").controlSize(.small) }
                else if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
                else {
                    Picker("Drive", selection: $root) {
                        Text("Choose a drive").tag("")
                        ForEach(disks.filter { $0.writable }) { d in Text(d.name + " · " + diskSize(d.free) + " free").tag(d.root) }
                    }.disabled(revision != nil)
                    if let disk { Text(disk.cache).font(.caption.monospaced()).textSelection(.enabled) }
                }
            }
            TextField(source == .ollama ? "Model tag, e.g. qwen3:8b" : "Owner/repository", text: $name).disabled(revision != nil)
            if source == .huggingFace {
                TextField("Optional file within repository", text: $file).disabled(revision != nil)
                if let revision { Text(revision).font(.caption.monospaced()) }
            }
            Text(source == .ollama ? "Ollama manages its own storage and partial downloads." :
                 (host.isEmpty ? "" : "Public Hugging Face models only. ") + "Leave the file blank to download the entire repository.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if host.isEmpty && source.executable == nil { Text("Missing tool: " + source.tool).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { downloads.presenting = false }.keyboardShortcut(.cancelAction)
                Button("Continue") { confirm = true }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(23).frame(width: 480)
        .onAppear {
            host = downloads.initial?.host ?? downloads.machine
            if let job = downloads.initial {
                source = job.source; name = job.name; file = job.file ?? ""; revision = job.revision
            }
        }.task(id: host) {
            let target = host
            if !target.isEmpty { source = .huggingFace }
            loadedHost = nil; disks = []; root = ""; issue = ""
            do {
                let values = try await Task.detached { try target.isEmpty ? Drive.list().map(\.destination) : MachineLibrary.disks(target) }.value
                guard !Task.isCancelled, host == target else { return }
                disks = values.filter { $0.writable }
                if disks.isEmpty { issue = "No writable drives found." }
                if let job = downloads.initial, job.host == target, let d = job.disk {
                    root = disks.first { $0.root == d.root && $0.device == d.device }?.root ?? ""
                } else if target.isEmpty { root = disks.first?.root ?? "" }
                if revision != nil && root.isEmpty { issue = "Original drive unavailable." }
            } catch {
                guard !Task.isCancelled, host == target else { return }
                issue = error.localizedDescription
            }
            loadedHost = target
        }.alert("Download \(name)?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Download") {
                guard valid else { return }
                downloads.enqueue(request)
                downloads.presenting = false
            }
        } message: {
            Text(request.target + "\n" + (request.disk?.cache ?? "Server-managed storage") + "\nThis may use several GB. No inference will run.")
        }
    }
}
