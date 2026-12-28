import Foundation

// What a run that has not started yet asks for. An agent registers it ahead of time and may change
// it until the run starts. A plan launches nothing: whoever registered it starts the run.
public struct RunPlan: Codable, Equatable {
    public var host: String?      // the SSH alias it is meant for. nil: whichever machine has room
    public var gpus = 1           // how many GPUs it needs
    public var vramMiB: Int?      // GPU memory it needs on each. nil: a GPU to itself
    public var seconds: Double?   // how long it is expected to run
    public var priority = 0       // higher goes first
    public var owner: String?     // who registered it, such as the name of an agent
    public var registered: Date   // when it joined the queue
    public init(registered: Date) { self.registered = registered }

    // What it asks for, in a few words: "20 GB on gpu-box · about 3h".
    public var line: String {
        var need = gpus > 1 ? "\(gpus) GPUs" : vramMiB == nil ? "a whole GPU" : ""
        if let vramMiB { need += (need.isEmpty ? "" : " with ") + Capacity.size(vramMiB) + (gpus > 1 ? " each" : "") }
        var parts = [need + " on " + (host ?? "any machine")]
        if let seconds { parts.append("about " + Forecast.span(seconds)) }
        return parts.joined(separator: " · ")
    }
}

// Where there is room. One board for every machine that was read: what each GPU has free, what
// holds the rest, and for each run that is waiting, where it would go now or what it waits for.
// An agent reads this before it starts a run. It is a reading, not a reservation, and an expected
// finish in it is an estimate: read the board again before starting anything.
public struct Capacity: Codable {
    // One machine as it was last read, or why it could not be.
    public struct Reading {
        public let host: String
        public let snapshot: RemoteSnapshot?
        public let error: String?
        public init(host: String, snapshot: RemoteSnapshot?, error: String? = nil) {
            self.host = host; self.snapshot = snapshot; self.error = error
        }
    }
    public struct GPU: Codable, Equatable {
        public let index: Int
        public let name: String
        public let totalMiB: Int?
        public let usedMiB: Int?
        public let freeMiB: Int?
        public let utilization: Int?
        public let idle: Bool         // next to nothing is on it
    }
    // A process that holds GPU memory, and the run it belongs to when Bench tracks it.
    public struct Occupant: Codable, Equatable {
        public let pid: Int
        public let name: String
        public let gpuMiB: Int
        public var run: String?
        public var runName: String?
        public var finish: Date?      // that run's expected finish. An estimate, not an ending
        public var margin: Double?
        public var assumed: Bool?     // the run is taken to be what this memory is for. It was not measured
    }
    public struct Machine: Codable, Equatable {
        public let host: String
        public let sampled: Date?
        public let error: String?
        public let gpus: [GPU]
        public let occupants: [Occupant]
        public let ramFree: Int64?
        public let diskFree: Int64?
    }
    public struct Slot: Codable, Equatable {
        public let host: String
        public let gpus: [Int]
    }
    public struct Entry: Codable, Equatable {
        public let run: String
        public let name: String
        public let position: Int      // 1 is first in line
        public let plan: RunPlan
        public let fits: Slot?        // where it would go if it started now, after those ahead of it
        public let waitsFor: String?  // the run whose expected finish would make room
        public let waitsForName: String?
        public let expected: Date?    // that run's expected finish
        public let margin: Double?
        public let line: String       // the same in a sentence
        public let brief: String      // and in a few words, for a row
    }
    public let generated: Date
    public let machines: [Machine]
    public let queue: [Entry]

    // A process counts as holding a GPU from this much memory. Below it is the desktop and the like.
    static let floor = 256
    // A run that was started from a plan holds what it planned for this long, while its process
    // has not shown up on the GPU yet. Loading a model takes a while.
    static let grace = 600.0

    public static func size(_ mib: Int) -> String {
        mib >= 1024 ? String(format: mib % 1024 == 0 ? "%.0f GB" : "%.1f GB", Double(mib) / 1024) : "\(mib) MB"
    }

