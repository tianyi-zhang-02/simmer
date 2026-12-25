import Foundation

// What the desktop pet's fire burns, chosen from how the machine under the nearest run is working.
// The colors are those of real flames. A fire goes from red through amber to blue and white as it
// burns hotter, and that ladder is the GPU's load. Green and violet are what a flame turns when
// something else is in it: here the processor doing the work, and memory running out.
public enum FlameFuel: String, CaseIterable, Sendable {
    case red        // a run is on and the GPU is hardly used
    case amber      // an ordinary fire: the GPU is partly used, or nothing was read
    case blue       // the GPU is busy
    case white      // flat out: the GPU is full and so is its memory
    case green      // the processor is working while the GPU waits for it
    case violet     // memory is nearly full

    // Why the fire has this color, in the reading the choice rests on. An ordinary fire needs no reason.
    public func reason(_ load: Workload) -> String? {
        func percent(_ value: Double?) -> String { value.map { "\(Int(($0 * 100).rounded()))%" } ?? "—" }
        switch self {
        case .amber: return nil
        case .red: return "GPU nearly idle at " + percent(load.gpu)
        case .blue: return "GPU busy at " + percent(load.gpu)
        case .white: return "flat out: GPU " + percent(load.gpu) + ", memory " + percent(load.memory)
        case .green: return "CPU at " + percent(load.cpu) + " while the GPU waits at " + percent(load.gpu)
        case .violet: return "memory nearly full at " + percent(load.memory)
        }
    }
}

// One reading of that machine, each part from 0 to 1. A part that was not read is nil, which is
// not zero. Memory is the memory a run would run out of: the GPU's own, or the machine's where
// the two are one.
public struct Workload: Equatable, Sendable {
    public var gpu: Double?
    public var cpu: Double?
    public var memory: Double?
    public init(gpu: Double? = nil, cpu: Double? = nil, memory: Double? = nil) {
        self.gpu = gpu; self.cpu = cpu; self.memory = memory
    }
}

// Chooses the fuel and keeps the choice steady. A load that sits on a threshold, or a spike, must
// not make the fire change color back and forth, so three things stand between a reading and a
// change. The readings are smoothed over about twenty seconds. Leaving a color takes a clearly
// different load than entering it did. And a new color has to be called for steadily for a while,
// and the last change has to be some time ago, before the fire takes it.
public struct FlameChooser: Sendable {
    public static let smoothing = 20.0   // seconds over which a reading is averaged in
    public static let settle = 12.0      // how long another color has to be called for without a break
    public static let dwell = 30.0       // the least time between two changes

    public private(set) var fuel = FlameFuel.amber
    public private(set) var load = Workload()   // the smoothed reading the choice rests on
    // Whether the machine has little to do, which is when the pet plays. Like a color, it is left
    // at a clearly different load than it was entered at: under 30% in, over 45% out.
    public private(set) var light = false
    private var seen: Date?
    private var wanted: FlameFuel?
    private var wantedSince = Date.distantPast
    private var changed: Date?

    public init() {}

    // The most particular color comes first: a fire that is flat out is also busy.
    private static let order: [FlameFuel] = [.white, .violet, .blue, .green, .red, .amber]

    // Whether the smoothed load calls for a color. Staying in one asks less than entering it.
    private func fits(_ fuel: FlameFuel, staying: Bool) -> Bool {
        switch fuel {
        case .white:
            guard let gpu = load.gpu, let memory = load.memory else { return false }
            return staying ? gpu >= 0.90 && memory >= 0.87 : gpu >= 0.97 && memory >= 0.92
        case .violet:
            guard let memory = load.memory else { return false }
            return memory >= (staying ? 0.87 : 0.92)
        case .blue:
            guard let gpu = load.gpu else { return false }
            return gpu >= (staying ? 0.60 : 0.75)
        case .green:
            guard let gpu = load.gpu, let cpu = load.cpu else { return false }
            return staying ? gpu < 0.42 && cpu >= 0.55 : gpu < 0.30 && cpu >= 0.70
        case .red:
            guard let gpu = load.gpu else { return false }
            let quiet = load.cpu.map { $0 < (staying ? 0.70 : 0.55) } ?? true
            return gpu < (staying ? 0.20 : 0.10) && quiet
        case .amber:
            return true
        }
    }

    private func called() -> FlameFuel {
        Self.order.first { fits($0, staying: $0 == fuel) } ?? .amber
    }

    // The machine being watched has changed. The color stays until the new machine has been read.
    public mutating func retarget() {
        seen = nil
        wanted = nil
    }

    // Takes one reading and returns the color to burn. A reading with nothing in it changes nothing.
    @discardableResult public mutating func update(_ reading: Workload, at now: Date = Date()) -> FlameFuel {
        guard reading != Workload() else { return fuel }
        let gap = seen.map { now.timeIntervalSince($0) } ?? .infinity
        // After a long silence the old average says nothing about now.
        let fresh = gap > 120
        if fresh { load = Workload() }
        let weight = fresh ? 1 : 1 - exp(-max(0, gap) / Self.smoothing)
        func blend(_ old: Double?, _ new: Double?) -> Double? {
            guard let new else { return old }
            let value = min(1, max(0, new))
            guard let old else { return value }
            return old + (value - old) * weight
        }
        load = Workload(gpu: blend(load.gpu, reading.gpu), cpu: blend(load.cpu, reading.cpu), memory: blend(load.memory, reading.memory))
        seen = now
        if let busiest = [load.gpu, load.cpu].compactMap({ $0 }).max() { light = busiest < (light ? 0.45 : 0.30) }
        let target = called()
        if fresh {
            // The first reading of a machine is all there is to go by, so it is taken at once.
            if target != fuel { fuel = target; changed = now }
            wanted = nil
            return fuel
        }
        guard target != fuel else { wanted = nil; return fuel }
        if wanted != target { wanted = target; wantedSince = now }
        let settled = now.timeIntervalSince(wantedSince) >= Self.settle
        let rested = changed.map { now.timeIntervalSince($0) >= Self.dwell } ?? true
        if settled && rested {
            fuel = target
            changed = now
            wanted = nil
        }
        return fuel
    }
}
