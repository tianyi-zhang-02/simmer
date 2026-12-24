import Foundation

// What the app hands to the desktop widget. The widget runs in a sandbox and can read this one
// folder, so everything it shows has to be in here. This file is also compiled into the widget.
public struct WidgetStatus: Codable, Equatable {
    public struct Run: Codable, Equatable {
        public var name: String
        public var host: String
        public var fraction: Double?
        public var finish: Date?
        public var observed: Date?
        public var alive: Bool
        public init(name: String, host: String, fraction: Double?, finish: Date?, observed: Date?, alive: Bool) {
            self.name = name; self.host = host; self.fraction = fraction
            self.finish = finish; self.observed = observed; self.alive = alive
        }
    }
    public var written: Date
    public var runs: [Run]
    // The most recent ending, shown when nothing is running.
    public var last: String?
    public var lastAt: Date?
    public var remote: String?
    public var remoteLive: Bool
    public var palette: [String]

    public init(written: Date, runs: [Run], last: String? = nil, lastAt: Date? = nil,
                remote: String? = nil, remoteLive: Bool = false, palette: [String] = []) {
        self.written = written; self.runs = runs; self.last = last; self.lastAt = lastAt
        self.remote = remote; self.remoteLive = remoteLive; self.palette = palette
    }

    // The real home folder. Inside a sandbox NSHomeDirectory points at the container instead.
    public static var folder: URL {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/WidgetFramework/Widget", isDirectory: true)
    }

    public static func read(from folder: URL = WidgetStatus.folder) -> WidgetStatus? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("status.json")) else { return nil }
        return try? JSONDecoder().decode(WidgetStatus.self, from: data)
    }

    public func write(to folder: URL = WidgetStatus.folder) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent("status.json"), options: .atomic)
    }

    // A change the widget should show soon: a run appeared or ended, contact was lost or regained,
    // the connection changed, or an estimate moved by more than two minutes.
    public func matters(since old: WidgetStatus?) -> Bool {
        guard let old else { return true }
        if runs.count != old.runs.count || last != old.last || remote != old.remote
            || remoteLive != old.remoteLive || palette != old.palette { return true }
        return zip(runs, old.runs).contains { new, was in
            if new.name != was.name || new.alive != was.alive || (new.finish == nil) != (was.finish == nil) { return true }
            guard let a = new.finish, let b = was.finish else { return false }
            return abs(a.timeIntervalSince(b)) > 120
        }
    }

    // The app writes at least once a minute while it runs. Older than this, nothing is confirmed.
    public func stale(_ now: Date) -> Bool { now.timeIntervalSince(written) > 600 }
}