    // The runs that are waiting, first in line first: by priority, then by who registered earlier.
    public static func order(_ runs: [Experiment]) -> [Experiment] {
        runs.filter { $0.state == "queued" }.sorted { a, b in
            let p = a.plan?.priority ?? 0, q = b.plan?.priority ?? 0
            if p != q { return p > q }
            let s = a.plan?.registered ?? a.updated, t = b.plan?.registered ?? b.updated
            return s != t ? s < t : a.id < b.id
        }
    }

    public static func board(_ readings: [Reading], runs: [Experiment], forecasts: [String: Forecast] = [:], now: Date = Date()) -> Capacity {
        var machines = [Machine]()
        // What each GPU can still take, changed as the runs ahead in line are placed.
        var free = [String: [Int]](), idle = [String: [Bool]](), total = [String: [Int]]()
        for reading in readings {
            guard let snapshot = reading.snapshot else {
                machines.append(Machine(host: reading.host, sampled: nil, error: reading.error ?? "Not read", gpus: [], occupants: [],
                                        ramFree: nil, diskFree: nil))
                continue
            }
            let gpus = snapshot.gpus.enumerated().map { index, gpu -> GPU in
                let left = gpu.total.flatMap { all in gpu.used.map { max(0, all - $0) } }
                let quiet = gpu.total.map { all in (gpu.used ?? all) * 10 <= all } == true && (gpu.utilization ?? 0) <= 10
                return GPU(index: index, name: gpu.name, totalMiB: gpu.total, usedMiB: gpu.used, freeMiB: left,
                           utilization: gpu.utilization, idle: quiet)
            }
            let live = runs.filter { ($0.state == "running" || $0.state == "paused") && $0.remoteHost == reading.host }
            let jobs = snapshot.jobs + (snapshot.windows?.jobs ?? [])
            var occupants = [Occupant]()
            var linux: Int?     // where the Linux inside a Windows PC is listed
            for job in jobs {
                let run = live.first { $0.remotePID == job.pid && $0.remoteIdentity == job.identity }
                guard let held = job.gpuMiB, held > 0 else { continue }
                // Windows also counts memory for the desktop's own processes, and those figures do
                // not add up to what the card has in use. Of its processes, only one that is working
                // the GPU, or is the Linux machine, is listed.
                let whole = job.windows && ["vmwp", "vmmem"].contains { job.name.lowercased().hasPrefix($0) }
                let working = !job.windows || whole || (job.gpuPercent ?? 0) >= 1
                guard run != nil || (held >= floor && working) else { continue }
                if whole && run == nil { linux = occupants.count }
                let forecast = run.flatMap { forecasts[$0.id] }
                occupants.append(Occupant(pid: job.pid, name: job.name, gpuMiB: held, run: run?.id, runName: run?.name,
                                          finish: forecast?.finish, margin: forecast?.margin))
            }
            // Linux inside Windows does not say how much GPU memory each of its processes holds. It
            // is counted on the Windows side, under the process that is the whole Linux machine. The
            // tracked runs in there are what that memory is for, and it comes back when the last ends.
            let inside = live.filter { run in
                !occupants.contains { $0.run == run.id } && snapshot.jobs.contains { $0.pid == run.remotePID && $0.identity == run.remoteIdentity }
            }
            if let linux, let last = inside.max(by: { (forecasts[$0.id]?.finish ?? .distantFuture) < (forecasts[$1.id]?.finish ?? .distantFuture) }) {
                occupants[linux].run = last.id
                occupants[linux].runName = inside.count == 1 ? last.name : "\(last.name) and \(inside.count - 1) more"
                occupants[linux].finish = forecasts[last.id]?.finish
                occupants[linux].margin = forecasts[last.id]?.margin
                occupants[linux].assumed = true
            }
            occupants.sort { $0.gpuMiB != $1.gpuMiB ? $0.gpuMiB > $1.gpuMiB : $0.pid < $1.pid }
            machines.append(Machine(host: reading.host, sampled: Date(timeIntervalSince1970: snapshot.timestamp), error: nil, gpus: gpus,
                                    occupants: Array(occupants.prefix(16)), ramFree: snapshot.ram - snapshot.ramUsed, diskFree: snapshot.diskFree))
            free[reading.host] = gpus.map { $0.freeMiB ?? 0 }
            idle[reading.host] = gpus.map(\.idle)
            total[reading.host] = gpus.map { $0.totalMiB ?? 0 }
            // A run that has just started from a plan, and whose process is not on the GPU yet,
            // still holds what it planned for.
            for run in runs where run.state == "running" {
                guard let plan = run.plan, (run.remoteHost ?? plan.host) == reading.host,
                      !occupants.contains(where: { $0.run == run.id }),
                      let began = run.startedAt, now.timeIntervalSince(began) < grace,
                      let taken = place(plan, free[reading.host] ?? [], idle[reading.host] ?? []) else { continue }
                hold(plan, taken, &free[reading.host]!, &idle[reading.host]!)
            }
        }

        var entries = [Entry]()
        // The room each waiting run was shown, so a run behind it can be told what it is behind.
        var shown = [String: [(run: Experiment, plan: RunPlan, gpus: [Int])]]()
        for (offset, run) in order(runs).enumerated() {
            let plan = run.plan ?? RunPlan(registered: run.updated)
            let wanted = machines.filter { plan.host == nil || plan.host == $0.host }
            let readable = wanted.filter { $0.error == nil }
            func entry(_ line: String, _ brief: String, fits: Slot? = nil, waits: Occupant? = nil, behind: Experiment? = nil) -> Entry {
                Entry(run: run.id, name: run.name, position: offset + 1, plan: plan, fits: fits, waitsFor: waits?.run ?? behind?.id,
                      waitsForName: waits?.runName ?? behind?.name, expected: waits?.finish, margin: waits?.margin, line: line, brief: brief)
            }
            // Where it goes now: the tightest room that takes it, so the larger rooms stay open.
            var best: (host: String, gpus: [Int], waste: Int)?
            for machine in readable {
                guard let taken = place(plan, free[machine.host] ?? [], idle[machine.host] ?? []) else { continue }
                let waste = taken.reduce(0) { $0 + (free[machine.host]?[$1] ?? 0) } - (plan.vramMiB ?? 0) * plan.gpus
                if best == nil || waste < best!.waste { best = (machine.host, taken, waste) }
            }
            if let best {
                let room = best.gpus.map { size(free[best.host]?[$0] ?? 0) + " free" }.joined(separator: ", ")
                hold(plan, best.gpus, &free[best.host]!, &idle[best.host]!)
                shown[best.host, default: []].append((run, plan, best.gpus))
                let which = best.gpus.count == 1 ? "GPU \(best.gpus[0])" : "GPUs " + best.gpus.map(String.init).joined(separator: ", ")
                entries.append(entry("Fits now on \(best.host), \(which) (\(room)).", "Fits now on \(best.host)", fits: Slot(host: best.host, gpus: best.gpus)))
                continue
            }
            guard !wanted.isEmpty else {
                entries.append(entry(plan.host.map { "\($0) was not read." } ?? "No machine was read.", (plan.host ?? "No machine") + " not read"))
                continue
            }
            guard !readable.isEmpty else {
                entries.append(entry(wanted.map { "\($0.host) could not be read: \($0.error ?? "no answer")." }.joined(separator: " "),
                                     names(wanted) + " not read"))
                continue
            }
            // More than any GPU there has: waiting will not help.
            let largest = readable.flatMap { total[$0.host] ?? [] }.max() ?? 0
            let most = readable.map { (total[$0.host] ?? []).count }.max() ?? 0
            if let need = plan.vramMiB, need > largest {
                entries.append(entry("Asks for \(size(need)). The largest GPU on \(names(readable)) has \(size(largest)).", "More than any GPU has"))
                continue
            }
            if plan.gpus > most {
                entries.append(entry("Asks for \(plan.gpus) GPUs. \(names(readable)) has \(most) at most.", "More GPUs than there are"))
                continue
            }
            // What it waits for: the tracked runs there, in the order they are expected to end,
            // each giving back what it holds, until there is room.
            var first: (Occupant, String, Bool)?
            var ahead: (Experiment, String)?
            for machine in readable {
                var left = free[machine.host] ?? []
                let all = total[machine.host] ?? []
                let ending = machine.occupants.filter { $0.run != nil && $0.finish != nil }.sorted { $0.finish! < $1.finish! }
                for occupant in ending {
                    // With several GPUs the reading does not say which one a process is on. The
                    // one with the most room is assumed, and the sentence says so.
                    let unsure = left.count > 1
                    guard let target = left.indices.max(by: { left[$0] < left[$1] }) else { break }
                    left[target] = min(all[target], left[target] + occupant.gpuMiB)
                    // A run that wants a GPU to itself has room once nine tenths of one are free.
                    let quiet = left.indices.map { left[$0] * 10 >= all[$0] * 9 }
                    if place(plan, left, quiet) != nil {
                        if first == nil || occupant.finish! < first!.0.finish! { first = (occupant, machine.host, unsure) }
                        break
                    }
                }
                // Still no room after everything with an expected end: the room may be the one
                // a run ahead in line was shown. That run has not started, so there is no time to give.
                guard place(plan, left, left.indices.map { left[$0] * 10 >= all[$0] * 9 }) == nil, ahead == nil else { continue }
                for other in shown[machine.host] ?? [] {
                    for index in other.gpus { left[index] = min(all[index], left[index] + (other.plan.vramMiB ?? all[index])) }
                    if place(plan, left, left.indices.map { left[$0] * 10 >= all[$0] * 9 }) != nil { ahead = (other.run, machine.host); break }
                }
            }
            if let (occupant, host, unsure) = first, let finish = occupant.finish {
                let span = finish > now ? "expected to end in about " + Forecast.span(finish.timeIntervalSince(now)) : "past its expected end"
                let margin = occupant.margin.map { " (±" + Forecast.span($0) + ")" } ?? ""
                let doubt = unsure ? " Which GPU that frees is not known." : ""
                let short = finish > now ? "about " + Forecast.span(finish.timeIntervalSince(now)) : "past its estimate"
                entries.append(entry("Waits for \(occupant.runName ?? occupant.name) on \(host), \(span)\(margin).\(doubt)",
                                     "After \(occupant.runName ?? occupant.name), \(short)", waits: occupant))
            } else if let (other, host) = ahead {
                entries.append(entry("Waits behind \(other.name) on \(host), which is ahead in line and has not started.",
                                     "Behind \(other.name) in line", behind: other))
            } else {
                let untracked = readable.flatMap(\.occupants).filter { $0.run == nil }.count
                let why = untracked > 0 ? " \(untracked) process\(untracked == 1 ? "" : "es") Simmer does not track hold\(untracked == 1 ? "s" : "") GPU memory there."
                    : " Nothing there has an expected finish."
                entries.append(entry("No room on \(names(readable)) now." + why, "No room on \(names(readable))"))
            }
        }
        return Capacity(generated: now, machines: machines, queue: entries)
    }

    private static func names(_ machines: [Machine]) -> String {
        let hosts = machines.map(\.host)
        return hosts.count <= 2 ? hosts.joined(separator: " or ") : "the \(hosts.count) machines read"
    }
    // The GPUs a plan would take on one machine: the tightest that fit, lowest number first.
    static func place(_ plan: RunPlan, _ free: [Int], _ idle: [Bool]) -> [Int]? {
        let able = free.indices.filter { index in
            plan.vramMiB.map { free[index] >= $0 } ?? (idle.indices.contains(index) && idle[index])
        }.sorted { free[$0] != free[$1] ? free[$0] < free[$1] : $0 < $1 }
        return able.count >= plan.gpus ? Array(able.prefix(plan.gpus)).sorted() : nil
    }
    private static func hold(_ plan: RunPlan, _ taken: [Int], _ free: inout [Int], _ idle: inout [Bool]) {
        for index in taken {
            free[index] = plan.vramMiB.map { max(0, free[index] - $0) } ?? 0
            idle[index] = false
        }
    }
}
