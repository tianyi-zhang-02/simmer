import WidgetKit
import SwiftUI

// The desktop widget: time left for the runs Bench is tracking. It reads the status file the app
// writes and ticks once a minute on its own, so it stays current while the app is busy or closed.
// It never confirms an ending. A status older than ten minutes is shown as unconfirmed.
struct RunsEntry: TimelineEntry {
    let date: Date
    let status: WidgetStatus?
}

struct RunsProvider: TimelineProvider {
    func placeholder(in context: Context) -> RunsEntry { RunsEntry(date: Date(), status: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (RunsEntry) -> Void) {
        completion(RunsEntry(date: Date(), status: context.isPreview ? .sample : WidgetStatus.read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<RunsEntry>) -> Void) {
        let status = WidgetStatus.read(), now = Date()
        let entries = (0..<30).map { RunsEntry(date: now.addingTimeInterval(Double($0) * 60), status: status) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(1800))))
    }
}

extension WidgetStatus {
    static var sample: WidgetStatus {
        let now = Date()
        return WidgetStatus(written: now, runs: [
            Run(name: "Policy tuning", host: "gpu-box", fraction: 0.62, finish: now.addingTimeInterval(3360), observed: now, alive: true),
            Run(name: "Reward model", host: "gpu-box", fraction: 0.24, finish: now.addingTimeInterval(14100), observed: now, alive: true),
        ], remote: "gpu-box", remoteLive: true)
    }
}

private enum Tone { case live, unconfirmed, late, idle }

private struct Row: Identifiable {
    let id: Int
    let name: String
    let fraction: Double
    let left: String      // "56 min"
    let note: String      // "left · ~2:43 AM"
    let tone: Tone
}

private func span(_ seconds: Double) -> String {
    let minutes = Int((max(0, seconds) / 60).rounded())
    if minutes < 1 { return "<1 min" }
    if minutes < 60 { return "\(minutes) min" }
    let hours = minutes / 60
    if hours >= 48 { return "\(hours / 24)d \(hours % 24)h" }
    return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m"
}

private func clock(_ date: Date, _ now: Date) -> String {
    Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened)
        : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
}

private func rows(_ status: WidgetStatus, _ now: Date) -> [Row] {
    let stale = status.stale(now)
    return status.runs.enumerated().map { index, run in
        let confirmed = run.alive && !stale
        let since = clock(stale ? status.written : run.observed ?? status.written, now)
        guard let finish = run.finish, let start = run.fraction else {
            return Row(id: index, name: run.name, fraction: run.fraction ?? 0, left: run.fraction.map { "\(Int($0 * 100))%" } ?? "—",
                       note: confirmed ? "no estimate yet" : "not confirmed since " + since, tone: confirmed ? .idle : .unconfirmed)
        }
        // Between readings the bar moves at the estimated pace. It stops short of full.
        var fraction = start
        if confirmed, let seen = run.observed, finish > seen {
            fraction += (1 - start) * min(1, max(0, now.timeIntervalSince(seen) / finish.timeIntervalSince(seen)))
        }
        let left = finish.timeIntervalSince(now)
        if !confirmed {
            return Row(id: index, name: run.name, fraction: min(0.99, start), left: left > 0 ? "~" + span(left) : "done?",
                       note: "not confirmed since " + since, tone: .unconfirmed)
        }
        if left <= 0 {
            return Row(id: index, name: run.name, fraction: 0.99, left: "late", note: "past ~" + clock(finish, now) + " · still running", tone: .late)
        }
        return Row(id: index, name: run.name, fraction: min(0.99, fraction), left: span(left), note: "left · ~" + clock(finish, now), tone: .live)
    }
}

private struct Bar: View {
    let value: Double
    let color: Color
    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.18))
                Capsule().fill(color).frame(width: max(4, box.size.width * min(1, max(0, value))))
            }
        }.frame(height: 5).accessibilityHidden(true)
    }
}

struct RunsView: View {
    let entry: RunsEntry
    @Environment(\.widgetFamily) private var family

    private var accent: Color {
        guard let hex = entry.status?.palette.first, let value = UInt32(hex, radix: 16) else { return .blue }
        return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
    private func color(_ tone: Tone) -> Color {
        switch tone {
        case .live: return accent
        case .unconfirmed: return .orange
        case .late: return .yellow
        case .idle: return .secondary
        }
    }
    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: "flask").font(.caption.weight(.semibold)).foregroundStyle(accent)
            Text("Bench").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let status = entry.status, let host = status.remote {
                let live = status.remoteLive && !status.stale(entry.date)
                Circle().fill(live ? Color.green : Color.orange).frame(width: 6, height: 6)
                Text(host).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
    @ViewBuilder private func empty(_ status: WidgetStatus?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text(status == nil ? "Open Bench to start" : "No runs in progress").font(.headline)
            if let status, let last = status.last, let at = status.lastAt {
                Text(last + " · " + span(entry.date.timeIntervalSince(at)) + " ago").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            } else if let status, status.stale(entry.date) {
                Text("Bench last wrote at " + clock(status.written, entry.date)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
    private func small(_ row: Row, more: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.name).font(.caption.weight(.medium)).lineLimit(1)
            Text(row.left).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(row.tone == .unconfirmed ? Color.orange : Color.primary).minimumScaleFactor(0.6).lineLimit(1)
            Text(row.note).font(.caption2).foregroundStyle(row.tone == .live ? Color.secondary : color(row.tone)).lineLimit(2)
            Spacer(minLength: 2)
            Bar(value: row.fraction, color: color(row.tone))
            if more > 0 { Text("+\(more) more").font(.caption2).foregroundStyle(.secondary) }
        }
    }
    private func line(_ row: Row) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color(row.tone)).frame(width: 7, height: 7)
                Text(row.name).font(.callout.weight(.medium)).lineLimit(1)
                Spacer(minLength: 4)
                Text(row.left).font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(row.tone == .unconfirmed ? Color.orange : Color.primary)
                Text(row.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Bar(value: row.fraction, color: color(row.tone))
        }
    }
    var body: some View {
        let list = entry.status.map { rows($0, entry.date) } ?? []
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 9) {
            header
            if list.isEmpty {
                empty(entry.status)
            } else if family == .systemSmall {
                small(list[0], more: list.count - 1)
            } else {
                ForEach(list.prefix(3)) { line($0) }
                Spacer(minLength: 0)
            }
        }
    }
}

struct RunsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "bench.runs", provider: RunsProvider()) { entry in
            RunsView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Training runs")
        .description("Time left for the runs Bench is tracking, and whether that is confirmed.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main struct BenchWidgets: WidgetBundle {
    var body: some Widget { RunsWidget() }
}
