import Foundation
import SwiftUI
import UserNotifications
import WidgetCore

// Finish estimates for running experiments and the notices that depend on them.
// Estimates come from the cached training log or an agent's reported percentage.
// They never confirm an ending. ExperimentMonitor does that from the process itself.
@MainActor final class RunForecasts: ObservableObject {
    static let shared = RunForecasts()
    @Published private(set) var estimates = [String:Forecast]()
    // The latest confirmed ending, kept until the owner acknowledges it on the pet.
    struct Finale: Equatable {
        enum Outcome { case completed, unknown, failed }
        let name:String
        let label:String
        let outcome:Outcome
        let at:Date
    }
    @Published var finale:Finale?

    private struct Source {
        var stamp:Date?          // modification date of the cached log, to skip decoding it again
        var checked = Date()
        var host = "", path = ""
        var saved:Date?
        var age:Double?
        var progress:Forecast.Progress?
    }
    private let preview = CommandLine.arguments.contains("--check")
    private var due = Date.distantPast
    private var working = false
    private var refreshing = false
    private var connectedHosts = Set<String>()
    private var recheck = Set<String>()
    private var sources = [String:Source]()
    private var readings = [String:(basis:String,samples:[Forecast.Sample])]()
    private var refreshDue = [String:Date]()
    private var alerts = [String:ForecastAlerts]()

    private init() {
        if !preview, let data = UserDefaults.standard.data(forKey:"forecastAlerts"),
           let saved = try? JSONDecoder().decode([String:ForecastAlerts].self,from:data) { alerts = saved }
    }

    func update(_ remote:Connections) {
        let now = Date()
        guard !preview, !working, now >= due, remote.registryError == nil else { return }
        due = now.addingTimeInterval(5)
        let runs = remote.runs.filter { $0.state == "running" && !remote.endedRuns.contains($0.historyKey) }
        let current = Set(runs.map(\.historyKey))
        for key in Set(sources.keys).union(alerts.keys).union(estimates.keys).subtracting(current) { finished(key) }
        guard !runs.isEmpty else { return }
        working = true
        let known = sources
        Task {
            let latest = await Task.detached(priority:.utility) { Self.read(runs,known:known) }.value
            working = false
            guard remote.registryError == nil else { return }
            let active = Set(remote.runs.filter { $0.state == "running" }.map(\.historyKey)).subtracting(remote.endedRuns)
            apply(runs.filter { active.contains($0.historyKey) },latest.filter { active.contains($0.key) },remote)
        }
    }

    // The run ended or stopped being estimated. Pending notices about its finish no longer apply.
    func finished(_ key:String) {
        withdraw(key)
        sources[key] = nil
        readings[key] = nil
        refreshDue[key] = nil
        recheck.remove(key)
        if estimates[key] != nil { estimates[key] = nil }
    }

    nonisolated private static func read(_ runs:[Experiment],known:[String:Source]) -> [String:Source] {
        let registry = Registry.shared
        let archive = TrainingArchive(root:registry.root)
        var result = [String:Source]()
        for run in runs {
            let key = run.historyKey
            let stamp = archive.modified(run)
            // A log without a budget is looked at again later, in case its W&B run has been cached since.
            if let old = known[key], old.stamp == stamp, (stamp != nil || old.path == (run.folder ?? "")), old.progress != nil || Date().timeIntervalSince(old.checked) < 300 {
                result[key] = old
                continue
            }
            var source = Source(stamp:stamp, path:run.folder ?? "")
            if stamp != nil, let entry = archive.cached(run) {
                source.host = entry.host
                source.path = entry.path
                source.saved = entry.saved
                source.age = entry.log.age
                source.progress = Forecast.progress(entry.log)
                    ?? registry.linkedParameters(run).flatMap { Forecast.progress(entry.log,parameters:$0) }
            }
            result[key] = source
        }
        return result
    }

    private func apply(_ runs:[Experiment],_ latest:[String:Source],_ remote:Connections) {
        let now = Date()
        sources = latest
        var next = [String:Forecast]()
        for run in runs {
            let key = run.historyKey
            var forecast:Forecast?
            if let source = latest[key], let progress = source.progress, let saved = source.saved {
                let logged = saved.addingTimeInterval(-(source.age ?? 0))
                forecast = Forecast.from(progress,logged:logged,observations:note(key,progress.basis,logged,progress.latest))
            } else if let percent = run.progress {
                forecast = Forecast.reported(run,observations:note(key,"reported",run.updated,Double(percent)/100))
            }
            guard let forecast else { withdraw(key); continue }
            next[key] = forecast
            notify(run,forecast,alive:Self.alive(run,remote,now),now:now)
        }
        if next != estimates { estimates = next }
        refresh(runs,remote,now)
    }

