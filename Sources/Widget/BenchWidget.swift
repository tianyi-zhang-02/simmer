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
    let left: String      // "56m"
    let note: String      // "~2:43 AM"
    let tone: Tone
    var percent: String? = nil   // "62% done"
    var seen: String? = nil      // "seen running 1m ago"
    // The word under the big figure, so "56m" reads as time left and "6%" as progress made.
    var caption: String {
        switch tone {
        case .late: return "over"
        case .idle: return left == "—" ? "" : "done"
        default: return left == "done?" ? "" : "left"
        }
    }
}

private func span(_ seconds: Double) -> String {
    let minutes = Int((max(0, seconds) / 60).rounded())
    if minutes < 1 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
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
                       note: confirmed ? "no estimate yet" : "unconfirmed since " + since, tone: confirmed ? .idle : .unconfirmed)
        }
        // Between readings the ring moves at the estimated pace, for ten minutes at most. A run whose
        // log has gone quiet must not look as if it were still advancing.
        var fraction = start
        var quiet = false
        if confirmed, let seen = run.observed, finish > seen {
            let since = now.timeIntervalSince(seen)
            quiet = since > 600
            fraction += (1 - start) * min(1, max(0, min(since, 600) / finish.timeIntervalSince(seen)))
        }
        let left = finish.timeIntervalSince(now)
        if !confirmed {
            return Row(id: index, name: run.name, fraction: min(0.99, start), left: left > 0 ? "~" + span(left) : "done?",
                       note: "unconfirmed since " + since, tone: .unconfirmed)
        }
        if left <= 0 {
            return Row(id: index, name: run.name, fraction: 0.99, left: span(-left), note: "past ~" + clock(finish, now), tone: .late,
                       percent: "still running", seen: run.observed.map { "last reading " + span(now.timeIntervalSince($0)) + " ago" })
        }
        if quiet {
            return Row(id: index, name: run.name, fraction: min(0.99, fraction), left: "~" + span(left), note: "no reading since " + since, tone: .live,
                       percent: "\(Int(min(0.99, fraction) * 100))% at the last reading", seen: "process still running")
        }
        return Row(id: index, name: run.name, fraction: min(0.99, fraction), left: span(left), note: "~" + clock(finish, now), tone: .live,
                   percent: "\(Int(min(0.99, fraction) * 100))% done",
                   seen: run.observed.map { "last reading " + span(now.timeIntervalSince($0)) + " ago" })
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
        }.frame(height: 4).accessibilityHidden(true)
    }
}

// The same ring the floating card uses for CPU and memory, so both widgets read as one family.
private struct Ring: View {
    let value: Double
    let color: Color
    var width: CGFloat = 8
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.16), lineWidth: width)
            Circle().trim(from: 0, to: min(1, max(0.012, value)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90)).widgetAccentable()
        }.padding(width / 2).accessibilityHidden(true)
    }
}

struct RunsView: View {
    let entry: RunsEntry
    let family: WidgetFamily
    // Outside full color the system tints the widget itself, so state is also carried by a symbol.
    var fullColor = true
    @Environment(\.colorScheme) private var scheme

