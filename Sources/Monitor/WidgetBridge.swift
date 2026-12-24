import Foundation
import WidgetKit
import WidgetCore

// Hands the desktop widget what it shows. The widget is sandboxed and reads one status file.
@MainActor final class WidgetBridge {
    static let shared = WidgetBridge()
    private var shown: WidgetStatus?
    private var wrote = Date.distantPast
    private var reloaded = Date.distantPast
    private let preview = CommandLine.arguments.contains("--check")

    func update(_ remote: Connections, palette: [String]) {
        guard !preview else { return }
        let now = Date()
        let ended = RunForecasts.shared.latest(remote, now: now)
        let runs = RunForecasts.shared.rows(remote, now: now).prefix(4).map { row in
            WidgetStatus.Run(name: row.run.name, host: row.run.remoteHost ?? "This Mac", fraction: row.forecast?.fraction,
                             finish: row.forecast?.finish, observed: row.forecast?.observed, alive: row.alive)
        }
        // Bench only polls a host while something needs it. With no run there, a stale reading would
        // look like a fault on the widget, so the host is left out.
        let watched = runs.contains { $0.host == remote.selected }
        let status = WidgetStatus(written: now, runs: Array(runs), last: ended?.text, lastAt: ended?.at,
                                  remote: watched ? remote.selected : nil, remoteLive: watched && remote.live, palette: palette)
        // Compared with what the widget last drew, so small drifts add up instead of hiding each other.
        let changed = status.matters(since: shown)
        // A write a minute also tells the widget the app is still there.
        guard changed || now.timeIntervalSince(wrote) >= 60 else { return }
        guard (try? status.write()) != nil else { return }
        wrote = now
        // The system budgets reloads, so only a change worth seeing asks for one, at most once a minute.
        guard changed, shown == nil || now.timeIntervalSince(reloaded) >= 60 else { return }
        shown = status
        reloaded = now
        WidgetCenter.shared.reloadAllTimelines()
    }
}
