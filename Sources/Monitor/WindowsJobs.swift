import SwiftUI
import WidgetCore

extension RemoteSnapshot.Job {
    var gpuText:String { gpuPercent.map { ($0 > 0 && $0 < 0.1) ? "<0.1%" : String(format:"%.1f%%",$0) } ?? "—" }
    var vramText:String { dedicated.map { String(format:"%.1f MiB",Double($0)/1048576) } ?? "—" }
    var localText:String { localBytes.map { String(format:"%.1f MiB",Double($0)/1048576) } ?? "—" }
}

private struct WindowsRequest:Identifiable {
    let id = UUID()
    let host:String
    let job:RemoteSnapshot.Job
    let action:WindowsAction
    let title:String
    let runID:String?
}

struct WindowsJobs:View {
    @ObservedObject var remote:Connections
    let data:RemoteSnapshot.Windows
    @Environment(\.benchPalette) private var palette

    @State private var sort = 0
    @State private var gpuOnly = false
    @State private var pending:WindowsRequest?
    @State private var busy = false
    @State private var notice = ""
    private let sorts = ["GPU activity","Allocated","Local VRAM","CPU","Memory"]

    private var filtered:[RemoteSnapshot.Job] {
        let search = remote.windowsSearch
        let rows = data.jobs.filter {
            (!gpuOnly || data.gpuName == nil || $0.usesGPU) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || String($0.pid) == search)
        }
        return rows.sorted { a,b in
            switch sort {
            case 0:
                if a.gpuPercent != b.gpuPercent { return (a.gpuPercent ?? -1) > (b.gpuPercent ?? -1) }
                if a.localBytes != b.localBytes { return (a.localBytes ?? -1) > (b.localBytes ?? -1) }
            case 1: if a.dedicated != b.dedicated { return (a.dedicated ?? -1) > (b.dedicated ?? -1) }
            case 2: if a.localBytes != b.localBytes { return (a.localBytes ?? -1) > (b.localBytes ?? -1) }
            case 3: if a.cpu != b.cpu { return (a.cpu ?? -1) > (b.cpu ?? -1) }
            default: break
            }
            return a.memory > b.memory
        }
    }

    private func active(_ job:RemoteSnapshot.Job) -> Experiment? {
        remote.runs.first { $0.remoteHost == remote.selected && $0.remotePID == job.pid &&
            $0.remoteIdentity == job.identity && ["running","paused"].contains($0.state) }
    }

    private func track(_ job:RemoteSnapshot.Job) {
        do {
            guard remote.live, active(job) == nil else { return }
            try Registry.shared.report(UUID().uuidString,name:job.name,state:"running",remote:(remote.selected,job),sampledAt:remote.snapshot.map { Date(timeIntervalSince1970:$0.timestamp) })
            remote.loadRuns()
            notice = "Tracking " + job.name + " in Experiments"
        } catch { notice = error.localizedDescription }
    }

    private func perform(_ request:WindowsRequest) {
        guard !busy, remote.selected == request.host, remote.live,
              remote.snapshot?.windows?.jobs.contains(where:{ $0.pid == request.job.pid && $0.identity == request.job.identity }) == true
        else { notice = "The machine or process changed. Refresh and retry."; return }
        busy = true
        notice = "Checking Windows process…"
        Task {
            defer { busy = false }
            do {
                try await Task.detached {
                    try Remote.controlWindows(request.host,job:request.job,action:request.action,runID:request.runID)
                }.value
                notice = request.action == .close ? "Close requested. Check Windows for save prompts." : request.title + " · confirmed"
                if request.action == .endRun, let id = request.runID {
                    try Registry.shared.report(id,state:"cancelled")
                    remote.loadRuns()
                }
                if remote.selected == request.host { await remote.fetch() }
            } catch { notice = error.localizedDescription }
        }
    }

    private func actions(_ job:RemoteSnapshot.Job) -> some View {
        let run = active(job)
        let host = remote.selected
        func ask(_ action:WindowsAction,_ title:String) {
            pending = WindowsRequest(host:host,job:job,action:action,title:title,runID:run?.id)
        }
        return HStack(spacing:6) {
            Button(run == nil ? "Track" : "Tracked") { track(job) }
                .disabled(run != nil || !job.trackable).buttonStyle(.borderless)
            Menu {
                Text("PID " + String(job.pid) + " · " + Duration.seconds(job.elapsed).formatted(.time(pattern:.hourMinuteSecond)))
                Text("Local VRAM · " + job.localText)
                Text("Allocated · " + job.vramText)
                Button("Copy PID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(job.pid),forType:.string)
                }
                Divider()
                Button("Lower CPU priority…") { ask(.lower,"Lower CPU priority") }
                Button("Set normal CPU priority…") { ask(.normal,"Set normal CPU priority") }
                Button("Request close…") { ask(.close,"Request close") }
                if run?.state == "running", ["python","python3","pythonw","julia","rscript","torchrun"].contains(job.name.split(separator:"#").first?.lowercased() ?? "") {
                    Button("End experiment…",role:.destructive) { ask(.endRun,"End experiment") }
                }
            } label: { Image(systemName:"ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width:24)
                .disabled(busy || !job.trackable).help("Manage Windows process")
        }
    }

    var body:some View {
        let rows = filtered
        VStack(spacing:8) {
            HStack {
                ResourceSearch(prompt:"Process or PID",query:$remote.windowsSearch)
                Text("\(rows.count) / \(data.jobs.count)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Button("GPU only  \(data.jobs.filter(\.usesGPU).count)") { gpuOnly.toggle() }
                    .buttonStyle(BenchButton(primary:gpuOnly)).disabled(data.gpuName == nil)
                BenchMenu(title:"Sort processes",value:sorts[sort],symbol:"arrow.down",width:160,items:sorts) { sort = $0 }
            }
            if !notice.isEmpty {
                HStack {
                    Text(notice).lineLimit(2).font(.callout)
                    Spacer()
                    Button { notice = "" } label: { Image(systemName:"xmark") }.buttonStyle(.plain)
                }
            }
            Table(rows) {
                TableColumn("Process") { Text($0.name).lineLimit(1).help($0.name) }.width(min:96,ideal:155)
                TableColumn("PID") { Text(String($0.pid)) }.width(54)
                TableColumn("CPU") { Text($0.cpu.map { String(format:"%.1f%%",$0) } ?? "—") }.width(53)
                TableColumn("RAM") { Text(diskSize($0.memory)) }.width(75)
                TableColumn("GPU") { job in
                    Text(job.gpuText).foregroundStyle((job.gpuPercent ?? 0) > 0 ? palette.remote : Color.secondary)
                }.width(45)
                TableColumn("Engine") { Text($0.engine ?? "—").lineLimit(1).help($0.engine ?? "No active engine reported") }.width(73)
                TableColumn(sort == 1 ? "VRAM alloc." : "Local VRAM") { job in
                    Text(sort == 1 ? job.vramText : job.localText).monospacedDigit()
                        .help("Dedicated allocation: " + job.vramText + " · Local usage: " + job.localText)
                }.width(94)
                TableColumn("Experiment") { actions($0) }.width(94)
            }
            Text(data.gpuName == nil ? "GPU attribution unavailable · no unique adapter match" :
                 "Busiest GPU engine · short sample. Local VRAM can be shared. Switch to Allocated for dedicated allocations.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
        }
        .alert(item:$pending) { request in
            let ending = request.action == .endRun
            let text = request.host + " · " + request.job.name + " · PID " + String(request.job.pid)
            return Alert(title:Text(request.title + "?"),
                message:Text(text + (ending ? "\nThis stops the process immediately. Unsaved work may be lost." : "\nOnly this Windows process will be affected.")),
                primaryButton:ending ? .destructive(Text("End process")) { perform(request) } : .default(Text("Confirm")) { perform(request) },
                secondaryButton:.cancel())
        }
    }
}
