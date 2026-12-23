import Foundation
import WidgetCore

final class TransferJournal {
    private struct Record: Codable {
        var version = 1
        let jobs: [Transfer]
        var limits: QueueLimits?
    }
    private let file: URL
    private let descriptor: Int32
    private var last: Data?
    private(set) var limits = QueueLimits()

    init(directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard directory.resolvingSymlinksInPath().path == directory.path else { throw ResourceError("Invalid queue directory") }
        file = directory.appendingPathComponent("queue.json")
        let fd = open(directory.appendingPathComponent("lock").path,O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard fd >= 0, flock(fd,LOCK_EX | LOCK_NB) == 0 else {
            if fd >= 0 { close(fd) }
            throw ResourceError("The transfer queue is locked by another instance or inaccessible.")
        }
        descriptor = fd
    }
    deinit { close(descriptor) }

    func load() throws -> [Transfer] {
        guard FileManager.default.fileExists(atPath:file.path) else { return [] }
        guard file.resolvingSymlinksInPath().path == file.path else { throw ResourceError("Invalid queue file") }
        let record = try JSONDecoder().decode(Record.self,from:Data(contentsOf:file))
        guard record.version == 1, Set(record.jobs.map(\.id)).count == record.jobs.count else {
            throw ResourceError("Unrecognized transfer queue")
        }
        limits = record.limits?.validated ?? QueueLimits()
        return record.jobs.map { saved in
            var job = saved
            job.retries = 0
            job.state = saved.move ? "Review move" : (["Paused","Pausing"].contains(saved.state) ? "Paused" : "Queued")
            job.message = saved.move ? "Check both folders before confirming source removal." : ""
            return job
        }
    }

    func save(_ jobs:[Transfer],limits:QueueLimits) throws {
        let pending = jobs.filter { ($0.active && $0.state != "Stopping") || $0.state == "Review move" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Record(jobs:pending,limits:limits))
        guard data != last else { return }
        try data.write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        last = data
    }
}

// Inspect only the last few KB in memory. Never persist provider output or credentials.
final class TransferDiagnostics {
    private var tail = Data()
    private let lock = NSLock()
    func append(_ bytes:Data) {
        lock.lock()
        defer { lock.unlock() }
        tail.append(bytes.suffix(8192))
        tail = tail.suffix(8192)
    }
    func retry(_ job:Transfer, status:Int32) -> Bool {
        guard status != 0, job.origin == nil else { return false }
        lock.lock()
        let text = String(decoding:tail,as:UTF8.self).lowercased()
        lock.unlock()
        let permanent = ["permission denied","host key verification failed","host identification has changed",
                         "bad configuration","bad owner","no matching","authentication failed","certificate verify failed",
                         "no space left","not enough free space","unauthorized","forbidden","not found","invalid revision"]
        if permanent.contains(where:text.contains) { return false }
        if !job.host.isEmpty { return status == 75 || status == 255 }
        let temporary = ["timed out","timeout","connection refused","connection reset","network is unreachable",
                         "temporary failure","could not connect","could not resolve","connecterror","connectionerror",
                         "newconnectionerror","is ollama running","ollama server not responding","unexpected eof",
                         "actively refused","no such host","failed to establish a new connection"]
        return temporary.contains(where:text.contains)
    }
}

struct QueueLimits: Codable, Equatable {
    var parallel = 1
    var downloads = 8
    var copies = 8
    var downloadMB = 0
    var copyMB = 0
    var totalMB: Int?
    var aggregate: Int { min(10000,max(0,totalMB ?? 0)) }
    var validated: Self {
        Self(parallel:min(8,max(1,parallel)),downloads:min(8,max(1,downloads)),copies:min(8,max(1,copies)),
             downloadMB:min(10000,max(0,downloadMB)),copyMB:min(10000,max(0,copyMB)),totalMB:totalMB == nil ? nil : aggregate)
    }
    func speed(for job:Transfer) -> Int {
        if job.managed, let custom = job.customMB { return min(10000,max(0,custom)) }
        if job.origin != nil { return copyMB }
        return job.source == .ollama ? 0 : downloadMB
    }
}

extension Transfer {
    var reorderable: Bool { ["Queued","Paused","Waiting for connection","Downloading"].contains(state) }
    private var destinationKey: String {
        if let disk, let origin { return host + ":" + origin.destination(disk) }
        if let disk { return host + ":" + disk.cache + "/models--" + name.replacingOccurrences(of:"/",with:"--") }
        return host + ":ollama:" + name
    }
    private var sourceKey: String? {
        guard let origin else { return nil }
        return origin.host + ":" + origin.entry.path
    }
    func conflicts(with other:Transfer) -> Bool {
        let target = destinationKey.lowercased(), second = other.destinationKey.lowercased()
        if target == second || target == other.sourceKey?.lowercased() || second == sourceKey?.lowercased() { return true }
        if let first = sourceKey, (move || other.move) && first.lowercased() == other.sourceKey?.lowercased() { return true }
        return false
    }
}
