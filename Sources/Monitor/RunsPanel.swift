import SwiftUI
import WidgetCore

// The first block of Overview: what is running, when the next run ends, and whether that is confirmed.
// With nothing running it shrinks to one line and names the last run that ended. A run's line opens
// in place into what its estimate rests on, so checking one does not mean leaving the page.
struct RunsPanel: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var remote: Connections
    @ObservedObject private var forecasts = RunForecasts.shared
    @ObservedObject private var fire = PetFire.shared
    @Environment(\.benchPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @State private var opened: String?

    // To the run in Experiments, with its line open there. Nothing is laid over the page.
    private func open(_ run: Experiment?) {
        model.resourceTab = 0
        model.page = 3
        model.focusRun = run?.historyKey
    }

    var body: some View {
        let now = Date()
        let rows = forecasts.rows(remote, now: now)
        var headline = RunForecasts.headline(rows, now: now)
        // The runs that wait for a machine are counted in the sentence, after the ones that are going.
        let waiting = remote.board?.queue.count ?? 0
        if waiting > 0 { headline.text += " · \(waiting) waiting" + (rows.isEmpty ? " for a machine" : "") }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                // The pet heads its own runs, in the mood it is in on the desktop.
                Color.clear.frame(width: 23, height: 20).overlay(alignment: .bottom) {
                    let mood = PetView.mood(rows, forecasts.finale, now: now)
                    PetMark(mood: mood, level: PetView.level(rows, forecasts.finale, now: now), fuel: PetFire.burning(fire.fuel, mood)).offset(y: 3)
                }
                Text(headline.text).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(headline.warning ? Color.orange : Color.primary).lineLimit(1)
                if rows.isEmpty, let last = forecasts.latest(remote, now: now) {
                    Text(last.text + " · " + Forecast.span(now.timeIntervalSince(last.at)) + " ago")
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                // Why the fire has the color it has, where there is room to say it.
                if !rows.isEmpty, let reason = fire.reason {
                    Text(reason).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .help("The pet's fire takes its color from the load of the machine under the nearest run")
                }
                Button(rows.isEmpty ? "Track a run…" : "All experiments") { open(nil) }.buttonStyle(BenchButton(quiet: true))
            }
            // The sentence is the heading. The runs under it are set off by a line.
            if !rows.isEmpty { SheetRule().padding(.top, 3).padding(.bottom, 2) }
            ForEach(rows.prefix(3)) { row in
                RunRow(row: row, now: now, status: remote.status(row.run), fields: model.appearance.runLine, alerts: model.notifications,
                       shown: opened == row.id || (checkDetails && opened == nil && row.id == rows.first?.id),
                       toggle: {
                           withAnimation(systemReduced || checkReducedMotion ? nil : .benchNavigation) { opened = opened == row.id ? nil : row.id }
                       },
                       open: { open(row.run) },
                       curves: { model.curvesRun = row.run },
                       history: row.run.cloud?.id == row.run.id ? nil : { model.historyRun = row.run })
            }
            if rows.count > 3 {
                Text("\(rows.count - 3) more in Experiments").font(.callout).foregroundStyle(.secondary).padding(.leading, 33)
            }
            // The runs that wait for a machine, first in line first, each with where it stands.
            if let queue = remote.board?.queue, !queue.isEmpty {
                SheetRule().padding(.top, 5).padding(.bottom, 2)
                Text("WAITING FOR A MACHINE").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 35).frame(height: 22)
                    .help("Runs an agent registered ahead of time. Bench shows where there is room. Whoever registered a run starts it.")
                ForEach(queue.prefix(4), id: \.run) { entry in
                    Button { open(remote.runs.first { $0.id == entry.run }) } label: {
                        HStack(spacing: 12) {
                            Text("\(entry.position)").font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.secondary).frame(width: 23)
                            Text(entry.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                .frame(width: 210, alignment: .leading).padding(.leading, -2)
                            Text(entry.plan.line).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 6)
                            if entry.fits != nil { Circle().fill(Color.sage).frame(width: 7, height: 7) }
                            Text(entry.brief).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(entry.fits != nil ? Color.primary : Color.secondary).layoutPriority(1)
                        }.padding(.trailing, 33).frame(height: 30).contentShape(Rectangle())
                    }.buttonStyle(RowButton(reach: 5)).help(entry.line)
                }
                if queue.count > 4 {
                    Text("\(queue.count - 4) more in Experiments").font(.callout).foregroundStyle(.secondary).padding(.leading, 33)
                }
            }
        }.padding(.horizontal, 17).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).benchSurface()
    }
}

