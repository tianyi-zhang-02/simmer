import SwiftUI
import WidgetCore

struct Origin: Codable {
    let entry: LibraryEntry
    let disk: ModelDisk
    let host: String

    func destination(_ disk: ModelDisk) -> String {
        let folder = entry.source == .huggingFace ? disk.cache : disk.root + "/Bench/Models"
        return folder + "/" + URL(fileURLWithPath:entry.path).lastPathComponent
    }

    func process(_ job: Transfer, limitMB:Int = 0, live:Bool = false) throws -> (Process,Data) {
        guard let target = job.disk, target.writable, host == job.host || job.host.isEmpty || host.isEmpty,
              !job.move || (host == job.host && disk.root != target.root),
              let script = Bundle.main.url(forResource:"transfer",withExtension:"py") else {
            throw ResourceError("Invalid transfer target")
        }
        func device(_ d: ModelDisk, _ machine: String) throws -> String {
            if !machine.isEmpty { return d.device }
            guard Drive.list().contains(where: { $0.destination.device == d.device && $0.destination.root == d.root && $0.destination.cache == d.cache }),
                  let v = try FileManager.default.attributesOfItem(atPath:d.root)[.systemNumber] as? NSNumber else {
                throw ResourceError("Drive changed")
            }
            return v.stringValue
        }
        let remote = host.isEmpty ? job.host : host
        var ssh = [String]()
        if !remote.isEmpty {
            let connection = try Remote.process(remote)
            ssh = ["/usr/bin/ssh"] + Array((connection.arguments ?? []).dropLast())
        }
        let request: [String:Any] = [
            "ssh":ssh,"live":live,"peer":remote,"limitMB":limitMB, "mode":host == job.host ? "direct" : host.isEmpty ? "receive" : "send",
            "path":entry.path, "hf":entry.source == .huggingFace, "move":job.move,
            "sourceVolume":disk.device,"fromRoot":disk.root,"fromCache":disk.cache,"fromDevice":try device(disk,host),
            "root":target.root,"cache":target.cache,"device":try device(target,job.host)]
        if live && !host.isEmpty && host == job.host {
            let process = try Remote.process(host)
            let folder = script.deletingLastPathComponent()
            let library = try String(contentsOf:folder.appendingPathComponent("remote_library.py"),encoding:.utf8)
            let worker = try String(contentsOf:script,encoding:.utf8).components(separatedBy:"\n# ENTRY POINT").first!
            let payload = try JSONSerialization.data(withJSONObject:request).base64EncodedString()
            let source = library + "\n" + worker + "\nworker(json.loads(base64.b64decode('\(payload)')), 'direct', True)\n"
            return (process,RateChannel.bootstrap(process,source:source))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        process.arguments = ["-I",script.path]
        return (process,try JSONSerialization.data(withJSONObject:request) + Data([10]))
    }
}

struct RelocateSheet: View {
    @ObservedObject var downloads: Downloads
    let hosts: [String]
    let origin: Origin
    @State private var machine = ""
    @State private var root = ""
    @State private var drives = [ModelDisk]()
    @State private var loaded: String?
    @State private var move = false
    @State private var confirm = false
    @State private var error = ""
    private var target: ModelDisk? { loaded == machine ? drives.first { $0.root == root } : nil }
    private var same: Bool { machine == origin.host }
    private var action: String { same && move ? "Move" : "Copy" }
    var body: some View {
        VStack(alignment:.leading, spacing:14) {
            Text("Transfer model").font(.title2.bold())
            Text(origin.entry.name).font(.headline)
            Text((origin.host.isEmpty ? "This Mac" : origin.host) + " · " + origin.disk.name + " · " + diskSize(origin.entry.bytes + origin.entry.shared))
            Text(origin.entry.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            Divider()
            Picker("Destination",selection:$machine) {
                Text("This Mac").tag("")
                ForEach(origin.host.isEmpty ? hosts : [origin.host],id:\.self) { Text($0).tag($0) }
            }
            if loaded != machine { ProgressView("Checking drives…").controlSize(.small) }
            else if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            else {
                Picker("Drive",selection:$root) {
                    Text("Choose a drive").tag("")
                    ForEach(drives) { d in Text(d.name + " · " + diskSize(d.free) + " free").tag(d.root) }
                }
                if let target { Text(origin.destination(target)).font(.caption.monospaced()).textSelection(.enabled) }
                if same { Toggle("Move · remove the original after verification",isOn:$move) }
            }
            Text(same ? "Copies the full directory. SHA-256 verification is required. Existing destinations are never replaced." : "Copies the full directory over SSH. Interrupted copies resume automatically after SHA-256 checks.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                Button("Cancel") { downloads.presenting = false }.keyboardShortcut(.cancelAction)
                Button(action + "…") { confirm = true }.disabled(target == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:500)
        .onAppear {
            if let saved = downloads.initial, saved.origin?.entry.path == origin.entry.path { machine = saved.host }
        }
        .task(id:machine) {
            let host = machine
            root = ""; move = false; loaded = nil; error = ""; drives = []
            do {
                let disks = try await Task.detached { try host.isEmpty ? Drive.list().map(\.destination) : MachineLibrary.disks(host) }.value
                guard !Task.isCancelled, host == machine else { return }
                drives = disks.filter { $0.writable && (!same || $0.root != origin.disk.root) }
                if drives.isEmpty { error = "No other writable drive. Choose another machine." }
                if let saved = downloads.initial, saved.host == host, saved.origin?.entry.path == origin.entry.path, let old = saved.disk {
                    root = drives.first { $0.root == old.root && $0.device == old.device }?.root ?? ""
                    move = same && saved.move && !root.isEmpty
                } else if drives.count == 1 { root = drives[0].root }
            } catch {
                guard !Task.isCancelled, host == machine else { return }
                self.error = error.localizedDescription
            }
            loaded = host
        }.alert(action + " " + origin.entry.name + "?",isPresented:$confirm) {
            Button("Cancel",role:.cancel) {}
            Button(action,role:same && move ? .destructive : nil) {
                guard let target else { return }
                downloads.enqueue(Transfer(source:origin.entry.source,name:origin.entry.name,host:machine,disk:target,origin:origin,move:same && move))
                downloads.presenting = false
            }
        } message: {
            Text((machine.isEmpty ? "This Mac" : machine) + "\n" + (target.map(origin.destination) ?? "") +
                 (same && move ? "\nStop any jobs using this folder first. The original directory will be deleted after verification." : "\nThe original will be kept."))
        }
    }
}
