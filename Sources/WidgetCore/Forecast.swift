import Foundation

// How far a run is through its stated training budget and when it should finish.
// An estimate never confirms an ending. Only the process or its reporter does.
public struct Forecast: Codable, Equatable {
    public struct Sample: Codable, Equatable {
        public let time: Double       // seconds on any one clock
        public let fraction: Double   // share of the budget completed
        public init(_ time: Double, _ fraction: Double) { self.time = time; self.fraction = fraction }
    }
    public let fraction: Double       // 0...1 at `observed`
    public let observed: Date         // when the newest progress was logged
    public let finish: Date?          // nil until two readings give a pace
    public let margin: Double?        // seconds either side, from how much the pace has varied
    public let basis: String          // "steps", "epochs" or "reported"
    public var cadence: Double?       // typical seconds between readings, to tell a quiet log from a normal wait

    public func remaining(_ now: Date) -> Double? { finish.map { $0.timeIntervalSince(now) } }
    // No new reading for much longer than the log's own rhythm: stalled, evaluating, or out of contact.
    public func quiet(_ now: Date) -> Bool { now.timeIntervalSince(observed) > max(600, 6 * (cadence ?? 0)) }

    public static func span(_ seconds: Double) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours >= 48 { return "\(hours / 24)d \(hours % 24)h" }
        return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m"
    }

    // The same span in the width of a menu bar item.
    public static func short(_ seconds: Double) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours >= 48 { return "\(hours / 24)d \(hours % 24)h" }
        return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m"
    }

    public struct Progress: Equatable {
        public let basis: String
        public let latest: Double      // at the newest point, with or without a time
        public let samples: [Sample]   // points that carry an elapsed time, in log order
    }

    static let stepNames = ["max_steps", "total_steps", "max_train_steps", "num_training_steps", "total_training_steps"]
    static let epochNames = ["num_train_epochs", "num_epochs", "max_epochs", "total_epochs", "n_epochs", "epochs"]

    // Nil when the log states no budget, or states one its own steps contradict.
    // `parameters` come from a linked W&B run when the log itself carries none.
    public static func progress(_ log: TrainingLog, parameters: [String: String]? = nil) -> Progress? {
        let settings = (parameters ?? [:]).merging(log.parameters ?? [:]) { _, own in own }
        func stated(_ names: [String]) -> Double? {
            // W&B flattens nested settings with dots, so the last component is the name.
            for name in names {
                for key in settings.keys.sorted() where key == name || key.hasSuffix("." + name) {
                    if let value = Double(settings[key] ?? ""), value.isFinite, value > 0 { return value }
                }
            }
            return nil
        }
        func epoch(_ point: TrainingPoint) -> Double? { point.epoch ?? point.metrics?["train/epoch"] ?? point.metrics?["epoch"] }
        var options = [(String, [(Double?, Double)])]()
        if let total = log.totalSteps.map(Double.init) ?? stated(stepNames), total > 0 {
            options.append(("steps", log.points.map { ($0.elapsed, Double($0.step) / total) }))
        }
        if let total = log.totalEpochs ?? stated(epochNames), total > 0 {
            options.append(("epochs", log.points.compactMap { point in epoch(point).map { (point.elapsed, $0 / total) } }))
        }
        // Progress past the budget means the budget counts something else.
        guard let (basis, values) = options.first(where: { ($0.1.last?.1 ?? 2) <= 1.05 }), let last = values.last else { return nil }
        return Progress(basis: basis, latest: min(1, last.1),
                        samples: values.compactMap { time, share in time.map { Sample($0, min(1, share)) } })
    }

    // `observed` is the wall-clock time of the last sample. Sample times only need to share a clock.
    public static func estimate(_ samples: [Sample], observed: Date, basis: String) -> Forecast? {
        // Keep the final stretch where time and progress both move forward. A restart resets either.
        var stretch = [Sample]()
        for sample in samples.reversed() where sample.time.isFinite && sample.fraction.isFinite && sample.fraction >= 0 {
            if let later = stretch.last {
                if sample.time > later.time || sample.fraction > later.fraction { break }
                if sample.time == later.time { continue }
            }
            stretch.append(sample)
        }
        stretch.reverse()
        guard let last = stretch.last, let first = stretch.first else { return nil }
        let done = min(1, last.fraction)
        if done >= 1 { return Forecast(fraction: 1, observed: observed, finish: observed, margin: 0, basis: basis) }
        // What each pair of consecutive readings cost in time and gained in progress.
        typealias Move = (time: Double, share: Double, end: Double)
        let moves: [Move] = zip(stretch, stretch.dropFirst()).map { ($1.time - $0.time, $1.fraction - $0.fraction, $1.time) }
        let gaps = moves.map(\.time).sorted()
        let cadence = gaps.isEmpty ? nil : gaps[(gaps.count - 1) / 2]
        guard moves.contains(where: { $0.share > 0 }) else {
            return Forecast(fraction: done, observed: observed, finish: nil, margin: nil, basis: basis, cadence: cadence)
        }
        // Median seconds per unit of progress, weighted by progress. A pause cannot move it.
        func usual(_ list: [Move]) -> Double {
            let sorted = list.filter { $0.share > 0 }.map { ($0.time / $0.share, $0.share) }.sorted { $0.0 < $1.0 }
            let half = sorted.reduce(0) { $0 + $1.1 } / 2
            var sum = 0.0
            for (pace, weight) in sorted {
                sum += weight
                if sum >= half { return pace }
            }
            return sorted[sorted.count - 1].0
        }
        // The latest half of the stretch by time, widened until it holds three moves and some progress.
        // Its average pace follows a slowdown and includes evaluation or checkpoint time that recurs.
        func latest(_ list: [Move]) -> [Move] {
            let length = list.reduce(0) { $0 + $1.time }
            var from = list.count, time = 0.0
            while from > 0 && (time < length / 2 || list.count - from < 3 || !list[from...].contains { $0.share > 0 }) {
                from -= 1
                time += list[from].time
            }
            return Array(list[from...])
        }
        func pace(_ list: [Move]) -> Double { list.reduce(0) { $0 + $1.time } / list.reduce(0) { $0 + $1.share } }
        var window = latest(moves)
        let measured = pace(window), typical = usual(window)
        // One gap that explains most of the time beyond the typical pace, and has no match anywhere
        // in the stretch, is a one-off pause. It is taken off the clock and the window chosen again,
        // so the estimate rests on training time and not on the few readings since the pause.
        let beyond = max(0, window.reduce(0) { $0 + $1.time - typical * $1.share })
        let largest = window.map { $0.time - typical * $0.share }.max() ?? 0
        if largest > 0.6 * beyond, moves.filter({ $0.time - typical * $0.share >= largest / 2 }).count < 2 {
            window = latest(moves.map { move in
                move.time - typical * move.share >= largest ? (typical * move.share, move.share, move.end) : move
            })
        }
        let expected = pace(window)
        let slowest = max(measured, (last.time - first.time) / (last.fraction - first.fraction))
        let fastest = min(usual(window), usual(moves))
        let left = (1 - done) * expected
        return Forecast(fraction: done, observed: observed, finish: observed.addingTimeInterval(left),
                        // A steady log still misses by up to a fifth of the time left on real runs, so never claim less.
                        margin: max((1 - done) * max(slowest - expected, expected - fastest), left / 4), basis: basis, cadence: cadence)
    }

    // Record a reading taken by Bench itself, for sources that carry no times of their own.
    public static func note(_ samples: inout [Sample], time: Double, fraction: Double) {
        if let last = samples.last, last.fraction == fraction || time <= last.time { return }
        samples.append(Sample(time, fraction))
        if samples.count > 240 { samples.removeFirst(samples.count - 240) }
    }

    // `logged` is when the newest reading was written. `observations` are Bench's own readings of the
    // same run on the wall clock, used when the log has no elapsed times.
    public static func from(_ progress: Progress, logged: Date, observations: [Sample] = []) -> Forecast {
        if let timed = estimate(progress.samples, observed: logged, basis: progress.basis), timed.finish != nil { return timed }
        if let last = observations.last,
           let seen = estimate(observations, observed: Date(timeIntervalSince1970: last.time), basis: progress.basis),
           seen.finish != nil { return seen }
        return Forecast(fraction: progress.latest, observed: logged, finish: nil, margin: nil, basis: progress.basis)
    }

    // From a cached training log, whose newest reading was logged `age` seconds before it was saved.
    public static func from(_ entry: TrainingArchive.Entry, parameters: [String: String]? = nil,
                            observations: [Sample] = []) -> Forecast? {
        progress(entry.log, parameters: parameters).map {
            from($0, logged: entry.saved.addingTimeInterval(-(entry.log.age ?? 0)), observations: observations)
        }
    }

    // From an agent's reported percentage. Without Bench's own readings the pace is the average since the start.
    public static func reported(_ run: Experiment, observations: [Sample] = []) -> Forecast? {
        guard let percent = run.progress else { return nil }
        var samples = observations
        if samples.isEmpty { samples = [Sample(run.updated.timeIntervalSince1970, Double(percent) / 100)] }
        if let start = run.startedAt?.timeIntervalSince1970, let first = samples.first, start < first.time, first.fraction > 0 {
            samples.insert(Sample(start, 0), at: 0)
        }
        guard let last = samples.last else { return nil }
        return estimate(samples, observed: Date(timeIntervalSince1970: last.time), basis: "reported")
    }
}

