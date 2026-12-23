import SwiftUI
import WidgetCore

private func durationText(_ seconds:Double?) -> String {
    guard let seconds else { return "—" }
    let n = Int(max(0,seconds.rounded()))
    return String(format:"%d:%02d:%02d",n/3600,n/60%60,n%60)
}
private func reading(_ n:Double?,_ index:Int) -> String {
    guard let n else { return "—" }
    if index.isMultiple(of:2) { return String(format:"%.1f%%",n) }
    return n >= 1073741824 ? String(format:"%.2f GiB",n/1073741824) : String(format:"%.1f MiB",n/1048576)
}
private func source(_ run:Experiment) -> String {
    if let host = run.remoteHost { return host + (run.windows ? " · Windows" : " · Linux") }
    return run.pid == nil ? "Reported" : "This Mac"
}

struct CompareRuns:View {
    let runs:[Experiment]
    @State var training = CommandLine.arguments.contains("--check-training")
    @ObservedObject var remote:Connections
    @Environment(\.dismiss) private var dismiss
    @Environment(\.benchPalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @State private var data = [RunComparison]()
    @State private var revision = 0
    @State private var peaks = [Double?](repeating:nil,count:4)
    @State private var error = ""
    @State private var cursor:Double?
    @State private var limit = 0
    private var colors:[Color] {
        [palette.local,palette.remote,BenchPalette.ink("BD691D",dark:scheme == .dark),BenchPalette.ink("995397",dark:scheme == .dark)]
    }
    private func refresh() async {
        do {
            var updated = [RunComparison]()
            for run in runs {
                let current = remote.runs.first { $0.historyKey == run.historyKey } ?? run
                let rows = try await ExperimentMonitor.shared.read(run.historyKey)
                let item = await Task.detached(priority:.utility) { RunComparison(run:current,points:rows) }.value
                updated.append(item)
            }
            guard !Task.isCancelled else { return }
            let window = limit == 0 ? Double.infinity : Double(limit*60)
            let series = updated
            let maxima = await Task.detached(priority:.utility) {
                var high = [Double?](repeating:nil,count:4)
                for item in series {
                    for row in item.samples {
                        if row.time > window { break }
                        for (i,v) in row.metrics.enumerated() {
                            if let v { high[i] = max(high[i] ?? v,v) }
                        }
                    }
                }
                return high
            }.value
            guard !Task.isCancelled else { return }
            data = updated
            peaks = maxima
            revision += 1
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    private var summary:some View {
        VStack(spacing:7) {
            HStack {
                Text("Experiment").frame(maxWidth:.infinity,alignment:.leading)
                ForEach(["Elapsed","Avg GPU","Peak VRAM","Avg CPU","Peak RAM"],id:\.self) {
                    Text($0).frame(width:97,alignment:.trailing)
                }
            }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
            ForEach(data.indices,id:\.self) { i in
                let item = data[i]
                Divider()
                HStack {
                    Text(["A","B","C","D"][i]).font(.caption.bold()).foregroundStyle(colors[i])
                        .frame(width:23,height:23).background(colors[i].opacity(0.12),in:RoundedRectangle(cornerRadius:7))
                    VStack(alignment:.leading,spacing:1) {
                        Text(item.run.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(source(item.run) + " · " + item.run.id).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }.frame(maxWidth:.infinity,alignment:.leading).help(item.run.id)
                    Text((item.approximate && item.elapsed != nil ? "≈ " : "")+durationText(item.elapsed))
                        .frame(width:97,alignment:.trailing)
                        .help(item.run.startedAt == nil ? "Aligned to the first saved sample" : item.run.finishedAt == nil ? "Through the latest sample" : "Start to reported finish")
                    Text(reading(item.gpuMean,0)).frame(width:97,alignment:.trailing)
                        .help("Time with valid GPU readings: " + durationText(item.gpuCoverage))
                    Text(reading(item.peakVRAM,1)).frame(width:97,alignment:.trailing)
                    Text(reading(item.cpuMean,2)).frame(width:97,alignment:.trailing)
                    Text(reading(item.peakRAM,3)).frame(width:97,alignment:.trailing)
                }.monospacedDigit()
            }
        }.padding(14).benchSurface()
    }
    var body:some View {
        let longest = data.map { max($0.elapsed ?? 0,$0.samples.last?.time ?? 0) }.max() ?? 1
        let span = max(1,limit > 0 ? min(longest,Double(limit*60)) : longest)
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(runs.count == 1 ? "Experiment" : "Compare experiments").font(.title2.bold())
                Picker("View",selection:$training) {
                    Text("Resources").tag(false)
                    Text("Training").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:205)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(BenchButton())
            }
            if training {
                TrainingView(runs:runs,colors:colors,remote:remote)
            } else {
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            if data.isEmpty && error.isEmpty { ProgressView() }
            summary
            HStack {
                Text("Time from start").font(.headline)
                if let cursor { Text("+ " + durationText(cursor)).monospacedDigit().foregroundStyle(.secondary) }
                Spacer()
                Picker("Time from start",selection:$limit) {
                    Text("First 15m").tag(15)
                    Text("First hour").tag(60)
                    Text("Full runs").tag(0)
                }.labelsHidden().pickerStyle(.segmented).frame(width:275)
            }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
                ForEach(0..<4,id:\.self) { metric in
                    ComparisonPlot(data:data,colors:colors,metric:metric,span:span,peak:peaks[metric],revision:revision,cursor:$cursor)
                }
            }
            Text("Full-run averages exclude gaps. ≈ uses the recorded interval where an endpoint is missing.").font(.callout).foregroundStyle(.secondary)
            if Set(data.map { source($0.run) }).count > 1 {
                Text("CPU and GPU accounting differs across platforms. Windows CPU uses all cores. Mac and Linux CPU use one core as 100%.").font(.caption).foregroundStyle(.secondary)
            }
            }
        }.padding(20).frame(width:868).background(Color(nsColor:.windowBackgroundColor))
            .task(id:training ? -1 : limit) {
                guard !training else { return }
                cursor = nil
                while !Task.isCancelled {
                    await refresh()
                    do { try await Task.sleep(nanoseconds:15_000_000_000) } catch { return }
                }
            }
    }
}

private struct ComparisonLines:View,Equatable {
    let data:[RunComparison]
    let colors:[Color]
    let metric:Int
    let span:Double
    let peak:Double
    let revision:Int
    static func ==(a:Self,b:Self) -> Bool {
        a.revision == b.revision && a.metric == b.metric && a.span == b.span && a.colors == b.colors
    }
    private var key:KeyPath<RunPoint,Double?> { [\.gpu,\.vram,\.cpu,\.ram][metric] }
    var body:some View {
        let top = metric == 0 ? 100 : max(1,peak*1.08)
        return Canvas { ctx,size in
            func px(_ t:Double) -> CGFloat { 3 + (size.width-6)*t/span }
            func py(_ n:Double) -> CGFloat { 3 + (size.height-6)*(1-n/top) }
            for level in [0.0,0.5,1.0] {
                var line = Path()
                line.move(to:CGPoint(x:0,y:py(top*level)))
                line.addLine(to:CGPoint(x:size.width,y:py(top*level)))
                ctx.stroke(line,with:.color(.secondary.opacity(0.22)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
            }
            for i in data.indices {
                var line = Path()
                var last:Double?
                for row in data[i].samples {
                    if row.time > span { break }
                    guard let n = row[keyPath:key] else { last = nil; continue }
                    let p = CGPoint(x:px(row.time),y:py(n))
                    if let last, row.time-last < RunComparison.maximumGap { line.addLine(to:p) }
                    else {
                        line.move(to:p)
                        ctx.fill(Path(ellipseIn:CGRect(x:p.x-2,y:p.y-2,width:4,height:4)),with:.color(colors[i]))
                    }
                    last = row.time
                }
                ctx.stroke(line,with:.color(colors[i]),style:StrokeStyle(lineWidth:1.8,lineJoin:.round))
            }
        }
    }
}

private struct ComparisonPlot:View {
    let data:[RunComparison]
    let colors:[Color]
    let metric:Int
    let span:Double
    let peak:Double?
    let revision:Int
    @Binding var cursor:Double?
    private func plot(_ peak:Double) -> some View {
        let top = metric == 0 ? 100 : max(1,peak*1.08)
        return ComparisonLines(data:data,colors:colors,metric:metric,span:span,peak:peak,revision:revision)
            .equatable()
            .overlay {
                Canvas { ctx,size in
                    guard let cursor else { return }
                    func px(_ t:Double) -> CGFloat { 3 + (size.width-6)*t/span }
                    func py(_ n:Double) -> CGFloat { 3 + (size.height-6)*(1-n/top) }
                    ctx.fill(Path(CGRect(x:px(cursor),y:0,width:1,height:size.height)),with:.color(.secondary.opacity(0.65)))
                    for i in data.indices {
                        if let row = data[i].nearest(cursor),let n = row.metrics[metric] {
                            ctx.fill(Path(ellipseIn:CGRect(x:px(row.time)-3,y:py(n)-3,width:6,height:6)),with:.color(colors[i]))
                        }
                    }
                }
            }.overlay {
            GeometryReader { area in
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    switch phase {
                    case .active(let point): cursor = span*min(1,max(0,Double(point.x-3)/max(1,Double(area.size.width)-6)))
                    case .ended: cursor = nil
                    }
                }
            }
        }
    }
    var body:some View {
        VStack(spacing:6) {
            HStack {
                Text(["GPU","VRAM","CPU","Memory"][metric]).font(.headline)
                Spacer()
                if let cursor {
                    ForEach(data.indices,id:\.self) { i in
                        Text(["A ","B ","C ","D "][i]+reading(data[i].nearest(cursor)?.metrics[metric],metric)).foregroundStyle(colors[i])
                            .font(.caption.weight(.semibold)).monospacedDigit()
                    }
                } else { Text("Peak  " + reading(peak,metric)).font(.callout).foregroundStyle(.secondary) }
            }.lineLimit(1).minimumScaleFactor(0.8)
            plot(peak ?? 1).frame(height:84)
                .overlay { if peak == nil { Text("No readings").foregroundStyle(.secondary).font(.caption) } }
            HStack {
                Text("0:00:00")
                Spacer()
                Text(durationText(span/2))
                Spacer()
                Text(durationText(span))
            }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }.padding(12).benchSurface()
    }
}
