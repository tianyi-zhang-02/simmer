import SwiftUI
import WidgetCore

// What is going and what is next, laid out to be drawn: one lane to a machine, time from left to
// right. A run that is going is a bar from its start to its expected finish. A run that waits is
// an outline where the board says it would go: now, where there is room, or after the run it
// waits for. A waiting run the board has no place for is kept apart, and nothing is invented for it.
struct Schedule {
    struct Bar: Identifiable {
        let id: String              // what opens it: a running run's history key, a waiting run's id
        let lane: String
        let name: String
        let start: Date
        let end: Date?              // nil when nothing says when it ends
        var margin: Double?
        var percent: Int?
        var waiting = false
        var tone = RunTone.live
        var fuel = FlameFuel.amber  // what its machine burns, which is the color of a run that is going
        var tip = ""
        var row = 0                 // which of its lane's rows it is on
    }
    var lanes = [(name: String, rows: Int)]()
    var bars = [Bar]()
    var unplaced = [Capacity.Entry]()
    var from = Date(), to = Date()

    @MainActor init(rows: [RunForecasts.Row], queue: [Capacity.Entry], now: Date) {
        var placed = [String: Bar]()    // by run id, so a run that waits behind another finds it
        for row in rows {
            let run = row.run
            let lane = run.remoteHost ?? (run.pid != nil ? "This Mac" : "Reports itself")
            var bar = Bar(id: run.historyKey, lane: lane, name: run.name, start: min(run.startedAt ?? now, now), end: row.forecast?.finish)
            bar.margin = row.forecast?.margin
            bar.percent = row.forecast.map { Int(($0.fraction * 100).rounded()) } ?? run.progress
            bar.tone = row.tone(now)
            bar.fuel = MachineFires.shared.fuel(run)
            bar.tip = run.name + " · " + (row.forecast?.line(now: now, alive: row.alive) ?? "no estimate yet")
            bars.append(bar)
            placed[run.id] = bar
        }
        for entry in queue {
            var start: Date?, lane: String?
            if let slot = entry.fits {
                start = now; lane = slot.host
            } else if let ahead = entry.waitsFor.flatMap({ placed[$0] }), let end = ahead.end {
                start = max(end, now); lane = ahead.lane
            }
            guard let start, let lane else { unplaced.append(entry); continue }
            var bar = Bar(id: entry.run, lane: lane, name: entry.name, start: start, end: entry.plan.seconds.map { start.addingTimeInterval($0) })
            bar.waiting = true
            bar.tip = entry.name + " · " + entry.line
            bars.append(bar)
            placed[entry.run] = bar
        }
        // From a little before now, so what has gone by shows, to the last end that is known.
        let last = max(bars.map { $0.end ?? max($0.start, now).addingTimeInterval(3600) }.max() ?? now, now.addingTimeInterval(7200))
        let ahead = last.timeIntervalSince(now)
        from = now.addingTimeInterval(-ahead * 0.2)
        to = last.addingTimeInterval(ahead * 0.07)
        // Two bars at the same time on one machine take a row each.
        for name in bars.map(\.lane) where !lanes.contains(where: { $0.name == name }) {
            var ends = [Date]()
            for index in bars.indices where bars[index].lane == name {
                let until = bars[index].end ?? to
                let row = ends.firstIndex { $0 <= bars[index].start } ?? ends.count
                if row == ends.count { ends.append(until) } else { ends[row] = until }
                bars[index].row = row
            }
            lanes.append((name, max(1, ends.count)))
        }
    }
}

struct ScheduleView: View {
    let plan: Schedule
    let now: Date
    var selected: String?
    let pick: (Schedule.Bar) -> Void
    @Environment(\.benchPalette) private var palette
    @Environment(\.colorScheme) private var scheme
    private let label = 112.0, axis = 24.0, row = 30.0, bar = 22.0, gap = 6.0

