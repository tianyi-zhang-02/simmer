import Foundation
import Metrics

public struct ResourceError: LocalizedError {
    public let errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

public struct Experiment: Codable, Identifiable {
    public var id: String
    public var name: String
    public var state: String
    public var updated: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    public var progress: Int?
    public var folder: String?
    public var pid: Int32?
    public var start: UInt64?
    public var note: String?
    public var cloud: CloudRun?
    public var remoteHost: String?
    public var remotePID: Int?
    public var remoteIdentity: String?
    // What it asks for while it waits for a machine, kept after it starts.
    public var plan: RunPlan?
    public var status: String {
        guard state == "running" || state == "paused" else { return state }
        if let pid {
            guard let identity = processIdentity(pid) else { return "unverified" }
            return identity == start ? state : "ended"
        }
        return state == "paused" ? state : (Date().timeIntervalSince(updated) > 3600 ? "stale" : "reported")
    }
}

public struct Registry {
    public static let shared = Registry(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("WidgetFramework/Resources"))
    public let root: URL
    public init(root: URL) { self.root = root }
    private var records: URL { root.appendingPathComponent("Runs") }
    private var settings: URL { root.appendingPathComponent("settings.json") }

    public func experiments() throws -> [Experiment] {
        guard FileManager.default.fileExists(atPath: records.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)
        return try files.filter { $0.pathExtension == "json" }.map {
            try JSONDecoder().decode(Experiment.self, from: Data(contentsOf: $0))
        }.sorted { $0.updated > $1.updated }
    }

    @discardableResult public func report(_ id: String, name: String? = nil, state: String, progress: Int? = nil,
                                          folder: String? = nil, pid: Int32? = nil, note: String? = nil, remote: (String, RemoteSnapshot.Job)? = nil, sampledAt: Date? = nil, expectedStart: UInt64? = nil) throws -> Experiment {
        guard id.range(of: "^[a-zA-Z0-9_-]{1,80}$", options: .regularExpression) != nil,
              ["queued","running","paused","completed","failed","cancelled"].contains(state),
              (0...100).contains(progress ?? 0), (note?.count ?? 0) <= 512 else {
            throw ResourceError("Invalid run ID, state, progress or note")
        }
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        let file = records.appendingPathComponent(id + ".json")
        var run = Experiment(id: id, name: id, state: state, updated: Date())
        let existing = FileManager.default.fileExists(atPath:file.path)
        if existing {
            run = try JSONDecoder().decode(Experiment.self, from: Data(contentsOf: file))
        }
        if let (host, job) = remote {
            guard Remote.valid(host), pid == nil, run.pid == nil else { throw ResourceError("Use a separate remote ID") }
            guard job.trackable else { throw ResourceError("Missing process creation time") }
            if let identity = run.remoteIdentity, identity != job.identity || run.remoteHost != host || run.remotePID != job.pid {
                throw ResourceError("Use a new ID for a different process")
            }
            if run.startedAt == nil && job.elapsed >= 0 {
                run.startedAt = min(Date(),sampledAt ?? Date()).addingTimeInterval(-Double(job.elapsed))
            }
            run.remoteHost = host
            run.remotePID = job.pid
            run.remoteIdentity = job.identity
        }
        if run.remoteHost != nil && pid != nil { throw ResourceError("Cannot bind a local PID to a remote experiment") }
        if let folder { run.folder = try Self.directory(folder) }
        if let name { run.name = name }
        if state == "running" && pid == nil && run.pid != nil && run.status != "running" && run.status != "paused" {
            throw ResourceError("Use a new ID or explicitly bind a live PID")
        }
        if let pid {
            guard pid > 1, let start = processIdentity(pid), start > 0, expectedStart == nil || expectedStart == start else { throw ResourceError("PID unavailable") }
            if run.start != start || run.pid != pid || run.startedAt == nil {
                let epoch = task_started_at(pid,start)
                run.startedAt = epoch > 0 ? Date(timeIntervalSince1970:epoch) : nil
            }
            run.pid = pid
            run.start = start
        }
        run.progress = state == "completed" ? 100 : progress ?? run.progress
        run.note = note ?? run.note
        let now = Date()
        if state == "running" || state == "paused" {
            if run.startedAt == nil && (!existing || run.state == "queued") { run.startedAt = now }
            run.finishedAt = nil
        } else if state != "queued", run.finishedAt == nil {
            run.finishedAt = now
        }
        run.state = state
        run.updated = now
        try JSONEncoder().encode(run).write(to: file, options: .atomic)
        return run
    }

