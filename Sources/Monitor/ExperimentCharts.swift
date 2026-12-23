import SwiftUI
import WidgetCore

struct ExperimentCharts:View {
    let run:Experiment
    @ObservedObject var remote:Connections
    @ObservedObject var model:MonitorModel
    @Environment(\.benchPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var points = [RunPoint]()
    @State private var error = ""
    @State private var selection:Double?
    @State private var minutes = 0
    @State private var confirm = false
    private var latest:Experiment { remote.runs.first { $0.historyKey == run.historyKey } ?? run }
    private var status:String { remote.status(latest) }
    private var saved:Bool { run.remoteHost == nil ? model.appearance.historyHours > 0 : model.appearance.remoteHistoryDays > 0 }
    private var visible:[RunPoint] {
        guard minutes > 0, let end = points.last?.time else { return points }
        return points.filter { $0.time >= end-Double(minutes*60) }
    }
    private var subtitle:String {
        if run.windows { return "Windows · busiest GPU engine · local VRAM · CPU across all cores" }
        if run.remotePID != nil { return "Linux · GPU SM activity · reported VRAM · CPU per core" }
        if run.pid != nil { return "This Mac · CPU per core · unified memory · process GPU unavailable" }
        return "Reported run · metrics supplied by the experiment"
    }
    private func load(clear:Bool = false) async {
        do {
            let rows = try await ExperimentMonitor.shared.read(run.historyKey,clear:clear)
            if !Task.isCancelled { points = rows; error = "" }
        } catch { self.error = error.localizedDescription }
    }

    var body:some View {
        let rows = visible
        let cursor = selection.flatMap { stamp -> RunPoint? in
            let row = rows.min { abs($0.time-stamp)<abs($1.time-stamp) }
            guard let row, abs(row.time-stamp) < 19 else { return nil }
            return row
        }
        let target = selection == nil ? rows.last : cursor
        let colors = [palette.remote,palette.accent,palette.local,Color.slate]
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(latest.name).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                TaskBadge(state:status)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(BenchButton()).keyboardShortcut(.cancelAction)
            }
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
            HStack {
                Label(run.remoteHost ?? "This Mac",systemImage:run.remoteHost == nil ? "laptopcomputer" : "server.rack")
                if let pid = run.remotePID ?? run.pid.map(Int.init) { Text("PID " + String(pid)) }
                Spacer()
                Picker("Range",selection:$minutes) {
                    Text("15m").tag(15)
                    Text("1h").tag(60)
                    Text("24h").tag(1440)
                    Text("Full run").tag(0)
                }.labelsHidden().pickerStyle(.segmented).frame(width:255)
            }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
                ForEach(0..<4,id:\.self) { index in
                    RunPlot(rows:rows,target:target,index:index,color:colors[index],selection:$selection)
                }
            }
            HStack {
                if let row = target {
                    Text(selection == nil ? "Last reading" : "Selected")
                    Text(Date(timeIntervalSince1970:row.time).formatted(date:.abbreviated,time:.standard)).monospacedDigit()
                    Spacer()
                    Text("\(rows.count) samples")
                    if let first = rows.first, let end = rows.last {
                        Text("· " + Duration.seconds(Int(end.time-first.time)).formatted(.time(pattern:.hourMinuteSecond)))
                    }
                } else if selection != nil { Text("No reading at this time") }
                else { Text(saved ? "Waiting for matching process samples. No historical data is inferred." : "Recording is disabled in history settings.") }
            }.foregroundStyle(.secondary).font(.callout)
            Divider()
            HStack {
                Text(error.isEmpty ? "Saved on this Mac until cleared. Gaps indicate missing readings." : error)
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Clear history…") { confirm = true }.disabled(points.isEmpty).buttonStyle(BenchButton())
            }
        }.padding(20).frame(width:770)
            .background(Color(nsColor:.windowBackgroundColor))
            .alert("Clear this experiment’s history?",isPresented:$confirm) {
                Button("Cancel",role:.cancel) {}
                Button("Clear",role:.destructive) { Task { await load(clear:true) } }
            } message: { Text("Only saved readings for this run will be removed. The experiment will keep running if active.") }
            .task {
                while !Task.isCancelled {
                    await load()
                    do { try await Task.sleep(nanoseconds:10_000_000_000) } catch { return }
                }
            }
    }
}

