import AppKit
import SwiftUI
import WidgetCore

final class Panel: NSPanel {
    var onClick: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    // Told of every click: which one of a run it is, when it goes down and again when it is let go.
    var onCount: ((Int, Bool) -> Void)?
    func activate(at point:NSPoint) {
        if let root = contentView, WidgetTarget.activate(in:root,at:point) { return }
        onClick?()
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown { onMenu?(event); return }
        guard event.type == .leftMouseDown else { super.sendEvent(event); return }
        onCount?(event.clickCount, false)
        let start = event.locationInWindow
        while let next = nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                activate(at:start)
                onCount?(event.clickCount, true)
                return
            }
            if hypot(start.x - next.locationInWindow.x, start.y - next.locationInWindow.y) > 3 {
                performDrag(with: next)
                return
            }
        }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let window = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("WidgetFramework/widget.json")
    let queue = DispatchQueue(label: "monitor.sampling", qos: .utility)
    let sampler: DataSource = SystemSampler()
    var config = Config()
    var previousData: Data?
    var invalid = false
    var busy = false
    var next = Date.distantPast
    var timer: Timer?
    var host: NSHostingView<AnyView>?
    let model = MonitorModel()
    lazy var remote = Connections()
    private var branded = ""
    // The menu bar's mark: the fire alone, in the color the pet burns, by day or by night.
    func brand() {
        let night = item.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fuel = BrandMark.fuel(remote)
        let key = "\(fuel) \(night)"
        guard key != branded else { return }
        let renderer = ImageRenderer(content: FireMark(fuel: fuel, dark: night).frame(width: 19, height: 19))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage else { return }
        image.size = NSSize(width: 19, height: 19)
        image.accessibilityDescription = "Simmer"
        item.button?.image = image
        branded = key
    }
    var dashboard: NSWindow?
    var insights = Insights()
    var pressure = false
    let pressureSource = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
    lazy var history = History(folder: file.deletingLastPathComponent().appendingPathComponent("History"))
    var stored = [Point]()
    var loadedHours: Int?
    var lastSize = CGSize.zero
    var morphing = false
    var opening: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "BenchFlat", withExtension: "icns"), let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
        if CommandLine.arguments.contains("--check") { check(); return }
        if let i = CommandLine.arguments.firstIndex(of:"--cache-wandb-projects"),
           CommandLine.arguments.indices.contains(i+1),let count = Int(CommandLine.arguments[i+1]) {
            WandbSync.shared.queueOffline(host:remote.selected,count:count)
        }
        if CommandLine.arguments.contains("--remote-library") { model.downloads.machine = remote.selected }
        if CommandLine.arguments.contains("--models") { model.page = 3; model.resourceTab = 1 }
        model.downloads.restore(from:Registry.shared.root.appendingPathComponent("Transfers"))
        if !model.downloads.saveError.isEmpty { model.notice = model.downloads.saveError }
        prepareManagement()
        window.onClick = { [weak self] in
            guard let self else { return }
            self.model.page = self.remote.widgetRemote ? 5 : 0
            self.openDashboard()
        }
        window.onMenu = { [weak self] event in self?.machineMenu(event) }
        // Two clicks open the pet into the card. It waits a moment first: a third click on their
        // heels is somebody poking the pet, and then it stays a pet.
        window.onCount = { [weak self] count, released in
            guard let self else { return }
            if count > 2 { self.opening?.cancel(); self.opening = nil }
            guard released, count == 2, self.config.widgetStyle == .pet, !self.model.petOpen else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.config.widgetStyle == .pet, !self.model.petOpen else { return }
                self.opening = nil
                self.setPet(open:true)
            }
            self.opening?.cancel()
            self.opening = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        // The app's own fire, so the way back to the window is recognized among the other icons.
        // It is drawn again whenever the color of the load changes.
        brand()
        let menu = NSMenu()
        for (title, action) in [("Open Simmer", #selector(openDashboard)), ("Edit Configuration…", #selector(edit)), ("Recenter", #selector(recenter)),
                                ("Quit Simmer", #selector(quit))] {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
        }
        item.menu = menu
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: file.path) {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(config).write(to: file, options: .withoutOverwriting)
            }
        } catch { NSLog("Configuration: %@", error.localizedDescription) }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer?.tolerance = 0.15
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.downloads.suspendForExit() { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Simmer could not save pending transfers"
        alert.informativeText = model.downloads.saveError
        alert.addButton(withTitle:"Keep Simmer Open")
        alert.addButton(withTitle:"Quit Without Saving")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        ExperimentMonitor.shared.flush()
        RemoteRecorder.shared.flush()
        if host != nil && !CommandLine.arguments.contains("--check") {
            let point = NSPoint(x: window.frame.minX, y: window.frame.maxY)
            UserDefaults.standard.set(NSStringFromPoint(point), forKey: "position")
        }
    }

    func machineMenu(_ event:NSEvent) {
        if !Connections.demo { remote.aliases = Remote.aliases() }
        let menu = NSMenu()
        // The window is one click from the pet, not only from the menu bar.
        let whole = menu.addItem(withTitle:"Open Simmer",action:#selector(openDashboard),keyEquivalent:"")
        whole.target = self
        menu.addItem(.separator())
        let heading = menu.addItem(withTitle:"Show on the desktop",action:nil,keyEquivalent:"")
        heading.isEnabled = false
        for host in [""] + remote.machines {
            let entry = menu.addItem(withTitle:host.isEmpty ? "This Mac" : host,action:#selector(setWidgetMachine(_:)),keyEquivalent:"")
            entry.target = self
            entry.representedObject = host
            entry.state = host == (remote.widgetRemote ? remote.selected : "") ? .on : .off
        }
        menu.addItem(.separator())
        let add = menu.addItem(withTitle:"Add Remote…",action:#selector(addWidgetMachine),keyEquivalent:"")
        add.target = self
        if let view = window.contentView { NSMenu.popUpContextMenu(menu,with:event,for:view) }
    }
    @objc func addWidgetMachine() {
        openDashboard()
        remote.choosing = true
    }
    @objc func setWidgetMachine(_ entry:NSMenuItem) {
        if let name = entry.representedObject as? String { remote.showWidget(name) }
    }

    @objc func edit() {
        NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }
    @objc func recenter() { window.center(); window.orderFrontRegardless() }
    @objc func quit() { NSApp.terminate(nil) }

    func reload() {
        let data = try? Data(contentsOf: file)
        if data != previousData || (data == nil && !invalid) {
            previousData = data
            if let data, let updated = try? Config.parse(data) {
                config = updated
                RemoteRecorder.shared.configure(days:updated.remoteHistoryDays)
                if model.appearance != updated { model.appearance = updated }
                invalid = false
            } else { invalid = true }
            item.button?.toolTip = invalid ? "Invalid widget.json — using last valid settings" : file.path
            next = .distantPast
        }
    }

    func tick() {
        model.downloads.rebalance(adaptive:true)
        remote.inspectRegistry()
        RunForecasts.shared.update(remote)
        WandbSync.shared.tick()
        remote.saveRunMetrics = config.remoteHistoryDays > 0
        remote.pollIfNeeded(dashboard:model.active)
        remote.lookForMachines()
        remote.refreshBoard(RunForecasts.shared.estimates)
        guard !busy else { return }
        reload()
        if !invalid { RemoteRecorder.shared.maintain() }
        guard Date().addingTimeInterval(0.2) >= next else { return }
        busy = true
        next = Date().addingTimeInterval(Double(config.refreshSeconds))
        let detailed = remote.needsDiscovery || remote.runs.contains { $0.monitoring && $0.pid != nil } || model.active && dashboard?.isVisible == true && (model.page == 2 || model.page == 3 || config.historyHours == 0)
        queue.async { [config, sampler] in
            let snapshot = sampler.sample(config, detailed: detailed)
            DispatchQueue.main.async {
                self.updateManagement(snapshot)
                self.show(snapshot)
                self.busy = false
            }
        }
    }

    // The pet grows into the card and back. The frame change is animated so the eye can follow it.
    func setPet(open:Bool) {
        model.petOpen = open
        morphing = true
        show(model.sample)
        morphing = false
    }

    func show(_ snapshot: Snapshot) {
        // The scripted widget check with a live host presses the card's tabs, so it keeps the card.
        let scripted = CommandLine.arguments.contains("--check") && CommandLine.arguments.contains("--connect")
        let asPet = config.widgetStyle == .pet && !model.petOpen && !scripted
        let card = Card(remote:remote,config:config,sample:snapshot,invalid:invalid,issue:model.issues.first,
                        runs:RunForecasts.shared.cardLines(remote,limit:config.widgetRuns),
                        collapse:config.widgetStyle == .pet && !scripted ? { [weak self] in self?.setPet(open:false) } : nil)
        let rows = RunForecasts.shared.rows(remote)
        // The flame flickers with the GPU of the machine the nearest run is on.
        let load:Double? = rows.first?.run.remoteHost != nil
            ? (remote.live ? remote.displayed?.gpus.first?.utilization.map { Double($0)/100 } : nil) : snapshot.values[.gpu]
        // What it burns follows the same machine: all of its load, steadied before it shows.
        if let run = rows.first?.run {
            var reading = Workload()
            if let host = run.remoteHost {
                // Only the selected host is read, and a reading older than a minute is no reading.
                if remote.fresh(host), let machine = run.windows ? remote.reading(host)?.windowsSnapshot : remote.reading(host) {
                    let cards = machine.gpus
                    reading.gpu = cards.compactMap(\.utilization).max().map { Double($0)/100 }
                    reading.memory = cards.compactMap { card -> Double? in
                        guard let used = card.used, let total = card.total, total > 0 else { return nil }
                        return Double(used)/Double(total)
                    }.max()
                    reading.cpu = machine.cpu.map { $0/100 }
                }
            } else {
                reading = Workload(gpu:snapshot.values[.gpu],cpu:snapshot.values[.cpu],memory:snapshot.values[.memory])
            }
            PetFire.shared.read(reading,machine:run.remoteHost ?? "")
        }
        // This Mac has a fire of its own too, for its line among the machines.
        MachineFires.shared.read("",Workload(gpu:snapshot.values[.gpu],cpu:snapshot.values[.cpu],memory:snapshot.values[.memory]))
        brand()
        let pet = PetView(rows:rows,finale:RunForecasts.shared.finale,last:RunForecasts.shared.latest(remote),activity:load,
                          colors:config.palette,fields:config.runLine,frame:{ [weak self] in self?.window.frame ?? .zero },
                          dismiss:{ RunForecasts.shared.finale = nil })
        let content = asPet ? AnyView(pet) : AnyView(card)
        // The nearest finish sits beside the menu bar icon, so it is readable with every window closed.
        let nearest = config.menuBarRun ? RunForecasts.shared.menuTitle(remote) : nil
        item.length = nearest == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        item.button?.imagePosition = .imageLeading
        item.button?.title = nearest.map { " " + $0.title } ?? ""
        item.button?.toolTip = invalid ? "Invalid widget.json — using last valid settings" : nearest?.tip ?? file.path
        WidgetBridge.shared.update(remote,palette:config.palette)
        let view = host ?? NSHostingView(rootView: content)
        window.appearance = config.theme == .system ? nil : NSAppearance(named: config.theme == .dark ? .darkAqua : .aqua)
        if dashboard?.appearance != window.appearance { dashboard?.appearance = window.appearance }
        if (CommandLine.arguments.contains("--connect") || CommandLine.arguments.contains("--models")) && dashboard == nil && !CommandLine.arguments.contains("--check") {
            DispatchQueue.main.async { [weak self] in self?.openDashboard() }
        }
        view.sizingOptions = [.intrinsicContentSize]
        view.rootView = content
        let natural = view.intrinsicContentSize
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let factor = min(config.scale, screen.height / max(1, natural.height), screen.width / max(1, natural.width))
        let size = CGSize(width: natural.width * factor, height: natural.height * factor)
        if host == nil {
            window.contentView = view
            host = view
        }
        if lastSize != size || abs(view.bounds.height - natural.height) > 1 {
            let top = window.frame.maxY
            let x = lastSize == .zero ? screen.maxX - size.width - 22 : window.frame.minX
            let y = lastSize == .zero ? screen.maxY - size.height - 22 : top - size.height
            let rect = NSRect(x: max(screen.minX, min(x, screen.maxX - size.width)),
                              y: max(screen.minY, min(y, screen.maxY - size.height)),
                              width: size.width, height: size.height)
            window.setFrame(rect, display: true, animate: morphing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            if lastSize == .zero, let saved = UserDefaults.standard.string(forKey: "position"),
               !CommandLine.arguments.contains("--check") {
                let point = NSPointFromString(saved)
                let frame = NSRect(x: point.x, y: point.y - size.height, width: size.width, height: size.height)
                if NSScreen.screens.contains(where: { $0.visibleFrame.contains(frame) }) {
                    window.setFrame(frame, display: true)
                }
            }
            view.bounds = NSRect(origin: .zero, size: natural)
            if lastSize == .zero { window.orderFrontRegardless() }
            lastSize = size
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { Delegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
