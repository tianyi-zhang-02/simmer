import SwiftUI
import WidgetCore

struct ByteProgress: Codable, Equatable {
    let done: Int64
    let total: Int64
    let scope: String
    var layer: Bool { scope.hasPrefix("layer-") }
    var percent: Double { Double(done) / Double(total) * 100 }

    init?(_ line: String) {
        let fields = line.split(separator:" ")
        guard fields.count == 4, fields[0] == "BENCH_BYTES",
              let n = Int64(fields[1]), let size = Int64(fields[2]), size > 0, n >= 0, n <= size,
              fields[3] == "model" || fields[3].hasPrefix("layer-") else { return nil }
        done = n
        total = size
        scope = String(fields[3])
    }
}

struct TransferRate {
    private var recent = [(Double,Int64)]()
    private var previous: ByteProgress?

    mutating func record(_ value: ByteProgress, at now: Double = ProcessInfo.processInfo.systemUptime) {
        if previous?.scope != value.scope || previous?.total != value.total || (previous?.done ?? 0) > value.done {
            recent.removeAll()
        }
        previous = value
        recent.append((now,value.done))
        while recent.count > 2 && (recent[1].0 < now-5 || recent.count > 40) { recent.removeFirst() }
    }
    func speed(at now: Double = ProcessInfo.processInfo.systemUptime) -> Double? {
        guard let first = recent.first, let last = recent.last, last.0-first.0 >= 0.25,
              now-last.0 < 5, last.1 > first.1 else { return nil }
        return Double(last.1-first.1) / max(now-first.0,last.0-first.0)
    }
}

struct TransferMeter: View {
    let job: Transfer
    let rate: TransferRate
    @Environment(\.benchPalette) private var palette
    let accent: Color?
    private func duration(_ seconds: Double) -> String {
        let n = Int(min(31_536_000,seconds.rounded(.up)))
        if n >= 86400 { return "\(n/86400)d \(n%86400/3600)h" }
        if n >= 3600 { return "\(n/3600)h \(n%3600/60)m" }
        if n >= 60 { return "\(n/60)m \(n%60)s" }
        return "\(max(1,n))s"
    }
    private var route: String {
        let source = job.origin.map { $0.host.isEmpty ? "This Mac" : $0.host } ?? job.source.rawValue
        return source + "  →  " + job.target
    }
    private var state: String {
        if job.state != "Downloading" { return job.state }
        if let bytes = job.bytes, bytes.done == bytes.total { return "Finalizing…" }
        return job.origin == nil ? "Downloading" : "Transferring"
    }
    private var amount: String {
        guard let bytes = job.bytes else { return job.percent.map { "Step \(Int($0))%" } ?? "" }
        return (bytes.layer ? "Layer · " : "") + diskSize(bytes.done) + " / " + diskSize(bytes.total)
    }
    var body: some View {
        VStack(spacing:10) {
            HStack(spacing:10) {
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(job.name).font(.system(size:15,weight:.semibold)).lineLimit(1).truncationMode(.middle).help(job.name)
                        if let accent {
                            Text("↑  Priority").font(.system(size:11,weight:.semibold)).foregroundStyle(accent)
                                .padding(.horizontal,9).padding(.vertical,3).background(accent.opacity(0.16),in:Capsule()).fixedSize()
                        }
                        Spacer(minLength:0)
                    }.frame(height:21)
                    HStack {
                        Text(route).lineLimit(1).truncationMode(.middle).help(route)
                        Spacer(minLength:2)
                        Text(amount).monospacedDigit().fixedSize()
                    }.font(.callout).foregroundStyle(.secondary)
                }
                TimelineView(.periodic(from:.now,by:1)) { _ in
                    VStack(alignment:.leading,spacing:6) {
                        if job.state == "Downloading", let bytes = job.bytes, bytes.done < bytes.total, let speed = rate.speed() {
                            Text(speed >= 1000000 ? String(format:"%.1f MB/s",speed/1e6) : diskSize(Int64(speed)) + "/s")
                                .font(.headline).foregroundStyle(accent ?? Color.primary).frame(height:21)
                            Text(duration(Double(bytes.total-bytes.done)/speed) + " left").font(.callout).foregroundStyle(.secondary)
                        } else { TaskBadge(state:state) }
                    }.monospacedDigit().frame(width:120,alignment:.leading)
                }
            }
            if job.active {
                GeometryReader { proxy in
                    let percent = job.bytes?.percent ?? job.percent ?? 0
                    Capsule().fill(Color.primary.opacity(0.13)).overlay(alignment:.leading) {
                        Capsule().fill(job.state == "Paused" ? Color.secondary.opacity(0.6) : accent ?? (job.peer.isEmpty ? palette.local : palette.remote))
                            .frame(width:proxy.size.width * min(1,max(0,percent/100)))
                    }.accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(percent))%")
                }.frame(height:4)
            }
        }
    }
}

enum LocalProvider {
    static func configure(_ tool:Process, job:Transfer, executable:URL, arguments:[String]) {
        tool.executableURL = executable
        tool.arguments = arguments
        guard let helper = Bundle.main.url(forResource:"provider_progress",withExtension:"py") else { return }
        if job.source == .ollama {
            tool.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
            tool.arguments = ["-I",helper.path,"ollama",job.name]
        } else if let disk = job.disk, let input = try? FileHandle(forReadingFrom:executable) {
            defer { try? input.close() }
            let first = String(decoding:input.readData(ofLength:512),as:UTF8.self).split(separator:"\n").first ?? ""
            guard first.hasPrefix("#!/"), !first.contains(" ") else { return }
            let python = URL(fileURLWithPath:String(first.dropFirst(2)))
            guard python.lastPathComponent.hasPrefix("python"), FileManager.default.isExecutableFile(atPath:python.path) else { return }
            tool.executableURL = python
            tool.arguments = ["-I",helper.path,"hf",job.name,disk.cache,job.file ?? "",job.revision ?? ""]
        }
    }
}
