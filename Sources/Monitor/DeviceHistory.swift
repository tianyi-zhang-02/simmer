import SwiftUI
import WidgetCore

struct Trace {
    struct Sample {
        let t: Double
        let y: Double
    }
    let groups: [[Sample]]
    private let samples: [[Sample]]
    let tolerance: Double
    init(_ rows:[DeviceReading],key:KeyPath<DeviceReading,Double?>,start:Double,end:Double,gap:Double) {
        tolerance = gap
        var segments = [[Sample]]()
        var last = -Double.infinity
        for row in rows where row.time >= start && row.time <= end {
            guard let y = row[keyPath:key], y.isFinite else { last = -Double.infinity; continue }
            if row.time-last > gap || row.time < last { segments.append([]) }
            segments[segments.count-1].append(Sample(t:row.time,y:min(100,max(0,y))))
            last = row.time
        }
        // Retain the extrema in time order. A 7-day range may contain 40k points.
        groups = segments.map { segment in
            guard segment.count > 2400 else { return segment }
            let step = (segment.count+1199)/1200
            var result = [segment[0]]
            for start in stride(from:1,to:segment.count-1,by:step) {
                let range = start..<min(start+step,segment.count-1)
                var low = start, high = start
                for i in range {
                    if segment[i].y < segment[low].y { low = i }
                    if segment[i].y > segment[high].y { high = i }
                }
                result.append(segment[min(low,high)])
                if low != high { result.append(segment[max(low,high)]) }
            }
            result.append(segment[segment.count-1])
            return result
        }
        samples = segments
    }
    func closest(_ time:Double) -> Sample? {
        var result:Sample?
        var distance = tolerance
        for group in samples {
            guard let first = group.first, let last = group.last,
                  time >= first.t-distance, time <= last.t+distance else { continue }
            var lo = 0, hi = group.count
            while lo < hi {
                let mid = (lo+hi)/2
                if group[mid].t < time { lo = mid+1 } else { hi = mid }
            }
            for i in [lo-1,lo] where group.indices.contains(i) {
                let d = abs(time-group[i].t)
                if d <= distance { distance = d; result = group[i] }
            }
        }
        return result
    }
}

private struct TracePlot: View {
    let a: Trace
    let b: Trace
    let start: Double
    let end: Double
    let local: Color
    let remote: Color
    var dashed = true
    @Binding var hover: Double?
    var body: some View {
        Canvas { context,size in
            let width = max(1,size.width-10), height = max(1,size.height-10)
            func x(_ time:Double) -> CGFloat { 5+width*(time-start)/(end-start) }
            func point(_ sample:Trace.Sample) -> CGPoint {
                CGPoint(x:x(sample.t),y:5+height*(1-sample.y/100))
            }
            for i in 0...4 {
                let y = 5+height*CGFloat(i)/4
                var grid = Path()
                grid.move(to:CGPoint(x:5,y:y))
                grid.addLine(to:CGPoint(x:width+5,y:y))
                context.stroke(grid,with:.color(.primary.opacity(i % 2 == 0 ? 0.11 : 0.06)),style:StrokeStyle(lineWidth:0.8,dash:[3,4]))
            }
            if let hover {
                var rule = Path()
                rule.move(to:CGPoint(x:x(hover),y:0))
                rule.addLine(to:CGPoint(x:x(hover),y:size.height))
                context.stroke(rule,with:.color(.secondary.opacity(0.65)),lineWidth:1)
            }
            func dot(_ sample:Trace.Sample,_ color:Color) {
                let p = point(sample)
                let r:CGFloat = hover == nil ? 3 : 4
                context.fill(Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:r*2,height:r*2)),with:.color(color))
            }
            func draw(_ trace:Trace,_ color:Color,_ dashed:Bool) {
                for group in trace.groups {
                    guard let first = group.first, let last = group.last else { continue }
                    if group.count == 1 { dot(first,color); continue }
                    var path = Path()
                    path.move(to:point(first))
                    for sample in group.dropFirst() { path.addLine(to:point(sample)) }
                    var fill = path
                    fill.addLine(to:CGPoint(x:x(last.t),y:height+5))
                    fill.addLine(to:CGPoint(x:x(first.t),y:height+5))
                    fill.closeSubpath()
                    context.fill(fill,with:.linearGradient(Gradient(colors:[color.opacity(0.16),color.opacity(0.008)]),startPoint:.zero,endPoint:CGPoint(x:0,y:height)))
                    context.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round,dash:dashed ? [5,4] : []))
                    if hover == nil { dot(last,color) }
                }
                if let hover,let sample = trace.closest(hover) { dot(sample,color) }
            }
            draw(a,local,false)
            draw(b,remote,dashed)
        }
        .contentShape(Rectangle())
        .overlay {
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    if case .active(let p) = phase {
                        hover = start + min(1,max(0,(p.x-5)/max(1,geo.size.width-10)))*(end-start)
                    } else { hover = nil }
                }
            }
        }
    }
}

