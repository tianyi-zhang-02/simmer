import SwiftUI
import WidgetCore

private let logStore = TrainingArchive(root:Registry.shared.root)
private let letters = ["A","B","C","D"]
private func scalar(_ value:Double?,_ metric:Int) -> String {
    guard let value else { return "—" }
    if metric == 4 { return String(format:"%.3g",value) }
    return String(format:metric%2 == 1 ? "%.2f%%" : "%.4g",value)
}
private func tickText(_ x:Double,_ byTime:Bool) -> String {
    let n = Int(x.rounded())
    return byTime ? String(format:"%d:%02d:%02d",n/3600,n/60%60,n%60) : String(n)
}

struct LogImporter:View {
    let run:Experiment?
    let hosts:[String]
    var didSave:()->Void
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var name = ""
    @State private var host = ""
    @State private var error = ""
    @State private var importing = false
    private func browse(folder:Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        if panel.runModal() == .OK,let url = panel.url { path = url.path }
    }
    private func link() {
        let path = path.trimmingCharacters(in:.whitespacesAndNewlines)
        let host = host,run = run,name = name
        importing = true
        Task {
            defer { importing = false }
            do {
                try await Task.detached(priority:.utility) {
                    let log = try TrainingLog.read(path:path,host:host)
                    if let run { try logStore.save(run,log:log,path:path,host:host) }
                    else {
                        let url = URL(fileURLWithPath:path.replacingOccurrences(of:"\\",with:"/"))
                        let title = url.pathExtension.isEmpty ? url.lastPathComponent : url.deletingLastPathComponent().lastPathComponent
                        _ = try Registry.shared.importTraining(name:name.isEmpty ? title : name,host:host,path:path,log:log)
                    }
                }.value
                didSave()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(run?.name ?? "Import training log").font(.title2.bold()).lineLimit(1)
            if run == nil { TextField("Experiment name (optional)",text:$name) }
            BenchMenu(title:"Machine",value:host.isEmpty ? "This Mac" : host,symbol:"folder",width:200,items:["This Mac"]+hosts) {
                host = $0 == 0 ? "" : hosts[$0-1]; path = ""
            }
            TextField(host.isEmpty ? "Log file or output directory" : "Absolute Windows or Linux path",text:$path)
            if host.isEmpty {
                HStack {
                    Button("Choose file…") { browse(folder:false) }
                    Button("Choose folder…") { browse(folder:true) }
                }
            }
            Text("One run per folder. Supports TensorBoard events, W&B .wandb or history files, Trainer JSON, JSONL, CSV and text. Reads nearby configuration files for model, batch size and learning rate.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !error.isEmpty { Text(error).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Spacer()
                if importing { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(run == nil ? "Import" : "Link log",action:link).buttonStyle(BenchButton(primary:true))
                    .keyboardShortcut(.defaultAction).disabled(path.isEmpty)
            }
        }.buttonStyle(BenchButton()).textFieldStyle(.roundedBorder).disabled(importing)
            .padding(22).frame(width:455)
            .onAppear { if let h = run?.remoteHost,hosts.contains(h) { host = h } else { path = run?.folder ?? "" } }
    }
}

struct TrainingView:View {
    let runs:[Experiment]
    let colors:[Color]
    @ObservedObject var remote:Connections
    @State private var logs = [TrainingLog?]()
    @State private var dataRevision = 0
    @State private var results = [[Double?]]()
    @State private var maxTime = 0.0
    @State private var messages = [String]()
    @State private var validation = CommandLine.arguments.contains("--check-validation")
    @State private var byTime = CommandLine.arguments.contains("--check-time")
    @State private var cursor:Double?
    @State private var linking:Experiment?
    @State private var revision = 0
    @State private var showParameters = false
    @State private var selectedMetrics = [String]()
    @State private var showMetrics = false
    @State private var zoom:ClosedRange<Double>?
    @State private var smooth = 0.0
    @State private var busy = false
    private var loss:Int { validation ? 2 : 0 }
    private func reload() async {
        busy = true
        defer { busy = false }
        let current = remote.available ? remote.selected : ""
        var loaded = [TrainingLog?](), warnings = [String]()
        for (i,run) in runs.enumerated() {
            if Task.isCancelled { return }
            if CommandLine.arguments.contains("--check") {
                loaded.append(trainingFixture(i)); continue
            }
            let result = await Task.detached(priority:.utility) { () -> (TrainingLog?,String?) in
                let cached = logStore.cached(run)
                if let row = run.cloud,let log = Registry.shared.storedCloudLog(row),
                   cached == nil || (cached?.host.isEmpty == false && current != cached?.host) {
                    return (log,nil)
                }
                guard let path = cached?.path ?? run.folder else { return (nil,"Link a log to this run.") }
                let host = cached?.host ?? ""
                if !host.isEmpty && current != host { return (cached?.log,"Using saved data. Connect to " + host + " to refresh.") }
                do {
                    let log = try TrainingLog.read(path:path,host:host)
                    try logStore.save(run,log:log,path:path,host:host,automatic:true)
                    return (log,nil)
                } catch {
                    return (cached?.log,(cached == nil ? "" : "Using saved data. ") + error.localizedDescription)
                }
            }.value
            if let row = run.cloud, result.0 == nil || result.1 != nil {
                let fetched = await WandbSync.shared.history(row)
                loaded.append((fetched.0?.points.count ?? 0) >= (result.0?.points.count ?? 0) ? fetched.0 ?? result.0 : result.0)
                warnings.append(letters[i] + " · " + (fetched.1 ?? "W&B saved history"))
            } else {
                loaded.append(result.0)
                if let message = result.1 { warnings.append(letters[i] + " · " + message) }
            }
        }
        guard !Task.isCancelled else { return }
        if logs.isEmpty && loaded.compactMap({$0}).allSatisfy({ $0.last(0) == nil && $0.last(1) == nil }) {
            validation = loaded.compactMap { $0 }.contains { $0.last(2) != nil || $0.last(3) != nil }
        }
        let snapshot = loaded
        let stats = await Task.detached(priority:.utility) {
            snapshot.map { log -> [Double?] in
                [log?.last(0),log?.best(0),log?.best(1),log?.last(2),log?.best(2),log?.best(3),log?.points.compactMap(\.elapsed).max()]
            }
        }.value
        guard !Task.isCancelled else { return }
        results = stats
        maxTime = stats.compactMap { $0[6] }.max() ?? 0
        logs = loaded
        dataRevision += 1
        messages = warnings
    }
    private func row(_ i:Int) -> some View {
        let run = runs[i]
        let log:TrainingLog? = logs.indices.contains(i) ? logs[i] : nil
        let family = log?.parameters?["model_type"].map { "Family · " + $0 }
        let modelName = log?.model ?? log?.parameters?["sft_model_path"] ?? family ?? "Model unknown"
        let tooltip = run.name + " · " + modelName + " · " + (log?.file ?? "—")
        let batch = log?.batch.map { String($0) } ?? "—"
        let step = log?.points.last.map { String($0.step) } ?? "—"
        let stats:[Double?] = results.indices.contains(i) ? results[i] : Array(repeating:nil,count:7)
        let j = validation ? 3 : 0
        let values = [batch,scalar(log?.learningRate,4),step,scalar(stats[j],loss),scalar(stats[j+1],loss),scalar(stats[j+2],loss+1)]
        let widths:[CGFloat] = [55,79,79,80,80,96]
        return HStack(spacing:8) {
            Text(letters[i]).font(.caption.bold()).foregroundStyle(colors[i])
                .frame(width:23,height:23).background(colors[i].opacity(0.12),in:RoundedRectangle(cornerRadius:7))
            VStack(alignment:.leading,spacing:2) {
                Text(run.name).fontWeight(.semibold)
                Text(modelName).foregroundStyle(.secondary).font(.callout)
            }.lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                .help(tooltip)
            ForEach(values.indices,id:\.self) { col in
                Text(values[col]).frame(width:widths[col],alignment:.trailing)
            }
            Button { linking = run } label: { Image(systemName:"link") }
                .buttonStyle(BenchButton(icon:true)).help("Link or replace log for " + run.name)
        }.monospacedDigit()
    }
    var body:some View {
        let series = logs.compactMap { $0 }
        let names = Set(series.flatMap { $0.metricNames ?? [] }).sorted()
        let maxStep = series.compactMap { $0.points.last?.step }.max() ?? 0
        let end = max(1,byTime ? maxTime : Double(maxStep))
        VStack(spacing:12) {
            HStack {
                Picker("Split",selection:Binding(get:{ validation },set:{ validation = $0; selectedMetrics = [] })) {
                    Text("Training").tag(false)
                    Text("Validation").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:195)
                Spacer()
                if series.contains(where:{ !($0.parameters ?? [:]).isEmpty }) {
                    Button("Parameters") { showParameters.toggle() }.buttonStyle(BenchButton(quiet:true))
                        .popover(isPresented:$showParameters) { ParameterTable(logs:logs,runs:runs) }
                }
                if let cursor { Text((byTime ? "Elapsed  " : "Step  ")+tickText(cursor,byTime)).monospacedDigit() }
                Picker("Align",selection:Binding(get:{ byTime },set:{ byTime = $0; zoom = nil; cursor = nil })) {
                    Text("Step").tag(false)
                    Text("Elapsed").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:160).disabled(maxTime <= 0 && !byTime)
                    .help("Elapsed requires time values in the training log.")
                Button { revision += 1 } label: { Image(systemName:"arrow.clockwise") }
                    .buttonStyle(BenchButton(icon:true)).disabled(busy).help("Refresh logs")
            }
            VStack(spacing:7) {
                HStack(spacing:8) {
                    Text("Experiment / Model").frame(maxWidth:.infinity,alignment:.leading)
                    Text("Batch").frame(width:55,alignment:.trailing)
                    Text("Initial LR").frame(width:79,alignment:.trailing)
                    Text("Last step").frame(width:79,alignment:.trailing)
                    Text("Last loss").frame(width:80,alignment:.trailing)
                    Text("Min loss").frame(width:80,alignment:.trailing)
                    Text("Best acc.").frame(width:96,alignment:.trailing)
                    Color.clear.frame(width:32,height:1)
                }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
                ForEach(runs.indices,id:\.self) { i in Divider(); row(i) }
            }.padding(13).benchSurface()
            if !messages.isEmpty {
                Text(messages.joined(separator:"   ")).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(messages.joined(separator:"\n"))
            }
            let policy = names.contains("train/loss/policy_avg") && names.contains("train/objective/rlhf_reward")
            let defaults = !validation && policy && series.allSatisfy({ $0.last(0) == nil }) ?
                ["train/loss/policy_avg","train/objective/rlhf_reward","@4"] : ["@\(loss)","@\(loss+1)","@4"]
            let keys = selectedMetrics.isEmpty ? defaults : selectedMetrics
            let range = zoom ?? 0...end
            HStack(spacing:10) {
                Button { showMetrics.toggle() } label: {
                    Label("Metrics · \(keys.count)",systemImage:"slider.horizontal.3")
                }.buttonStyle(BenchButton()).popover(isPresented:$showMetrics) {
                    MetricSelection(names:names,defaults:defaults,selection:$selectedMetrics)
                }
                Text("Smooth").foregroundStyle(.secondary)
                Slider(value:$smooth,in:0...0.95,step:0.05).frame(width:108)
                    .help("Exponential moving average. Hover values and summary statistics stay raw.")
                Text(smooth == 0 ? "Off" : String(format:"%.0f%%",smooth*100)).monospacedDigit().frame(width:40)
                Spacer()
                Text(zoom == nil ? "Drag across a plot to zoom" : tickText(range.lowerBound,byTime)+" – "+tickText(range.upperBound,byTime))
                    .foregroundStyle(.secondary)
                Button("Reset zoom") { zoom = nil; cursor = nil }.buttonStyle(BenchButton(quiet:true)).disabled(zoom == nil)
            }.font(.callout)
            ScrollView {
                LazyVStack(spacing:10) {
                    ForEach(Array(stride(from:0,to:keys.count,by:2)),id:\.self) { start in
                        HStack(spacing:10) {
                            ForEach(Array(keys[start..<min(start+2,keys.count)]),id:\.self) { key in
                                let index = standardMetrics.firstIndex(of:key)
                                TrainingPlot(logs:logs,revision:dataRevision,colors:colors,title:metricTitle(key),
                                    metric:index ?? 0,custom:index == nil ? key : nil,byTime:byTime,
                                    range:range,weight:smooth,expanded:keys.count <= 2,cursor:$cursor,zoom:$zoom)
                                    .frame(maxWidth:.infinity)
                            }
                        }
                    }
                }
            }.frame(height:312)
            Text("Hover shows recorded values. Smoothing affects only the lines. Missing values stay blank.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item:$linking) { run in
            LogImporter(run:run,hosts:remote.machines) { revision += 1 }
        }.task(id:String(revision)+remote.selected) {
            while !Task.isCancelled {
                await reload()
                do { try await Task.sleep(nanoseconds:30_000_000_000) } catch { return }
            }
        }
    }
}

private let standardMetrics = ["@0","@1","@2","@3","@4"]
private func metricTitle(_ key:String) -> String {
    if let i = standardMetrics.firstIndex(of:key) {
        return ["Training loss","Training accuracy","Validation loss","Validation accuracy","Learning rate"][i]
    }
    return ["train/loss/policy_avg":"Policy loss","train/objective/rlhf_reward":"RLHF reward"][key] ?? key
}

private struct MetricSelection:View {
    let names,defaults:[String]
    @Binding var selection:[String]
    @State private var query = ""
    var body:some View {
        let active = selection.isEmpty ? defaults : selection
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Compare metrics").font(.headline)
                Spacer()
                Button("Defaults") { selection = [] }
            }
            TextField("Find a metric",text:$query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:9) {
                    ForEach((standardMetrics+names.filter { !standardMetrics.contains($0) }).filter {
                        query.isEmpty || metricTitle($0).localizedCaseInsensitiveContains(query) || $0.localizedCaseInsensitiveContains(query)
                    },id:\.self) { key in
                        Toggle(metricTitle(key),isOn:Binding(get:{ active.contains(key) },set:{ on in
                            selection = on ? active+[key] : active.filter { $0 != key }
                        })).disabled(active.count == 1 && active.contains(key)).help(key.hasPrefix("@") ? metricTitle(key) : key)
                    }
                }
            }
        }.padding(16).frame(width:325,height:340)
    }
}

