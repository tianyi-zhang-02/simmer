import Foundation
import WidgetCore

extension Connections {
    var needsDiscovery:Bool {
        autoDiscover && !CommandLine.arguments.contains("--check") && Date() >= (discoveryDue[""] ?? .distantPast)
    }

    func discoverRuns(_ host:String, local:[ProcessUsage] = [], jobs:[RemoteSnapshot.Job] = []) {
        guard autoDiscover, !CommandLine.arguments.contains("--check"),
              Date() >= (discoveryDue[host] ?? .distantPast), !discovering.contains(host) else { return }
        discoveryDue[host] = Date().addingTimeInterval(45)
        func runtime(_ name:String) -> Bool {
            let value = name.lowercased().components(separatedBy:"#")[0]
            return ["python","torchrun","accelerate","pypy","deepspeed"].contains { value.hasPrefix($0) }
        }
        let localRows = local.filter { $0.start > 0 && runtime($0.name) }.map(TrainingLog.Candidate.init).filter { (0..<315360000).contains($0.age) }
        let remoteRows = jobs.filter { $0.trackable && runtime($0.name) }
        let rows = localRows + remoteRows.map(TrainingLog.Candidate.init)
        guard !rows.isEmpty else { discoveryStatus[host] = "No training writers detected"; return }
        discovering.insert(host)
        let sampled = Date()
        Task {
            defer { discovering.remove(host) }
            do {
                let matches = try await Task.detached(priority:.utility) {
                    try TrainingLog.discover(rows,host:host)
                }.value
                var linked = 0, pending = 0
                let registry = Registry.shared
                let cache = TrainingArchive(root:registry.root)
                for match in matches where rows.indices.contains(match.index) {
                    guard autoDiscover, host.isEmpty || host == selected else { return }
                    guard let path = match.path else { pending += 1; continue }
                    let row = rows[match.index]
                    let job = host.isEmpty ? nil : remoteRows[match.index]
                    do {
                        let log = try await Task.detached(priority:.utility) {
                            try TrainingLog.read(path:path,host:host)
                        }.value
                        guard autoDiscover, host.isEmpty || host == selected else { return }
                        let existing = try registry.experiments().filter { run in
                            if host.isEmpty { return run.pid == Int32(row.pid) && run.start.map({ String($0) }) == row.identity }
                            return run.remoteHost == host && run.remotePID == row.pid && run.remoteIdentity == row.identity
                        }
                        guard existing.count <= 1 else { pending += 1; continue }
                        let run:Experiment
                        if let known = existing.first {
                            guard known.monitoring else { continue }
                            run = known
                        } else {
                            let dir = URL(fileURLWithPath:path).deletingLastPathComponent().lastPathComponent
                            let kind = log.file.hasPrefix("events.out.tfevents") ? "TensorBoard" :
                                (log.file.hasSuffix(".wandb") || log.file.hasPrefix("wandb-") ? "W&B" : "Training")
                            let title = (log.model ?? dir) + " · " + kind
                            run = try registry.report("auto-"+UUID().uuidString.prefix(12).lowercased(),name:title,state:"running",
                                pid:host.isEmpty ? Int32(row.pid) : nil,
                                remote:job.map { (host,$0) },sampledAt:sampled,
                                expectedStart:host.isEmpty ? UInt64(row.identity) : nil)
                        }
                        try await Task.detached(priority:.utility) {
                            try cache.save(run,log:log,path:path,host:host,automatic:true)
                        }.value
                        linked += 1
                    } catch { pending += 1 }
                }
                loadRuns()
                discoveryStatus[host] = "\(linked) matched" + (pending == 0 ? "" : " · \(pending) pending or ambiguous")
            } catch { discoveryStatus[host] = "Scan unavailable · retrying" }
        }
    }
}
