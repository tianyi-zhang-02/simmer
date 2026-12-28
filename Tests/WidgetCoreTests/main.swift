import Foundation
@testable import WidgetCore

let stamp = 1_800_000_000.0
let gap = DeviceReading(gap:Date(timeIntervalSince1970:stamp-15))
let latest = DeviceReading(time:stamp,memory:46,cpu:3,gpu:nil,vram:0)
let old = DeviceReading(time:stamp-86401,memory:25,cpu:18,gpu:82,vram:65)
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--fixture-writer" {
    let store = try RemoteHistory(folder:URL(fileURLWithPath:CommandLine.arguments[2]))
    try store.append(old,host:"alpha")
    try store.append(old,host:"beta")
    try store.append(latest,host:"windows:alpha")
    try store.append(gap,host:"alpha")
    try store.append(latest,host:"alpha")
    try store.append(latest,host:"alpha")
    _exit(0)
}

let defaults = try Config.parse(Data(contentsOf: URL(fileURLWithPath: "widget.json")))
precondition(defaults == Config())
let colors = ["2255FF","D04A33","009D88"]
let applied = try Config.updatingAppearance(Data(#"{"scale":1.3,"appCount":6}"#.utf8),theme:.dark,palette:colors)
let changed = try Config.parse(applied)
precondition(changed.scale == 1.3 && changed.appCount == 6 && changed.theme == .dark && changed.palette == colors)
precondition((try? Config.updatingAppearance(applied,theme:.light,palette:["broken"])) == nil)
precondition((try? Config.parse(Data(#"{"palette":["FFFFFF","000000","xxxxxx"]}"#.utf8))) == nil)
print("Appearance migration, preservation and validation passed")
let custom = try Config.parse(Data(#"{"theme":"dark","historyHours":0,"sections":["summary"],"summary":["cpu"]}"#.utf8))
precondition(custom.theme == .dark && custom.summary == [.cpu] && custom.refreshSeconds == 2)
for invalid in [#"{"rings":["swap"]}"#, #"{"foo":true}"#, #"{"appCount":0}"#,
                #"{"sections":[]}"#, #"{"sections":["apps","apps"]}"#, #"{"scale":9}"#,
                #"{"refreshSeconds":0}"#, #"{"ringColors":["000000","ZZZZZZ"]}"#, "{"] {
    precondition((try? Config.parse(Data(invalid.utf8))) == nil)
}
// Files written before the display options existed keep working and get the defaults.
precondition(custom.overview == [.runs,.machines,.history,.activity] && custom.runLine == [.progress,.left,.finish])
precondition(custom.widgetRuns == 1 && custom.menuBarRun && custom.widgetStyle == .pet)
let shown = try Config.parse(Config.updatingDisplay(applied,overview:[.machines,.runs],runLine:[.left,.finish],widgetRuns:2,menuBarRun:false,widgetStyle:.card))
precondition(shown.overview == [.machines,.runs] && shown.runLine == [.left,.finish] && shown.widgetRuns == 2 && !shown.menuBarRun && shown.widgetStyle == .card)
precondition(shown.scale == 1.3 && shown.appCount == 6 && shown.palette == colors && shown.theme == .dark)
for invalid in [#"{"overview":[]}"#, #"{"overview":["runs","runs"]}"#, #"{"overview":["charts"]}"#, #"{"runLine":[]}"#,
                #"{"runLine":["speed"]}"#, #"{"widgetRuns":4}"#, #"{"menuBarRun":"yes"}"#, #"{"widgetStyle":"dog"}"#] {
    precondition((try? Config.parse(Data(invalid.utf8))) == nil)
}
precondition((try? Config.updatingDisplay(applied,overview:[],runLine:[.left],widgetRuns:1,menuBarRun:true,widgetStyle:.pet)) == nil)
print("Display options: defaults for older files, preservation and validation passed")
do {
    // The desktop widget reads what the app wrote, and is asked to redraw only for a change worth seeing.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:folder) }
    let at = Date(timeIntervalSince1970:stamp)
    let run = WidgetStatus.Run(name:"a",host:"box",fraction:0.5,finish:at.addingTimeInterval(600),observed:at,alive:true)
    let status = WidgetStatus(written:at,runs:[run],remote:"box",remoteLive:true,palette:colors)
    precondition(WidgetStatus.read(from:folder) == nil)
    try status.write(to:folder)
    precondition(WidgetStatus.read(from:folder) == status && status.matters(since:nil))
    var later = status
    later.written = at.addingTimeInterval(61)
    later.runs[0].finish = at.addingTimeInterval(700)
    precondition(!later.matters(since:status) && !later.stale(at.addingTimeInterval(660)) && later.stale(at.addingTimeInterval(662)))
    later.runs[0].finish = at.addingTimeInterval(721)
    precondition(later.matters(since:status))
    var lost = status
    lost.runs[0].alive = false
    var ended = status
    ended.runs = []
    ended.last = "a · Completed"
    var offline = status
    offline.remoteLive = false
    precondition(lost.matters(since:status) && ended.matters(since:status) && offline.matters(since:status))
    print("Widget status: round trip, redraw triggers and staleness passed")
}
let totals = Totals()
totals.add("/A.app/Contents/X.app/MacOS/X", bytes: 10)
totals.add("/A.app/Contents/MacOS/A", bytes: 4)
totals.add("/B.app/Contents/MacOS/B", bytes: 13)
precondition(totals.top(1) == [AppUsage(id: "/A.app", bytes: 14, count: 2)])
let sampler = SystemSampler()
let first = sampler.sample(defaults)
precondition(first.display(.cpu) == "—")
Thread.sleep(forTimeInterval: 0.3)
var sample = sampler.sample(defaults)
for _ in 0..<3 where sample.values[.cpu] == nil || sample.values[.memory] == nil {
    Thread.sleep(forTimeInterval: 0.2)
    sample = sampler.sample(defaults)
}
print(sample.values, "ranked apps:", sample.apps.count)
precondition(sample.values[.cpu] != nil && sample.values[.memory] != nil)
let limited = sampler.sample(custom)
precondition(limited.apps.isEmpty && limited.values[.gpu] == nil)
print("Checks passed")
var insights = Insights()
var hot = Snapshot()
hot.thermal = .nominal
hot.values[.cpu] = 0.95
for second in stride(from: 0, through: 62, by: 2) {
    let fired = insights.update(hot, pressure: false, config: defaults, time: Double(second), enabled: true)
    precondition(fired == (second == 60 ? [.cpu] : []))
}
hot.thermal = .serious
precondition(insights.update(hot, pressure: true, config: defaults, time: 64, enabled: true) == [.heat, .pressure])
hot.thermal = .nominal
_ = insights.update(hot, pressure: false, config: defaults, time: 66, enabled: true)
precondition(insights.update(hot, pressure: true, config: defaults, time: 68, enabled: true).isEmpty)
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: folder) }
let legacy = try Config.parse(Data("{}".utf8))
precondition(legacy.remoteHistoryDays == 7)
let revised = try Config.updatingAppearance(applied,theme:.dark,palette:colors,remoteHistoryDays:30)
let parsed = try Config.parse(revised)
precondition(parsed.remoteHistoryDays == 30 && parsed.historyHours == 24 && parsed.appCount == 6)
precondition((try? Config.parse(Data(#"{"remoteHistoryDays":31}"#.utf8))) == nil)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
// SQLite NOFOLLOW rejects the /var symlink even after Foundation standardization.
let resolved = realpath(folder.path,nil)!
defer { free(resolved) }
let historyDir = URL(fileURLWithPath:String(cString:resolved)).appendingPathComponent("RemoteHistory")
let writer = Process()
writer.executableURL = Bundle.main.executableURL
writer.arguments = ["--fixture-writer",historyDir.path]
try writer.run()
writer.waitUntilExit()
precondition(writer.terminationStatus == 0)
do {
    let store = try RemoteHistory(folder:historyDir)
    let all = try store.load(host:"alpha",from:0,through:stamp)
    precondition(all == [old,gap,latest])
    let windowsOnly = try store.load(host:"windows:alpha",from:0,through:stamp)
    precondition(windowsOnly == [latest])
    precondition(!Remote.valid("windows:alpha"))
    precondition((try? store.load(host:"windows:invalid/alias",from:0,through:stamp)) == nil)
    let subset = try store.load(host:"beta",from:0,through:stamp)
    precondition(subset == [old])
    try store.prune(days:1,now:Date(timeIntervalSince1970:stamp))
    let retained = try store.load(host:"alpha",from:0,through:stamp)
    let inactive = try store.load(host:"beta",from:0,through:stamp)
    precondition(retained == [gap,latest] && inactive.isEmpty)
    try store.prune(days:0)
    let disabled = try store.load(host:"alpha",from:0,through:stamp)
    let disabledWindows = try store.load(host:"windows:alpha",from:0,through:stamp)
    precondition(disabled.isEmpty && disabledWindows.isEmpty)
}
print("Remote history reopen, alias isolation, missing values, retention and opt-out passed")
let history = History(folder: folder)
_ = try history.load(hours: 24)
let point = Point(hot)
try history.save([point], hours: 24)
let restored = try history.load(hours: 24)
precondition(restored.first?.system.cpu == 95)
_ = try history.load(hours: 0)
let cleared = try history.load(hours: 24)
precondition(cleared.isEmpty)
let details = sampler.sample(defaults, detailed: true)
print("Processes:", details.processes.count, "Apps:", details.apps.count)
precondition(!details.processes.isEmpty && !details.apps.isEmpty)
print("Insights, history and process checks passed")

let registry = Registry(root: folder.appendingPathComponent("Registry"))
let work = folder.appendingPathComponent("work")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
try Data(repeating: 0x41, count: 8192).write(to: work.appendingPathComponent("data.ckpt"))
try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("link"), withDestinationURL: folder)
let child = Process()
child.executableURL = URL(fileURLWithPath: "/bin/sleep")
child.arguments = ["15"]
try child.run()
defer {
    if child.isRunning {
        kill(child.processIdentifier, SIGCONT)
        child.terminate()
    }
}
let tracked = try registry.report("test", state: "running", progress: 20, folder: work.path, pid: child.processIdentifier)
precondition(tracked.status == "running")
precondition((try? registry.report("../bad", state: "running")) == nil)
precondition((try? registry.report("bad", state: "running", progress: 102)) == nil)
precondition((try? registry.control("test", resume: false, expected: 0)) == nil)
try registry.control("test", resume: false, expected: tracked.start)
let stopped = try registry.experiments()
precondition(stopped.first?.state == "paused")
try registry.control("test", resume: true, expected: tracked.start)
let inventory = try Inventory.scan(registry: registry, defaults: false)
precondition(inventory.items.count == 1 && inventory.items[0].protected && inventory.items[0].files == 1)
precondition(inventory.items[0].runs == ["test"] && inventory.items[0].checkpointBytes > 0)
let partial = try Inventory.scan(registry: registry, defaults: false, limit: 0)
precondition(partial.incomplete)
child.terminate()
child.waitUntilExit()
precondition(tracked.status != "running")
let done = try registry.report("test", state: "completed")
precondition(done.progress == 100)
let ollama = ModelService.decode(Data(#"{"models":[{"name":"fixture"}]}"#.utf8), port: 11434)
let compatible = ModelService.decode(Data(#"{"data":[{"id":"fixture"}]}"#.utf8), port: 1234)
precondition(ollama?.state == "Loaded" && compatible?.state == "Advertised")
precondition(ModelService.decode(Data("{}".utf8), port: 8000) == nil)
print("Registry, PID control, protected inventory and model response checks passed")
precondition(Remote.valid("machine-01") && !Remote.valid("-oProxyCommand=test") && !Remote.valid("host; echo"))
precondition((try? Remote.read("../invalid-host")) == nil)
print("Remote alias validation passed")
let wslData = Data(#"{"system":"WSL2","kernel":"test","modules":[34359738368,34359738368]}"#.utf8)
let wslHardware = try JSONDecoder().decode(RemoteSnapshot.Hardware.self,from:wslData)
precondition(wslHardware.installed == 64 * 1024 * 1024 * 1024)
let missingHardware = try JSONDecoder().decode(RemoteSnapshot.Hardware.self,from:Data(#"{"system":"WSL2","kernel":"test"}"#.utf8))
precondition(missingHardware.installed == nil)
print("Installed RAM and unavailable Windows metadata passed")

func winJob(_ ticks:Int) throws -> RemoteSnapshot.Job {
    let data = Data("""
    {"identity":"windows:\(ticks)","pid":84,"name":"python","memory":65536,"elapsed":20,"gpuPercent":23,"engine":"Compute","dedicated":3145728,"localBytes":1048576}
    """.utf8)
    return try JSONDecoder().decode(RemoteSnapshot.Job.self,from:data)
}
let win = try winJob(1234)
precondition(win.trackable && win.usesGPU && win.windows && win.engine == "Compute")
let processRun = try registry.report("win",state:"running",remote:("workstation",win))
precondition(processRun.pid == nil && processRun.remotePID == 84 && processRun.remoteIdentity == "windows:1234")
precondition((try? registry.report("win",state:"running",remote:("workstation",try winJob(4567)))) == nil)
precondition((try? registry.report("invalid",state:"running",remote:("workstation",try winJob(0)))) == nil)
precondition((try? registry.control("win",resume:false,expected:0)) == nil)
print("Windows GPU fields, experiment binding, missing creation time and PID reuse checks passed")

let revision = String(repeating: "a", count: 40)
let hub = folder.appendingPathComponent(".cache/huggingface/hub")
let blob = hub.appendingPathComponent("blobs/shared")
try FileManager.default.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
try Data(repeating: 1, count: 16384).write(to: blob)
for model in ["Qwen3-8B","Qwen3-9B"] {
    let snapshot = hub.appendingPathComponent("models--org--" + model + "/snapshots/" + revision)
    try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: snapshot.appendingPathComponent("model.safetensors"), withDestinationURL: blob)
    if model.hasSuffix("9B") {
        try Data(#"{"weight_map":{"a":"model-00001-of-00002.safetensors"}}"#.utf8)
            .write(to: snapshot.appendingPathComponent("model.safetensors.index.json"))
    }
}
let catalog = ModelLibrary.scan(home: folder)
precondition(catalog.entries.count == 2 && catalog.sharedBytes > 0)
precondition(catalog.entries.allSatisfy { $0.family == "Qwen" && $0.shared == catalog.sharedBytes })
precondition(catalog.entries.last?.status == "Missing shard")
precondition(catalog.entries.first?.status == "Cached")
precondition((try? ModelSource.huggingFace.arguments("org/name",file:"../bad")) == nil)
precondition((try? ModelSource.ollama.arguments("-bad")) == nil)
let args = try ModelSource.huggingFace.arguments("org/name", file:"model-00001-of-00002.safetensors", revision:revision)
precondition(args.contains("--revision") && args.contains(revision))
print("Model family, shared storage, missing shard and download arguments passed")

let archiveFolder = URL(fileURLWithPath:String(cString:resolved)).appendingPathComponent("charts")
let winPoint = RunPoint(time:12345,job:win)
let trialKey = processRun.historyKey
do {
    let db = try RunHistory(folder:archiveFolder)
    try db.append(winPoint,key:trialKey)
    try db.append(RunPoint(time:12350,cpu:0),key:trialKey)
    try db.append(winPoint,key:"another")
    let active = try db.observe(processRun,.present)
    let missing = try db.observe(processRun,.absent)
    let disconnected = try db.observe(processRun,.unknown)
    let first = try db.observe(processRun,.absent)
    let gone = try db.observe(processRun,.absent)
    precondition(active == nil && missing == nil && disconnected == nil && first == nil && gone == "ended")
}
do {
    let db = try RunHistory(folder:archiveFolder)
    let restored = try db.load(trialKey)
    precondition(restored.count == 2 && restored[0].gpu == 23 && restored[0].vram == 1048576)
    precondition(restored[1].gpu == nil && restored[1].cpu == 0)
    let noRepeat = try db.observe(processRun,.absent)
    var failed = processRun
    failed.state = "failed"
    let failure = try db.observe(failed,.unknown)
    let repeated = try db.observe(failed,.unknown)
    precondition(noRepeat == nil && failure == "failed" && repeated == nil)
    var success = processRun
    success.id = "short"
    success.state = "completed"
    success.updated = Date()
    let finished = try db.observe(success,.unknown)
    precondition(finished == "completed")
    try db.clear(trialKey)
    let removed = try db.load(trialKey)
    let kept = try db.load("another")
    precondition(removed.isEmpty && kept == [winPoint])
}
print("Per-experiment archive, isolated deletion, disconnect handling and notification deduplication passed")

var alignedRun = processRun
alignedRun.startedAt = Date(timeIntervalSince1970:100)
alignedRun.finishedAt = Date(timeIntervalSince1970:280)
let seriesA = [
    RunPoint(time:110,gpu:10,vram:120,cpu:0,ram:200),
    RunPoint(time:120,gpu:30,vram:130,cpu:20,ram:250),
    RunPoint(time:150,gpu:50,vram:180,cpu:20,ram:210),
    RunPoint(time:160),
    RunPoint(time:170,gpu:90),
    RunPoint(time:270,gpu:95)
]
let chartA = RunComparison(run:alignedRun,points:seriesA)
precondition(chartA.elapsed == 180 && !chartA.approximate)
precondition(chartA.gpuCoverage == 40 && chartA.gpuMean == 35 && chartA.cpuMean == 17.5)
precondition(chartA.peakVRAM == 180 && chartA.peakRAM == 250)
precondition(chartA.samples.first?.time == 10 && chartA.nearest(5) == nil)
precondition(chartA.nearest(20)?.gpu == 30 && chartA.nearest(110) == nil && chartA.nearest(171) == nil)
alignedRun.startedAt = Date(timeIntervalSince1970:10000)
let chartB = RunComparison(run:alignedRun,points:[RunPoint(time:10020,gpu:45)])
precondition(chartB.nearest(20)?.gpu == 45 && chartB.gpuMean == nil)
alignedRun.startedAt = nil
alignedRun.finishedAt = nil
let legacyChart = RunComparison(run:alignedRun,points:seriesA)
precondition(legacyChart.approximate && legacyChart.samples.first?.time == 0 && legacyChart.elapsed == 160)
let emptyChart = RunComparison(run:alignedRun,points:[])
precondition(emptyChart.elapsed == nil && emptyChart.gpuMean == nil && emptyChart.peakVRAM == nil)
let queuedRun = try registry.report("timing",state:"queued")
let startedRun = try registry.report("timing",state:"running")
let closedRun = try registry.report("timing",state:"completed")
precondition(queuedRun.startedAt == nil && startedRun.startedAt != nil && closedRun.startedAt == startedRun.startedAt)
precondition(closedRun.finishedAt != nil && tracked.startedAt != nil && processRun.startedAt != nil)
print("Elapsed alignment, lifecycle dates, weighted averages, missing data, legacy and cursor tests passed")

do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let registry = Registry(root:root)
    let archive = TrainingArchive(root:root)
    let log = try JSONDecoder().decode(TrainingLog.self,from:Data(#"{"file":"run-123.wandb","wandbPath":"team/a/123","points":[{"step":1,"loss":0.5}]}"#.utf8))
    let a = CloudRun(path:"team/a/123",name:"same",state:"finished",created:123,heartbeat:nil,summary:log)
    let b = CloudRun(path:"team/b/123",name:"same",state:"finished",created:456,heartbeat:nil,summary:nil)
    try registry.replaceCloud([a,b,a])
    let before = try registry.combinedExperiments()
    precondition(before.count == 2 && before.first?.id == b.id)
    let local = try registry.importTraining(name:"same",host:"",path:"/logs/a",log:log)
    let remote = try registry.importTraining(name:"same",host:"workstation",path:"/mnt/d/b",log:log)
    let plain = try registry.report("plain",name:"same",state:"completed")
    try registry.replaceCloud([a,b])
    let merged = try Registry(root:root).combinedExperiments()
    precondition(merged.count == 3 && merged.contains { $0.id == plain.id && $0.cloud == nil })
    precondition(merged.contains { $0.cloud?.path == a.path && $0.id == remote.id })
    precondition(archive.cached(local)?.path == "/logs/a" && archive.cached(remote)?.host == "workstation")
    try archive.overrideCloud(plain,path:b.path)
    let explicit = try registry.combinedExperiments()
    precondition(explicit.count == 2 && explicit.contains { $0.id == plain.id && $0.cloud?.path == b.path })
    try archive.overrideCloud(plain,path:nil)
    precondition(archive.wandbPath(plain) == nil)
    try registry.storeCloudLog(log,for:a)
    precondition(registry.cloudLog(a)?.points.first?.loss == 0.5)
    var reused = remote
    reused.remotePID = 123
    precondition(archive.wandbPath(reused) == nil)
    try registry.replaceCloud([])
    let restored = try registry.combinedExperiments()
    precondition(restored.count == 3 && restored.allSatisfy { $0.cloud == nil })
    print("W&B cross-device merge, project isolation, offline history and original run preservation passed")
}

do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let store = Registry(root:root)
    let run = CloudRun(path:"org/lab/run",name:"test",state:"finished",created:20,heartbeat:100,summary:nil)
    func page(_ next:String?) throws -> CloudPage {
        let json = """
        {"runs":[],"cursor":\(next == nil ? "null" : "\"1500\""),"log":{"file":"W&B Cloud · history","wandbPath":"org/lab/run","parameters":{"epochs":"10"},"metricNames":["metric"],"points":[{"step":\(next == nil ? 1500 : 1),"metrics":{"metric":0.42}}]}}
        """
        return try JSONDecoder().decode(CloudPage.self,from:Data(json.utf8))
    }
    let count = try store.cacheHistory(run) { try page($0 == nil ? "1500" : nil) }
    precondition(count == 2)
    let cold = Registry(root:root)
    let cached = cold.storedCloudLog(run)!
    precondition(cached.parameters?["epochs"]=="10" && cached.points.map(\.step)==[1,1500])
    precondition(cached.projected("metric").last(0) == 0.42)
    _ = try cold.cacheHistory(run) { _ in fatalError("Unchanged run should not require a network call") }
    let changed = CloudRun(path:run.path,name:run.name,state:run.state,created:20,heartbeat:101,summary:nil)
    do {
        _ = try cold.cacheHistory(changed) { cursor in
            if cursor != nil { throw ResourceError("offline") }
            return try page("1500")
        }
        fatalError("Failed page was accepted")
    } catch { precondition(cold.storedCloudLog(run)?.points.count == 2) }
    print("W&B offline reopen, custom metrics, paging, retry and interrupted cache protection passed")
}

do {
    typealias Sample = Forecast.Sample
    func log(_ json:String) -> TrainingLog { try! JSONDecoder().decode(TrainingLog.self,from:Data(json.utf8)) }
    let at = Date(timeIntervalSince1970:stamp)
    precondition(Forecast.span(20) == "under a minute" && Forecast.span(12*60) == "12 min" && Forecast.span(80*60) == "1h 20m")
    precondition(Forecast.span(2*3600+10) == "2h" && Forecast.span(50*3600) == "2d 2h" && Forecast.span(-5) == "under a minute")
    precondition(Forecast.short(20) == "<1m" && Forecast.short(56*60) == "56m" && Forecast.short(80*60) == "1h 20m" && Forecast.short(7200) == "2h")

    // Budgets: explicit steps, epochs from the log, epochs from linked W&B settings, and none at all.
    let stepped = log(#"{"file":"a","totalSteps":1000,"totalEpochs":3,"points":[{"step":100,"elapsed":0,"loss":1},{"step":200,"elapsed":100,"loss":1},{"step":300,"loss":1}]}"#)
    let bySteps = Forecast.progress(stepped)!
    precondition(bySteps.basis == "steps" && bySteps.latest == 0.3 && bySteps.samples == [Sample(0,0.1),Sample(100,0.2)])
    let cloudy = log(#"{"file":"a","parameters":{"trainer.num_train_epochs":"2","max_steps":"-1"},"points":[{"step":5,"elapsed":10,"metrics":{"train/epoch":0.5}},{"step":9,"elapsed":30,"epoch":1.0},{"step":12,"elapsed":40}]}"#)
    let byEpochs = Forecast.progress(cloudy)!
    precondition(byEpochs.basis == "epochs" && byEpochs.latest == 0.5 && byEpochs.samples == [Sample(10,0.25),Sample(30,0.5)])
    let plain = log(#"{"file":"a","points":[{"step":5,"elapsed":10,"epoch":0.5},{"step":10,"elapsed":20,"epoch":1.0}]}"#)
    precondition(Forecast.progress(plain) == nil && Forecast.progress(plain,parameters:["epochs":"4"])?.latest == 0.25)
    // A step budget the log has already passed counts something else. Fall back, or give no answer.
    let passed = log(#"{"file":"a","totalSteps":8,"totalEpochs":4,"points":[{"step":10,"elapsed":20,"epoch":1.0}]}"#)
    precondition(Forecast.progress(passed)?.basis == "epochs")
    precondition(Forecast.progress(log(#"{"file":"a","totalSteps":8,"points":[{"step":10,"elapsed":20}]}"#)) == nil)

    // A steady pace keeps a quarter of the time left as its margin. A slowdown moves the estimate toward the recent pace.
    let steady = Forecast.estimate([Sample(0,0.1),Sample(100,0.2),Sample(200,0.3)],observed:at,basis:"steps")!
    precondition(abs(steady.remaining(at)!-700) < 1e-6 && abs(steady.margin!-175) < 1e-6 && steady.fraction == 0.3)
    precondition(steady.cadence == 100 && !steady.quiet(at.addingTimeInterval(600)) && steady.quiet(at.addingTimeInterval(601)))
    precondition(Forecast.estimate([Sample(0,0.1),Sample(1800,0.2)],observed:at,basis:"steps")!.quiet(at.addingTimeInterval(3600)) == false)
    let slowing = Forecast.estimate([Sample(0,0),Sample(100,0.4),Sample(200,0.5),Sample(300,0.6),Sample(400,0.7)],observed:at,basis:"steps")!
    precondition(abs(slowing.remaining(at)!-300) < 1e-6 && abs(slowing.margin!-225) < 1e-6)
    // Evaluation after every third reading is part of the rhythm, so the rest of the run pays for it too.
    let rhythm = (0...12).map { Sample(Double($0)*10+Double($0/3)*30,Double($0)*0.05) }
    let periodic = Forecast.estimate(rhythm,observed:at,basis:"steps")!
    precondition(abs(periodic.remaining(at)!-160) < 1e-6 && abs(periodic.margin!-80) < 1e-6)
    // One long pause is not expected again, but the margin allows for it.
    let interrupted = (0...12).map { Sample(Double($0)*10+($0 > 4 ? 600 : 0),Double($0)*0.05) }
    let once = Forecast.estimate(interrupted,observed:at,basis:"steps")!
    precondition(abs(once.remaining(at)!-80) < 1e-6 && abs(once.margin!-600) < 1e-6)
    // Only the stretch after a restart counts. One reading gives progress without a finish time.
    let restarted = Forecast.estimate([Sample(0,0.5),Sample(500,0.9),Sample(20,0.1),Sample(120,0.2)],observed:at,basis:"steps")!
    precondition(abs(restarted.remaining(at)!-800) < 1e-6)
    let single = Forecast.estimate([Sample(5,0.4)],observed:at,basis:"epochs")!
    precondition(single.finish == nil && single.fraction == 0.4 && single.remaining(at) == nil)
    precondition(Forecast.estimate([],observed:at,basis:"steps") == nil)
    let complete = Forecast.estimate([Sample(0,0.5),Sample(10,1.2)],observed:at,basis:"steps")!
    precondition(complete.fraction == 1 && complete.finish == at)
    // Readings without progress count as time the rest of the run may also spend.
    let stalled = Forecast.estimate([Sample(0,0),Sample(100,0.5),Sample(150,0.5),Sample(200,0.5)],observed:at,basis:"steps")!
    precondition(abs(stalled.remaining(at)!-200) < 1e-6 && abs(stalled.margin!-100) < 1e-6)
    print("Forecast budgets, pace windows, restarts, stalls and single readings passed")

    // The newest reading was logged `age` seconds before the log was read.
    let run = Experiment(id:"eta",name:"eta",state:"running",updated:at,startedAt:at.addingTimeInterval(-1000),progress:25)
    var aged = stepped
    aged.age = 40
    let entry = TrainingArchive.Entry(key:run.historyKey,host:"",path:"/x",log:aged,saved:at)
    let fromLog = Forecast.from(entry)!
    precondition(fromLog.observed == at.addingTimeInterval(-40) && abs(fromLog.finish!.timeIntervalSince(at)-(800-40)) < 1e-6)
    // Without elapsed times Bench's own readings supply the pace.
    let untimed = TrainingArchive.Entry(key:run.historyKey,host:"",path:"/x",
        log:log(#"{"file":"a","totalSteps":100,"points":[{"step":10,"loss":1},{"step":30,"loss":1}]}"#),saved:at)
    precondition(Forecast.from(untimed)! == Forecast(fraction:0.3,observed:at,finish:nil,margin:nil,basis:"steps"))
    var seen = [Sample]()
    Forecast.note(&seen,time:stamp-200,fraction:0.1)
    Forecast.note(&seen,time:stamp-150,fraction:0.1)
    Forecast.note(&seen,time:stamp,fraction:0.3)
    precondition(seen == [Sample(stamp-200,0.1),Sample(stamp,0.3)])
    precondition(abs(Forecast.from(untimed,observations:seen)!.remaining(at)!-700) < 1e-6)
    precondition(Forecast.from(TrainingArchive.Entry(key:"",host:"",path:"",log:plain,saved:at)) == nil)
    // A reported percentage alone assumes the average pace since the start.
    let reported = Forecast.reported(run)!
    precondition(reported.basis == "reported" && abs(reported.remaining(at)!-3000) < 1e-6)
    precondition(Forecast.reported(Experiment(id:"x",name:"x",state:"running",updated:at)) == nil)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let store = Registry(root:root)
    precondition(store.forecast(run) == reported)
    try TrainingArchive(root:root).save(run,log:aged,path:"/x",host:"")
    precondition(store.forecast(run)?.basis == "steps" && TrainingArchive(root:root).modified(run) != nil)
    var paused = run
    paused.state = "paused"
    precondition(store.forecast(paused) == nil)
    print("Forecast log age, observed pace, reported progress and cached lookup passed")

    typealias Action = ForecastAlerts.Action
    let finish = at.addingTimeInterval(7200), started = at.addingTimeInterval(-3600)
    var alerts = ForecastAlerts()
    precondition(alerts.plan(finish:finish,started:started,now:at,alive:true) ==
        [.schedule(.headsUp,finish.addingTimeInterval(-600)),.schedule(.overdue,finish.addingTimeInterval(180))])
    precondition(alerts.plan(finish:finish.addingTimeInterval(20),started:started,now:at.addingTimeInterval(60),alive:true).isEmpty)
    let later = finish.addingTimeInterval(900)
    precondition(alerts.plan(finish:later,started:started,now:at.addingTimeInterval(120),alive:true) ==
        [.schedule(.headsUp,later.addingTimeInterval(-600)),.schedule(.overdue,later.addingTimeInterval(180))])
    // Contact lost. Both notices fire on their own, then the run turns out to be still going.
    precondition(alerts.plan(finish:later,started:started,now:later.addingTimeInterval(200),alive:false).isEmpty)
    precondition(alerts.headsUpSent && alerts.overdueSent)
    let revised = later.addingTimeInterval(3600), back = later.addingTimeInterval(300)
    // Reconnection can confirm liveness before a fresh log supplies the revised ETA.
    precondition(alerts.plan(finish:later,started:started,now:back,alive:true).isEmpty)
    precondition(alerts.plan(finish:revised,started:started,now:back,alive:true) ==
        [.deliver(.revised),.schedule(.headsUp,revised.addingTimeInterval(-600)),.schedule(.overdue,revised.addingTimeInterval(180))])
    // Seen running past its estimate. The unconfirmed-finish notice keeps moving ahead instead of firing.
    var late = ForecastAlerts()
    late.headsUpSent = true
    precondition(late.plan(finish:at,now:at.addingTimeInterval(30),alive:true) == [.schedule(.overdue,at.addingTimeInterval(210))])
    precondition(late.plan(finish:at,now:at.addingTimeInterval(60),alive:true).isEmpty)
    precondition(late.plan(finish:at,now:at.addingTimeInterval(120),alive:true) == [.schedule(.overdue,at.addingTimeInterval(300))])
    // First estimate inside the last ten minutes, a short run, and a stale record with no contact.
    var near = ForecastAlerts()
    precondition(near.plan(finish:at.addingTimeInterval(300),started:started,now:at,alive:true) ==
        [.deliver(.headsUp),.schedule(.overdue,at.addingTimeInterval(480))])
    var brief = ForecastAlerts()
    precondition(brief.plan(finish:at.addingTimeInterval(900),started:at.addingTimeInterval(-300),now:at,alive:true) ==
        [.schedule(.overdue,at.addingTimeInterval(1080))])
    var stale = ForecastAlerts()
    let ancient = at.addingTimeInterval(-90000)
    precondition(stale.plan(finish:at.addingTimeInterval(-86400),started:ancient,now:at,alive:false) == [.cancel(.headsUp)])
    precondition(stale.plan(finish:at.addingTimeInterval(-86400),started:ancient,now:at.addingTimeInterval(5),alive:false).isEmpty)
    let coded = try JSONDecoder().decode(ForecastAlerts.self,from:JSONEncoder().encode(alerts))
    precondition(coded == alerts)
    print("Forecast notices: scheduling, drift, lost contact, revision, overrun and stale records passed")
}

// The pet's fire takes its color from the load, and keeps it through noise and at a threshold.
do {
    let began = Date(timeIntervalSince1970:stamp)
    func feed(_ chooser:inout FlameChooser,from:Int,seconds:Int,every step:Int = 2,_ load:(Int) -> Workload) -> [(at:Int,fuel:FlameFuel)] {
        stride(from:from,to:from+seconds,by:step).map { t in (t,chooser.update(load(t),at:began.addingTimeInterval(Double(t)))) }
    }
    func switches(_ seen:[(at:Int,fuel:FlameFuel)]) -> [Int] {
        zip(seen,seen.dropFirst()).filter { $0.fuel != $1.fuel }.map { $1.at }
    }
    // The first reading of a machine is taken at once, the most particular color first.
    for (load,fuel) in [(Workload(gpu:0.99,cpu:0.5,memory:0.95),FlameFuel.white),(Workload(gpu:0.5,cpu:0.3,memory:0.95),.violet),
                        (Workload(gpu:0.9,cpu:0.3,memory:0.5),.blue),(Workload(gpu:0.1,cpu:0.9,memory:0.4),.green),
                        (Workload(gpu:0.03,cpu:0.1,memory:0.4),.red),(Workload(gpu:0.4,cpu:0.3,memory:0.4),.amber),
                        (Workload(cpu:0.9,memory:0.5),.amber),(Workload(memory:0.96),.violet)] {
        var chooser = FlameChooser()
        precondition(chooser.update(load,at:began) == fuel)
    }
    // A load that sits on the threshold changes the color once at most.
    var hovering = FlameChooser()
    let onEdge = feed(&hovering,from:0,seconds:900) { Workload(gpu:$0 / 2 % 2 == 0 ? 0.71 : 0.79) }
    precondition(switches(onEdge).count <= 1)
    // A spike is not a change.
    var spiked = FlameChooser()
    let spikes = feed(&spiked,from:0,seconds:600) { Workload(gpu:$0 % 60 == 0 && $0 > 0 ? 1 : 0.4) }
    precondition(switches(spikes).isEmpty && spiked.fuel == .amber)
    // A real change is followed, after it has lasted and not before.
    var risen = FlameChooser()
    _ = feed(&risen,from:0,seconds:60) { _ in Workload(gpu:0.4) }
    let rise = feed(&risen,from:60,seconds:180) { _ in Workload(gpu:0.95) }
    precondition(switches(rise).count == 1 && risen.fuel == .blue)
    precondition(switches(rise)[0] - 60 >= Int(FlameChooser.settle) && switches(rise)[0] - 60 <= 90)
    // Leaving a color takes a clearly different load than entering it did.
    let stays = feed(&risen,from:240,seconds:300) { _ in Workload(gpu:0.66) }
    precondition(switches(stays).isEmpty)
    let falls = feed(&risen,from:540,seconds:240) { _ in Workload(gpu:0.35) }
    precondition(switches(falls).count == 1 && risen.fuel == .amber)
    // A load that really swings is followed no faster than the least time between two changes.
    var swinging = FlameChooser()
    let swings = switches(feed(&swinging,from:0,seconds:1800) { Workload(gpu:$0 / 90 % 2 == 0 ? 0.05 : 0.98,cpu:0.2) })
    precondition(swings.count >= 2 && zip(swings,swings.dropFirst()).allSatisfy { $1 - $0 >= Int(FlameChooser.dwell) })
    // No reading is not a reading of zero: the color holds while the machine cannot be read.
    var silent = FlameChooser()
    _ = feed(&silent,from:0,seconds:120) { _ in Workload(gpu:0.9,memory:0.4) }
    precondition(silent.fuel == .blue && switches(feed(&silent,from:120,seconds:100) { _ in Workload() }).isEmpty && silent.fuel == .blue)
    // A machine polled every fifteen seconds is followed too.
    var polled = FlameChooser()
    _ = feed(&polled,from:0,seconds:60,every:15) { _ in Workload(gpu:0.4) }
    let slow = feed(&polled,from:60,seconds:90,every:15) { _ in Workload(gpu:0.96) }
    precondition(switches(slow).count == 1 && polled.fuel == .blue)
    // Another machine starts from its own first reading.
    polled.retarget()
    precondition(polled.update(Workload(gpu:0.02,cpu:0.1),at:began.addingTimeInterval(151)) == .red)
    precondition(FlameFuel.blue.reason(Workload(gpu:0.954)) == "GPU busy at 95%" && FlameFuel.amber.reason(Workload(gpu:0.4)) == nil)
    // Little to do is entered under 30% of the busier of GPU and processor and left over 45%.
    var easy = FlameChooser()
    _ = feed(&easy,from:0,seconds:120) { _ in Workload(gpu:0.05,cpu:0.2) }
    precondition(easy.light)
    _ = feed(&easy,from:120,seconds:240) { _ in Workload(gpu:0.05,cpu:0.4) }
    precondition(easy.light)
    _ = feed(&easy,from:360,seconds:240) { _ in Workload(gpu:0.6,cpu:0.2) }
    precondition(!easy.light)
    _ = feed(&easy,from:600,seconds:240) { _ in Workload(gpu:0.36,cpu:0.2) }
    precondition(!easy.light && !FlameChooser().light)
    print("Flame color choice, hysteresis and dwell passed")
}

// Runs that wait for a machine: the plan an agent registers ahead of time, and the board that
// says where there is room.
do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let registry = Registry(root:root)
    let first = try registry.plan("sweep-1",name:"Sweep 1",host:.some("box"),vramMiB:16000,seconds:3*3600,owner:"agent-a")
    precondition(first.state == "queued" && first.startedAt == nil && first.plan?.host == "box" && first.plan?.gpus == 1)
    precondition(first.plan?.line == "15.6 GB on box · about 3h 0m" || first.plan?.line == "15.6 GB on box · about 3h")
    // Given again, only what is named changes, and its place in line is kept.
    let changed = try registry.plan("sweep-1",vramMiB:12288,priority:5)
    precondition(changed.plan?.vramMiB == 12288 && changed.plan?.host == "box" && changed.plan?.priority == 5)
    precondition(changed.plan?.registered == first.plan?.registered && changed.name == "Sweep 1" && changed.plan?.owner == "agent-a")
    let anywhere = try registry.plan("sweep-1",host:.some(nil))
    precondition(anywhere.plan?.host == nil)
    for bad in [{ try registry.plan("sweep-2",gpus:0) }, { try registry.plan("sweep-2",vramMiB:0) },
                { try registry.plan("sweep-2",host:.some("not a host")) }, { try registry.plan("sweep 2") },
                { try registry.plan("sweep-2",seconds:5) }, { try registry.plan("sweep-2",priority:101) }] {
        do { _ = try bad(); preconditionFailure("an invalid plan was taken") } catch {}
    }
    let kept = try registry.experiments()
    precondition(kept.count == 1)
    // Starting keeps the plan, and a started run is no longer planned.
    let started = try registry.report("sweep-1",state:"running")
    precondition(started.plan?.vramMiB == 12288 && started.startedAt != nil)
    do { _ = try registry.plan("sweep-1",vramMiB:1000); preconditionFailure("a started run was planned again") } catch {}
    // A waiting run that is withdrawn is a cancelled one.
    try registry.plan("sweep-3")
    let withdrawn = try registry.report("sweep-3",state:"cancelled")
    precondition(withdrawn.state == "cancelled" && withdrawn.finishedAt != nil)

    let now = Date(timeIntervalSince1970:1_800_000_000)
    func snapshot(_ gpus:String,_ jobs:String = "[]") throws -> RemoteSnapshot {
        try JSONDecoder().decode(RemoteSnapshot.self,from:Data(#"{"host":"h","cpu":10,"ram":64000000000,"ramUsed":8000000000,"disk":900000000000,"diskFree":400000000000,"gpus":\#(gpus),"jobs":\#(jobs),"timestamp":1800000000}"#.utf8))
    }
    // One 24 GB card, most of it held by a tracked run that is expected to end in two hours.
    let box = try snapshot(#"[{"name":"RTX 4090","utilization":96,"used":20000,"total":24564,"temperature":70}]"#,
                           #"[{"identity":"boot-1","pid":100,"name":"python","memory":1,"gpuMiB":19000,"elapsed":3600},{"identity":"boot-2","pid":7,"name":"Xorg","memory":1,"gpuMiB":90,"elapsed":9}]"#)
    // Two idle 12 GB cards.
    let spare = try snapshot(#"[{"name":"A","utilization":0,"used":4,"total":12288,"temperature":30},{"name":"B","utilization":1,"used":6,"total":12288,"temperature":30}]"#)
    var holder = Experiment(id:"holder",name:"ViT fine-tune",state:"running",updated:now)
    holder.remoteHost = "box"; holder.remotePID = 100; holder.remoteIdentity = "boot-1"
    let ends = Forecast(fraction:0.5,observed:now,finish:now.addingTimeInterval(7200),margin:600,basis:"steps")
    func waiting(_ id:String,_ host:String?,_ vram:Int?,gpus:Int = 1,priority:Int = 0,at:Double = 0) -> Experiment {
        var run = Experiment(id:id,name:id,state:"queued",updated:now)
        var plan = RunPlan(registered:now.addingTimeInterval(at))
        plan.host = host; plan.vramMiB = vram; plan.gpus = gpus; plan.priority = priority
        run.plan = plan
        return run
    }
    let both = [Capacity.Reading(host:"box",snapshot:box),Capacity.Reading(host:"spare",snapshot:spare)]
    var board = Capacity.board(both,runs:[holder,waiting("big","box",16000),waiting("small",nil,4000,at:1),waiting("whole","box",nil,at:2),
                                          waiting("huge",nil,30000,at:3),waiting("pair",nil,10000,gpus:2,at:4),waiting("many",nil,1000,gpus:3,at:5)],
                               forecasts:["holder":ends],now:now)
    precondition(board.machines.count == 2 && board.machines[0].gpus[0].freeMiB == 4564 && !board.machines[0].gpus[0].idle)
    // The desktop's few megabytes are not an occupant. The tracked run is, with its expected end.
    precondition(board.machines[0].occupants.count == 1 && board.machines[0].occupants[0].run == "holder")
    precondition(board.machines[0].occupants[0].finish == ends.finish && board.machines[1].gpus.allSatisfy(\.idle))
    func entry(_ id:String) -> Capacity.Entry { board.queue.first { $0.run == id }! }
    precondition(board.queue.map(\.run) == ["big","small","whole","huge","pair","many"] && entry("big").position == 1)
    // Too big for what is free now: it waits for the run that holds the card, and says when.
    precondition(entry("big").fits == nil && entry("big").waitsFor == "holder" && entry("big").expected == ends.finish)
    precondition(entry("big").line == "Waits for ViT fine-tune on box, expected to end in about 2h 0m (±10 min)."
                 || entry("big").line.hasPrefix("Waits for ViT fine-tune on box, expected to end in about 2h"))
    // A run further back that fits goes where it wastes least: the tight room on the busy card.
    precondition(entry("small").fits == Capacity.Slot(host:"box",gpus:[0]) && entry("small").line.hasPrefix("Fits now on box, GPU 0 (4.5 GB free)"))
    // A run that wants a card to itself is behind the small one that was shown the room first.
    precondition(entry("whole").fits == nil && entry("whole").waitsFor == "small" && entry("whole").expected == nil)
    precondition(entry("whole").line == "Waits behind small on box, which is ahead in line and has not started.")
    // More than any card has: waiting will not help, and it says so.
    precondition(entry("huge").fits == nil && entry("huge").waitsFor == nil && entry("huge").line.contains("largest GPU"))
    precondition(entry("pair").fits == Capacity.Slot(host:"spare",gpus:[0,1]))
    precondition(entry("many").fits == nil && entry("many").line.contains("3 GPUs"))
    // Alone in line, the run that wants a card to itself waits for the card to empty.
    board = Capacity.board(both,runs:[holder,waiting("whole","box",nil)],forecasts:["holder":ends],now:now)
    precondition(entry("whole").fits == nil && entry("whole").waitsFor == "holder" && entry("whole").expected == ends.finish)
    // Two runs cannot be shown the same room: the first in line takes it.
    board = Capacity.board(both,runs:[waiting("late","spare",10000,gpus:2,at:9),waiting("urgent","spare",10000,priority:9,at:10)],now:now)
    precondition(board.queue.map(\.run) == ["urgent","late"] && entry("urgent").fits?.gpus == [1] && entry("late").fits == nil)
    precondition(entry("late").waitsFor == "urgent" && entry("late").line.hasPrefix("Waits behind urgent on spare"))
    // A machine that could not be read is said to be so, and nothing is assumed about it.
    board = Capacity.board([Capacity.Reading(host:"down",snapshot:nil,error:"timed out")],runs:[waiting("there","down",1000),waiting("else","other",1000,at:1)],now:now)
    precondition(board.machines[0].error == "timed out" && entry("there").line == "down could not be read: timed out.")
    precondition(entry("else").line == "other was not read.")
    // A run that has just started from its plan holds its room before its process shows up.
    var fresh = waiting("fresh","spare",10000)
    fresh.state = "running"; fresh.startedAt = now.addingTimeInterval(-60)
    board = Capacity.board(both,runs:[fresh,waiting("pair",nil,10000,gpus:2,at:1)],now:now)
    precondition(entry("pair").fits == nil)
    fresh.startedAt = now.addingTimeInterval(-3600)
    board = Capacity.board(both,runs:[fresh,waiting("pair",nil,10000,gpus:2,at:1)],now:now)
    precondition(entry("pair").fits == Capacity.Slot(host:"spare",gpus:[0,1]))
    // An old queued record without a plan asks for a card to itself, on any machine.
    board = Capacity.board(both,runs:[Experiment(id:"bare",name:"bare",state:"queued",updated:now)],now:now)
    precondition(entry("bare").fits?.host == "spare" && entry("bare").plan.vramMiB == nil)
    let json = String(decoding:try JSONEncoder().encode(board),as:UTF8.self)
    precondition(json.contains("\"queue\"") && json.contains("\"freeMiB\""))
    // A PC that runs Linux inside Windows: the run is a Linux process with no GPU memory of its
    // own to show, the memory is under the Windows process that is the Linux machine, and the
    // desktop's own figures do not add up and are left out.
    let pc = try JSONDecoder().decode(RemoteSnapshot.self,from:Data(#"{"host":"h","cpu":10,"ram":32000000000,"ramUsed":8000000000,"disk":900000000000,"diskFree":400000000000,"hardware":{"system":"WSL2","kernel":"k"},"gpus":[{"name":"RTX 4090","utilization":99,"used":16820,"total":24564,"temperature":70}],"jobs":[{"identity":"boot-7","pid":300,"name":"python","memory":1,"elapsed":100}],"windows":{"host":"PC","drive":"C:","cpu":14,"ram":64000000000,"ramUsed":20000000000,"disk":1,"diskFree":1,"threads":32,"jobs":[{"identity":"windows:1","pid":900,"name":"vmwp","memory":1,"gpuMiB":14000,"elapsed":10,"gpuPercent":60},{"identity":"windows:2","pid":901,"name":"NVIDIA Overlay","memory":1,"gpuMiB":17832,"elapsed":10,"gpuPercent":0},{"identity":"windows:3","pid":902,"name":"game","memory":1,"gpuMiB":900,"elapsed":10,"gpuPercent":30}]},"timestamp":1800000000}"#.utf8))
    var inside = Experiment(id:"inside",name:"Tuning in Linux",state:"running",updated:now)
    inside.remoteHost = "pc"; inside.remotePID = 300; inside.remoteIdentity = "boot-7"
    board = Capacity.board([Capacity.Reading(host:"pc",snapshot:pc)],runs:[inside,waiting("next","pc",20000)],forecasts:["inside":ends],now:now)
    precondition(board.machines[0].occupants.map(\.name) == ["vmwp","game"] && board.machines[0].gpus[0].freeMiB == 7744)
    precondition(board.machines[0].occupants[0].run == "inside" && board.machines[0].occupants[0].assumed == true)
    precondition(entry("next").fits == nil && entry("next").waitsFor == "inside" && entry("next").expected == ends.finish)
    // Untracked, the same memory is nobody's that Bench knows, and nothing is promised.
    board = Capacity.board([Capacity.Reading(host:"pc",snapshot:pc)],runs:[waiting("next","pc",20000)],now:now)
    precondition(board.machines[0].occupants[0].run == nil && entry("next").waitsFor == nil && entry("next").line.contains("2 processes Simmer does not track"))
    // A machine that does not answer is asked less and less often, and never given up on.
    precondition([0,1,2,3,4,9,-1].map { Remote.pause(afterFailures:$0) } == [60,120,240,480,600,600,60])
    print("Run plans, queue order and the capacity board passed")
}