private struct TrainingPlot:View {
    typealias Sample = ComparisonTools.Sample
    let logs:[TrainingLog?]
    let revision:Int
    @State private var rows = [[Sample]]()
    @State private var traces = [[Sample]]()
    @State private var reach = [Double]()
    @State private var recorded:ClosedRange<Double>?
    @State private var peak:Double?
    @State private var floorValue = 0.0
    @GestureState private var drag:DragGesture.Value?
    let colors:[Color]
    let title:String
    let metric:Int
    let custom:String?
    let byTime:Bool
    let range:ClosedRange<Double>
    let weight:Double
    let expanded:Bool
    @Binding var cursor:Double?
    @Binding var zoom:ClosedRange<Double>?
    private var span:Double { range.upperBound-range.lowerBound }
    // A step must match exactly. Elapsed times rarely coincide across runs,
    // so each run reads its closest sample within one typical logging interval.
    private func reading(_ i:Int,_ x:Double)->Sample? {
        ComparisonTools.nearest(rows[i],x,within:byTime && reach.indices.contains(i) ? max(reach[i],span/100) : 0)
    }
    private func snap(_ t:Double)->Double? {
        rows.compactMap { ComparisonTools.nearest($0,t)?.x }.min { abs($0-t) < abs($1-t) }
    }
    private func prepare() async {
        let logs = logs, metric = metric, timed = byTime, custom = custom, weight = weight, range = range
        let next = await Task.detached(priority:.utility) {
            let lines = logs.map { ComparisonTools.samples($0,metric:metric,key:custom,time:timed,weight:weight,range:range,neighbors:true) }
            let limits = ComparisonTools.limits(lines.flatMap { ComparisonTools.visible($0,in:range) })
            return (lines.map { $0.filter { range.contains($0.x) } },lines.map(ComparisonTools.reduced),
                    lines.map { ComparisonTools.spacing($0) ?? 0 },limits)
        }.value
        guard !Task.isCancelled else { return }
        rows = next.0
        traces = next.1
        reach = next.2
        // The title reports recorded values. Drawing limits add a margin around the lines.
        let raw = rows.flatMap { $0.map(\.raw) }
        recorded = raw.min().flatMap { low in raw.max().map { low...$0 } }
        floorValue = next.3?.lowerBound ?? 0
        peak = next.3?.upperBound
    }
    var body:some View {
        let top = peak ?? 1
        VStack(spacing:5) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let cursor {
                    ForEach(rows.indices,id:\.self) { i in
                        let hit = reading(i,cursor)
                        Text(letters[i]+" "+scalar(hit?.raw,metric)).foregroundStyle(colors[i])
                            .font(.caption.weight(.semibold)).monospacedDigit()
                    }
                } else {
                    Text(recorded.map { scalar($0.lowerBound,metric)+" – "+scalar($0.upperBound,metric) } ?? "—")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.78)
            Canvas { ctx,size in
                func x(_ value:Double)->CGFloat { 3 + (size.width-6)*(value-range.lowerBound)/span }
                func y(_ value:Double)->CGFloat { 3 + (size.height-6)*(1-(value-floorValue)/(top-floorValue)) }
                for level in [0.0,0.5,1.0] {
                    var line = Path()
                    line.move(to:CGPoint(x:0,y:y(floorValue+level*(top-floorValue))))
                    line.addLine(to:CGPoint(x:size.width,y:y(floorValue+level*(top-floorValue))))
                    ctx.stroke(line,with:.color(.secondary.opacity(0.2)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
                }
                // Lines run to samples beyond the range and stop at the plot edges.
                var lines = ctx
                lines.clip(to:Path(CGRect(x:3,y:0,width:size.width-6,height:size.height)))
                for i in rows.indices {
                    var path = Path()
                    var last:Double?
                    for point in traces[i] {
                        let t = point.x, value = point.y
                        let p = CGPoint(x:x(t),y:y(value))
                        if let last,t >= last { path.addLine(to:p) } else { path.move(to:p) }
                        last=t
                        if rows[i].count <= 32,range.contains(t) {
                            ctx.fill(Path(ellipseIn:CGRect(x:p.x-2,y:p.y-2,width:4,height:4)),with:.color(colors[i]))
                        }
                    }
                    lines.stroke(path,with:.color(colors[i]),style:StrokeStyle(lineWidth:1.8,lineJoin:.round))
                    if let cursor,let hit = reading(i,cursor) {
                        let t = hit.x, value = hit.y
                        ctx.fill(Path(ellipseIn:CGRect(x:x(t)-3,y:y(value)-3,width:6,height:6)),with:.color(colors[i]))
                    }
                }
                if let cursor { ctx.fill(Path(CGRect(x:x(cursor),y:0,width:1,height:size.height)),with:.color(.secondary.opacity(0.55))) }
            }.frame(height:expanded ? 226 : 80)
                .overlay { if peak == nil { Text("No logged values").font(.callout).foregroundStyle(.secondary) } }
                .overlay { GeometryReader { area in
                    if let drag {
                        Rectangle().fill(Color.accentColor.opacity(0.16))
                            .frame(width:abs(drag.location.x-drag.startLocation.x))
                            .offset(x:min(drag.location.x,drag.startLocation.x))
                    }
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:6).updating($drag) { value,state,_ in state = value }
                            .onEnded { value in
                                let w = max(1,area.size.width-6)
                                if abs(value.translation.width)>6,let limit = ComparisonTools.zoom((value.startLocation.x-3)/w,(value.location.x-3)/w,in:range) {
                                    cursor = nil
                                    zoom = limit
                                }
                            })
                        .onTapGesture(count:2) { zoom = nil; cursor = nil }
                        .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): cursor = snap(range.lowerBound+Double(p.x-3)*span/max(1,Double(area.size.width)-6))
                        case .ended: cursor=nil
                        }
                    }
                } }
            HStack {
                Text(tickText(range.lowerBound,byTime)); Spacer()
                Text(tickText(range.lowerBound+span/2,byTime)); Spacer()
                Text(tickText(range.upperBound,byTime))
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }.padding(13).benchSurface()
            .task(id:"\(revision)-\(metric)-\(byTime)-\(range)-\(weight)") { cursor = nil; await prepare() }
    }
}

