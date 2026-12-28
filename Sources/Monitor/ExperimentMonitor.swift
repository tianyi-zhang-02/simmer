import Foundation
import WidgetCore
import UserNotifications

final class ExperimentMonitor {
    static let shared = ExperimentMonitor()
    private let queue = DispatchQueue(label:"bench.experiments",qos:.utility)
    private let started = Date()
    private var archive:RunHistory?
    private var seen = [String:Date]()
    private var last = [String:Double]()
    private var lastEvidence = [String:RunHistory.Evidence]()
    private var problem = false
    private let preview = CommandLine.arguments.contains("--check")

    private func store() throws -> RunHistory {
        dispatchPrecondition(condition:.onQueue(queue))
        if let archive { return archive }
        let db = try RunHistory(folder:Registry.shared.root.appendingPathComponent("RunHistory"),opened:started)
        archive = db
        return db
    }

    private func deliver(_ run:Experiment,_ status:String) {
        DispatchQueue.main.async {
            let label = ["ended":"Process exited · result unknown","completed":"Completed","failed":"Failed","cancelled":"Cancelled"][status] ?? status
            let length = run.startedAt.map { " · ran " + Forecast.span((run.finishedAt ?? Date()).timeIntervalSince($0)) } ?? ""
            let body = run.name + " · " + label + length
            // A confirmed ending replaces any pending notice about the expected one.
            RunForecasts.shared.finished(run.historyKey)
            RunForecasts.shared.finale = .init(name:run.name,label:label + length,
                outcome:status == "completed" ? .completed : status == "ended" ? .unknown : .failed,at:Date())
            Events.shared.add(run.remoteHost ?? "",body,warning:status == "ended" || status == "failed",notify:false)
            guard UserDefaults.standard.bool(forKey:"notifications") else { return }
            let message = UNMutableNotificationContent()
            message.sound = .default
            message.title = "Simmer · " + (run.remoteHost ?? "This Mac")
            message.body = body
            message.userInfo = ["experiment":run.historyKey]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"experiment."+run.historyKey,content:message,trigger:nil)) { error in
                if let error { DispatchQueue.main.async { Events.shared.add("",error.localizedDescription,warning:true,notify:false) } }
            }
        }
    }

    func observe(_ run:Experiment, evidence:RunHistory.Evidence, point:RunPoint?, save:Bool) {
        guard !preview else { return }
        queue.async { [self] in
            let key = run.historyKey
            if let date = seen[key], date > run.updated || (!run.monitoring && date == run.updated) { return }
            if seen[key] == run.updated && lastEvidence[key] == evidence && evidence == .present,
               let point, point.time - (last[key] ?? 0) < 9 { return }
            lastEvidence[key] = evidence
            do {
                let db = try store()
                if let status = try db.observe(run,evidence) { deliver(run,status) }
                seen[key] = run.updated
                if save, let point, point.time - (last[key] ?? 0) >= 9 {
                    try db.append(point,key:key)
                    last[key] = point.time
                }
                problem = false
            } catch {
                if !problem {
                    DispatchQueue.main.async { Events.shared.add("","Experiment history unavailable: " + error.localizedDescription,warning:true,notify:false) }
                }
                problem = true
            }
        }
    }

    func read(_ key:String,clear:Bool = false) async throws -> [RunPoint] {
        if preview { return key.hasPrefix("check-charts/") ? chartFixture() : comparisonSeries(key) }
        return try await withCheckedThrowingContinuation { result in
            queue.async { [self] in
                do {
                    let db = try store()
                    if clear { try db.clear(key) }
                    result.resume(returning:try db.load(key))
                } catch { result.resume(throwing:error) }
            }
        }
    }
    func flush() { queue.sync {} }
}

extension Connections {
    var watchingExperiments:Bool {
        !selected.isEmpty && runs.contains { $0.monitoring && $0.remoteHost == selected && !endedRuns.contains($0.historyKey) }
    }

    func inspectRegistry() {
        guard Date() >= registryDue else { return }
        registryDue = Date().addingTimeInterval(3)
        loadRuns()
        guard registryError == nil else { return }
        for run in runs where !run.monitoring || (run.pid == nil && run.remotePID == nil) {
            ExperimentMonitor.shared.observe(run,evidence:.unknown,point:nil,save:false)
        }
    }

    func localRuns(_ sample:Snapshot,save:Bool) {
        if needsDiscovery && !sample.processes.isEmpty { discoverRuns("",local:sample.processes) }
        let now = Date().timeIntervalSince1970
        for run in runs where run.monitoring {
            guard let pid = run.pid, let start = run.start else { continue }
            let row = sample.processes.first { $0.pid == pid && $0.start == start }
            let missing = row == nil && (run.status == "ended" || (kill(pid,0) != 0 && errno == ESRCH))
            let point = row.map { RunPoint(time:now,cpu:$0.cpu,ram:$0.bytes.map(Double.init)) }
            record(run,point:point,absent:missing,save:save)
        }
    }

    func remoteRuns(host:String,info:RemoteSnapshot?) {
        if let info, host == selected { discoverRuns(host,jobs:info.jobs + (info.windows?.jobs ?? [])) }
        let now = Date().timeIntervalSince1970
        for run in runs where run.monitoring && run.remoteHost == host {
            guard let pid = run.remotePID else { continue }
            let rows = run.windows ? info?.windows?.jobs : info?.jobs
            let row = rows?.first { $0.pid == pid }
            let same = row?.identity == run.remoteIdentity && row?.trackable == true
            let absent = row != nil ? !same && row?.trackable == true :
                (run.windows ? rows?.isEmpty == false : info?.absentPIDs?.contains(pid) == true)
            let point = same ? row.map { RunPoint(time:now,job:$0) } : nil
            record(run,point:point,absent:absent,save:saveRunMetrics)
        }
    }

    private func record(_ run:Experiment,point:RunPoint?,absent:Bool,save:Bool) {
        let key = run.historyKey
        if absent {
            missingCounts[key,default:0] += 1
            if missingCounts[key] == 2 { endedRuns.insert(key) }
        } else {
            missingCounts[key] = nil
            if point != nil && endedRuns.contains(key) { endedRuns.remove(key) }
        }
        ExperimentMonitor.shared.observe(run,evidence:absent ? .absent : point == nil ? .unknown : .present,point:point,save:save)
    }
}