    // The app's accent, lifted toward white on a dark backdrop where a deep hue would sink.
    private var accent: Color {
        guard let hex = entry.status?.palette.first, let value = UInt32(hex, radix: 16) else { return .blue }
        let lift = scheme == .dark ? 0.42 : 0
        func part(_ shift: UInt32) -> Double { let c = Double((value >> shift) & 255) / 255; return c + (1 - c) * lift }
        return Color(red: part(16), green: part(8), blue: part(0))
    }
    private func color(_ tone: Tone) -> Color {
        guard fullColor else { return .primary }
        switch tone {
        case .live: return accent
        case .unconfirmed: return .orange
        case .late: return .yellow
        case .idle: return .secondary
        }
    }
    private func symbol(_ tone: Tone) -> String? {
        switch tone {
        case .unconfirmed: return "exclamationmark.triangle.fill"
        case .late: return "clock.badge.exclamationmark"
        default: return nil
        }
    }
    // The symbol carries the state's color. The words stay readable: orange holds up as text, yellow does not.
    private func note(_ row: Row) -> some View {
        HStack(spacing: 3) {
            if let name = symbol(row.tone) { Image(systemName: name).imageScale(.small).foregroundStyle(color(row.tone)) }
            Text(row.note).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(row.tone == .unconfirmed ? AnyShapeStyle(color(.unconfirmed)) : AnyShapeStyle(.secondary))
        }.font(.system(size: 11))
    }
    // The focus of the widget: one run as a ring, with the time left where the eye lands first.
    private func dial(_ row: Row, size: CGFloat) -> some View {
        ZStack {
            Ring(value: row.fraction, color: color(row.tone), width: size > 90 ? 9 : 8)
            VStack(spacing: -1) {
                Text(row.left).font(.system(size: size * 0.25, weight: .semibold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.6).lineLimit(1).contentTransition(.numericText()).widgetAccentable()
                Text(row.caption).font(.system(size: 11)).foregroundStyle(.secondary)
            }.padding(.horizontal, size * 0.17)
        }.frame(width: size, height: size)
            .accessibilityElement().accessibilityLabel(row.name + ", " + row.left + " " + row.note)
    }
    private func small(_ row: Row, more: Int) -> some View {
        VStack(spacing: 5) {
            dial(row, size: 88)
            VStack(spacing: 1) {
                Text(row.name + (more > 0 ? "  +\(more)" : "")).font(.system(size: 12, weight: .medium)).lineLimit(1)
                note(row)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func line(_ row: Row) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(row.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if let name = symbol(row.tone) { Image(systemName: name).font(.system(size: 10)).foregroundStyle(color(row.tone)) }
                Text(row.left).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            Bar(value: row.fraction, color: color(row.tone))
        }
    }
    private func headline(_ list: [Row]) -> String {
        let lost = list.filter { $0.tone == .unconfirmed }.count
        if lost > 0 { return lost == list.count ? "Not confirmed" : "\(lost) of \(list.count) not confirmed" }
        return list.count == 1 ? "1 run" : "\(list.count) runs"
    }
    private func medium(_ list: [Row]) -> some View {
        HStack(spacing: 16) {
            dial(list[0], size: 108)
            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(list[0].name).font(.headline).lineLimit(1)
                    note(list[0])
                }
                if list.count > 1 {
                    ForEach(list.dropFirst().prefix(2)) { line($0) }
                } else {
                    // One run has the room to say a little more about itself.
                    VStack(alignment: .leading, spacing: 3) {
                        if let percent = list[0].percent { Label(percent, systemImage: "chart.bar.fill") }
                        if let seen = list[0].seen { Label(seen, systemImage: "dot.radiowaves.left.and.right") }
                    }.font(.system(size: 11)).foregroundStyle(.secondary).labelStyle(.titleAndIcon).padding(.top, 2)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text(headline(list)).foregroundStyle(list.contains { $0.tone == .unconfirmed } ? AnyShapeStyle(color(.unconfirmed)) : AnyShapeStyle(.secondary))
                    if let status = entry.status, let host = status.remote { Text("· " + host).foregroundStyle(.tertiary).lineLimit(1) }
                }.font(.system(size: 11))
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    @ViewBuilder private func empty(_ status: WidgetStatus?) -> some View {
        VStack(spacing: 6) {
            Image(systemName: status == nil ? "flask" : "moon.zzz").font(.system(size: 26, weight: .regular))
                .foregroundStyle(.secondary).widgetAccentable()
            Text(status == nil ? "Waiting for Simmer" : "No runs in progress").font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center)
            if let status, let last = status.last, let at = status.lastAt {
                VStack(spacing: 1) {
                    Text(last).lineLimit(1).minimumScaleFactor(0.8)
                    Text(span(entry.date.timeIntervalSince(at)) + " ago")
                }.font(.system(size: 11)).foregroundStyle(.secondary)
            } else if let status, status.stale(entry.date) {
                Text("Last heard from Simmer at " + clock(status.written, entry.date)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    var body: some View {
        let list = entry.status.map { rows($0, entry.date) } ?? []
        if list.isEmpty {
            empty(entry.status)
        } else if family == .systemSmall {
            small(list[0], more: list.count - 1)
        } else {
            medium(list)
        }
    }
}

#if !BENCH_WIDGET_PREVIEW
private struct RunsWidgetView: View {
    let entry: RunsEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    var body: some View { RunsView(entry: entry, family: family, fullColor: mode == .fullColor) }
}

struct RunsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "bench.runs", provider: RunsProvider()) { entry in
            RunsWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Training runs")
        .description("Time left for the runs Simmer is tracking, and whether that is confirmed.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main struct BenchWidgets: WidgetBundle {
    var body: some Widget { RunsWidget() }
}
#endif