    // Bench's own readings, for sources that carry no times.
    private func note(_ key:String,_ basis:String,_ time:Date,_ fraction:Double) -> [Forecast.Sample] {
        var entry = readings[key].flatMap { $0.basis == basis ? $0 : nil } ?? (basis:basis,samples:[])
        Forecast.note(&entry.samples,time:time.timeIntervalSince1970,fraction:fraction)
        readings[key] = entry
        return entry.samples
    }

    // Seen running just now. A dropped connection or a silent reporter is not alive, and not ended either.
    static func alive(_ run:Experiment,_ remote:Connections,_ now:Date) -> Bool {
        if run.remoteIdentity != nil { return remote.job(run) != nil }
        if run.pid != nil { return run.status == "running" }
        return now.timeIntervalSince(run.updated) < 300
    }

    // Discovery already re-reads logs it matched to a process. This covers the rest, such as a
    // log linked by hand or a run an agent registered with an output folder.
    private func refresh(_ runs:[Experiment],_ remote:Connections,_ now:Date) {
        // A machine that answers again has its logs read at once, so the estimate catches up.
        let connected = Set(sources.values.map(\.host).filter { !$0.isEmpty && remote.fresh($0,now:now) })
        if connectedHosts != connected {
            let back = connected.subtracting(connectedHosts)
            connectedHosts = connected
            recheck = recheck.filter { key in sources[key].map { connected.contains($0.host) } == true }
                .union(sources.compactMap { back.contains($0.value.host) ? $0.key : nil })
        }
        guard !refreshing else { return }
        for run in runs {
            let key = run.historyKey
            guard let source = sources[key], !source.path.isEmpty,
                  recheck.contains(key) || (now.timeIntervalSince(source.saved ?? .distantPast) > 75 && now >= (refreshDue[key] ?? .distantPast)),
                  source.host.isEmpty || remote.fresh(source.host,now:now) else { continue }
            recheck.remove(key)
            refreshDue[key] = now.addingTimeInterval(60)
            refreshing = true
            let host = source.host, path = source.path
            Task {
                await Task.detached(priority:.utility) {
                    guard let log = try? TrainingLog.read(path:path,host:host) else { return }
                    try? TrainingArchive(root:Registry.shared.root).save(run,log:log,path:path,host:host,automatic:true)
                }.value
                refreshing = false
            }
            return
        }
    }

    private static func identifier(_ kind:ForecastAlerts.Kind,_ key:String) -> String { "forecast.\(kind.rawValue)." + key }

    func disableAlerts() {
        for key in Array(alerts.keys) { withdraw(key) }
    }

