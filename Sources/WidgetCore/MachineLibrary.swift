import Foundation

public struct ModelDisk: Codable, Identifiable, Equatable {
    public let name, root, cache: String
    public let total, free: Int64
    public let writable: Bool
    public let device: String
    public var id: String { root }
    public init(name: String, root: String, cache: String, total: Int64, free: Int64, writable: Bool, device: String) {
        self.name = name; self.root = root; self.cache = cache
        self.total = total; self.free = free; self.writable = writable; self.device = device
    }
}

public struct MachineLibrary: Codable {
    public struct Item: Codable, Identifiable {
        public let path, drive: String
        public let bytes: Int64
        public let files: Int
        public var id: String { path }
    }
    public let drives: [ModelDisk]
    public let items: [Item]
    public let entries: [LibraryEntry]
    public let partial: Bool
    public let sharedBytes: Int64
    public var library: ModelLibrary {
        var result = ModelLibrary()
        result.entries = entries
        result.partial = partial
        result.sharedBytes = sharedBytes
        return result
    }
    public static func script(_ request: [String:String]) throws -> String {
        let folder = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()
        let url = folder.appendingPathComponent("Resources/remote_library.py")
        let source = try String(contentsOf: url, encoding: .utf8)
        let data = try JSONEncoder().encode(request).base64EncodedString()
        return source + "\nimport base64\nmain(json.loads(base64.b64decode('\(data)')))\n"
    }
    public static func scan(_ host: String) throws -> MachineLibrary {
        let data = try Remote.execute(host, script: script(["action":"scan"]))
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              var rows = json["entries"] as? [[String:Any]] else { throw ResourceError("Invalid remote inventory") }
        for i in rows.indices { rows[i]["family"] = LibraryEntry.family(rows[i]["name"] as? String ?? "") }
        json["entries"] = rows
        return try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: json))
    }
    public static func disks(_ host: String) throws -> [ModelDisk] {
        let data = try Remote.execute(host, script: script(["action":"drives"]))
        return try JSONDecoder().decode([ModelDisk].self, from: data)
    }
}
