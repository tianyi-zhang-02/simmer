import SwiftUI
import WidgetCore

// The first block of Overview, drawn and not written: how many runs are going, how long until the
// next one ends, how many wait, and under that a schedule with a lane for each machine. A bar opens
// in place into what its estimate rests on, so checking one does not mean leaving the page.
struct RunsPanel: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var remote: Connections
    @ObservedObject private var forecasts = RunForecasts.shared
    @ObservedObject private var fire = PetFire.shared
    @ObservedObject private var fires = MachineFires.shared
    @Environment(\.benchPalette) private var palette
    @Environment(\.colorScheme) private var scheme
    // A run that is going has the color of its machine's load. Any other state keeps its own color.
    private func color(_ row: RunForecasts.Row, _ now: Date) -> Color {
        let tone = row.tone(now)
        return tone == .live ? fires.fuel(row.run).mark(scheme) : tone.color(palette)
    }
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @State private var opened: String?

    // To the run in Experiments, with its line open there. Nothing is laid over the page.
    private func open(_ run: Experiment?) {
        model.resourceTab = 0
        model.page = 3
        model.focusRun = run?.historyKey
    }

    // One figure, large, with what it counts under it and something to see beside it.
    private func figure<Mark: View>(_ value: String, _ caption: String, color: Color = .primary, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 11) {
            mark()
            VStack(alignment: .leading, spacing: 0) {
                // These change about once a minute at most, so their digits may roll.
                Text(value).font(.system(size: 28, weight: .semibold)).monospacedDigit().foregroundStyle(color).lineLimit(1)
                    .rolling(value)
                Text(caption).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }.fixedSize()
    }
    // The next finish: a ring for how far that run has got, the time left, and the hour it ends.
    @ViewBuilder private func next(_ rows: [RunForecasts.Row], _ now: Date) -> some View {
        if let row = rows.first(where: { $0.forecast?.finish != nil }), let forecast = row.forecast, let finish = forecast.finish {
            let left = finish.timeIntervalSince(now)
            figure(left > 0 ? Forecast.span(left) : "late",
                   !row.alive ? "not confirmed · was due " + RunForecasts.clock(finish, now)
                        : left > 0 ? "to the next finish · " + RunForecasts.clock(finish, now) : "past its estimate of " + RunForecasts.clock(finish, now),
                   color: row.alive ? .primary : .orange) {
                ProgressRing(fraction: forecast.fraction, color: color(row, now))
            }.help(row.run.name)
        } else if let row = rows.first {
            figure(row.run.progress.map { "\($0)%" } ?? "—", "no estimate yet") {
                ProgressRing(fraction: Double(row.run.progress ?? 0) / 100, color: Color.secondary)
            }.help(row.run.name)
        }
    }

    var body: some View {
        let now = Date()
        let rows = forecasts.rows(remote, now: now)
        let queue = remote.board?.queue ?? []
        let plan = Schedule(rows: rows, queue: queue, now: now)
        let mood = PetView.mood(rows, forecasts.finale, now: now)
        let shown = opened ?? (checkDetails ? rows.first?.id : nil)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 30) {
                // The pet heads its own runs, in the mood it is in on the desktop.
                HStack(spacing: 12) {
                    PetMark(mood: mood, level: PetView.level(rows, forecasts.finale, now: now), height: 44, fuel: PetFire.burning(fire.fuel, mood))
                        .frame(width: 40, height: 44)
                    if rows.isEmpty && queue.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Nothing running").font(.system(size: 22, weight: .semibold))
                            if let last = forecasts.latest(remote, now: now) {
                                Text(last.text + " · " + Forecast.span(now.timeIntervalSince(last.at)) + " ago")
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            } else {
                                Text("Track a process, or let an agent report its run.").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        figure("\(rows.count)", rows.count == 1 ? "run going" : "runs going") { EmptyView() }
                    }
                }
                next(rows, now)
                if !queue.isEmpty {
                    let fits = queue.filter { $0.fits != nil }.count
                    figure("\(queue.count)", "waiting" + (fits > 0 ? " · \(fits) fit\(fits == 1 ? "s" : "") now" : "")) {
                        // A waiting run is drawn as an outline everywhere.
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Color.secondary.opacity(0.8), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3])).frame(width: 30, height: 20)
                    }.help("Runs an agent registered ahead of time. Simmer shows where there is room. Whoever registered a run starts it.")
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    Button(rows.isEmpty && queue.isEmpty ? "Track a run…" : "All experiments") { open(nil) }.buttonStyle(BenchButton(quiet: true))
                    // Why the fire has the color it has, where there is room to say it.
                    if !rows.isEmpty, let reason = fire.reason {
                        Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .help("The pet's fire takes its color from the load of the machine under the nearest run")
                    }
                }
            }.frame(minHeight: 50)
            if !plan.bars.isEmpty {
                SheetRule().padding(.top, 12).padding(.bottom, 8)
                ScheduleView(plan: plan, now: now, selected: shown) { bar in
                    withAnimation(systemReduced || checkReducedMotion ? nil : .benchNavigation) { opened = shown == bar.id ? nil : bar.id }
                }.enter(model.presentation, after: 0.05, wipe: true)
            }
            // A waiting run with nowhere to go yet has no place on the schedule. It is named under it.
            if !plan.unplaced.isEmpty {
                HStack(spacing: 8) {
                    ForEach(plan.unplaced.prefix(4), id: \.run) { entry in
                        Button { opened = shown == entry.run ? nil : entry.run } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "hourglass").font(.caption)
                                Text(entry.name).fontWeight(.medium).lineLimit(1)
                                Text(entry.brief).foregroundStyle(.secondary).lineLimit(1)
                            }.font(.callout).padding(.horizontal, 10).frame(height: 26)
                                .background(Color.primary.opacity(0.055), in: Capsule())
                        }.buttonStyle(.plain).help(entry.line)
                    }
                }.padding(.top, 8)
            }
            if let shown { detail(shown, rows, queue, now) }
        }.padding(.horizontal, 17).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading).benchSurface()
    }

    // What was opened: a run that is going, with what its estimate rests on, or one that waits, with where it stands.
    @ViewBuilder private func detail(_ key: String, _ rows: [RunForecasts.Row], _ queue: [Capacity.Entry], _ now: Date) -> some View {
        if let row = rows.first(where: { $0.id == key }) {
            let tone = row.tone(now), status = remote.status(row.run)
            VStack(alignment: .leading, spacing: 11) {
                SheetRule()
                HStack(spacing: 8) {
                    Circle().fill(color(row, now)).frame(width: 8, height: 8)
                    Text(row.run.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    if tone != .live { TaskBadge(state: status) }
                }
                RunDetails(run: row.run, forecast: row.forecast, alive: row.alive, now: now, alerts: model.notifications, color: color(row, now))
                // What one most often wants of a run is here, a click away from its bar.
                HStack(spacing: 8) {
                    Button("Training curves") { model.curvesRun = row.run }
                    if row.run.cloud?.id != row.run.id {
                        Button { model.historyRun = row.run } label: { Label("Resource history", systemImage: "chart.xyaxis.line") }
                    }
                    Button { open(row.run) } label: { Label("Show in Experiments", systemImage: "arrow.up.forward") }
                }.buttonStyle(BenchButton())
            }.padding(.top, 12).transition(.opacity)
        } else if let entry = queue.first(where: { $0.run == key }), let run = remote.runs.first(where: { $0.id == key }) {
            VStack(alignment: .leading, spacing: 11) {
                SheetRule()
                HStack(spacing: 8) {
                    Text(entry.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    TaskBadge(state: "queued")
                    Text(entry.position == 1 ? "First in line" : "Number \(entry.position) in line").font(.callout).foregroundStyle(.secondary)
                }
                Text(entry.line).font(.callout).foregroundStyle(entry.fits != nil ? Color.primary : Color.secondary)
                RunDetails(run: run, forecast: nil, alive: true, now: now, alerts: model.notifications, color: Color.secondary)
                Button { open(run) } label: { Label("Show in Experiments", systemImage: "arrow.up.forward") }.buttonStyle(BenchButton())
            }.padding(.top, 12).transition(.opacity)
        }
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
