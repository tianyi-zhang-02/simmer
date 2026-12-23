import Foundation

public struct RunComparison {
    public let run:Experiment
    public let samples:[RunPoint]
    public let origin:Double?
    public let elapsed:Double?
    public let approximate:Bool
    public let gpuMean,cpuMean,peakVRAM,peakRAM:Double?
    public let gpuCoverage:Double
    public static let maximumGap = 38.0

    public init(run:Experiment,points:[RunPoint]) {
        self.run = run
        let recorded = run.startedAt?.timeIntervalSince1970
        let first = points.first?.time
        let start = recorded.flatMap { t in first.map { t <= $0 } ?? true ? t : nil } ?? first
        origin = start
        let finish = run.finishedAt?.timeIntervalSince1970
        let end = finish ?? points.last?.time
        approximate = recorded != start || recorded == nil || finish == nil
        if let start, let end, end >= start, finish != nil || recorded != nil || points.count > 1 {
            elapsed = end-start
        } else { elapsed = nil }
        let offset = start ?? 0
        samples = points.map { RunPoint(time:$0.time-offset,gpu:$0.gpu,vram:$0.vram,cpu:$0.cpu,ram:$0.ram) }
        peakVRAM = points.compactMap(\.vram).max()
        peakRAM = points.compactMap(\.ram).max()
        func mean(_ metric:KeyPath<RunPoint,Double?>) -> (Double?,Double) {
            var area = 0.0, seconds = 0.0
            for (a,b) in zip(points,points.dropFirst()) {
                let dt = b.time-a.time
                guard dt > 0, dt < Self.maximumGap, let left = a[keyPath:metric],let right = b[keyPath:metric] else { continue }
                area += (left+right)*0.5*dt
                seconds += dt
            }
            return (seconds > 0 ? area/seconds : nil,seconds)
        }
        (gpuMean,gpuCoverage) = mean(\.gpu)
        cpuMean = mean(\.cpu).0
    }

    public func nearest(_ seconds:Double) -> RunPoint? {
        guard let first = samples.first, let last = samples.last, seconds >= first.time, seconds <= last.time else { return nil }
        var low = 0, high = samples.count-1
        while low < high {
            let mid = (low+high)/2
            if samples[mid].time < seconds { low = mid+1 } else { high = mid }
        }
        let before = samples[max(0,low-1)], after = samples[low]
        if seconds != after.time && after.time-before.time >= Self.maximumGap { return nil }
        return seconds-before.time < after.time-seconds ? before : after
    }
}