struct DeviceHistory: View {
    let points:[Point]
    @ObservedObject var remote: Connections
    @Environment(\.benchPalette) private var palette
    @ObservedObject private var recorder = RemoteRecorder.shared
    @State private var saved = [DeviceReading]()
    @State private var loadedKey = ""
    @State private var minutes = 60
    private var historyKey:String { "\(remote.historyHost)/\(minutes)/\(recorder.days)" }
    @Binding var metric: Int
    // On a machine's own page the chart is that machine's alone, and the readings above it
    // choose what it draws.
    var solo = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var marker
    // The GPU comes first: it is what a training run is watched for.
    private let names = ["GPU","VRAM","CPU","Memory"]
    private let keys:[KeyPath<DeviceReading,Double?>] = [\.gpu,\.vram,\.cpu,\.memory]
    private let ranges = [15,60,1440,10080,43200]
    private let captions = ["15m","1h","24h","7d","30d"]

    private var controls:some View {
        HStack(spacing:17) {
            if solo { Text(names[metric] + " history").font(.headline).frame(height:30) }
            ForEach(solo ? [] : Array(names.indices),id:\.self) { i in
                Button {
                    metric = i
                } label: {
                    Text(names[i]).font(.system(size:13,weight:.semibold)).frame(height:30)
                        .foregroundStyle(metric == i ? Color.primary : Color.secondary)
                        .overlay(alignment:.bottom) {
                            if metric == i { Capsule().frame(height:2).matchedGeometryEffect(id:"metric",in:marker) }
                        }
                }.buttonStyle(.plain).accessibilityAddTraits(metric == i ? .isSelected : [])
            }
            Spacer()
            // The GPU is one for both systems of such a machine. CPU and memory are not, so the
            // choice shows up with those two and nowhere else.
            if remote.hasWSL && metric >= 2 && !solo {
                BenchSegments("System",selection:Binding(get:{ remote.windows },set:{ remote.scope($0) }),
                              options:[(true,"Windows"),(false,remote.snapshot?.hardware?.system ?? "WSL")]).frame(width:150)
                    .help("Which system of " + remote.selected + " the dashed line reads. Its GPU is the same for both.")
            }
            HStack(spacing:2) {
                ForEach(ranges.indices,id:\.self) { i in
                    Button {
                        minutes = ranges[i]
                    } label: {
                        Text(captions[i]).font(.system(size:12,weight:.medium)).frame(width:39,height:25)
                            .background {
                                if minutes == ranges[i] {
                                    RoundedRectangle(cornerRadius:7).fill(Color.primary.opacity(0.1))
                                        .matchedGeometryEffect(id:"period",in:marker)
                                }
                            }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(minutes == ranges[i] ? .isSelected : [])
                }
            }
        }
        .animation(reduced || checkReducedMotion ? nil : .benchNavigation,value:metric)
        .animation(reduced || checkReducedMotion ? nil : .benchNavigation,value:minutes)
    }
    var body: some View {
        let now = Date().timeIntervalSince1970
        let start = now-Double(minutes*60)
        let a = Trace(solo ? [] : points.compactMap { $0.date.timeIntervalSince1970 >= start ? DeviceReading($0) : nil },key:keys[metric],start:start,end:now,gap:125)
        let previous = loadedKey == historyKey ? saved : []
        let live = recorder.live[remote.historyHost] ?? []
        let cutoff = max(start,now-Double(recorder.days == 0 ? 7 : recorder.days)*86400)
        let b = Trace(previous + live,key:keys[metric],start:cutoff,end:now,gap:125)
        VStack(spacing:8) {
            controls
            SheetRule().padding(.top,1).padding(.bottom,3)
            if !recorder.problem.isEmpty {
                Text(recorder.problem).font(.caption).foregroundStyle(.orange)
            }
            HistoryReadout(a:a,b:b,start:start,now:now,minutes:minutes,metric:metric,
                           host:remote.selected + (remote.hasWSL ? (metric < 2 ? " · Whole GPU" : " · " + remote.scopeName) : ""),online:remote.live,days:recorder.days,solo:solo)
                .id("\(minutes)-\(metric)-\(remote.historyHost)")
        }.task(id:historyKey) {
            let key = historyKey
            let result = await recorder.previous(host:remote.historyHost,minutes:minutes)
            guard !Task.isCancelled, key == historyKey else { return }
            saved = result
            loadedKey = key
        }
    }
}

private struct HistoryReadout: View {
    let a:Trace
    let b:Trace
    let start:Double
    let now:Double
    let minutes:Int
    let metric:Int
    let host:String
    let online:Bool
    let days:Int
    var solo = false
    @State private var hover:Double?
    @Environment(\.benchPalette) private var palette
    private func legend(_ name:String,_ trace:Trace,_ color:Color,_ dashed:Bool,_ time:Double) -> some View {
        let current = trace.closest(time)
        return HStack(spacing:7) {
            Path { path in
                path.move(to:CGPoint(x:0,y:5)); path.addLine(to:CGPoint(x:22,y:5))
            }.stroke(color,style:StrokeStyle(lineWidth:2.5,lineCap:.round,dash:dashed ? [4,4] : [])).frame(width:22,height:10)
            Text(name).lineLimit(1).truncationMode(.middle)
            Text(current.map { String(format:"%.1f%%",$0.y) } ?? "—").fontWeight(.semibold).foregroundStyle(color)
        }.monospacedDigit().accessibilityElement(children:.combine)
    }
    private func axis(_ time:Double) -> String {
        let date = Date(timeIntervalSince1970:time)
        return minutes > 1440 ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.hour().minute())
    }
    var body: some View {
        let cursor = hover ?? now
        VStack(spacing:8) {
            HStack(spacing:20) {
                if metric != 1 && !solo { legend("This Mac",a,palette.local,false,cursor) }
                if !host.isEmpty {
                    legend(host,b,palette.remote,!solo,cursor)
                }
                Spacer(minLength:0)
                if let hover {
                    Text(Date(timeIntervalSince1970:hover),format:.dateTime.month().day().hour().minute().second()).monospacedDigit()
                } else if !host.isEmpty && !solo {
                    Text(online ? (days == 0 ? "Remote · this session" : "Remote · \(days)d retention") : "Remote · no live data")
                }
            }.font(.callout).lineLimit(1)
            HStack(spacing:8) {
                VStack(alignment:.trailing,spacing:0) {
                    Text("100%"); Spacer(); Text("50%"); Spacer(); Text("0%")
                }.font(.caption).foregroundStyle(.secondary).frame(width:35,alignment:.trailing)
                TracePlot(a:a,b:b,start:start,end:now,local:palette.local,remote:palette.remote,dashed:!solo,hover:$hover)
                    .overlay {
                        if a.groups.isEmpty && b.groups.isEmpty {
                            Text(metric == 1 ? "No remote GPU memory samples" : "No samples in this range")
                                .font(.callout).foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }
                    .enter("\(minutes)-\(metric)-\(host)",wipe:true)
            }.frame(minHeight:74)
            HStack {
                ForEach(0...4,id:\.self) { i in
                    if i > 0 { Spacer() }
                    Text(axis(start+(now-start)*Double(i)/4))
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.leading,46)
        }
    }
}
