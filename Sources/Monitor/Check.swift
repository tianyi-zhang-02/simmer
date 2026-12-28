import AppKit
import SwiftUI
import WidgetCore

func chartFixture() -> [RunPoint] {
    let base = Date().timeIntervalSince1970 - 1800
    return (0...120).compactMap { i -> RunPoint? in
        if (56...61).contains(i) { return nil }
        let x = Double(i)
        let active = min(1,x/12,(120-x)/6)
        let gpu = (84+6*sin(x*0.32)+7*cos(x*2.7))*active
        let cpu = 16+7*cos(x*0.42)+5*sin(x*0.91)
        return RunPoint(time:base+x*15,gpu:gpu,vram:(12+floor(x/35))*active*1073741824,
                        cpu:cpu,ram:(3+x/75+0.1*sin(x*0.2))*1073741824)
    }
}

func trainingFixture(_ i:Int) -> TrainingLog? {
    let count = [120,96,108,85][i]
    var rows = [[String:Any]]()
    let rate = [0.00003,0.00005,0.0001,0.00015][i]
    for n in 0...count {
        let x = Double(n), k = Double(i)
        let noise = 0.05*sin(x*1.7+k)+0.025*cos(x*0.61)
        let loss = (2.0-0.15*k)*exp(-x/(24+4*k))+0.24+k*0.11+noise
        let acc = 0.38+(0.53-k*0.045)*(1-exp(-x/28))+noise*0.32
        let lr = rate*min(1,x/8)*(1-x/Double(count))
        var row:[String:Any] = ["step":n*10,"elapsed":x*15,"loss":loss,"accuracy":acc,"lr":lr]
        if n%8 == 0 { row["evalLoss"] = loss+0.12; row["evalAccuracy"] = acc-0.04 }
        rows.append(row)
    }
    let obj:[String:Any] = ["file":"metrics.jsonl","model":["Qwen3-8B","Qwen3-8B","Gemma 3 4B","Llama 3.2 3B"][i],"batch":8 << i,"learningRate":rate,"points":rows]
    return try? JSONDecoder().decode(TrainingLog.self,from:JSONSerialization.data(withJSONObject:obj))
}

func comparisonFixtures() -> [Experiment] {
    (0..<(CommandLine.arguments.contains("--four") ? 4 : 3)).map { i in
        let start = 800000000 + 6000*i
        let end = start + [1800,1440,1620,1155][i]
        let data = Data("""
        {"id":"sample-\(i)","name":"Batch size \(8 << i) · preview","state":"completed","updated":\(end),"startedAt":\(start),"finishedAt":\(end),"remoteHost":"workstation","remotePID":1234,"remoteIdentity":"windows:123"}
        """.utf8)
        return try! JSONDecoder().decode(Experiment.self,from:data)
    }
}

