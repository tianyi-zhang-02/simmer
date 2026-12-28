import Foundation
import WidgetCore

let registry = Registry.shared
let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

func output<T: Encodable>(_ value: T) throws {
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}
struct RunInfo: Encodable {
    let run: Experiment
    let status: String
    let memoryBytes: UInt64?
    let cpuPercent: Double?
    let forecast: Forecast?
}
struct TaskInfo: Encodable {
    let name: String
    let pid: Int32
    let memoryBytes: UInt64?
    let cpuPercent: Double?
}
func sample() -> [ProcessUsage] {
    let sampler = SystemSampler()
    _ = sampler.sample(Config(), detailed: true)
    Thread.sleep(forTimeInterval: 0.25)
    return sampler.sample(Config(), detailed: true).processes
}
let help = """
monitorctl runs | models | library | cached | disk [PATH] | settings
monitorctl processes [name-or-pid]
monitorctl hosts | remote-library SSH_ALIAS | remote SSH_ALIAS | track-remote ID SSH_ALIAS PID | track-windows ID SSH_ALIAS PID
monitorctl metrics ID GPU_PERCENT VRAM_MIB CPU_PERCENT RAM_MIB
monitorctl finish ID EXIT_CODE
monitorctl training ID [PATH [SSH_ALIAS]]
monitorctl pause ID START | resume ID START
monitorctl report ID STATE [--name NAME] [--pid PID] [--folder PATH] [--progress 0-100] [--note TEXT]
monitorctl plan ID [--name NAME] [--host SSH_ALIAS|any] [--gpus N] [--vram MIB|NG] [--hours H] [--priority N] [--owner WHO] [--note TEXT]
monitorctl capacity [SSH_ALIAS ...]
monitorctl watch PATH | unwatch PATH | keep PATH | unkeep PATH
monitorctl port PORT | unport PORT
States: queued running paused completed failed cancelled. Report and plan change metadata only. Nothing is launched.
"""
do {
    let args = Array(CommandLine.arguments.dropFirst())
    let command = args.first ?? "help"
    switch command {
    case "help","--help": print(help)
    case "runs":
        let tasks = sample()
        try output(registry.combinedExperiments().map { run in
            let task = tasks.first { $0.pid == run.pid && $0.start == run.start }
            return RunInfo(run: run, status: run.status, memoryBytes: task?.bytes, cpuPercent: task?.cpu,
                           forecast: registry.forecast(run))
        })
    case "processes":
        let query = args.dropFirst().first ?? ""
        try output(sample().filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || String($0.pid) == query }
            .map { TaskInfo(name: $0.name, pid: $0.pid, memoryBytes: $0.bytes, cpuPercent: $0.cpu) })
    case "remote-library":
        guard args.count == 2 else { throw ResourceError(help) }
        try output(MachineLibrary.scan(args[1]))
    case "library": try output(ModelLibrary.scan())
    case "cached": try output(CachedModel.list())
    case "hosts": try output(Remote.aliases())
    case "track-remote", "track-windows":
        guard args.count == 4, let target = Int(args[3]) else { throw ResourceError(help) }
        let snapshot = try Remote.read(args[2])
        let jobs = command == "track-windows" ? snapshot.windows?.jobs : snapshot.jobs
        guard let job = jobs?.first(where: { $0.pid == target }) else {
            throw ResourceError("No matching remote process")
        }
        try output(registry.report(args[1], name: job.name, state: "running", remote: (args[2], job),sampledAt:Date(timeIntervalSince1970:snapshot.timestamp)))
    case "remote":
        guard args.count == 2 else { throw ResourceError(help) }
        try output(Remote.read(args[1]))
    case "models": try output(await ModelService.discover(try registry.preferences().ports))
    case "disk":
        guard args.count <= 2 else { throw ResourceError(help) }
        try output(Inventory.scan(only: args.dropFirst().first))
    case "settings": try output(registry.preferences())
    case "watch","unwatch","keep","unkeep","port","unport":
        guard args.count == 2 else { throw ResourceError(help) }
        var settings = try registry.preferences()
        if command.hasSuffix("port") {
            guard let port = Int(args[1]), (1...65535).contains(port) else { throw ResourceError("Invalid port") }
            settings.ports.removeAll { $0 == port }
            if command == "port" { settings.ports.append(port) }
            guard settings.ports.count <= 16 else { throw ResourceError("Limit 16 ports") }
        } else {
            let path = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
            if command == "watch" { _ = try Registry.directory(path) }
            if command == "keep" && !FileManager.default.fileExists(atPath: path) { throw ResourceError("Path does not exist") }
            if command.hasSuffix("watch") {
                settings.folders.removeAll { $0 == path }
                if command == "watch" { settings.folders.append(path) }
            } else {
                settings.keep.removeAll { $0 == path }
                if command == "keep" { settings.keep.append(path) }
            }
        }
        try registry.save(settings)
        try output(settings)
    case "pause","resume":
        guard args.count == 3, let start = UInt64(args[2]) else { throw ResourceError(help) }
        try registry.control(args[1], resume: command == "resume", expected: start)
        try output(["id":args[1],"requested":command])
    case "training":
        guard (2...4).contains(args.count), let run = try registry.combinedExperiments().first(where:{ $0.id == args[1] }) else {
            throw ResourceError("Choose an existing experiment ID.")
        }
        let archive = TrainingArchive(root:registry.root)
        let saved = archive.cached(run)
        if args.count == 2, let log = saved?.log ?? run.cloud.flatMap({ registry.cloudLog($0) }) { try output(log) }
        else {
            guard let path = args.count > 2 ? args[2] : run.folder else { throw ResourceError("Supply the log file or output directory.") }
            let host = args.count == 4 ? args[3] : ""
            let log = try TrainingLog.read(path:path,host:host)
            try archive.save(run,log:log,path:path,host:host)
            try output(log)
        }
    case "metrics":
        guard args.count == 6, let run = try registry.experiments().first(where: { $0.id == args[1] }),
              run.monitoring, run.pid == nil, run.remotePID == nil else {
            throw ResourceError("Expected a running, reported experiment without a process binding")
        }
        let values = try args.dropFirst(2).map { text -> Double? in
            if text == "-" { return nil }
            guard let n = Double(text), n.isFinite, n >= 0, n < 1e12 else { throw ResourceError("Invalid sample") }
            return n
        }
        guard values.contains(where:{ $0 != nil }), (values[0] ?? 0) <= 100 else { throw ResourceError("Invalid sample") }
        let point = RunPoint(time:Date().timeIntervalSince1970,gpu:values[0],vram:values[1].map { $0*1048576 },
                             cpu:values[2],ram:values[3].map { $0*1048576 })
        let history = try RunHistory(folder:registry.root.appendingPathComponent("RunHistory"))
        try history.append(point,key:run.historyKey)
        try output(["recorded":run.id])
    case "finish":
        guard args.count == 3, let code = Int32(args[2]),
              let run = try registry.experiments().first(where:{ $0.id == args[1] }), run.monitoring else {
            throw ResourceError("Expected an active run ID and numeric exit code.")
        }
        let note = [run.note.map { String($0.prefix(470)) }, "Exit code: " + String(code)].compactMap { $0 }.joined(separator:" · ")
        try output(registry.report(run.id,state:code == 0 ? "completed" : "failed",note:note))
    case "plan":
        // A run that waits for a machine: what it needs, where, for how long. Given again with
        // the same ID it changes the plan. Starting the run is `report ID running`.
        guard args.count >= 2, args.count % 2 == 0 else { throw ResourceError(help) }
        var options = [String: String]()
        for index in stride(from: 2, to: args.count, by: 2) {
            guard ["--name","--host","--gpus","--vram","--hours","--priority","--owner","--note"].contains(args[index]),
                  options[args[index]] == nil else { throw ResourceError(help) }
            options[args[index]] = args[index + 1]
        }
        var host: String?? = nil
        if let named = options["--host"] {
            guard named == "any" || Remote.aliases().contains(named) else { throw ResourceError("Unknown host. See monitorctl hosts, or use any.") }
            host = named == "any" ? .some(nil) : .some(named)
        }
        var vram: Int?
        if let text = options["--vram"]?.uppercased() {
            // Plain MiB, or gigabytes with a G: 20000, 24G, 23.5GB.
            let digits = text.prefix { $0.isNumber || $0 == "." }, unit = text.dropFirst(digits.count)
            guard let amount = Double(digits), amount > 0, ["","M","MB","MIB","G","GB","GIB"].contains(String(unit)) else {
                throw ResourceError("Give --vram in MiB, or in gigabytes as 24G")
            }
            vram = Int((unit.hasPrefix("G") ? amount * 1024 : amount).rounded())
        }
        let gpus = options["--gpus"].flatMap(Int.init), priority = options["--priority"].flatMap(Int.init)
        let hours = options["--hours"].flatMap(Double.init)
        guard (gpus != nil) == (options["--gpus"] != nil), (priority != nil) == (options["--priority"] != nil),
              (hours != nil) == (options["--hours"] != nil), hours.map({ $0.isFinite && $0 > 0 }) ?? true else { throw ResourceError("Invalid number") }
        try output(registry.plan(args[1], name: options["--name"], host: host, gpus: gpus, vramMiB: vram,
                                 seconds: hours.map { max(60, $0 * 3600) }, priority: priority, owner: options["--owner"], note: options["--note"]))
    case "capacity":
        // Every machine named, or else the ones connected in the app and the ones a tracked run is
        // on. A host is not read because a plan names it. Each is read once, side by side.
        let runs = try registry.experiments()
        let known = Remote.aliases()
        var hosts = Array(args.dropFirst())
        if hosts.isEmpty {
            // This executable sits in the app's bundle, so these are the app's own saved machines.
            hosts = UserDefaults.standard.stringArray(forKey: "savedSSH") ?? []
            hosts += runs.filter { $0.state == "running" || $0.state == "paused" }.compactMap(\.remoteHost)
            hosts = hosts.filter(known.contains)
        }
        var seen = Set<String>()
        hosts = hosts.filter { seen.insert($0).inserted }
        guard !hosts.isEmpty, hosts.count <= 16, hosts.allSatisfy(known.contains) else {
            throw ResourceError(hosts.isEmpty ? "No machine to read. Name an SSH alias, or connect one in Simmer." : "Unknown host, or more than 16. See monitorctl hosts.")
        }
        var readings = [Capacity.Reading?](repeating: nil, count: hosts.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: hosts.count) { index in
            let host = hosts[index]
            let tracked = runs.filter { $0.remoteHost == host && ($0.state == "running" || $0.state == "paused") }.compactMap(\.remotePID)
            let reading: Capacity.Reading
            do { reading = Capacity.Reading(host: host, snapshot: try Remote.read(host, tracked: tracked)) }
            catch {
                let said = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                reading = Capacity.Reading(host: host, snapshot: nil, error: String(said.prefix(160)))
            }
            lock.lock(); readings[index] = reading; lock.unlock()
        }
        var forecasts = [String: Forecast]()
        for run in runs where run.state == "running" { forecasts[run.id] = registry.forecast(run) }
        try output(Capacity.board(readings.compactMap { $0 }, runs: runs, forecasts: forecasts))
    case "report":
        guard args.count >= 3, args.count % 2 == 1 else { throw ResourceError(help) }
        var options = [String: String]()
        for index in stride(from: 3, to: args.count, by: 2) {
            let key = args[index]
            guard ["--name","--pid","--folder","--progress","--note"].contains(key),
                  options[key] == nil else { throw ResourceError(help) }
            options[key] = args[index + 1]
        }
        let pid = options["--pid"].flatMap(Int32.init)
        let progress = options["--progress"].flatMap(Int.init)
        guard (pid != nil) == (options["--pid"] != nil), (progress != nil) == (options["--progress"] != nil)
        else { throw ResourceError("Invalid number") }
        try output(registry.report(args[1], name: options["--name"], state: args[2], progress: progress,
                                   folder: options["--folder"], pid: pid, note: options["--note"]))
    default: throw ResourceError(help)
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