    // Registers a run that waits for a machine, or changes what it asks for. Only what is given
    // changes. `host` given as nil inside means whichever machine has room. Nothing is launched.
    @discardableResult public func plan(_ id: String, name: String? = nil, host: String?? = nil, gpus: Int? = nil, vramMiB: Int? = nil,
                                        seconds: Double? = nil, priority: Int? = nil, owner: String? = nil, note: String? = nil) throws -> Experiment {
        guard id.range(of: "^[a-zA-Z0-9_-]{1,80}$", options: .regularExpression) != nil, (note?.count ?? 0) <= 512,
              (owner?.count ?? 0) <= 64, (1...16).contains(gpus ?? 1), (1...4_000_000).contains(vramMiB ?? 1),
              (60...7_776_000).contains(seconds ?? 60), (-100...100).contains(priority ?? 0) else {
            throw ResourceError("Invalid run ID or plan")
        }
        if case .some(.some(let alias)) = host, !Remote.valid(alias) { throw ResourceError("Invalid host alias") }
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        let file = records.appendingPathComponent(id + ".json")
        let now = Date()
        var run = Experiment(id: id, name: id, state: "queued", updated: now)
        if FileManager.default.fileExists(atPath: file.path) {
            run = try JSONDecoder().decode(Experiment.self, from: Data(contentsOf: file))
            guard run.state == "queued" else { throw ResourceError("This run has already started or ended. Plan under a new ID.") }
        }
        var plan = run.plan ?? RunPlan(registered: now)
        if let host { plan.host = host }
        if let gpus { plan.gpus = gpus }
        if let vramMiB { plan.vramMiB = vramMiB }
        if let seconds { plan.seconds = seconds }
        if let priority { plan.priority = priority }
        if let owner { plan.owner = owner }
        run.plan = plan
        if let name { run.name = name }
        run.note = note ?? run.note
        run.updated = now
        try JSONEncoder().encode(run).write(to: file, options: .atomic)
        return run
    }

    public func importTraining(name:String,host:String,path:String,log:TrainingLog) throws -> Experiment {
        let run = Experiment(id:UUID().uuidString,name:name,state:"imported",updated:Date(),remoteHost:host.isEmpty ? nil : host)
        try FileManager.default.createDirectory(at:records,withIntermediateDirectories:true)
        try TrainingArchive(root:root).save(run,log:log,path:path,host:host)
        try JSONEncoder().encode(run).write(to:records.appendingPathComponent(run.id+".json"),options:.atomic)
        return run
    }

    public static func directory(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path != "/", (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw ResourceError("Choose an existing project folder")
        }
        return url.path
    }

    public struct Settings: Codable {
        public var folders: [String] = []
        public var ports = [11434, 1234, 8080, 8000]
        public var keep: [String] = []
        public init() {}
    }
    public func preferences() throws -> Settings {
        guard FileManager.default.fileExists(atPath: settings.path) else { return Settings() }
        return try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settings))
    }
    public func save(_ value: Settings) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: settings, options: .atomic)
    }
}

private func processIdentity(_ pid: Int32) -> UInt64? {
    var start: UInt64 = 0
    return task_identity(pid, &start) ? start : nil
}

