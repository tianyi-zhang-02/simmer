import Metrics
import Foundation

public struct TrainingPoint:Codable {
    public let step:Int
    public let elapsed,loss,accuracy,evalLoss,evalAccuracy,lr:Double?
    public var metrics:[String:Double]?
    public var epoch:Double?
    public func value(_ index:Int) -> Double? {
        switch index {
        case 0: return loss
        case 1: return accuracy.map { $0*100 }
        case 2: return evalLoss
        case 3: return evalAccuracy.map { $0*100 }
        default: return lr
        }
    }
}

public struct TrainingLog:Codable {
    public let model:String?
    public let batch:Int?
    public let learningRate:Double?
    public let points:[TrainingPoint]
    public let file:String
    public var wandbPath:String?
    public var parameters:[String:String]?
    public var revision:String?
    public var metricNames:[String]?
    // The stated training budget, and seconds between the newest reading and the moment the log was read.
    public var totalSteps:Int?
    public var totalEpochs:Double?
    public var age:Double?
    public func projected(_ name:String) -> TrainingLog {
        let series = points.compactMap { p -> TrainingPoint? in
            guard let v = p.metrics?[name] else { return nil }
            return TrainingPoint(step:p.step,elapsed:p.elapsed,loss:v,accuracy:nil,evalLoss:nil,evalAccuracy:nil,lr:nil)
        }
        return TrainingLog(model:model,batch:batch,learningRate:learningRate,points:series,file:file)
    }
    public func last(_ index:Int) -> Double? {
        points.last(where:{ $0.value(index) != nil })?.value(index)
    }
    public func best(_ index:Int) -> Double? {
        let valid = points.compactMap { $0.value(index) }
        return index%2 == 0 ? valid.min() : valid.max()
    }

    public static func read(path:String,host:String) throws -> TrainingLog {
        guard !path.isEmpty, path.utf8.count <= 4096, !path.contains("\0") else { throw ResourceError("Invalid log path") }
        let data = try collect(path,entry:"main",host:host)
        let log = try JSONDecoder().decode(Self.self,from:data)
        guard !log.points.isEmpty,log.points.count <= 100000,
              zip(log.points,log.points.dropFirst()).allSatisfy({ $0.step < $1.step }) else {
            throw ResourceError("Invalid training steps")
        }
        return log
    }

    public struct Candidate: Codable {
        public let pid:Int
        public let identity:String
        public let age:Int
        public init(_ row:ProcessUsage) {
            pid = Int(row.pid)
            identity = String(row.start)
            age = Int(Date().timeIntervalSince1970 - task_started_at(row.pid,row.start))
        }
        public init(_ job:RemoteSnapshot.Job) {
            pid = job.pid
            identity = job.identity
            age = job.elapsed
        }
    }
    public struct Match: Decodable {
        public let index:Int
        public let path:String?
    }
    public static func discover(_ candidates:[Candidate],host:String) throws -> [Match] {
        guard !candidates.isEmpty else { return [] }
        let arg = String(decoding:try JSONEncoder().encode(candidates),as:UTF8.self)
        let data = try collect(arg,entry:"discover",host:host)
        return try JSONDecoder().decode([Match].self,from:data)
    }

    public struct RemoteLogin:Codable,Equatable {
        public let host,system,account:String
        public init(host:String,system:String,account:String = "") {
            self.host = host
            self.system = system
            self.account = account
        }
    }

    public static func catalog(key:String,entity:String? = nil,cursor:String? = nil,via:RemoteLogin? = nil) throws -> CloudPage {
        var request = ["key":key,"catalog":entity == nil ? "viewer" : "projects"]
        request["entity"] = entity
        request["cursor"] = cursor
        return try cloudRequest(request,via:via)
    }

    public static func cloud(key:String,project:String,cursor:String? = nil,run:String? = nil,via:RemoteLogin? = nil) throws -> CloudPage {
        var request = ["key":key,"project":project]
        request["cursor"] = cursor
        request["run"] = run
        return try cloudRequest(request,via:via)
    }

    private static func cloudRequest(_ input:[String:String],via:RemoteLogin?) throws -> CloudPage {
        var request = input
        if let via {
            guard !via.host.isEmpty,["WSL","Windows"].contains(via.system),input["key"] == "" else {
                throw ResourceError("Invalid remote login source")
            }
            request.removeValue(forKey:"key")
            request["system"] = via.system
            request["expected"] = via.account
        }
        let arg = String(decoding:try JSONEncoder().encode(request),as:UTF8.self)
        let data = try collect(arg,entry:via == nil ? "cloud" : "remote_cloud",host:via?.host ?? "")
        return try JSONDecoder().decode(CloudPage.self,from:data)
    }