private struct RunPlot:View {
    let rows:[RunPoint]
    let target:RunPoint?
    let index:Int
    let color:Color
    @Binding var selection:Double?
    private var name:String { ["GPU","VRAM","CPU","Memory"][index] }
    private func display(_ number:Double?) -> String {
        guard let n = number else { return "—" }
        if index%2 == 0 { return String(format:"%.1f%%",n) }
        if n >= 1073741824 { return String(format:"%.2f GiB",n/1073741824) }
        return String(format:"%.1f MiB",n/1048576)
    }
    var body:some View {
        let start = rows.first?.time ?? 0
        let span = max(1,(rows.last?.time ?? start)-start)
        let values = rows.map { $0.metrics[index] }
        let peak = values.compactMap { $0 }.max()
        let top = max(1,(peak ?? 0)*1.1)
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Circle().fill(color).frame(width:8,height:8)
                Text(name).font(.headline)
                Spacer()
                Text("Peak  " + display(peak)).foregroundStyle(.secondary).font(.callout)
            }
            Text(display(target?.metrics[index])).font(.system(size:22,weight:.semibold)).monospacedDigit()
            Canvas { context,size in
                let height = max(1,size.height-8)
                func x(_ t:Double)->CGFloat { 4+(t-start)/span*(size.width-8) }
                func y(_ value:Double)->CGFloat { 4+height*(1-value/top) }
                for f in [0.0,0.5,1.0] {
                    var line = Path()
                    line.move(to:CGPoint(x:0,y:y(top*f)))
                    line.addLine(to:CGPoint(x:size.width,y:y(top*f)))
                    context.stroke(line,with:.color(.secondary.opacity(0.2)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
                }
                var path = Path()
                var last:Double?
                for (i,row) in rows.enumerated() {
                    guard let v = values[i] else { last = nil; continue }
                    let p = CGPoint(x:x(row.time),y:y(v))
                    if let previous = last,row.time-previous < 38 { path.addLine(to:p) }
                    else {
                        path.move(to:p)
                        context.fill(Path(ellipseIn:CGRect(x:p.x-2,y:p.y-2,width:4,height:4)),with:.color(color))
                    }
                    last = row.time
                }
                context.stroke(path,with:.color(color),lineWidth:1.8)
                if let target {
                    let px = x(target.time)
                    if selection != nil {
                        context.fill(Path(CGRect(x:px,y:0,width:1,height:size.height)),with:.color(.secondary))
                    }
                    if let n = target.metrics[index] {
                        context.fill(Path(ellipseIn:CGRect(x:px-3,y:y(n)-3,width:6,height:6)),with:.color(color))
                    }
                }
            }.frame(height:72).contentShape(Rectangle())
                .overlay { if peak == nil { Text("No process readings").foregroundStyle(.secondary).font(.caption).allowsHitTesting(false) } }
                .overlay { GeometryReader { area in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    switch phase {
                    case .active(let point): selection = start + span*min(1,max(0,Double(point.x-4)/max(1,Double(area.size.width)-8)))
                    case .ended: selection = nil
                    }
                } } }
            HStack {
                if let first = rows.first,let last = rows.last {
                    Text(Date(timeIntervalSince1970:first.time),style:.time)
                    Spacer()
                    Text(Date(timeIntervalSince1970:last.time),style:.time)
                }
            }.font(.caption).foregroundStyle(.secondary).frame(height:12)
        }.padding(14).benchSurface()
    }
}