public struct InventoryItem: Codable, Identifiable {
    public var id: String { path }
    public let path: String
    public var bytes: Int64 = 0
    public var files = 0
    public var latest: Date?
    public var reason: String?
    public var protected = false
    public var runs: [String] = []
    public var checkpointBytes: Int64 = 0
    public var logBytes: Int64 = 0
    public var archiveBytes: Int64 = 0
}
public struct Inventory: Codable {
    public var items: [InventoryItem] = []
    public var incomplete = false
    public var total: Int64 = 0
    public var free: Int64 = 0
    public var roots: [String] = []
    public init() {}
    public static func scan(registry: Registry = .shared, defaults: Bool = true, only: String? = nil, limit: Int = 100000) throws -> Inventory {
        let settings = try registry.preferences()
        let runs = try registry.experiments()
        let active = runs.filter { !["completed","failed","cancelled"].contains($0.state) }.compactMap(\.folder)
        let protected = settings.keep + active
        var result = Inventory()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fs = try FileManager.default.attributesOfFileSystem(forPath: home.path)
        result.total = (fs[.systemSize] as? NSNumber)?.int64Value ?? 0
        result.free = (fs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        var paths = settings.folders + runs.compactMap(\.folder)
        if defaults {
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? []
            paths += volumes.filter { $0.path.hasPrefix("/Volumes/") && (try? $0.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal) == true }
                .map { $0.appendingPathComponent("Bench/.cache/huggingface/hub").path }.filter { FileManager.default.fileExists(atPath: $0) }
            paths += volumes.filter { $0.path.hasPrefix("/Volumes/") && (try? $0.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal) == true }
                .map { $0.appendingPathComponent("Bench/Models").path }.filter { FileManager.default.fileExists(atPath:$0) }
            paths += ["Bench/Models",".cache/huggingface/hub", ".ollama/models", ".lmstudio/models", ".cache/torch", ".cache/llama.cpp"]
                .map { home.appendingPathComponent($0).path }.filter { FileManager.default.fileExists(atPath: $0) }
        }
        if let only { paths = [try Registry.directory(only)] }
        var count = 0
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey,.fileAllocatedSizeKey,
                                         .contentModificationDateKey,.fileResourceIdentifierKey,.volumeIdentifierKey]
        var seen = Set<AnyHashable>()
        var groups = [String: InventoryItem]()
        for path in Set(paths).sorted() {
            guard let root = try? Registry.directory(path) else { result.incomplete = true; continue }
            if result.roots.contains(where: { root == $0 || root.hasPrefix($0 + "/") }) { continue }
            let base = URL(fileURLWithPath: root)
            let volume = try base.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
            var failed = false
            guard let iterator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: Array(keys),
                options: [], errorHandler: { _,_ in failed = true; return true }) else { result.incomplete = true; continue }
            result.roots.append(root)
            for case let file as URL in iterator {
                count += 1
                if count > limit { failed = true; break }
                guard let v = try? file.resourceValues(forKeys: keys) else { failed = true; continue }
                if v.isSymbolicLink == true { continue }
                if v.isDirectory == true {
                    if file.lastPathComponent == ".git" { iterator.skipDescendants() }
                    else if let volume, !volume.isEqual(v.volumeIdentifier) { iterator.skipDescendants(); failed = true }
                    continue
                }
                guard v.isRegularFile == true else { continue }
                if let id = v.fileResourceIdentifier as? AnyHashable, !seen.insert(id).inserted { continue }
                let name = file.path.dropFirst(root.count + 1).prefix { $0 != "/" }
                let key = root + "/" + name
                var item = groups[key] ?? InventoryItem(path: String(key))
                guard let bytes = v.fileAllocatedSize else { failed = true; continue }
                item.bytes += Int64(bytes)
                item.files += 1
                switch file.pathExtension.lowercased() {
                case "ckpt", "pth", "pt", "gguf", "safetensors", "onnx", "h5": item.checkpointBytes += Int64(bytes)
                case "log", "tfevents": item.logBytes += Int64(bytes)
                case "zip", "gz", "tar", "zst", "xz", "bz2", "7z": item.archiveBytes += Int64(bytes)
                default: break
                }
                if let date = v.contentModificationDate { item.latest = max(item.latest ?? .distantPast, date) }
                groups[String(key)] = item
            }
            if failed { result.incomplete = true }
            if count > limit { break }
        }
        result.items = groups.values.map { original in
            var item = original
            item.runs = runs.compactMap { run in
                guard let path = run.folder else { return nil }
                return item.path == path || item.path.hasPrefix(path + "/") || path.hasPrefix(item.path + "/") ? run.id : nil
            }
            item.protected = item.path.hasSuffix("/blobs") || protected.contains { item.path == $0 || item.path.hasPrefix($0 + "/") || $0.hasPrefix(item.path + "/") }
            if !item.protected && !result.incomplete && item.bytes >= 1_000_000_000,
               let date = item.latest, date.timeIntervalSinceNow < -30 * 86400 {
                item.reason = "≥1 GB · unchanged for 30+ days"
            }
            return item
        }.sorted { $0.bytes > $1.bytes }
        return result
    }
}

extension Registry {
    public func control(_ id: String, resume: Bool, expected: UInt64?) throws {
        guard let run = try experiments().first(where: { $0.id == id }),
              run.state == (resume ? "paused" : "running"),
              let pid = run.pid, pid > 1, pid != getpid(), pid != getppid(),
              let start = run.start, start == expected, start > 0,
              processIdentity(pid) == start else {
            throw ResourceError("Run state or PID identity changed. Refresh runs before retrying.")
        }
        guard kill(pid, resume ? SIGCONT : SIGSTOP) == 0 else {
            throw ResourceError("Signal not permitted or process exited")
        }
        do {
            try report(id, state: resume ? "running" : "paused")
        } catch {
            if !resume && processIdentity(pid) == start { _ = kill(pid, SIGCONT) }
            throw error
        }
    }
}
