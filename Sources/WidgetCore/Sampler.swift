import Foundation
import Metrics

public struct AppUsage: Identifiable, Equatable {
    public var id: String
    public var bytes: UInt64
    public var cpu: Double? = nil
    public var count: Int = 1
    public init(id: String, bytes: UInt64, cpu: Double? = nil, count: Int = 1) {
        self.id = id; self.bytes = bytes; self.cpu = cpu; self.count = count
    }
}

public struct ProcessUsage: Identifiable {
    public let name: String
    public let pid: Int32
    public let start: UInt64
    public var id: String { "\(pid)-\(start)" }
    public let bytes: UInt64?
    public let cpu: Double?
    public let app: String?
    public init(name: String, pid: Int32, start: UInt64, bytes: UInt64?, cpu: Double?, app: String?) {
        self.name = name; self.pid = pid; self.start = start; self.bytes = bytes; self.cpu = cpu; self.app = app
    }
}

final class Totals {
    var apps: [String: AppUsage] = [:]
    var processes: [ProcessUsage] = []
    var times: [Int32: (UInt64, UInt64)] = [:]
    var previous: [Int32: (UInt64, UInt64)] = [:]
    var elapsed = 0.0
    var detailed = false

    func record(_ path: String, _ pid: Int32, _ start: UInt64, _ bytes: UInt64, _ ticks: UInt64) {
        var cpu: Double?
        if bytes != .max {
            times[pid] = (start, ticks)
            if let old = previous[pid], old.0 == start, ticks >= old.1, elapsed > 0 {
                cpu = 100 * Double(ticks - old.1) / elapsed
            }
        }
        let bundle = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
        if bytes != .max, let bundle { add(bundle + "/", bytes: bytes, cpu: cpu) }
        if detailed {
            processes.append(ProcessUsage(name: (path as NSString).lastPathComponent, pid: pid,
                start: start, bytes: bytes == .max ? nil : bytes, cpu: cpu, app: bundle))
        }
    }

    func add(_ path: String, bytes: UInt64, cpu: Double? = nil) {
        guard let end = path.range(of: ".app/") else { return }
        let app = String(path[..<end.lowerBound]) + ".app"
        var usage = apps[app] ?? AppUsage(id: app, bytes: 0, count: 0)
        usage.bytes += bytes
        usage.count += 1
        if let cpu { usage.cpu = (usage.cpu ?? 0) + cpu }
        apps[app] = usage
    }

    func top(_ count: Int) -> [AppUsage] {
        let rows = apps.values.sorted { lhs, rhs in
            if lhs.bytes == rhs.bytes { return lhs.id < rhs.id }
            return lhs.bytes > rhs.bytes
        }
        return Array(rows.prefix(count))
    }
}

public struct Snapshot {
    public var values: [Metric: Double] = [:]
    public var apps: [AppUsage] = []
    public var processes: [ProcessUsage] = []
    public var thermal = ProcessInfo.processInfo.thermalState
    public init() {}
    public func display(_ metric: Metric) -> String {
        guard let value = values[metric] else { return "—" }
        return metric == .swap ? String(format: "%.1f GB", value / 1e9) : "\(Int((value * 100).rounded()))%"
    }
}

public protocol DataSource {
    func sample(_ config: Config, detailed: Bool) -> Snapshot
}

// Call from a single serial queue. The first CPU reading establishes the baseline.
public final class SystemSampler: DataSource {
    private var previous: Ticks?
    public init() {}
    private var times: [Int32: (UInt64, UInt64)] = [:]
    private var last: UInt64 = 0
    public func sample(_ config: Config, detailed: Bool = false) -> Snapshot {
        var result = Snapshot()
        var requested: Set<Metric> = detailed || config.historyHours > 0 ? [.cpu, .memory, .gpu, .swap] : Set((config.sections.contains(.rings) ? config.rings : []) +
                            (config.sections.contains(.summary) ? config.summary : []))
        requested.insert(.cpu)
        for metric in requested {
            let value: Double
            switch metric {
            case .cpu:
                var ticks = Ticks()
                guard read_ticks(&ticks) else { previous = nil; continue }
                defer { previous = ticks }
                guard let old = previous else { continue }
                let busy = Double(ticks.user &- old.user) + Double(ticks.system &- old.system) +
                    Double(ticks.nice &- old.nice)
                value = busy / (busy + Double(ticks.idle &- old.idle))
            case .memory: value = read_memory()
            case .gpu: value = read_gpu()
            case .swap: value = read_swap()
            }
            if value.isFinite && value >= 0 { result.values[metric] = metric == .swap ? value : min(1, value) }
        }
        if !requested.contains(.cpu) { previous = nil }
        if detailed || config.historyHours > 0 || config.sections.contains(.apps) {
            let totals = Totals()
            totals.detailed = detailed
            let now = mach_absolute_time()
            totals.elapsed = Double(now - last)
            last = now
            totals.previous = times
            read_tasks(detailed, { path, pid, start, bytes, ticks, context in
                guard let path, let context else { return }
                Unmanaged<Totals>.fromOpaque(context).takeUnretainedValue()
                    .record(String(cString: path), pid, start, bytes, ticks)
            }, Unmanaged.passUnretained(totals).toOpaque())
            times = totals.times
            result.apps = totals.top(.max)
            result.processes = totals.processes
        }
        return result
    }
}