    private var height: Double { axis + plan.lanes.reduce(0) { $0 + Double($1.rows) * row + gap } }
    private func top(_ lane: String) -> Double {
        var y = axis
        for each in plan.lanes {
            if each.name == lane { break }
            y += Double(each.rows) * row + gap
        }
        return y
    }
    private func x(_ date: Date, _ width: Double) -> Double {
        label + (width - label) * date.timeIntervalSince(plan.from) / max(1, plan.to.timeIntervalSince(plan.from))
    }
    // Where a bar is drawn. One whose end is not known runs on a short way and fades.
    private func frame(_ item: Schedule.Bar, _ width: Double) -> CGRect {
        let left = max(label, x(item.start, width))
        let right = item.end.map { x($0, width) } ?? max(x(now, width), left) + (width - label) * 0.14
        return CGRect(x: left, y: top(item.lane) + Double(item.row) * row + (row - bar) / 2, width: max(14, min(width, right) - left), height: bar)
    }
    // The hours along the top, on round times of the clock.
    private func ticks() -> (dates: [Date], whole: Bool) {
        let span = plan.to.timeIntervalSince(plan.from)
        let step = [900.0, 1800, 3600, 7200, 10800, 21600, 43200, 86400].first { span / $0 <= 7 } ?? 86400
        let zone = Double(TimeZone.current.secondsFromGMT(for: now))
        var time = ((plan.from.timeIntervalSinceReferenceDate + zone) / step).rounded(.up) * step - zone
        var list = [Date]()
        while time < plan.to.timeIntervalSinceReferenceDate {
            list.append(Date(timeIntervalSinceReferenceDate: time))
            time += step
        }
        return (list, step >= 3600)
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let width = size.width, here = x(now, width)
        let marks = ticks()
        for date in marks.dates {
            let at = x(date, width)
            var line = Path()
            line.move(to: CGPoint(x: at, y: axis - 3)); line.addLine(to: CGPoint(x: at, y: size.height))
            context.stroke(line, with: .color(.primary.opacity(0.07)), lineWidth: 1)
            guard abs(at - here) > 40 else { continue }
            let text = Text(date, format: marks.whole ? .dateTime.hour() : .dateTime.hour().minute()).font(.caption).foregroundColor(.secondary)
            context.draw(text, at: CGPoint(x: at, y: axis / 2 - 2), anchor: .center)
        }
        for item in plan.bars {
            let box = frame(item, width)
            let shape = Path(roundedRect: box, cornerRadius: 6, style: .continuous)
            // A run that is going has the color of its machine's load. One that is not confirmed, or
            // is past its estimate, keeps the color of that state.
            let color = item.waiting ? Color.secondary : item.tone == .live ? item.fuel.mark(scheme) : item.tone.color(palette)
            if item.waiting {
                context.fill(shape, with: .color(.primary.opacity(0.05)))
                context.stroke(shape, with: .color(.secondary.opacity(0.75)), style: StrokeStyle(lineWidth: 1.1, dash: [4, 3]))
            } else {
                // Pale for the whole of it, solid for what has gone by.
                if item.end == nil {
                    context.fill(shape, with: .linearGradient(Gradient(colors: [color.opacity(0.3), color.opacity(0)]),
                                                              startPoint: CGPoint(x: min(here, box.maxX), y: 0), endPoint: CGPoint(x: box.maxX, y: 0)))
                } else {
                    context.fill(shape, with: .color(color.opacity(0.26)))
                }
                var done = context
                done.clip(to: shape)
                done.fill(Path(CGRect(x: box.minX, y: box.minY, width: max(0, min(here, box.maxX) - box.minX), height: box.height)), with: .color(color))
                // How far either side the finish may fall.
                if let margin = item.margin, let end = item.end, margin > 60 {
                    let far = x(end.addingTimeInterval(margin), width)
                    let tail = Path(roundedRect: CGRect(x: box.maxX - 6, y: box.minY + 5, width: max(0, far - box.maxX) + 6, height: box.height - 10), cornerRadius: 4)
                    context.fill(tail, with: .linearGradient(Gradient(colors: [color.opacity(0.26), color.opacity(0)]),
                                                             startPoint: CGPoint(x: box.maxX, y: 0), endPoint: CGPoint(x: max(far, box.maxX + 1), y: 0)))
                }
            }
            if selected == item.id { context.stroke(shape.strokedPath(StrokeStyle(lineWidth: 1)), with: .color(.primary.opacity(0.85)), lineWidth: 1.4) }
            // The name goes on its bar, light over what has gone by and dark over the rest. A bar
            // too short for it has the name after it, where nothing else begins, or as much as fits.
            let words = item.name + (item.percent.map { "  \($0)%" } ?? "")
            func set(_ string: String, _ color: Color) -> GraphicsContext.ResolvedText {
                context.resolve(Text(string).font(.system(size: 12, weight: .medium)).foregroundColor(color))
            }
            func wide(_ string: String) -> Double { set(string, .primary).measure(in: CGSize(width: 2000, height: 40)).width }
            let ink: Color = item.waiting ? .secondary : .primary
            let inside = box.width - 16
            if wide(words) <= inside {
                let at = CGPoint(x: box.minX + 8, y: box.midY)
                if item.waiting {
                    context.draw(set(words, ink), at: at, anchor: .leading)
                } else {
                    let turn = min(here, box.maxX)
                    var over = context
                    over.clip(to: Path(CGRect(x: box.minX, y: box.minY, width: max(0, turn - box.minX), height: box.height)))
                    // By night the solid part is the pale one, and wants dark letters.
                    over.draw(set(words, scheme == .dark || item.fuel == .white ? Color.black.opacity(0.85) : .white), at: at, anchor: .leading)
                    var rest = context
                    rest.clip(to: Path(CGRect(x: turn, y: box.minY, width: max(0, size.width - turn), height: box.height)))
                    rest.draw(set(words, ink), at: at, anchor: .leading)
                }
            } else {
                // Room after the bar reaches to the next bar on the same row, or to the edge.
                let next = plan.bars.filter { $0.lane == item.lane && $0.row == item.row && $0.start > item.start }
                    .map { frame($0, width).minX }.min() ?? width
                if wide(words) <= next - box.maxX - 16 {
                    context.draw(set(words, ink), at: CGPoint(x: box.maxX + 8, y: box.midY), anchor: .leading)
                } else if inside > 24 {
                    var short = item.name
                    while short.count > 1 && wide(short + "…") > inside { short.removeLast() }
                    let light: Color = scheme == .dark || item.fuel == .white ? Color.black.opacity(0.85) : .white
                    context.draw(set(short + "…", item.waiting || here < box.minX + 12 ? ink : light), at: CGPoint(x: box.minX + 8, y: box.midY), anchor: .leading)
                }
            }
        }
        // Now, over everything.
        var line = Path()
        line.move(to: CGPoint(x: here, y: axis - 5)); line.addLine(to: CGPoint(x: here, y: size.height))
        context.stroke(line, with: .color(.primary.opacity(0.6)), lineWidth: 1.2)
        context.draw(Text("now").font(.caption.weight(.semibold)).foregroundColor(.primary), at: CGPoint(x: here, y: axis / 2 - 2), anchor: .center)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(&context, size) }
                ForEach(plan.lanes, id: \.name) { lane in
                    Text(lane.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        .frame(width: label - 12, height: row, alignment: .leading).offset(y: top(lane.name))
                }
                // Each bar can be pointed at and opened.
                ForEach(plan.bars) { item in
                    let box = frame(item, geo.size.width)
                    Button { pick(item) } label: { Color.clear.contentShape(Rectangle()) }.buttonStyle(.plain)
                        .frame(width: box.width, height: box.height).offset(x: box.minX, y: box.minY)
                        .help(item.tip).accessibilityLabel(item.tip)
                }
            }
        }.frame(height: height)
    }
}

// A share of the way, as a ring.
struct ProgressRing: View {
    let fraction: Double
    let color: Color
    var size = 38.0
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: 5)
            Settled(value: min(1, max(0.015, fraction))) { share in
                Circle().trim(from: 0, to: share).stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }.frame(width: size, height: size)
    }
}
