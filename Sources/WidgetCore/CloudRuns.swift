import Foundation
import CryptoKit

public struct CloudPage: Codable {
    public let runs:[CloudRun]
    public let cursor:String?
    public let log:TrainingLog?
    public var total:Int?
    public var account:String?
    public var names:[String]?
}

public struct CloudRun:Codable {
    public let path,name,state:String
    public let created:Double
    public let heartbeat:Double?
    public let summary:TrainingLog?
    public var revision:String { "\(created)/\(heartbeat ?? 0)/\(state)" }
    public var project:String { String(path.split(separator:"/").dropLast().joined(separator:"/")) }
    public var id:String {
        "wb-"+SHA256.hash(data:Data(path.utf8)).map { String(format:"%02x",$0) }.joined()
    }
}

public extension Registry {
    private var cloudFolder:URL { root.appendingPathComponent("Wandb") }
    private var index:URL { cloudFolder.appendingPathComponent("runs.json") }

    func cloudRuns() throws -> [CloudRun] {
        guard FileManager.default.fileExists(atPath:index.path) else { return [] }
        return try JSONDecoder().decode([CloudRun].self,from:Data(contentsOf:index))
    }

    func replaceCloud(_ rows:[CloudRun]) throws {
        try FileManager.default.createDirectory(at:cloudFolder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(rows).write(to:index,options:.atomic)
    }

    func storeCloudLog(_ log:TrainingLog,for row:CloudRun) throws {
        guard log.wandbPath == row.path else { throw ResourceError("Unexpected W&B identity") }
        try FileManager.default.createDirectory(at:cloudFolder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var record = log
        record.revision = row.revision
        try JSONEncoder().encode(record).write(to:cloudFolder.appendingPathComponent(row.id+".json"),options:.atomic)
    }

    func storedCloudLog(_ row:CloudRun) -> TrainingLog? {
        guard let bytes = try? Data(contentsOf:cloudFolder.appendingPathComponent(row.id+".json")),
              let cached = try? JSONDecoder().decode(TrainingLog.self,from:bytes),cached.wandbPath == row.path else { return nil }
        return cached
    }

    func cloudLog(_ row:CloudRun) -> TrainingLog? {
        storedCloudLog(row) ?? row.summary
    }

    func cacheHistory(_ row:CloudRun,fetch:(String?) throws -> CloudPage) throws -> Int {
        let old = storedCloudLog(row)
        if let old, old.revision == row.revision, old.file == "W&B Cloud · cached",
           ["finished","failed","crashed","killed","completed"].contains(row.state) { return old.points.count }
        var cursor:String?, seen = Set<String>(), names = Set<String>()
        var points = [Int:TrainingPoint]()
        var first:TrainingLog?
        repeat {
            let page = try fetch(cursor)
            guard let log = page.log, log.wandbPath == row.path else { throw ResourceError("Unexpected W&B history") }
            if first == nil { first = log }
            names.formUnion(log.metricNames ?? [])
            for p in log.points { points[p.step] = p }
            cursor = page.cursor
            guard points.count <= 100000,seen.count < 200 else { throw ResourceError("W&B history exceeds cache limit") }
            if let cursor,!seen.insert(cursor).inserted { throw ResourceError("Repeated W&B history cursor") }
        } while cursor != nil
        guard let first else { throw ResourceError("Missing W&B log") }
        if points.isEmpty,let old,!old.points.isEmpty { throw ResourceError("Empty W&B response. Previous history retained.") }
        let log = TrainingLog(model:first.model ?? row.summary?.model,batch:first.batch ?? row.summary?.batch,
            learningRate:first.learningRate ?? row.summary?.learningRate,points:points.values.sorted { $0.step < $1.step },
            file:"W&B Cloud · cached",wandbPath:row.path,parameters:first.parameters,metricNames:names.sorted(),
            totalSteps:first.totalSteps,totalEpochs:first.totalEpochs)
        try storeCloudLog(log,for:row)
        return log.points.count
    }

    // Keep each process lifetime intact in Runs. Collapse only the presentation.
    func combinedExperiments() throws -> [Experiment] {
        let local = try experiments()
        let cloud = try cloudRuns()
        guard !cloud.isEmpty else { return local }
        var byPath = [String:CloudRun]()
        for row in cloud { byPath[row.path] = row }
        let archive = TrainingArchive(root:root)
        var result = [Experiment](), linked = [String:Int]()
        for var run in local {
            guard let path = archive.wandbPath(run),let row = byPath[path] else {
                result.append(run)
                continue
            }
            run.cloud = row
            if let i = linked[path] {
                if run.monitoring && !result[i].monitoring { result[i] = run }
            } else {
                linked[path] = result.count
                result.append(run)
            }
        }
        for (path,row) in byPath where linked[path] == nil {
            let start = Date(timeIntervalSince1970:row.created)
            let state = ["running","paused"].contains(row.state) ? "cloud "+row.state : row.state
            result.append(Experiment(id:row.id,name:row.name,state:state,updated:row.heartbeat.map(Date.init(timeIntervalSince1970:)) ?? start,
                                     startedAt:start,cloud:row))
        }
        return result.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
    }
}