    private func withdraw(_ key:String) {
        guard alerts[key] != nil else { return }
        alerts[key] = nil
        store()
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers:[Self.identifier(.headsUp,key),Self.identifier(.overdue,key)])
    }

    private func store() {
        if let data = try? JSONEncoder().encode(alerts) { UserDefaults.standard.set(data,forKey:"forecastAlerts") }
    }

    private func notify(_ run:Experiment,_ forecast:Forecast,alive:Bool,now:Date) {
        let key = run.historyKey
        guard let finish = forecast.finish, UserDefaults.standard.bool(forKey:"notifications") else { withdraw(key); return }
        var state = alerts[key] ?? ForecastAlerts()
        let actions = state.plan(finish:finish,started:run.startedAt,now:now,alive:alive)
        if alerts[key] != state {
            alerts[key] = state
            store()
        }
        let center = UNUserNotificationCenter.current()
        for action in actions {
            switch action {
            case .cancel(let kind):
                center.removePendingNotificationRequests(withIdentifiers:[Self.identifier(kind,key)])
            case .schedule(let kind,let date):
                // A calendar trigger follows the wall clock, so it still fires on time after sleep,
                // without a connection, and when Bench is not running.
                let parts = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute,.second],from:date)
                let message = Self.message(kind,run,forecast,now:now,alive:alive,scheduled:true)
                center.add(UNNotificationRequest(identifier:Self.identifier(kind,key),content:message,
                                                 trigger:UNCalendarNotificationTrigger(dateMatching:parts,repeats:false)))
            case .deliver(let kind):
                let message = Self.message(kind,run,forecast,now:now,alive:alive,scheduled:false)
                Events.shared.add(run.remoteHost ?? "",message.body,notify:false)
                center.add(UNNotificationRequest(identifier:Self.identifier(kind,key),content:message,trigger:nil))
            }
        }
    }

    private static func message(_ kind:ForecastAlerts.Kind,_ run:Experiment,_ forecast:Forecast,
                                now:Date,alive:Bool,scheduled:Bool) -> UNMutableNotificationContent {
        let finish = forecast.finish ?? now
        let text:String
        switch kind {
        case .headsUp:
            text = "about " + Forecast.span(scheduled ? ForecastAlerts.lead : finish.timeIntervalSince(now)) + " left · expected " + clock(finish,now)
        case .overdue:
            // Fires only when nothing has confirmed the ending by then, so say what is and is not known.
            text = "should be finished (estimate " + clock(finish,now) + ") · not confirmed · last update "
                + clock(forecast.observed,now)
        case .revised:
            text = "still running · new estimate " + clock(finish,now)
        }
        let message = UNMutableNotificationContent()
        message.sound = .default
        message.title = "Simmer · " + (run.remoteHost ?? "This Mac")
        message.body = run.name + " · " + text
        message.userInfo = ["experiment":run.historyKey]
        return message
    }

    nonisolated static func clock(_ date:Date,_ now:Date) -> String {
        Calendar.current.isDate(date,inSameDayAs:now) ? date.formatted(date:.omitted,time:.shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    struct Row: Identifiable {
        let run:Experiment
        let forecast:Forecast?
        let alive:Bool
        var id:String { run.historyKey }
        func tone(_ now:Date) -> RunTone { RunTone(forecast,alive:alive,now:now) }
    }

    // The most recent ending within a day, so a finished run is still the first thing seen.
    func latest(_ remote:Connections,now:Date = Date()) -> (text:String,at:Date)? {
        let labels = ["completed":"Completed","failed":"Failed","cancelled":"Cancelled","ended":"Process exited"]
        return remote.runs.compactMap { run -> (text:String,at:Date)? in
            guard let label = labels[remote.status(run)] else { return nil }
            let at = run.finishedAt ?? run.updated
            return now.timeIntervalSince(at) < 86400 ? (run.name + " · " + label,at) : nil
        }.max { $0.at < $1.at }
    }

    // Running experiments, the one closest to finishing first. Runs without an estimate come last.
    func rows(_ remote:Connections,now:Date = Date()) -> [Row] {
        remote.runs.filter { $0.state == "running" && !remote.endedRuns.contains($0.historyKey) }
            .map { Row(run:$0,forecast:estimates[$0.historyKey],alive:Self.alive($0,remote,now)) }
            .sorted {
                let a = $0.forecast?.finish ?? .distantFuture, b = $1.forecast?.finish ?? .distantFuture
                return a == b ? $0.run.name < $1.run.name : a < b
            }
    }

    // The first thing to read: how many runs, when the next one ends, and whether anything is unconfirmed.
    nonisolated static func headline(_ rows:[Row],now:Date) -> (text:String,warning:Bool) {
        guard !rows.isEmpty else { return ("No runs in progress",false) }
        let count = rows.count == 1 ? "1 run" : "\(rows.count) runs"
        let lost = rows.filter { !$0.alive }
        if !lost.isEmpty {
            let since = lost.compactMap { $0.forecast?.observed }.min().map { " since " + clock($0,now) } ?? ""
            return (count + " · " + (lost.count == rows.count ? "" : "\(lost.count) ") + "not confirmed" + since,true)
        }
        guard let next = rows.first(where:{ $0.forecast?.finish != nil }), let finish = next.forecast?.finish else {
            return (count + " · no estimate yet",false)
        }
        let left = finish.timeIntervalSince(now)
        if left <= 0 { return (count + " · " + next.run.name + " is past its estimate",false) }
        return (count + " · next finishes in " + Forecast.span(left),false)
    }

    // Run lines for the desktop card, nearest finish first.
    func cardLines(_ remote:Connections,limit:Int,now:Date = Date()) -> [(name:String,text:String,tone:RunTone)] {
        rows(remote,now:now).filter { $0.forecast != nil }.prefix(max(0,limit)).map { row in
            (row.run.name,row.forecast!.brief(now:now,alive:row.alive),row.tone(now))
        }
    }

    // Time left for the nearest finish, short enough for the menu bar. A question mark means unconfirmed.
    func menuTitle(_ remote:Connections,now:Date = Date()) -> (title:String,tip:String)? {
        guard let row = rows(remote,now:now).first(where:{ $0.forecast?.finish != nil }),
              let forecast = row.forecast, let finish = forecast.finish else { return nil }
        let left = finish.timeIntervalSince(now)
        let title = (left > 0 ? Forecast.short(left) : row.alive ? "late" : "done") + (row.alive ? "" : "?")
        return (title,row.run.name + " · " + forecast.line(now:now,alive:row.alive))
    }

    // Layout preview only. Real estimates never come from here.
    // A capture meant to be shared shows the estimates of its stand-in runs.
    func show(_ made:[String:Forecast]) {
        if preview { estimates = made }
    }
    func seed(_ runs:[Experiment],now:Date = Date()) {
        guard preview else { return }
        var next = [String:Forecast]()
        for (i,run) in runs.enumerated() {
            let share = [0.62,0.31,0.97][i%3], pace = [14400.0,5400,2400][i%3]
            let samples = (0...20).map { Forecast.Sample(Double($0)*pace*share/20,Double($0)*share/20) }
            next[run.historyKey] = Forecast.estimate(samples,observed:now.addingTimeInterval(i == 1 ? -1500 : -40),basis:i == 1 ? "steps" : "epochs")
        }
        estimates = next
    }
}

// One color per state, used the same way on every surface: the accent while a run is seen running,
// orange when nothing confirms it, yellow once it is past its estimate, gray with no estimate.
enum RunTone {
    case live, unconfirmed, late, waiting
    init(_ forecast:Forecast?,alive:Bool,now:Date) {
        guard let forecast else { self = .waiting; return }
        if !alive { self = .unconfirmed }
        else if let finish = forecast.finish, finish <= now { self = .late }
        else { self = .live }
    }
    func color(_ palette:BenchPalette) -> Color {
        switch self {
        case .live: return palette.accent
        case .unconfirmed: return .orange
        case .late: return .yellow
        case .waiting: return .secondary
        }
    }
}

// A thin progress bar in the state's color. It looks the same whether or not the window is active.
struct StateBar: View {
    let value:Double
    let tone:RunTone
    @Environment(\.benchPalette) private var palette
    var body:some View {
        let color = tone.color(palette)
        GeometryReader { box in
            ZStack(alignment:.leading) {
                Capsule().fill(color.opacity(0.16))
                Capsule().fill(color).frame(width:max(5,box.size.width*min(0.99,max(0,value))))
            }
        }.frame(height:5).accessibilityElement().accessibilityLabel("Progress")
            .accessibilityValue("\(Int(min(0.99,max(0,value))*100)) percent")
    }
}

extension Forecast {
    // While a run is going it is never shown as complete. Only a confirmed ending is.
    private var percent:String { "\(min(99,Int((fraction*100).rounded())))%" }

    // One line for a supervisor: progress, time left, expected finish, and whether it is confirmed.
    // The owner picks the parts of a healthy line. A warning replaces or follows them regardless.
    // `compact` leaves out since when, for a row that sits under a headline already saying it.
    func line(now:Date,alive:Bool,fields:[RunField] = [.progress,.left,.finish],compact:Bool = false) -> String {
        guard let finish else { return percent + " · estimating finish" }
        let left = finish.timeIntervalSince(now), due = "~" + RunForecasts.clock(finish,now)
        let last = RunForecasts.clock(observed,now)
        if !alive {
            return (left > 0 ? percent + " · about " + Forecast.span(left) + " left · " + due : "should be finished (" + due + ")")
                + (compact ? "" : " · not confirmed since " + last)
        }
        if left <= 0 { return percent + " · past its estimate (" + due + ") · still running" }
        var parts = [String]()
        for field in fields {
            switch field {
            case .progress: parts.append(percent)
            case .left: parts.append(Forecast.span(left) + " left")
            case .finish: parts.append(due)
            case .margin: if let margin, margin >= 60 { parts.append("± " + Forecast.span(margin)) }
            case .updated: parts.append("log " + Forecast.span(now.timeIntervalSince(observed)) + " ago")
            }
        }
        return parts.joined(separator:" · ") + (quiet(now) ? " · no new log since " + last : "")
    }

    // The same conclusion in the space of a table cell.
    func brief(now:Date,alive:Bool) -> String {
        guard let finish else { return percent }
        let left = finish.timeIntervalSince(now)
        if !alive { return (left > 0 ? "~" : "due ") + RunForecasts.clock(finish,now) + " unconfirmed" }
        return percent + " · " + (left > 0 ? Forecast.span(left) + " left" : "past estimate")
    }

    // What the line is based on, for whoever wants to check it.
    func details(now:Date,alive:Bool,alerts:Bool) -> [(String,String)] {
        var rows = [("Progress",percent + " of the planned " + (basis == "reported" ? "work, as reported" : basis))]
        if let finish {
            let spread = margin.flatMap { $0 >= 60 ? " ± " + Forecast.span($0) : nil } ?? ""
            rows.append(("Expected finish",RunForecasts.clock(finish,now) + spread))
            let left = finish.timeIntervalSince(now)
            rows.append(("Time left",left > 0 ? Forecast.span(left) : "past the estimate by " + Forecast.span(-left)))
        } else { rows.append(("Expected finish","needs a second progress reading")) }
        rows.append(("Last progress",RunForecasts.clock(observed,now) + " · " + Forecast.span(now.timeIntervalSince(observed)) + " ago"))
        rows.append(("Confirmed",alive ? "seen running just now" : "no · not seen running, which does not mean it ended"))
        rows.append(("Alerts",!alerts ? "off" : finish == nil ? "once an estimate exists"
            : "10 min before the expected finish, and again if nothing confirms the ending"))
        return rows
    }
}