// Running experiments for the finish-estimate layout: one reported and current, one remote
// and out of contact, one almost done.
func forecastFixtures() -> [Experiment] {
    let now = Int(Date().timeIntervalSince1970)
    return ["Policy tuning · preview","Reward model · preview","Adapter sweep · preview"].enumerated().map { i,name in
        let remote = i == 1 ? #","remoteHost":"workstation","remotePID":4321,"remoteIdentity":"99""# : ""
        let data = Data(#"{"id":"forecast-\#(i)","name":"\#(name)","state":"running","updated":\#(now-978307200-20),"startedAt":\#(now-978307200-3600)\#(remote)}"#.utf8)
        return try! JSONDecoder().decode(Experiment.self,from:data)
    }
}

func comparisonSeries(_ key:String) -> [RunPoint] {
    guard let run = comparisonFixtures().first(where:{ $0.historyKey == key }),
          let i = Int(run.id.suffix(1)), let start = run.startedAt, let finish = run.finishedAt else { return [] }
    var result = [RunPoint]()
    let count = Int(finish.timeIntervalSince(start)/15)
    for j in 0...count {
        if i == 0 && (48...52).contains(j) { continue }
        let t = Double(j), k = Double(i)
        let warm = min(1,t/9,Double(count-j)/5)
        let gpu = (62+9*k+6*sin(t*0.24+k)+4*sin(1.2*t))*warm
        let cpu = 16+7*k+5*sin(t*0.17+k)+3*cos(t*0.95)
        let vram = (7+4*k+floor(t/45))*warm*1073741824
        let ram = (3+1.5*k+t/58+0.15*cos(t*0.4))*1073741824
        result.append(RunPoint(time:start.timeIntervalSince1970+t*15,gpu:gpu,vram:vram,cpu:cpu,ram:ram))
    }
    return result
}

extension Delegate {
    func check() {
        // A picture must not depend on where the owner's pointer happens to be, and a stray click
        // on a window of the check must not change what it shows. The check drives its windows
        // through the model and never through events.
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate, .leftMouseDown, .leftMouseUp,
                                                    .leftMouseDragged, .rightMouseDown, .rightMouseUp, .scrollWheel]) { _ in nil }
        var sample = Snapshot()
        sample.values[.memory] = 0.42
        let series = [0.0,60,400,460].map { DeviceReading(Point(sample,date:Date(timeIntervalSince1970:$0))) }
        let trace = Trace(series,key:\.memory,start:0,end:480,gap:125)
        precondition(trace.groups.count == 2 && trace.closest(230) == nil && trace.closest(62)?.y == 42)
        var dense = [DeviceReading]()
        for i in 0..<5000 {
            sample.values[.memory] = i == 3777 ? 1 : 0.4
            dense.append(DeviceReading(Point(sample,date:Date(timeIntervalSince1970:Double(i)))))
        }
        let reduced = Trace(dense,key:\.memory,start:0,end:5000,gap:125)
        precondition(reduced.groups[0].count < 2405 && reduced.groups[0].contains { $0.y == 100 })
        precondition(reduced.closest(3776)?.y == 40)
        print("Chart gaps, peak preservation and cursor lookup passed")
        let log = Events()
        log.connection("test",true)
        log.connection("test",false)
        log.connection("test",false)
        log.connection("test",true)
        precondition(log.entries.count == 2 && log.entries.last?.warning == true && !log.entries[0].warning)
        for _ in 0..<2 { log.state("test","ram",true,"pressure","normal",after:3) }
        precondition(log.entries.count == 2)
        log.state("test","ram",true,"pressure","normal",after:3)
        precondition(log.entries.count == 3)
        print("Disconnect, recovery, deduplication and sustained alert checks passed")
        var attempts = 0
        let restoring = Downloads { job in
            attempts += 1
            return (URL(fileURLWithPath:"/bin/sh"),["-c",attempts == 1 ? "exit 75" : "exit 0"])
        }
        restoring.enqueue(Transfer(source:.ollama,name:"reconnect"))
        let stopped = Downloads { _ in (URL(fileURLWithPath:"/bin/sh"),["-c","exit 75"]) }
        stopped.enqueue(Transfer(source:.ollama,name:"stop"))
        DispatchQueue.main.asyncAfter(deadline:.now()+0.06) { stopped.cancel(stopped.jobs[0].id) }
        let queue = Downloads { job in
            switch job.name {
            case "cancel": return (URL(fileURLWithPath: "/bin/sleep"), ["8"])
            case "fail": return (URL(fileURLWithPath: "/usr/bin/false"), [])
            default: return (URL(fileURLWithPath: "/usr/bin/true"), [])
            }
        }
        for name in ["cancel","fail","ok","ok"] { queue.enqueue(Transfer(source: .ollama, name: name)) }
        queue.cancel(queue.jobs[0].id)
        if CommandLine.arguments.contains("--check-pet") {
            // Every mood of the pet on one sheet, in both appearances.
            for dark in [false,true] {
                let renderer = ImageRenderer(content:PetView.sheet(dark:dark))
                renderer.scale = 2
                guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data:tiff),
                      let png = bitmap.representation(using:.png,properties:[:]) else { exit(9) }
                try! png.write(to:URL(fileURLWithPath:dark ? ".build/pet-dark.png" : ".build/pet-light.png"))
            }
            // Stills cannot show how it moves, so ten seconds of it are written out as well.
            guard PetSheet.reel(to:URL(fileURLWithPath:".build/pet-motion.gif"),dark:true,colors:PetView.paper(dark:true)) else { exit(9) }
            // And as long again of it being teased: blown on, stroked, and poked until it turns its back.
            guard PetSheet.reel(to:URL(fileURLWithPath:".build/pet-play.gif"),dark:true,colors:PetView.paper(dark:true),teased:true) else { exit(9) }
            // And the fire going through everything it burns, with the change from each to the next.
            guard PetSheet.reel(to:URL(fileURLWithPath:".build/pet-fuel.gif"),dark:true,colors:PetView.paper(dark:true),fueled:true) else { exit(9) }
            print("Pet moods rendered")
        }
        let first = Point(sampler.sample(config, detailed: true))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            precondition(restoring.jobs[0].state == "Finished" && attempts == 2)
            precondition(stopped.jobs[0].state == "Cancelled")
            print("Reconnect retry and cancellation checks passed")
            print("Transfer fixture", queue.jobs.map(\.state))
            precondition(queue.jobs.map(\.state) == ["Cancelled","Failed","Finished"])
            var snapshot = self.sampler.sample(self.config, detailed: true)
            if Connections.demo {
                // Stand-ins for the owner's own apps and load.
                snapshot.apps = [("/System/Applications/Utilities/Terminal.app",2_310_000_000),("/System/Applications/Preview.app",1_480_000_000),
                                 ("/System/Applications/Notes.app",620_000_000)].map { AppUsage(id:$0.0,bytes:$0.1) }
                snapshot.processes = Demo.processes
                snapshot.values = [.cpu:0.23,.memory:0.58,.gpu:0.31,.swap:0]
                snapshot.thermal = .nominal
            }
            print(snapshot.values, snapshot.apps.count)
            self.capture(.dark, snapshot) {
                self.capture(.light, snapshot) {
                    let saved = (try? self.history.load(hours: 1, readOnly: true)) ?? []
                    self.checkReload(snapshot)
                    let pages = {
                        self.model.sample = snapshot
                        self.model.points = Connections.demo ? Demo.history(to: snapshot) : saved + [first, Point(snapshot)]
                        self.openDashboard()
                        if CommandLine.arguments.contains("--check-reduced") {
                            precondition(self.dashboard?.alphaValue == 1)
                        }
                        self.checkPage(0)
                    }
                    // Seeded after the size checks above, which describe the widget without a run line.
                    guard CommandLine.arguments.contains("--check-forecast") else { return pages() }
                    self.remote.runs = forecastFixtures()
                    RunForecasts.shared.seed(self.remote.runs)
                    self.capture(.dark, snapshot, name:"widget-forecast-dark") {
                        self.capture(.light, snapshot, name:"widget-forecast", done:pages)
                    }
                }
            }
        }
    }

    @MainActor private func checkPage(_ index: Int) {
        if index == 7 { dashboard?.appearance = NSAppearance(named: .darkAqua) }
        if index == 0 { dashboard?.appearance = NSAppearance(named: .aqua) }
        // The site is dark, so its pictures are taken with every page in the dark look.
        if CommandLine.arguments.contains("--check-dark") { dashboard?.appearance = NSAppearance(named: .darkAqua) }
        model.page = index >= 9 ? 3 : index == 6 ? 4 : index == 7 ? 0 : index == 8 ? 5 : min(index, 3)
        model.resourceTab = index >= 9 ? 1 : min(2, max(0, index - 3))
        if (index == 10 || index == 16) && CommandLine.arguments.contains("--check-meters") {
            if index == 16 { dashboard?.appearance = NSAppearance(named:.aqua) }
            let disk = Drive.shown().first!.destination
            model.downloads.configure(QueueLimits(parallel:4,totalMB:20))
            let names = ["Qwen3-8B","Gemma 3 · 4B","Whisper large-v3","Llama 3.2 · 3B"]
            model.downloads.jobs = names.enumerated().map { i,name in
                Transfer(source:.huggingFace,name:name,disk:disk,state:i == 3 ? "Paused" : "Downloading",boosted:i == 0)
            }
            if index == 16 { model.downloads.expandedTask = model.downloads.jobs[0].id }
            let now = ProcessInfo.processInfo.systemUptime
            for (i,(done,total,speed)) in [(5440,16400,14),(3200,8100,3),(2510,3090,3),(1100,6430,0)].enumerated() {
                for t in [4,0] {
                    let line = "BENCH_BYTES \((done-speed*t)*1000000) \(total*1000000) model"
                    model.downloads.updateMeter(ByteProgress(line)!,index:i,now:now-Double(t))
                }
            }
        } else if index == 11 && CommandLine.arguments.contains("--check-meters") {
            model.downloads.jobs = []
        }
        if index == 16 { model.downloads.page = 1 }
        else if index >= 12 {
            model.downloads.machine = Connections().selected
            model.resourceTab = index == 12 ? 1 : 2
            model.downloads.page = 0
        } else if index >= 9 { model.downloads.page = index - 9 }
        DispatchQueue.main.asyncAfter(deadline: .now() + (index >= 12 ? 3.0 : index == 0 ? 2.1 : 0.85)) {
            guard let view = self.dashboard?.contentView, self.dashboard?.isVisible == true, self.dashboard?.alphaValue == 1,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/page-\(index).png"))
            print("Dashboard", index, view.bounds.size)
            self.shareable("page \(index)", rep)
            if index == 7 && !self.remote.selected.isEmpty, let card = self.host {
                @MainActor func press(_ x:CGFloat) {
                    let point = NSPoint(x:card.bounds.width*x,y:card.isFlipped ? 69 : card.bounds.height-69)
                    self.window.activate(at:card.convert(point,to:nil))
                }
                @MainActor func save(_ name:String) {
                    guard let image = card.bitmapImageRepForCachingDisplay(in:card.bounds) else { exit(1) }
                    card.cacheDisplay(in:card.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/"+name+".png"))
                }
                press(0.84)
                guard self.remote.widgetRemote, !self.remote.windows else { print("Remote switch failed"); exit(5) }
                self.config.theme = .dark
                self.show(self.model.sample)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
                    save("widget-remote")
                    if self.remote.snapshot?.windows != nil {
                        let linuxKey = self.remote.historyHost
                        press(0.5)
                        guard self.remote.windows, self.remote.live, linuxKey != self.remote.historyHost,
                              RemoteRecorder.shared.live[linuxKey]?.last?.memory != nil,
                              RemoteRecorder.shared.live[self.remote.historyHost]?.last?.memory != nil
                            else { print("Windows switch failed"); exit(6) }
                        print("Both history streams live, Windows jobs:",self.remote.displayed?.jobs.count ?? 0)
                    }
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
                        if self.remote.windows { save("widget-windows") }
                        press(0.16)
                        guard !self.remote.widgetRemote else { print("Local switch failed"); exit(5) }
                        print("Widget round trip OK, live:",self.remote.available)
                        self.checkPage(8)
                    }
                }
                return
            }
            if index == 3 && CommandLine.arguments.contains("--check-compare") {
                if CommandLine.arguments.contains("--four") { self.dashboard?.appearance = NSAppearance(named:.darkAqua) }
                if !CommandLine.arguments.contains("--check-cloud") { self.model.comparing = true }
                DispatchQueue.main.asyncAfter(deadline:.now()+1.0) {
                    guard let sheet = self.dashboard?.attachedSheet?.contentView,let image = sheet.bitmapImageRepForCachingDisplay(in:sheet.bounds) else { exit(8) }
                    sheet.cacheDisplay(in:sheet.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/compare.png"))
                    self.shareable("the comparison sheet", image)
                    print("Comparison sheet",sheet.bounds.size)
                    self.model.comparing = false
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
                        self.dashboard?.close()
                        NSApp.terminate(nil)
                    }
                }
            } else if index == 3 && CommandLine.arguments.contains("--check-track") {
                // The two places a thing is picked from a list rather than typed from memory:
                // the hosts offered for connecting, then the processes offered for tracking.
                @MainActor func picture(_ view: NSView?, _ name: String, _ what: String, _ code: Int32) {
                    guard let view, let image = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { exit(code) }
                    view.cacheDisplay(in:view.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/" + name + ".png"))
                    self.shareable(what, image)
                    print(what,view.bounds.size)
                }
                self.remote.choosing = true
                DispatchQueue.main.asyncAfter(deadline:.now()+0.9) {
                    let popover = NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") }
                    picture(popover?.contentView,"add-remote","the host list",10)
                    self.remote.choosing = false
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
                        self.model.pageAction = .trackRun
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.9) {
                            picture(self.dashboard?.attachedSheet?.contentView,"track","the track sheet",11)
                            self.dashboard?.close()
                            NSApp.terminate(nil)
                        }
                    }
                }
            } else if index == 3 && CommandLine.arguments.contains("--check-machine") {
                // A connected machine's own page: its readings, its history and its processes. The
                // machine is put in front without being selected, which would write a setting.
                let host = Demo.hosts[0]
                self.remote.selected = host
                self.model.page = 5
                DispatchQueue.main.asyncAfter(deadline:.now()+1.3) {
                    guard let view = self.dashboard?.contentView, let image = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { exit(14) }
                    view.cacheDisplay(in:view.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/machine.png"))
                    self.shareable("the machine page", image)
                    print("Machine page",view.bounds.size)
                    self.dashboard?.close()
                    NSApp.terminate(nil)
                }
            } else if index == 3 && CommandLine.arguments.contains("--check-queue") {
                // A waiting run's line, opened: what it asks for and where it stands.
                self.model.focusRun = Demo.runs.first { $0.state == "queued" }?.historyKey
                DispatchQueue.main.asyncAfter(deadline:.now()+0.9) {
                    guard let view = self.dashboard?.contentView, let image = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { exit(13) }
                    view.cacheDisplay(in:view.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/queue.png"))
                    self.shareable("the waiting run", image)
                    print("Waiting run",view.bounds.size)
                    self.dashboard?.close()
                    NSApp.terminate(nil)
                }
            } else if index == 3 && CommandLine.arguments.contains("--check-charts") {
                let data = Data(#"{"id":"check-charts","name":"Training run · preview","state":"completed","updated":0,"remoteHost":"workstation","remotePID":1234,"remoteIdentity":"windows:123"}"#.utf8)
                self.model.historyRun = try! JSONDecoder().decode(Experiment.self,from:data)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.95) {
                    guard let sheet = self.dashboard?.attachedSheet?.contentView,let image = sheet.bitmapImageRepForCachingDisplay(in:sheet.bounds) else { exit(7) }
                    sheet.cacheDisplay(in:sheet.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/experiment-chart.png"))
                    self.shareable("the experiment chart", image)
                    print("Experiment history sheet",sheet.bounds.size)
                    self.model.historyRun = nil
                    self.checkPage(4)
                }
            } else if index == 0 && CommandLine.arguments.contains("--check-appearance") {
                self.model.settingsOpen = true
                DispatchQueue.main.asyncAfter(deadline:.now()+0.7) {
                    guard let sheet = self.dashboard?.attachedSheet?.contentView,
                          let image = sheet.bitmapImageRepForCachingDisplay(in:sheet.bounds) else { exit(4) }
                    sheet.cacheDisplay(in:sheet.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/appearance.png"))
                    self.shareable("the settings sheet", image)
                    self.model.settingsOpen = false
                    self.model.appearance.palette = ["8759C6","D55E76","168D87"]
                    self.checkPage(1)
                }
            } else if index == 10 && CommandLine.arguments.contains("--check-meters") {
                self.checkPage(16)
            } else if index == 16 {
                self.dashboard?.appearance = NSAppearance(named:.darkAqua)
                self.model.downloads.expandedTask = nil
                self.checkPage(11)
            } else if index == 13 {
                let host = self.model.downloads.machine
                DispatchQueue.global().async {
                    guard let inventory = try? MachineLibrary.scan(host),
                          let target = inventory.drives.last(where: { $0.writable }) else { exit(2) }
                    DispatchQueue.main.async {
                        let testCopy = CommandLine.arguments.contains("--check-copy")
                        if testCopy, let entry = inventory.entries.first(where: { $0.hasWeights }),
                           let source = inventory.drives.first(where: { $0.root == entry.drive }),
                           let local = Drive.list().first?.destination {
                            let origin = Origin(entry:entry,disk:source,host:host)
                            let job = Transfer(source:entry.source,name:entry.name,host:"",disk:local,origin:origin)
                            let (_,data) = try! origin.process(job)
                            let request = try! JSONSerialization.jsonObject(with:data) as! [String:Any]
                            var info = stat()
                            precondition(stat(local.root,&info)==0 && request["device"] as? String == String(info.st_dev))
                            precondition(request["mode"] as? String == "send")
                            self.model.downloads.present(job)
                        } else {
                            self.model.downloads.present(Transfer(source:.huggingFace, name:"", host:host, disk:target))
                        }
                        DispatchQueue.main.asyncAfter(deadline:.now()+2.5) {
                            guard let sheet = self.dashboard?.attachedSheet?.contentView,
                                  let image = sheet.bitmapImageRepForCachingDisplay(in:sheet.bounds) else { exit(3) }
                            sheet.cacheDisplay(in:sheet.bounds,to:image)
                            try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:testCopy ? ".build/page-15.png" : ".build/page-14.png"))
                            self.model.downloads.presenting = false
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
                                self.dashboard?.close()
                                NSApp.terminate(nil)
                            }
                        }
                    }
                }
            } else if index == 11 && !CommandLine.arguments.contains("--remote-library") {
                self.dashboard?.close()
                precondition(!self.model.active)
                NSApp.terminate(nil)
            } else { self.checkPage(index == 7 && !CommandLine.arguments.contains("--connect") ? 9 : index + 1) }
        }
    }

    private func checkReload(_ snapshot: Snapshot) {
        file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func save(_ json: String) {
            try! Data(json.utf8).write(to: file, options: .atomic)
            reload()
            show(snapshot)
        }
        save(#"{"widgetStyle":"card","sections":["summary","rings"],"scale":1.5,"rings":["gpu"]}"#)
        precondition(!invalid && window.frame.width == 465 && window.frame.height < 410)
        save("{")
        precondition(invalid && config.rings == [.gpu])
        save("{}")
        precondition(!invalid && config == Config() && window.frame.width == 176)
        save(#"{"widgetStyle":"card"}"#)
        precondition(!invalid && window.frame.width == 310)
        save("{}")
        print("Reload, scaling and recovery passed")
    }

    private func capture(_ theme: Theme, _ snapshot: Snapshot, name: String? = nil, done: @escaping () -> Void) {
        config.theme = theme
        window.isOpaque = false
        window.backgroundColor = .clear
        show(snapshot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            print(theme, self.window.frame.size)
            guard let view = self.host, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = URL(fileURLWithPath: ".build/\(name ?? theme.rawValue).png")
            try! rep.representation(using: .png, properties: [:])!.write(to: url)
            self.shareable(name ?? "the widget", rep)
            done()
        }
    }

    // A demo capture is meant to be shared, so the picture is read back before the check goes on.
    // What it finds is named by its kind and never by its value.
    @MainActor private func shareable(_ what: String, _ picture: NSBitmapImageRep) {
        guard Connections.demo else { return }
        if !Self.readerProven {
            // The reader has to see a name on a picture before its silence means anything.
            let sample = ImageRenderer(content: Text(verbatim: NSHomeDirectory() + "/Projects").font(.system(size: 13))
                .foregroundColor(.black).padding(20).background(Color.white))
            sample.scale = 2
            guard let image = sample.cgImage, Demo.leak(in: image) != nil else {
                print("The demo reader could not read a test picture, so the captures are unchecked")
                exit(12)
            }
            Self.readerProven = true
        }
        guard let image = picture.cgImage else { print("The demo capture of \(what) could not be read back"); exit(12) }
        guard let found = Demo.leak(in: image) else { return }
        print("The demo capture of \(what) shows \(found)")
        exit(12)
    }
    @MainActor private static var readerProven = false
}
