import Foundation
import SQLite3

public extension Experiment {
    var historyKey:String {
        [id,remoteHost ?? "",String(remotePID ?? Int(pid ?? 0)),remoteIdentity ?? String(start ?? 0)].joined(separator:"/")
    }
    var monitoring:Bool { state == "running" || state == "paused" }
    var windows:Bool { remoteIdentity?.hasPrefix("windows:") == true }
}

public struct RunPoint:Equatable {
    public let time:Double
    public let gpu,vram,cpu,ram:Double?
    public init(time:Double,gpu:Double? = nil,vram:Double? = nil,cpu:Double? = nil,ram:Double? = nil) {
        self.time=time; self.gpu=gpu; self.vram=vram; self.cpu=cpu; self.ram=ram
    }
    public init(time:Double,job:RemoteSnapshot.Job) {
        self.init(time:time,gpu:job.gpuPercent,
            vram:job.windows ? job.localBytes.map(Double.init) : job.gpuMiB.map { Double($0)*1048576 },
            cpu:job.cpu,ram:Double(job.memory))
    }
    public var metrics:[Double?] { [gpu,vram,cpu,ram] }
}

// One serial owner. Keys include the process lifetime, not just the PID.
public final class RunHistory {
    private var db:OpaquePointer?
    private var misses = [String:Int]()
    private let opened:Date
    public init(folder:URL,opened:Date = Date()) throws {
        self.opened = opened
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let path = folder.appendingPathComponent("experiments.sqlite").path
        guard sqlite3_open_v2(path,&db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW,nil)==SQLITE_OK else {
            sqlite3_close(db); db=nil; throw ResourceError("Cannot open experiment history")
        }
        sqlite3_busy_timeout(db,1500)
        guard sqlite3_exec(db,"""
        CREATE TABLE IF NOT EXISTS points(run TEXT,stamp REAL,gpu REAL,vram REAL,cpu REAL,ram REAL,
            PRIMARY KEY(run,stamp)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS lifecycle(run TEXT PRIMARY KEY,status TEXT NOT NULL) WITHOUT ROWID;
        """,nil,nil,nil)==SQLITE_OK else { throw failure }
    }
    deinit { sqlite3_close(db) }
    private var failure:ResourceError { ResourceError(String(cString:sqlite3_errmsg(db))) }
    private func statement(_ sql:String,_ key:String) throws -> OpaquePointer {
        var s:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&s,nil)==SQLITE_OK,let s else { throw failure }
        guard sqlite3_bind_text(s,1,key,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))==SQLITE_OK else {
            sqlite3_finalize(s); throw failure
        }
        return s
    }
    public func append(_ p:RunPoint,key:String) throws {
        let s = try statement("INSERT OR REPLACE INTO points VALUES(?,?,?,?,?,?)",key)
        defer { sqlite3_finalize(s) }
        sqlite3_bind_double(s,2,p.time)
        for (i,value) in p.metrics.enumerated() {
            if let value, value.isFinite, value >= 0 { sqlite3_bind_double(s,Int32(i+3),value) }
        }
        guard sqlite3_step(s)==SQLITE_DONE else { throw failure }
    }
    public func load(_ key:String,since:Double = 0) throws -> [RunPoint] {
        let s = try statement("SELECT stamp,gpu,vram,cpu,ram FROM points WHERE run=? AND stamp>=? ORDER BY stamp",key)
        defer { sqlite3_finalize(s) }
        sqlite3_bind_double(s,2,since)
        func value(_ i:Int32)->Double? { sqlite3_column_type(s,i)==SQLITE_NULL ? nil : sqlite3_column_double(s,i) }
        var points=[RunPoint]()
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: points.append(RunPoint(time:sqlite3_column_double(s,0),gpu:value(1),vram:value(2),cpu:value(3),ram:value(4)))
            case SQLITE_DONE: return points
            default: throw failure
            }
        }
    }
    public func clear(_ key:String) throws {
        let s = try statement("DELETE FROM points WHERE run=?",key)
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s)==SQLITE_DONE else { throw failure }
    }
    public func state(_ key:String) throws -> String? {
        let s = try statement("SELECT status FROM lifecycle WHERE run=?",key)
        defer { sqlite3_finalize(s) }
        switch sqlite3_step(s) {
        case SQLITE_ROW: return String(cString:sqlite3_column_text(s,0))
        case SQLITE_DONE: return nil
        default: throw failure
        }
    }
    // A missing reading or failed connection is not a confirmed absence.
    public enum Evidence { case unknown, present, absent }
    public func observe(_ run:Experiment,_ evidence:Evidence) throws -> String? {
        let key = run.historyKey
        let old = try state(key)
        var status = run.state
        if run.monitoring {
            if evidence == .absent {
                misses[key,default:0] += 1
                if misses[key,default:0] >= 2 || old == "ended" { status = "ended" }
            } else {
                misses[key] = nil
                if evidence == .unknown && old == "ended" { return nil }
            }
        } else { misses[key] = nil }
        guard status != old else { return nil }
        let s = try statement("INSERT OR REPLACE INTO lifecycle VALUES(?,?)",key)
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s,2,status,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
        guard sqlite3_step(s)==SQLITE_DONE else { throw failure }
        guard ["ended","completed","failed","cancelled"].contains(status),
              old != nil || run.updated >= opened else { return nil }
        return status
    }
}
