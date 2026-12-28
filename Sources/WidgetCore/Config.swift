import Foundation

public enum Theme: String, Codable { case system, light, dark }
public enum Section: String, Codable { case rings, summary, apps }
// Blocks of the Overview page, in the order they are listed.
public enum OverviewBlock: String, Codable, CaseIterable { case runs, machines, history, activity }
// Parts of a running experiment's line. Warnings are not optional and always show.
public enum RunField: String, Codable, CaseIterable { case progress, left, finish, margin, updated }
// How the floating widget presents itself: a small character, or the card of gauges.
public enum WidgetStyle: String, Codable, CaseIterable { case pet, card }
public enum Metric: String, Codable {
    case cpu, memory, gpu, swap
    public var label: String {
        switch self {
        case .cpu, .gpu: return rawValue.uppercased()
        default: return rawValue.capitalized
        }
    }
}

public struct Config: Codable, Equatable {
    public var title = "Simmer"
    public var theme = Theme.system
    public var scale = 1.0
    public var refreshSeconds = 2
    public var cpuAlertPercent = 90
    public var cpuAlertSeconds = 60
    public var historyHours = 24
    public var remoteHistoryDays = 7
    public var sections: [Section] = [.rings, .summary, .apps]
    public var rings: [Metric] = [.cpu, .memory]
    public var summary: [Metric] = [.gpu, .swap]
    public var appCount = 3
    public var palette = ["305B93", "526ECB", "14857D"]
    public var ringColors = ["00A8FF", "2BDDB2"]
    public var overview: [OverviewBlock] = [.runs, .machines, .history, .activity]
    public var runLine: [RunField] = [.progress, .left, .finish]
    public var widgetStyle = WidgetStyle.pet
    // Run lines on the desktop card. Zero hides them.
    public var widgetRuns = 1
    // Time left for the run closest to finishing, beside the menu bar icon.
    public var menuBarRun = true

    public init() {}

    public static func parse(_ data: Data) throws -> Config {
        let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Config())) as! [String: Any]
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              fields.keys.allSatisfy({ defaults[$0] != nil }) else { throw Invalid.keys }
        let merged = defaults.merging(fields) { _, new in new }
        let config = try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: merged))
        guard (0.75...2).contains(config.scale), (1...60).contains(config.refreshSeconds),
              (1...100).contains(config.cpuAlertPercent), (5...3600).contains(config.cpuAlertSeconds),
              (0...168).contains(config.historyHours), (0...30).contains(config.remoteHistoryDays),
              (1...10).contains(config.appCount), !config.title.isEmpty,
              !config.overview.isEmpty, Set(config.overview).count == config.overview.count,
              !config.runLine.isEmpty, Set(config.runLine).count == config.runLine.count,
              (0...3).contains(config.widgetRuns),
              !config.sections.isEmpty, Set(config.sections).count == config.sections.count,
              [config.rings, config.summary].allSatisfy({ (1...2).contains($0.count) && Set($0).count == $0.count }),
              !config.rings.contains(.swap), config.ringColors.count == 2,
              config.palette.count == 3, (config.palette + config.ringColors).allSatisfy({ $0.utf8.count == 6 && $0.allSatisfy(\.isHexDigit) })
        else { throw Invalid.values }
        return config
    }
    public static func updatingAppearance(_ data: Data, theme: Theme, palette: [String], remoteHistoryDays: Int? = nil) throws -> Data {
        _ = try parse(data)
        guard var fields = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw Invalid.keys }
        fields["theme"] = theme.rawValue
        fields["palette"] = palette
        if let remoteHistoryDays { fields["remoteHistoryDays"] = remoteHistoryDays }
        let result = try JSONSerialization.data(withJSONObject:fields,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        _ = try parse(result)
        return result
    }
    public static func updatingDisplay(_ data: Data, overview: [OverviewBlock], runLine: [RunField], widgetRuns: Int, menuBarRun: Bool,
                                       widgetStyle: WidgetStyle) throws -> Data {
        _ = try parse(data)
        guard var fields = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw Invalid.keys }
        fields["overview"] = overview.map(\.rawValue)
        fields["runLine"] = runLine.map(\.rawValue)
        fields["widgetRuns"] = widgetRuns
        fields["menuBarRun"] = menuBarRun
        fields["widgetStyle"] = widgetStyle.rawValue
        let result = try JSONSerialization.data(withJSONObject:fields,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        _ = try parse(result)
        return result
    }
    enum Invalid: Error { case keys, values }
}
