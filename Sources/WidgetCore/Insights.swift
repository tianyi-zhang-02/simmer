import Foundation

public enum Issue: String, CaseIterable {
    case heat, pressure, cpu
    public var label: String {
        switch self {
        case .heat: return "Hot"
        case .pressure: return "Pressure"
        case .cpu: return "High CPU"
        }
    }
    public var advice: String {
        switch self {
        case .heat: return "High thermal load. Pause intensive work and check ventilation."
        case .pressure: return "Memory pressure. Review large apps and close unused tabs."
        case .cpu: return "Sustained CPU load. Sort processes by CPU to find busy tasks."
        }
    }
}

public struct Insights {
    private var since: TimeInterval?
    private var last: TimeInterval?
    private var sent: [Issue: TimeInterval] = [:]
    private var active = Set<Issue>()
    public private(set) var issues: [Issue] = []
    public init() {}
    public mutating func update(_ sample: Snapshot, pressure: Bool, config: Config,
                                time: TimeInterval, enabled: Bool) -> [Issue] {
        if let last, time - last > Double(config.refreshSeconds * 2 + 2) { since = nil }
        last = time
        issues = []
        if sample.thermal == .serious || sample.thermal == .critical { issues.append(.heat) }
        if pressure { issues.append(.pressure) }
        if let cpu = sample.values[.cpu], cpu * 100 >= Double(config.cpuAlertPercent) {
            let start = since ?? time
            since = start
            if time - start >= Double(config.cpuAlertSeconds) { issues.append(.cpu) }
        } else { since = nil }
        defer { active = enabled ? Set(issues) : [] }
        guard enabled else { return [] }
        var alerts = [Issue]()
        for issue in issues where !active.contains(issue) && time - (sent[issue] ?? -.infinity) >= 900 {
            sent[issue] = time
            alerts.append(issue)
        }
        return alerts
    }
}
