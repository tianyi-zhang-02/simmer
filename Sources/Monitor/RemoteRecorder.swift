import Foundation
import SwiftUI
import WidgetCore

// Access to SQLite is confined to this queue. The app drains pending commits
// before quitting. A failed disk write never changes SSH availability.
private final class ArchiveWorker {
    let queue = DispatchQueue(label:"bench.remote.history",qos:.utility)
    private var database:RemoteHistory?
    func store() throws -> RemoteHistory {
        dispatchPrecondition(condition:.onQueue(queue))
        if let database { return database }
        let folder = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("WidgetFramework/RemoteHistory",isDirectory:true)
        let opened = try RemoteHistory(folder:folder)
        database = opened
        return opened
    }
}

final class RemoteRecorder: ObservableObject {
    static let shared = RemoteRecorder()
    private let worker = ArchiveWorker()
    private let sessionStart = Date().timeIntervalSince1970
    private let preview = CommandLine.arguments.contains("--check")
    private var cleanupDue = Date.distantPast
    @Published private(set) var days = 0
    @Published private(set) var problem = ""
    @Published private(set) var live = [String:[DeviceReading]]()

    func configure(days value:Int) {
        guard !preview else { return }
        if days != value {
            days = value
            cleanupDue = .distantPast
        }
        maintain()
    }

    func maintain() {
        let now = Date()
        guard !preview, now >= cleanupDue else { return }
        cleanupDue = now.addingTimeInterval(3600)
        let retention = days
        let cutoff = now.timeIntervalSince1970 - Double(retention == 0 ? 7 : retention)*86400
        for key in Array(live.keys) {
            live[key]?.removeAll { $0.time < cutoff }
        }
        worker.queue.async { [self] in
            do {
                try worker.store().prune(days:retention,now:now)
                DispatchQueue.main.async { self.problem = "" }
            } catch { report(error) }
        }
    }

    func record(_ reading:DeviceReading,host:String) {
        if let last = live[host]?.last, last.time > reading.time {
            live[host]?.removeAll { $0.time >= reading.time }
        }
        live[host,default:[]].append(reading)
        guard days > 0, !preview else { return }
        worker.queue.async { [self] in
            do { try worker.store().append(reading,host:host) }
            catch { report(error) }
        }
    }

    // The current session is already in memory, including uncommitted readings.
    func previous(host:String,minutes:Int) async -> [DeviceReading] {
        guard days > 0, !host.isEmpty, !preview else { return [] }
        let cutoff = Date().timeIntervalSince1970 - Double(min(minutes,days*1440))*60
        guard cutoff < sessionStart else { return [] }
        return await withCheckedContinuation { continuation in
            worker.queue.async { [self] in
                do {
                    var saved = try worker.store().load(host:host,from:cutoff,through:sessionStart.nextDown)
                    if !saved.isEmpty { saved.append(DeviceReading(gap:Date(timeIntervalSince1970:sessionStart))) }
                    continuation.resume(returning:saved)
                } catch {
                    report(error)
                    continuation.resume(returning:[])
                }
            }
        }
    }
    private func report(_ error:Error) {
        let message = "Remote history unavailable · " + error.localizedDescription
        DispatchQueue.main.async {
            self.problem = message
            self.cleanupDue = min(self.cleanupDue,Date().addingTimeInterval(60))
        }
    }
    func flush() { worker.queue.sync {} }
}
