import SwiftUI
import WidgetCore

// The first block of Overview: what is running, when the next run ends, and whether that is confirmed.
// With nothing running it shrinks to one line and names the last run that ended.
struct RunsPanel: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var remote: Connections
    @ObservedObject private var forecasts = RunForecasts.shared
    @Environment(\.benchPalette) private var palette

    private func open(_ run: Experiment?) {
        model.resourceTab = 0
        model.page = 3
        model.historyRun = run
    }

    var body: some View {
        let now = Date()
        let rows = forecasts.rows(remote, now: now)
        let headline = RunForecasts.headline(rows, now: now)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Image(systemName: "flask").font(.system(size: 15, weight: .medium)).foregroundStyle(palette.accent).frame(width: 23)
                Text(headline.text).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(headline.warning ? Color.orange : Color.primary).lineLimit(1)
                if rows.isEmpty, let last = forecasts.latest(remote, now: now) {
                    Text(last.text + " · " + Forecast.span(now.timeIntervalSince(last.at)) + " ago")
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button(rows.isEmpty ? "Track a run…" : "All experiments") { open(nil) }.buttonStyle(BenchButton(quiet: true))
            }
            ForEach(rows.prefix(3)) { row in
                let tone = row.tone(now)
                Button { open(row.run) } label: {
                    HStack(spacing: 12) {
                        Circle().fill(tone.color(palette)).frame(width: 8, height: 8).frame(width: 23)
                        Text(row.run.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            .frame(width: 210, alignment: .leading).padding(.leading, -2)
                        StateBar(value: row.forecast?.fraction ?? 0, tone: tone).frame(width: 130)
                        Text(row.forecast?.line(now: now, alive: row.alive, fields: model.appearance.runLine, compact: true) ?? "no estimate yet")
                            .monospacedDigit().lineLimit(1)
                            .foregroundStyle(tone == .waiting ? Color.secondary : tone == .unconfirmed ? Color.orange : Color.primary)
                        Spacer(minLength: 6)
                        // A healthy run needs no label. The badge appears when something is off.
                        if tone != .live { TaskBadge(state: remote.status(row.run)) }
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary).font(.caption)
                    }.frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Open " + row.run.name)
            }
            if rows.count > 3 {
                Text("\(rows.count - 3) more in Experiments").font(.callout).foregroundStyle(.secondary).padding(.leading, 33)
            }
        }.padding(.horizontal, 17).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).benchSurface()
    }
}