// One run: its line, and under it, when asked for, where it is between its start and its expected
// finish and what that estimate is based on.
private struct RunRow: View {
    let row: RunForecasts.Row
    let now: Date
    let status: String
    let fields: [RunField]
    let alerts: Bool
    let shown: Bool
    let toggle: () -> Void
    let open: () -> Void
    let curves: () -> Void
    let history: (() -> Void)?
    @State private var hovered = false
    @Environment(\.benchPalette) private var palette

    var body: some View {
        let tone = row.tone(now)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Button(action: toggle) {
                    HStack(spacing: 12) {
                        Circle().fill(tone.color(palette)).frame(width: 8, height: 8).frame(width: 23)
                        Text(row.run.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            .frame(width: 210, alignment: .leading).padding(.leading, -2)
                        // Without an estimate, the progress the run reported is still shown.
                        let reported: Double? = row.run.progress.map { Double($0) / 100 }
                        StateBar(value: row.forecast?.fraction ?? reported ?? 0, tone: tone).frame(width: 130)
                        Text(row.forecast?.line(now: now, alive: row.alive, fields: fields, compact: true)
                             ?? (row.run.progress.map { "\($0)% · " } ?? "") + "no estimate yet")
                            .monospacedDigit().lineLimit(1)
                            .foregroundStyle(tone == .waiting ? Color.secondary : tone == .unconfirmed ? Color.orange : Color.primary)
                        Spacer(minLength: 6)
                        // A healthy run needs no label. The badge appears when something is off.
                        if tone != .live { TaskBadge(state: status) }
                        Image(systemName: "chevron.down").rotationEffect(.degrees(shown ? 180 : 0))
                            .foregroundStyle(hovered || shown ? .secondary : .tertiary).font(.caption)
                    }.frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(RowButton(reach: 5)).help(shown ? "Hide the details" : "Show what this estimate rests on")
                    .accessibilityValue(shown ? "Details shown" : "Details hidden")
                // The way to the run's own page shows up with the pointer, and stays while the row is open.
                Button(action: open) {
                    Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 24, height: 30).contentShape(Rectangle())
                }.buttonStyle(RowButton(reach: 2)).help("Open " + row.run.name).accessibilityLabel("Open " + row.run.name)
                    .opacity(hovered || shown ? 1 : 0)
            }
            if shown {
                VStack(alignment: .leading, spacing: 11) {
                    RunDetails(run: row.run, forecast: row.forecast, alive: row.alive, now: now, alerts: alerts, color: tone.color(palette))
                    // What one most often wants of a run is here, a click away from the line.
                    HStack(spacing: 8) {
                        Button("Training curves", action: curves)
                        if let history { Button(action: history) { Label("Resource history", systemImage: "chart.xyaxis.line") } }
                        Button(action: open) { Label("Show in Experiments", systemImage: "arrow.up.forward") }
                    }.buttonStyle(BenchButton())
                }.padding(.leading, 35).padding(.trailing, 33).padding(.top, 8).padding(.bottom, 12)
                    .transition(.opacity)
            }
        }.onHover { hovered = $0 }
    }
}

// What a run's estimate rests on: where the run is between its start and its expected finish, and
// the facts behind that. Overview and Experiments open a run into the same thing.
struct RunDetails: View {
    let run: Experiment
    let forecast: Forecast?
    let alive: Bool
    let now: Date
    let alerts: Bool
    let color: Color
    var note = true
    var ended = false     // it is over: when it ended and how long it took, and no estimate

