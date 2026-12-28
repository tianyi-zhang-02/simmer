import Foundation
import SQLite3

// Keep only metrics, never a second history of process names or command lines.
public struct DeviceReading: Equatable {
    public let time: Double
    public let memory: Double?
    public let cpu: Double?
    public let gpu: Double?
    public let vram: Double?

    public init(time:Double,memory:Double?,cpu:Double?,gpu:Double?,vram:Double?) {
        self.time = time
        self.memory = memory
        self.cpu = cpu
        self.gpu = gpu
        self.vram = vram
    }
    public init(gap:Date) {
        time = gap.timeIntervalSince1970
        memory = nil
        cpu = nil
        gpu = nil
        vram = nil
    }
    public init(_ point:Point) {
        time = point.date.timeIntervalSince1970
        memory = point.system.memory
        cpu = point.system.cpu
        gpu = point.gpu
        vram = nil
    }
    public init(_ snapshot:RemoteSnapshot,received:Date) {
        time = received.timeIntervalSince1970
        memory = snapshot.ram > 0 ? Double(snapshot.ramUsed) / Double(snapshot.ram) * 100 : nil
        cpu = snapshot.cpu
        gpu = snapshot.gpus.first?.utilization.map(Double.init)
        if let first = snapshot.gpus.first, let used = first.used, let total = first.total, total > 0 {
            vram = Double(used) / Double(total) * 100
        } else { vram = nil }
    }
}

// Open on the recorder's serial queue. Each completed insert is a committed
// SQLite transaction, independent of window lifetime or orderly shutdown.
public final class RemoteHistory {
    private var db: OpaquePointer?
    public init(folder:URL) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,
                                               attributes:[.posixPermissions:0o700])
        let path = folder.appendingPathComponent("metrics.sqlite").path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path,&db,flags,nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw ResourceError("Cannot open the remote history database.")
        }
        sqlite3_busy_timeout(db,1500)
        try execute("""
        PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS samples(
          machine TEXT NOT NULL, stamp REAL NOT NULL,
          memory REAL, cpu REAL, gpu REAL, vram REAL,
          PRIMARY KEY(machine, stamp)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS expiry ON samples(stamp);
        """)
    }
    deinit { sqlite3_close(db) }
    private var failure:ResourceError { ResourceError(String(cString:sqlite3_errmsg(db))) }
    private func execute(_ sql:String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw failure }
    }
    private func statement(_ sql:String,host:String? = nil) throws -> OpaquePointer {
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK, let stmt else { throw failure }
        if let host {
            guard (Remote.valid(host) || (host.hasPrefix("windows:") && Remote.valid(String(host.dropFirst(8))))), sqlite3_bind_text(stmt,1,host,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK else {
                sqlite3_finalize(stmt)
                throw ResourceError("Invalid remote history alias.")
            }
        }
        return stmt
    }
    public func append(_ reading:DeviceReading,host:String) throws {
        let stmt = try statement("INSERT OR REPLACE INTO samples(machine,stamp,memory,cpu,gpu,vram) VALUES(?,?,?,?,?,?)",host:host)
        defer { sqlite3_finalize(stmt) }
        for (i,value) in [reading.time,reading.memory,reading.cpu,reading.gpu,reading.vram].enumerated() {
            if let value { sqlite3_bind_double(stmt,Int32(i+2),value) }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure }
    }
    public func load(host:String,from:Double,through:Double) throws -> [DeviceReading] {
        let stmt = try statement("SELECT stamp,memory,cpu,gpu,vram FROM samples WHERE machine=? AND stamp BETWEEN ? AND ? ORDER BY stamp",host:host)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt,2,from)
        sqlite3_bind_double(stmt,3,through)
        func value(_ i:Int32) -> Double? {
            sqlite3_column_type(stmt,i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt,i)
        }
        var rows = [DeviceReading]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                rows.append(DeviceReading(time:sqlite3_column_double(stmt,0),memory:value(1),cpu:value(2),gpu:value(3),vram:value(4)))
            case SQLITE_DONE: return rows
            default: throw failure
            }
        }
    }
    public func prune(days:Int,now:Date = Date()) throws {
        guard (0...30).contains(days) else { throw ResourceError("Invalid remote retention.") }
        if days == 0 { try execute("DELETE FROM samples"); return }
        let stmt = try statement("DELETE FROM samples WHERE stamp < ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt,1,now.timeIntervalSince1970-Double(days)*86400)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure }
    }
}
