import Foundation
import WidgetCore

enum ComparisonTools {
    struct Sample {
        let x, raw, y:Double
    }
    static func differences(_ columns:[[String:String]],only:Bool) -> [String] {
        Set(columns.flatMap(\.keys)).filter { key in
            !only || columns.count < 2 || Set(columns.map { $0[key] }).count > 1
        }.sorted()
    }
    static func zoom(_ a:Double,_ b:Double,in range:ClosedRange<Double>) -> ClosedRange<Double>? {
        let width = range.upperBound-range.lowerBound
        let lo = range.lowerBound + max(0,min(a,b))*width
        let hi = range.lowerBound + min(1,max(a,b))*width
        return hi-lo >= 1 ? lo...hi : nil
    }
    // With neighbors, the result also holds the closest sample beyond each edge
    // so a line can cross a range that falls between two logged points.
    static func samples(_ log:TrainingLog?,metric:Int,key:String?,time:Bool,weight:Double,range:ClosedRange<Double>,neighbors:Bool = false) -> [Sample] {
        var values = (log?.points ?? []).compactMap { p -> (Double,Double)? in
            guard let value = key == nil ? p.value(metric) : p.metrics?[key!],
                  let x = time ? p.elapsed : Double(p.step) else { return nil }
            return (x,value)
        }
        if time { values.sort { $0.0 < $1.0 } }
        // Smooth before clipping so a zoom never changes the underlying trace.
        var previous:Double?
        var before:Sample?
        var result = [Sample]()
        for (x,v) in values {
            let y = previous.map { $0*weight + v*(1-weight) } ?? v
            previous = y
            let sample = Sample(x:x,raw:v,y:y)
            if x < range.lowerBound { before = sample; continue }
            if neighbors,let edge = before { result.append(edge) }
            before = nil
            if x > range.upperBound {
                if neighbors { result.append(sample) }
                break
            }
            result.append(sample)
        }
        return result
    }
    // Values the drawn part of a line passes through, including where it crosses an edge.
    static func visible(_ line:[Sample],in range:ClosedRange<Double>) -> [Double] {
        var values = line.filter { range.contains($0.x) }.map(\.y)
        let edges = [range.lowerBound,range.upperBound]
        for (a,b) in zip(line,line.dropFirst()) {
            for edge in edges where a.x < edge && edge < b.x {
                values.append(a.y+(b.y-a.y)*(edge-a.x)/(b.x-a.x))
            }
        }
        return values
    }
    // Padded drawing limits. Nil when nothing is visible.
    static func limits(_ values:[Double]) -> ClosedRange<Double>? {
        guard let high = values.max(),let low = values.min() else { return nil }
        let margin = max(1e-15,max(abs(high)*0.001,(high-low)*0.09))
        return low-margin...high+margin
    }
    // Closest logged sample. A zero tolerance accepts only the exact position.
    static func nearest(_ points:[Sample],_ x:Double,within tolerance:Double = .infinity) -> Sample? {
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count
        while lo < hi {
            let m = (lo+hi)/2
            if points[m].x < x { lo = m+1 } else { hi = m }
        }
        let hit = lo == points.count || (lo > 0 && x-points[lo-1].x < points[lo].x-x) ? points[lo-1] : points[lo]
        return abs(hit.x-x) <= tolerance ? hit : nil
    }
    // Typical distance between logged samples, taking the lower median so a long
    // pause is never mistaken for the logging interval. Nil for fewer than two positions.
    static func spacing(_ points:[Sample]) -> Double? {
        let gaps = zip(points,points.dropFirst()).map { $1.x-$0.x }.filter { $0 > 0 }.sorted()
        return gaps.isEmpty ? nil : gaps[(gaps.count-1)/2]
    }
    static func reduced(_ values:[Sample]) -> [Sample] {
        guard values.count > 1600 else { return values }
        var line = [Sample]()
        let width = (values.count+399)/400
        for start in stride(from:0,to:values.count,by:width) {
            let end = min(start+width,values.count)
            var low=start, high=start
            for index in start..<end {
                if values[index].y < values[low].y { low = index }
                if values[index].y > values[high].y { high = index }
            }
            for index in Set([start,low,high,end-1]).sorted() { line.append(values[index]) }
        }
        return line
    }
}
