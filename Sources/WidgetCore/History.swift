import Foundation

public struct Reading: Codable {
    public let cpu: Double?
    public let memory: Double?
}

public struct Point: Codable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public let system: Reading
    public let apps: [String: Reading]
    public let gpu: Double?
    public let swap: Double?
    public init(_ snapshot: Snapshot, date: Date = Date()) {
        self.date = date
        system = Reading(cpu: snapshot.values[.cpu].map { $0 * 100 },
                         memory: snapshot.values[.memory].map { $0 * 100 })
        gpu = snapshot.values[.gpu].map { $0 * 100 }
        swap = snapshot.values[.swap].map { $0 / 1e9 }
        var rows = [String: Reading]()
        for app in snapshot.apps {
            let key = (app.id as NSString).lastPathComponent
            let old = rows[key]
            let cpu = app.cpu.map { $0 + (old?.cpu ?? 0) } ?? old?.cpu
            rows[key] = Reading(cpu: cpu, memory: Double(app.bytes) / 1e9 + (old?.memory ?? 0))
        }
        apps = rows
    }
}

// One atomic file per hour. Only the current hour is rewritten on each minute tick.
public struct History {
    let folder: URL
    public init(folder: URL) { self.folder = folder }
    private func hour(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 3600) }

    public func load(hours: Int, now: Date = Date(), readOnly: Bool = false) throws -> [Point] {
        if !readOnly { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let cutoff = now.addingTimeInterval(-Double(hours * 3600))
        var rows = [Point]()
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            guard file.pathExtension == "json", let key = Int(file.deletingPathExtension().lastPathComponent) else { continue }
            if hours == 0 || key < hour(cutoff) {
                if !readOnly { try FileManager.default.removeItem(at: file) }
                continue
            }
            let data = try Data(contentsOf: file)
            let saved = try JSONDecoder().decode([Point].self, from: data)
            rows += saved.filter { $0.date >= cutoff && $0.date <= now }
        }
        return rows.sorted { $0.date < $1.date }
    }

    public func save(_ rows: [Point], hours: Int) throws {
        guard let last = rows.last, hours > 0 else { return }
        let key = hour(last.date)
        let file = folder.appendingPathComponent("\(key).json")
        let data = try JSONEncoder().encode(rows.filter { hour($0.date) == key })
        try data.write(to: file, options: .atomic)
        let expired = folder.appendingPathComponent("\(key - hours - 1).json")
        if FileManager.default.fileExists(atPath: expired.path) { try FileManager.default.removeItem(at: expired) }
    }
}