private struct ParameterTable:View {
    let logs:[TrainingLog?]
    let runs:[Experiment]
    @State private var onlyDifferences = true
    @State private var search = ""
    var body:some View {
        let columns = logs.map { $0?.parameters ?? [:] }
        let keys = ComparisonTools.differences(columns,only:onlyDifferences).filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("Parameters · "+String(keys.count)).font(.headline)
                Spacer()
                if runs.count > 1 { Toggle("Differences only",isOn:$onlyDifferences).toggleStyle(.switch).controlSize(.small) }
            }
            TextField("Filter parameters",text:$search).textFieldStyle(.roundedBorder)
            if keys.isEmpty { Text(search.isEmpty ? "No parameter differences found." : "No matching parameters.").foregroundStyle(.secondary) }
            HStack {
                Text("Parameter").frame(width:186,alignment:.leading)
                ForEach(runs.indices,id:\.self) { i in
                    Text(letters[i]+" · "+runs[i].name).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                }
            }.font(.callout.bold())
            Divider()
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(keys,id:\.self) { key in
                        HStack(alignment:.top) {
                            Text(key).font(.callout).foregroundStyle(.secondary).frame(width:186,alignment:.leading)
                            ForEach(logs.indices,id:\.self) { i in
                                Text(logs[i]?.parameters?[key] ?? "—").frame(maxWidth:.infinity,alignment:.leading)
                            }
                        }.textSelection(.enabled)
                    }
                }
            }
        }.padding(18).frame(width:runs.count > 2 ? 760 : 608,height:370)
    }
}
