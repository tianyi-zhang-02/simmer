import SwiftUI
import WidgetCore

// Every machine on one line: this Mac first, then each connected one. Three machines and fifteen
// read the same way, and none of them has to be the selected one to be current. A line opens its
// machine's page.
struct MachineList: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var remote: Connections
    @ObservedObject private var forecasts = RunForecasts.shared
    @Environment(\.benchPalette) private var palette

    private struct Line: Identifiable {
        let id: String          // the SSH alias, or nothing for this Mac
        let name: String
        let note: String        // what the machine is, or what is wrong with reaching it
        var warning = false
        var help = ""
        var cpu: Double?, memory: Double?, gpu: Double?
        var room = "—"          // GPU memory that is free
        var runs = "—"
    }

    // The runs that are going on a machine, and when the next of them is expected to end.
    private func going(_ host: String, now: Date) -> String {
        let live = remote.runs.filter { run in
            run.state == "running" && !remote.endedRuns.contains(run.historyKey)
                && (host.isEmpty ? run.remoteHost == nil && run.pid != nil : run.remoteHost == host)
        }
        guard !live.isEmpty else { return "—" }
        var said = live.count == 1 ? "1 run" : "\(live.count) runs"
        if let next = live.compactMap({ forecasts.estimates[$0.historyKey]?.finish }).min() {
            said += " · " + (next > now ? (live.count == 1 ? "" : "next ") + Forecast.span(next.timeIntervalSince(now)) + (live.count == 1 ? " left" : "")
                             : "past estimate")
        }
        return said
    }

    private var lines: [Line] {
        let now = Date()
        let machine = ProcessInfo.processInfo
        // A capture meant to be shared describes a stand-in machine.
        let installed = Connections.demo ? Demo.memory : machine.physicalMemory, cores = Connections.demo ? Demo.cores : machine.processorCount
        let issue = model.issues.first?.label
        var mac = Line(id: "", name: "This Mac",
                       note: issue ?? "\(cores) cores · " + ByteCountFormatter.string(fromByteCount: Int64(installed), countStyle: .memory),
                       warning: issue != nil)
        mac.cpu = model.sample.values[.cpu].map { $0 * 100 }
        mac.memory = model.sample.values[.memory].map { $0 * 100 }
        mac.gpu = model.sample.values[.gpu].map { $0 * 100 }
        mac.room = "shared with memory"
        mac.runs = going("", now: now)
        var list = [mac]
        for host in remote.machines.prefix(Connections.most) {
            guard remote.fresh(host, now: now), let reading = remote.shown(host) else {
                let failure = remote.failures[host]
                // With the window open a machine without a current reading is being read.
                let note = failure != nil ? "No answer" : "Reading…"
                var line = Line(id: host, name: host, note: note, warning: failure != nil, help: failure ?? "")
                line.runs = going(host, now: now)
                list.append(line)
                continue
            }
            let names = reading.gpus.map(\.name)
            var what = names.isEmpty ? "No GPU" : names.count == 1 ? names[0]
                : Set(names).count == 1 ? "\(names.count) × \(names[0])" : "\(names.count) GPUs"
            // One PC that runs Windows and Linux at once is one machine. The line says which side is shown.
            if let system = reading.hardware?.system, system != "Linux" { what += " · " + system }
            var line = Line(id: host, name: host, note: what)
            line.cpu = reading.cpu
            line.memory = reading.ram > 0 ? Double(reading.ramUsed) / Double(reading.ram) * 100 : nil
            line.gpu = reading.gpus.compactMap(\.utilization).max().map(Double.init)
            let free = reading.gpus.compactMap { gpu in gpu.total.flatMap { all in gpu.used.map { max(0, all - $0) } } }
            if let most = free.max() {
                // With several GPUs, the one with the most room is the one that matters for the next run.
                line.room = Capacity.size(most) + " free" + (free.count > 1 ? " · \(free.count) GPUs" : "")
            }
            line.runs = going(host, now: now)
            list.append(line)
        }
        return list
    }

    private func open(_ host: String) {
        if host.isEmpty { model.page = 4; return }
        if remote.selected != host { remote.select(host) }
        model.page = 5
    }

    private func meter(_ value: Double?, _ color: Color) -> some View {
        let ink = (value ?? 0) >= 95 ? Color.sand : color
        return VStack(alignment: .leading, spacing: 4) {
            Text(value.map { String(format: "%.0f%%", $0) } ?? "—").font(.callout.weight(.medium)).monospacedDigit()
                .foregroundStyle(value == nil ? Color.secondary : Color.primary)
            GeometryReader { geo in
                Capsule().fill(ink.opacity(0.14)).overlay(alignment: .leading) {
                    Capsule().fill(ink).frame(width: geo.size.width * min(1, max(0, (value ?? 0) / 100)))
                }
            }.frame(height: 3)
        }.frame(width: 60, alignment: .leading)
    }

    var body: some View {
        let lines = lines
        VStack(alignment: .leading, spacing: 0) {
            // What each column is, in the places the lines under it keep.
            HStack(spacing: 12) {
                Text("MACHINE").padding(.leading, 35)
                Spacer(minLength: 6)
                Text("CPU").frame(width: 60, alignment: .leading)
                Text("MEMORY").frame(width: 60, alignment: .leading)
                Text("GPU").frame(width: 60, alignment: .leading)
                Text("GPU MEMORY").frame(width: 140, alignment: .leading)
                Text("RUNS").frame(width: 146, alignment: .leading)
                Color.clear.frame(width: 8, height: 1)
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).frame(height: 26)
            SheetRule().padding(.top, 5).padding(.bottom, 3)
            ForEach(lines) { line in
                Button { open(line.id) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: line.id.isEmpty ? "laptopcomputer" : "server.rack").font(.system(size: 13, weight: .medium))
                            .foregroundStyle(line.id.isEmpty ? palette.local : palette.remote).frame(width: 23)
                        Text(line.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).layoutPriority(1).padding(.leading, -2)
                        Text(line.note).font(.callout).foregroundStyle(line.warning ? Color.orange : Color.secondary)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 6)
                        let color = line.id.isEmpty ? palette.local : palette.remote
                        meter(line.cpu, color)
                        meter(line.memory, color)
                        meter(line.gpu, color)
                        Text(line.room).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                            .frame(width: 140, alignment: .leading)
                        Text(line.runs).font(.callout).lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(line.runs == "—" ? Color.secondary : Color.primary).frame(width: 146, alignment: .leading)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).frame(width: 8)
                    }.frame(height: 40).contentShape(Rectangle())
                }.buttonStyle(RowButton(reach: 5))
                    .help(line.help.isEmpty ? "Open " + line.name : line.help)
                    .contextMenu {
                        if !line.id.isEmpty {
                            Button("Disconnect " + line.id) {
                                model.downloads.disconnect(line.id)
                                if model.downloads.machine == line.id { model.downloads.machine = "" }
                                remote.forget(line.id)
                            }
                        }
                    }
            }
            // The way to one more machine is where the machines are.
            Button { remote.choosing = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 23)
                    Text("Connect a machine").fontWeight(.medium).padding(.leading, -2)
                    if lines.count == 1 {
                        Text("An SSH host, to follow its GPU and the runs on it.").font(.callout).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.foregroundStyle(.secondary).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(RowButton(reach: 5)).help("Connect a machine over SSH")
        }.padding(.horizontal, 17).padding(.top, 8).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading).benchSurface()
    }
}