    private static func collect(_ path:String,entry:String,host:String) throws -> Data {
        let folder = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()
        var code = try String(contentsOf:folder.appendingPathComponent("Resources/training_log.py"),encoding:.utf8)
        if entry == "cloud" || entry == "remote_cloud" {
            guard host.isEmpty == (entry == "cloud") else { throw ResourceError("Mismatched W&B source") }
            code += try String(contentsOf:folder.appendingPathComponent("Resources/wandb_cloud.py"),encoding:.utf8)
        }
        if entry == "remote_cloud" {
            let local = try String(contentsOf:folder.appendingPathComponent("Resources/wandb_local.py"),encoding:.utf8)
            code += "\n" + local.components(separatedBy:"if __name__ ==")[0]
            code += try String(contentsOf:folder.appendingPathComponent("Resources/wandb_remote.py"),encoding:.utf8)
        }
        let arg = Data(path.utf8).base64EncodedString()
        let script = code + "\nimport base64\n\(entry)(base64.b64decode('\(arg)').decode('utf-8'))\n"
        let data:Data
        if host.isEmpty {
            let child = Process(), input = Pipe(), output = Pipe()
            child.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
            child.arguments = ["-I","-B","-"]
            child.standardInput = input
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            try child.run()
            let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
            DispatchQueue.global().asyncAfter(deadline:.now()+15,execute:timeout)
            defer { timeout.cancel() }
            _ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
            try input.fileHandleForWriting.write(contentsOf:Data(script.utf8))
            try input.fileHandleForWriting.close()
            data = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            guard child.terminationStatus == 0 else { throw ResourceError("Log import failed or timed out.") }
        } else {
            data = try Remote.execute(host,script:script)
        }
        if let issue = try? JSONDecoder().decode([String:String].self,from:data),let error = issue["error"] {
            throw ResourceError(error)
        }
        return data
    }
}

public struct TrainingArchive {
    public struct Entry:Codable {
        public let key,host,path:String
        public let log:TrainingLog
        public let saved:Date
    }
    private let folder:URL
    public init(root:URL) { folder = root.appendingPathComponent("TrainingLogs") }
    private func url(_ run:Experiment) throws -> URL {
        guard run.id.range(of:"^[a-zA-Z0-9_-]{1,80}$",options:.regularExpression) != nil else {
            throw ResourceError("Invalid experiment ID")
        }
        return folder.appendingPathComponent(run.id+".json")
    }
    public func cached(_ run:Experiment) -> Entry? {
        guard let path = try? url(run),let bytes = try? Data(contentsOf:path),
              let entry = try? JSONDecoder().decode(Entry.self,from:bytes),entry.key == run.historyKey else { return nil }
        return entry
    }
    // Changes whenever the cached log is rewritten, so callers can skip decoding it again.
    public func modified(_ run:Experiment) -> Date? {
        guard let path = try? url(run) else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath:path.path))?[.modificationDate] as? Date
    }
    public func wandbPath(_ run:Experiment) -> String? {
        guard let url = try? url(run) else { return nil }
        for ext in ["manual","link"] {
            if let data = try? Data(contentsOf:url.appendingPathExtension(ext)),
               let link = try? JSONDecoder().decode([String].self,from:data),link.count==2,
               link[0]==run.historyKey { return link[1].isEmpty ? nil : link[1] }
        }
        return nil
    }

    public func overrideCloud(_ run:Experiment,path:String?) throws {
        let file = try url(run).appendingPathExtension("manual")
        if let path {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode([run.historyKey,path]).write(to:file,options:.atomic)
        } else if FileManager.default.fileExists(atPath:file.path) {
            try FileManager.default.removeItem(at:file)
        }
    }
    private static let lock = NSLock()
    public func save(_ run:Experiment,log:TrainingLog,path:String,host:String,automatic:Bool = false) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        if automatic, let existing = cached(run), existing.host != host || existing.path != path { return }
        let file = try url(run)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let entry = Entry(key:run.historyKey,host:host,path:path,log:log,saved:Date())
        try JSONEncoder().encode(entry).write(to:file,options:.atomic)
        let identity = file.appendingPathExtension("link")
        let link = [run.historyKey,log.wandbPath ?? ""]
        if log.wandbPath != nil || FileManager.default.fileExists(atPath:identity.path) {
            try JSONEncoder().encode(link).write(to:identity,options:.atomic)
        }
    }
}