// Which notices are pending for one run. Stored so a restart neither repeats nor forgets them.
public struct ForecastAlerts: Codable, Equatable {
    public enum Kind: String, Codable { case headsUp, overdue, revised }
    public enum Action: Equatable {
        case schedule(Kind, Date)   // replaces a pending notice of that kind
        case deliver(Kind)
        case cancel(Kind)
    }
    public static let lead = 600.0    // heads-up this long before the expected finish
    public static let grace = 180.0   // unconfirmed-finish notice this long after it
    public var headsUp: Date?
    public var headsUpSent = false
    public var overdue: Date?
    public var overdueSent = false
    public init() {}

    // `alive` means the run was just seen running, so a finish time already past is known to be wrong
    // and the unconfirmed-finish notice keeps moving ahead. Without contact the pending notices stand
    // and macOS delivers them on time, whether or not Bench is connected or open.
    public mutating func plan(finish: Date, started: Date? = nil, now: Date, alive: Bool) -> [Action] {
        var actions = [Action]()
        if let due = headsUp, due <= now { headsUpSent = true }
        if let due = overdue, due <= now { overdueSent = true }
        if overdueSent && alive && finish > now {
            // The user was told it should be done. It is not, so correct that once.
            actions.append(.deliver(.revised))
            overdueSent = false
            overdue = nil
            if finish.timeIntervalSince(now) > Self.lead { headsUpSent = false; headsUp = nil }
        }
        if !headsUpSent {
            let due = finish.addingTimeInterval(-Self.lead)
            // A heads-up ten minutes before the end of a short run is noise.
            let brief = started.map { finish.timeIntervalSince($0) < 3 * Self.lead } ?? false
            if brief {
                headsUpSent = true
                if headsUp != nil { actions.append(.cancel(.headsUp)) }
            } else if due > now {
                if headsUp.map({ abs($0.timeIntervalSince(due)) > 30 }) ?? true {
                    headsUp = due
                    actions.append(.schedule(.headsUp, due))
                }
            } else {
                headsUpSent = true
                actions.append(finish.timeIntervalSince(now) > 60 ? .deliver(.headsUp) : .cancel(.headsUp))
                headsUp = now
            }
        }
        if !overdueSent {
            let due = (alive ? max(finish, now) : finish).addingTimeInterval(Self.grace)
            if due > now, overdue.map({ abs($0.timeIntervalSince(due)) > 60 }) ?? true {
                overdue = due
                actions.append(.schedule(.overdue, due))
            }
        }
        return actions
    }
}

public extension Registry {
    // Settings of the W&B run linked to this experiment, for a local log that states no budget.
    func linkedParameters(_ run: Experiment) -> [String: String]? {
        guard let path = TrainingArchive(root: root).wandbPath(run),
              let row = (try? cloudRuns())?.first(where: { $0.path == path }) else { return nil }
        return storedCloudLog(row)?.parameters
    }

    // Estimate for a running experiment from what is already cached on this Mac.
    func forecast(_ run: Experiment) -> Forecast? {
        guard run.state == "running" else { return nil }
        if let entry = TrainingArchive(root: root).cached(run),
           let forecast = Forecast.from(entry) ?? linkedParameters(run).flatMap({ Forecast.from(entry, parameters: $0) }) {
            return forecast
        }
        return Forecast.reported(run)
    }
}