    private var facts: [(String, String)] {
        // A run that waits for a machine has a plan and nothing else yet.
        if run.state == "queued" {
            let plan = run.plan ?? RunPlan(registered: run.updated)
            let cards = plan.gpus > 1 ? "\(plan.gpus) GPUs" : "One GPU"
            var list = [("Asks for", plan.vramMiB.map { cards + ", " + Capacity.size($0) + (plan.gpus > 1 ? " on each" : "") } ?? cards + " to itself"),
                        ("Machine", plan.host ?? "Any with room")]
            if let seconds = plan.seconds { list.append(("Planned length", "about " + Forecast.span(seconds))) }
            list.append(("Registered", (plan.owner.map { "by " + $0 + " · " } ?? "") + Forecast.span(now.timeIntervalSince(plan.registered)) + " ago"))
            if plan.priority != 0 { list.append(("Priority", String(plan.priority))) }
            return list
        }
        var list = [("Machine", run.remoteHost ?? (run.pid == nil ? "Reported by the run" : "This Mac"))]
        if let began = run.startedAt {
            list.append(("Started", RunForecasts.clock(began, now) + " · " + Forecast.span(now.timeIntervalSince(began)) + " ago"))
        }
        if ended {
            if let over = run.finishedAt {
                list.append(("Ended", RunForecasts.clock(over, now) + " · " + Forecast.span(now.timeIntervalSince(over)) + " ago"))
                if let began = run.startedAt, over > began { list.append(("Took", Forecast.span(over.timeIntervalSince(began)))) }
            }
            if let progress = run.progress { list.append(("Progress", "\(progress)% when it ended")) }
        } else if let forecast {
            list += forecast.details(now: now, alive: alive, alerts: alerts).filter { $0.0 != "Time left" }
        } else {
            list.append(("Estimate", "none yet: it needs a planned length and two progress readings"))
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let forecast, let began = run.startedAt, let finish = forecast.finish, finish > began {
                RunTimeline(began: began, finish: finish, margin: forecast.margin, now: now, color: color)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .topLeading), count: 3), alignment: .leading, spacing: 9) {
                ForEach(facts, id: \.0) { fact in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fact.0).font(.caption).foregroundStyle(.secondary)
                        Text(fact.1).font(.callout).monospacedDigit().lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if note, let text = run.note, !text.isEmpty {
                Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

// Where a run is in time: from its start to its expected finish, with now marked on the way. The
// pale end is how far either side the finish may fall, from how much the pace has varied.
private struct RunTimeline: View {
    let began: Date
    let finish: Date
    let margin: Double?
    let now: Date
    let color: Color

    var body: some View {
        let spread: Double = margin.map { $0 >= 60 ? $0 : 0 } ?? 0
        let whole: Double = max(1, finish.timeIntervalSince(began) + spread)
        let at: Double = min(1, max(0, now.timeIntervalSince(began) / whole))
        let early: Double = min(1, max(0, (finish.timeIntervalSince(began) - spread) / whole))
        let late: Bool = now > finish
        VStack(spacing: 4) {
            GeometryReader { box in
                let wide = box.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.14)).frame(height: 4)
                    if spread > 0 {
                        // The stretch the finish may fall in.
                        Capsule().fill(color.opacity(0.3)).frame(width: max(4, wide * (1 - early)), height: 4).offset(x: wide * early)
                    }
                    Capsule().fill(color).frame(width: max(4, wide * at), height: 4)
                    Circle().fill(color).frame(width: 10, height: 10).overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                        .offset(x: min(wide - 10, max(0, wide * at - 5)))
                }.frame(height: 10)
            }.frame(height: 10)
            HStack(spacing: 6) {
                Text("started " + RunForecasts.clock(began, now))
                Spacer(minLength: 6)
                Text(late ? "past its estimate" : "now · " + Forecast.span(finish.timeIntervalSince(now)) + " to go")
                Spacer(minLength: 6)
                Text("~" + RunForecasts.clock(finish, now) + (spread > 0 ? " ± " + Forecast.span(spread) : ""))
            }.font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }.accessibilityElement(children: .ignore).accessibilityLabel("Timeline")
            .accessibilityValue("\(Int(at * 100)) percent of the expected time has passed")
    }
}
