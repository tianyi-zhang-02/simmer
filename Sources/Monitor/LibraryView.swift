import SwiftUI
import WidgetCore

func diskSize(_ value: Int64) -> String {
    if value == 0 { return "0 B" }
    if value >= 1_000_000_000_000 { return String(format: "%.2f TB", Double(value) / 1e12) }
    if value >= 1_000_000_000 { return String(format: "%.2f GB", Double(value) / 1e9) }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
}

struct ResourceSearch: View {
    let prompt:String
    @Binding var query:String
    var body:some View {
        HStack(spacing:8) {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt,text:$query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }.padding(.horizontal,11).frame(height:34)
            .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:10))
    }
}

struct StorageStrip: View {
    struct Part: Identifiable {
        let name: String
        let bytes: Int64
        let color: Color
        var id: String { name }
    }
    let title: String
    let parts: [Part]
    var subtitle:String = ""
    var total: Int64 { parts.reduce(0) { $0 + $1.bytes } }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(diskSize(total)).font(.system(size: 21, weight: .semibold)).monospacedDigit()
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(subtitle).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(parts) { part in
                        part.color.frame(width: geometry.size.width * Double(part.bytes) / Double(max(total,1)))
                    }
                }
            }.frame(height: 9).background(.quaternary).clipShape(RoundedRectangle(cornerRadius: 5))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(parts) { part in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 9, height: 9)
                            Text(part.name).fontWeight(.medium)
                            Text(diskSize(part.bytes)).foregroundStyle(.secondary)
                        }.font(.callout)
                    }
                }.fixedSize()
            }.frame(height: 20)
        }.padding(15).benchSurface()
    }
}

private struct DisclosureArrow: View {
    let open: Bool
    var body: some View {
        Image(systemName:"chevron.right").font(.system(size:11,weight:.bold))
            .frame(width:14,height:14).rotationEffect(.degrees(open ? 90 : 0))
    }
}

// Keep the header anchored. Reveal the content from its top without scaling the text.
private struct RevealLayout: Layout {
    var fraction: CGFloat
    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(.init(width:proposal.width,height:nil))
        return CGSize(width:size.width,height:size.height * max(0,min(1,fraction)))
    }
    func placeSubviews(in bounds:CGRect, proposal:ProposedViewSize, subviews:Subviews, cache:inout ()) {
        subviews[0].place(at:bounds.origin,anchor:.topLeading,proposal:.init(width:bounds.width,height:nil))
    }
}

private struct Reveal: ViewModifier {
    var fraction: CGFloat
    func body(content:Content) -> some View {
        RevealLayout(fraction:fraction) { content }.clipped().opacity(fraction)
    }
}

private extension AnyTransition {
    static var reveal: AnyTransition {
        .modifier(active:Reveal(fraction:0),identity:Reveal(fraction:1))
    }
}

struct LibraryView: View {
    @ObservedObject var downloads: Downloads
    let library: ModelLibrary
    let services: [ModelService]
    let disks: [ModelDisk]
    @State private var query = ""
    @State private var source = "All Sources"
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.benchPalette) private var palette
    @State private var cachedOnly = false
    @State private var needsReview = false
    @State private var folded = Set<String>()
    @State private var opened: String?
    @AppStorage("librarySort") private var bySize = false
    // This file is also built without the rest of the app, so it reads the check's flag itself.
    private static let checksDetails = CommandLine.arguments.contains("--check-details")
    private func color(_ family: String) -> Color {
        switch family {
        case "Qwen": return palette.accent
        case "Gemma": return .slate
        case "Llama": return .sage
        case "Pythia": return .sand
        case "Shared": return .gray
        default: return .secondary
        }
    }
    private var families: [String] {
        let keys = Set(library.entries.map(\.family))
        let first = ["Qwen","Gemma","Llama","Pythia"]
        return first.filter { keys.contains($0) } + keys.subtracting(first).sorted()
    }
    // The list follows the chosen order. The strip above keeps its own, so its colors stay put.
    private var ordered: [String] {
        guard bySize else { return families }
        let totals = Dictionary(grouping:library.entries,by:\.family).mapValues { $0.reduce(0) { $0 + $1.bytes } }
        return families.sorted { (totals[$0] ?? 0) > (totals[$1] ?? 0) }
    }
    private var parts: [StorageStrip.Part] {
        var data = families.map { name in
            StorageStrip.Part(name: name, bytes: library.entries.filter { $0.family == name }.reduce(0) { $0 + $1.bytes }, color: color(name))
        }
        if library.sharedBytes > 0 { data.append(.init(name: "Shared", bytes: library.sharedBytes, color: .gray)) }
        return data.filter { $0.bytes > 0 }
    }
    private var matching: [LibraryEntry] {
        library.entries.filter { row in
            (!cachedOnly || (row.hasWeights && row.missing.isEmpty)) &&
            (!needsReview || !row.missing.isEmpty) &&
            (source == "All Sources" || source == row.source.rawValue) &&
            (query.isEmpty || row.name.localizedCaseInsensitiveContains(query) || row.family.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            StorageStrip(title: library.partial ? "Model storage · partial scan" : "Model storage", parts: parts,
                         subtitle:"\(library.entries.count) entries   ·   \(families.count) families")
                .help("Allocated bytes referenced by snapshots and manifests. Files shared by models count once.")
            HStack {
                ResourceSearch(prompt:"Search models or families",query:$query)
                let cached = library.entries.filter { $0.hasWeights && $0.missing.isEmpty }.count
                Button("Downloaded  \(cached)") { cachedOnly.toggle(); needsReview = false }
                    .buttonStyle(BenchButton(primary:cachedOnly)).help("Only show models whose weights are on disk with no file known to be missing")
                let missing = library.entries.filter { !$0.missing.isEmpty }.count
                if missing > 0 || needsReview {
                    Button { needsReview.toggle(); cachedOnly = false } label: {
                        Label("Missing files  \(missing)",systemImage:needsReview ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(needsReview ? palette.accent : Color.primary)
                    }.buttonStyle(BenchButton()).help("Filter models with missing files")
                }
                Spacer()
                let sources = ["All Sources"] + ModelSource.allCases.map(\.rawValue)
                BenchMenu(title:"Source",value:source,symbol:"line.3.horizontal.decrease",width:162,items:sources) {
                    source = sources[$0]
                }
            }
            VStack(spacing:8) {
            HStack(spacing: 12) {
                if disks.count > 1 { Text("DRIVE").frame(width:75) }
                heading("MODEL",size:false).frame(maxWidth: .infinity, alignment: .leading)
                Text("SOURCE").frame(width: 106, alignment: .leading)
                Text("STATE").frame(width: 115, alignment: .leading)
                heading("SIZE",size:true).frame(width: 93, alignment: .trailing)
                Color.clear.frame(width: 28,height: 1)
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal,12).padding(.top,3)
            SheetRule(margin:10)
            let rows = matching
            // The check opens the entry that has something to say, so its details are on the picture.
            let featured = Self.checksDetails ? (rows.first { !$0.missing.isEmpty } ?? rows.first)?.id : nil
            ScrollView {
                LazyVStack(spacing: 2) {
                    if rows.isEmpty {
                        Text("No model matches").foregroundStyle(.secondary).padding(25)
                    }
                    ForEach(ordered, id: \.self) { family in
                        let items = rows.filter { $0.family == family }.sorted {
                            bySize && $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                        }
                        if !items.isEmpty {
                            Button {
                                withAnimation(reduced ? nil : .easeInOut(duration:0.24)) {
                                    if folded.contains(family) { folded.remove(family) } else { folded.insert(family) }
                                }
                            } label: {
                                HStack {
                                    DisclosureArrow(open:!folded.contains(family))
                                    Circle().fill(color(family)).frame(width:7,height:7)
                                    Text(family).fontWeight(.semibold)
                                    Text("· \(items.count)").foregroundStyle(.secondary)
                                    Spacer()
                                    Text(diskSize(items.reduce(0) { $0 + $1.bytes })).monospacedDigit().padding(.trailing,40)
                                }.padding(.horizontal,12).frame(height: 36).contentShape(Rectangle())
                                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10,style:.continuous))
                            }.buttonStyle(.plain)
                            if !folded.contains(family) {
                                VStack(spacing:2) {
                                    ForEach(items) { item in
                                        row(item,shown:opened == item.id || (opened == nil && featured == item.id))
                                        Divider().padding(.leading, 36)
                                    }
                                }.transition(reduced ? .identity : .reveal)
                            }
                        }
                    }
                }
            }
            }.padding(10).benchSurface()
        }
    }
    // A column that can order the list says so, and shows an arrow while it does.
    private func heading(_ title:String,size:Bool) -> some View {
        Button { bySize = size } label: {
            HStack(spacing:3) {
                if size { Image(systemName:"arrow.down").font(.system(size:8,weight:.bold)).opacity(bySize ? 1 : 0) }
                Text(title)
                if !size { Image(systemName:"arrow.up").font(.system(size:8,weight:.bold)).opacity(bySize ? 0 : 1) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(bySize == size ? Color.primary : Color.secondary)
            .help(size ? "Largest first" : "By name").accessibilityLabel(size ? "Sort by size" : "Sort by name")
            .accessibilityAddTraits(bySize == size ? .isSelected : [])
    }
    // What can be done with an entry. The open row shows these as buttons and the context menu lists them.
    private func actions(_ entry:LibraryEntry,_ disk:ModelDisk?) -> [LibraryAction] {
        let local = downloads.machine.isEmpty
        let named = entry.source == .huggingFace || (entry.source == .ollama && local)
        var list = [LibraryAction]()
        if let disk, entry.source != .ollama && entry.hasWeights && entry.missing.isEmpty {
            list.append(.init(id:"Copy or move…") {
                downloads.initial = nil
                downloads.relocating = Origin(entry:entry,disk:disk,host:downloads.machine)
                downloads.presenting = true
            })
        }
        if named {
            list.append(.init(id:"Download or update…") {
                downloads.present(Transfer(source:entry.source, name:entry.name,host:downloads.machine,disk:disk))
            })
        }
        if local {
            list.append(.init(id:"Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:entry.path)]) })
        }
        list.append(.init(id:"Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.path,forType:.string) })
        if named {
            list.append(.init(id:"Copy Model ID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.name,forType:.string) })
        }
        return list
    }
    private func row(_ entry: LibraryEntry,shown:Bool) -> some View {
        let service = services.first { $0.state == "Loaded" && $0.models.contains(entry.name) } ?? services.first { $0.models.contains(entry.name) }
        let disk = disks.first { $0.root == entry.drive || $0.root + "/Bench" == entry.drive }
        let repairs = entry.source == .huggingFace && downloads.machine.isEmpty
        return LibraryRow(entry:entry,disk:disk,drives:disks.count > 1,service:service,shown:shown,actions:actions(entry,disk),
                          repair:repairs ? { revision,file in
                              downloads.present(Transfer(source:entry.source, name:entry.name, file:file,revision:revision,disk:disk))
                          } : nil,
                          toggle:{
                              // Closing leaves a value behind, so the check's opened entry does not open again.
                              withAnimation(reduced ? nil : .easeInOut(duration:0.2)) { opened = shown ? "" : entry.id }
                          })
    }
}

private struct LibraryAction: Identifiable {
    let id: String
    let run: () -> Void
}

// One model: its line, and under it, when asked for, where it is kept, what is wrong with it and
// what can be done about it. Nothing is hidden in a menu; the context menu repeats the same actions.
private struct LibraryRow: View {
    let entry: LibraryEntry
    let disk: ModelDisk?
    let drives: Bool
    let service: ModelService?
    let shown: Bool
    let actions: [LibraryAction]
    let repair: ((_ revision:String,_ file:String) -> Void)?
    let toggle: () -> Void
    @State private var hovered = false

    private var loaded: Bool { service?.state == "Loaded" }
    private var facts: [(String,String)] {
        var list = [("Location",entry.path)]
        if let disk { list.append(("Drive",disk.name + " · " + diskSize(disk.free) + " free")) }
        list.append(("On disk",diskSize(entry.bytes) + (entry.shared > 0 ? " of its own, " + diskSize(entry.shared) + " shared with other models" : "")))
        if let service {
            list.append(("Server",(loaded ? "Loaded by " : "Offered by ") + service.kind + " on port \(service.port)" + (loaded ? "" : ", not loaded")))
        }
        if !entry.hasWeights && entry.missing.isEmpty { list.append(("Weights","None here. Only the metadata is cached.")) }
        return list
    }
    // A missing file is recorded as its revision and its path inside the model.
    private func parts(_ path:String) -> (revision:String,file:String)? {
        let fields = path.split(separator:"/",maxSplits:1)
        return fields.count == 2 ? (String(fields[0]),String(fields[1])) : nil
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            Button(action:toggle) {
                HStack(spacing: 12) {
                    if drives { Text(disk?.name ?? "–").foregroundStyle(.secondary).font(.caption).frame(width:75).lineLimit(1) }
                    Text(entry.name).lineLimit(1).truncationMode(.middle).help(entry.name)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 25)
                    Text(entry.source.rawValue).foregroundStyle(.secondary).frame(width: 106, alignment: .leading)
                    HStack(spacing: 6) {
                        Circle().fill(!entry.missing.isEmpty ? Color.sand : entry.hasWeights ? .sage : .gray).frame(width: 8, height: 8)
                        // Said in plain words: what is on disk, what is missing, what a server has in memory.
                        Text(loaded ? "Loaded" : !entry.missing.isEmpty ? (entry.missing.count == 1 ? "1 file missing" : "\(entry.missing.count) files missing")
                             : entry.hasWeights ? "Downloaded" : "No weights")
                            .help(loaded ? "A model server on this Mac has it in memory" : entry.missing.isEmpty && !entry.hasWeights ? "Only its description is on disk" : "")
                    }.frame(width: 115, alignment: .leading)
                    Text(diskSize(entry.bytes)).monospacedDigit().frame(width: 93, alignment: .trailing)
                    Image(systemName:"chevron.down").rotationEffect(.degrees(shown ? 180 : 0)).font(.caption)
                        .foregroundStyle(hovered || shown ? .secondary : .tertiary).frame(width:28)
                }.frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(RowButton(reach:8)).padding(.horizontal,12)
                .help(shown ? "Hide the details" : "Show where it is kept and what can be done with it")
                .accessibilityValue(shown ? "Details shown" : "Details hidden")
            if shown {
                VStack(alignment:.leading,spacing:11) {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:18,alignment:.topLeading),count:facts.count > 3 ? 2 : facts.count),
                              alignment:.leading,spacing:9) {
                        ForEach(facts,id:\.0) { fact in
                            VStack(alignment:.leading,spacing:2) {
                                Text(fact.0).font(.caption).foregroundStyle(.secondary)
                                Text(fact.1).font(.callout).monospacedDigit().lineLimit(2).truncationMode(.middle)
                                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled).help(fact.1)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                    if !entry.missing.isEmpty {
                        VStack(alignment:.leading,spacing:3) {
                            Text(entry.missing.count == 1 ? "1 file is missing" : "\(entry.missing.count) files are missing")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(entry.missing.prefix(4),id:\.self) { path in
                                HStack(spacing:8) {
                                    Image(systemName:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(Color.sand)
                                    Text(parts(path)?.file ?? path).font(.callout).lineLimit(1).truncationMode(.middle).help(path)
                                    Spacer(minLength:8)
                                    if let repair, let found = parts(path) {
                                        Button("Repair…") { repair(found.revision,found.file) }.buttonStyle(BenchButton())
                                            .accessibilityLabel("Repair " + found.file)
                                    }
                                }.frame(minHeight:32)
                            }
                            if entry.missing.count > 4 {
                                Text("and \(entry.missing.count - 4) more, all in the context menu").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack(spacing:8) {
                        ForEach(actions) { action in Button(action.id,action:action.run).buttonStyle(BenchButton()) }
                    }
                }.padding(.leading,37).padding(.trailing,40).padding(.top,5).padding(.bottom,12).transition(.opacity)
            }
        }.onHover { hovered = $0 }
            .contextMenu {
                ForEach(actions) { action in Button(action.id,action:action.run) }
                if let repair {
                    ForEach(entry.missing,id:\.self) { path in
                        if let found = parts(path) { Button("Repair " + found.file + "…") { repair(found.revision,found.file) } }
                    }
                }
            }
    }
}

private struct QueueOptions: View {
    @ObservedObject var downloads: Downloads
    @State private var draft = QueueLimits()
    @Environment(\.dismiss) private var dismiss

    private func cap(_ title:String,_ count:Binding<Int>,_ speed:Binding<Int>) -> some View {
        HStack {
            Text(title).frame(width:106,alignment:.leading)
            Picker("Concurrent",selection:count) {
                ForEach(1...8,id:\.self) { Text(String($0)).tag($0) }
            }.labelsHidden().frame(width:66)
            Spacer()
            TextField("Unlimited",value:speed,format:.number.grouping(.never)).frame(width:80)
                .multilineTextAlignment(.trailing)
            Text("MB/s").foregroundStyle(.secondary)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Queue limits").font(.headline)
            Stepper("All machines · up to \(draft.parallel) active",value:$draft.parallel,in:1...8)
            HStack {
                Text("Total bandwidth")
                Spacer()
                TextField("Unlimited",value:Binding(get:{ draft.totalMB ?? 0 },set:{ draft.totalMB = $0 }),
                          format:.number.grouping(.never)).frame(width:80).multilineTextAlignment(.trailing)
                Text("MB/s").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Text("TYPE").frame(width:106,alignment:.leading)
                Text("MAX ACTIVE")
                Spacer()
                Text("TASK DEFAULT")
            }.font(.caption).foregroundStyle(.secondary)
            cap("Downloads",$draft.downloads,$draft.downloadMB)
            cap("Transfers",$draft.copies,$draft.copyMB)
            Text("0 = unlimited. Changes apply immediately. Tasks share the total across machines. Ollama is excluded.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("Reset") { draft = QueueLimits() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { downloads.configure(draft); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(draft != draft.validated)
            }
        }.padding(18).frame(width:400).onAppear { draft = downloads.limits }
    }
}

private struct TaskLimit: View {
    @ObservedObject var downloads: Downloads
    let job: Transfer
    @State private var open = false
    @State private var value = 0
    @State private var inherit = true
    var body: some View {
        Button {
            value = downloads.limits.speed(for:job)
            inherit = job.customMB == nil
            open = true
        } label: {
            Label(job.customMB.map { $0 == 0 ? "Unlimited" : "\($0) MB/s" } ?? "Speed limit",systemImage:"speedometer")
        }.help("Set this task’s maximum speed")
        .popover(isPresented:$open) {
            VStack(alignment:.leading,spacing:12) {
                Text("Task speed limit").font(.headline)
                Text(job.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Toggle("Use category default",isOn:$inherit)
                HStack {
                    TextField("Unlimited",value:$value,format:.number.grouping(.never))
                        .disabled(inherit).frame(width:92)
                    Text("MB/s · 0 = unlimited")
                }
                Text("The total limit still applies.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { open = false }.keyboardShortcut(.cancelAction)
                    Button("Apply") {
                        downloads.setLimit(job.id,mb:inherit ? nil : value)
                        open = false
                    }.keyboardShortcut(.defaultAction).disabled(!inherit && !(0...10000).contains(value))
                }
            }.padding(16).frame(width:300)
        }
    }
}

struct TransfersView: View {
    @ObservedObject var downloads: Downloads
    @State private var options = false
    @State private var all = true
    @State private var hovered: UUID?

    private var controls: some View {
        HStack(spacing:10) {
            let host = downloads.machine.isEmpty ? "This Mac" : downloads.machine
            BenchMenu(title:"Show transfers",value:all ? "All machines" : host,
                      symbol:"line.3.horizontal.decrease",width:172,items:["All machines",host]) { all = $0 == 0 }

            Spacer()
            Button { options = true } label: { Label("Limits",systemImage:"slider.horizontal.3") }
                .popover(isPresented:$options) { QueueOptions(downloads:downloads) }
            Button("Pause all") { downloads.pauseAll() }.disabled(!downloads.jobs.contains(where: \.canPause))
                .help("Pause all eligible tasks on all machines")
            Button("Resume all") { downloads.resumeAll() }.disabled(!downloads.jobs.contains { $0.state == "Paused" })
                .help("Resume paused tasks on all machines")
        }.buttonStyle(BenchButton())
    }
    private var expanded: UUID? { downloads.expandedTask }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var motion: Animation? { reduced ? nil : .spring(response:0.32,dampingFraction:0.88) }
    @Environment(\.benchPalette) private var palette
    private var priorityColor: Color { scheme == .dark ? Color.orange : Color(red:0.73,green:0.33,blue:0.035) }
    private func metric(_ label:String,_ value:String,_ symbol:String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Label(label,systemImage:symbol).foregroundStyle(.secondary).font(.callout)
            Text(value).font(.system(size:19,weight:.semibold)).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var summary:some View {
        TimelineView(.periodic(from:.now,by:1)) { _ in
            let rates = downloads.jobs.filter { $0.state == "Downloading" }.compactMap { downloads.rate(for:$0.id).speed() }
            HStack(spacing:18) {
                metric("Running now", "\(downloads.running) of \(downloads.limits.parallel) at a time","square.stack")
                Divider()
                metric("Speed now",rates.isEmpty ? "—" : String(format:"%.1f MB/s",rates.reduce(0,+)/1e6),"speedometer")
                Divider()
                metric("Speed limit",downloads.limits.aggregate > 0 ? "\(downloads.limits.aggregate) MB/s" : "Auto","slider.horizontal.3")
                    .help("Applies to Hugging Face and file transfers. Ollama manages its own speed.")
                Divider()
                metric("Paused",String(downloads.jobs.filter { $0.state == "Paused" }.count),"pause.circle")
            }.frame(height:47).padding(15).benchSurface()
        }
    }

    var body: some View {
        let jobs = downloads.jobs.filter { all || $0.host == downloads.machine || $0.origin?.host == downloads.machine }
        let pending = jobs.filter(\.reorderable)
        let rest = jobs.filter { !$0.reorderable }
        VStack(alignment:.leading,spacing:10) {
            if downloads.jobs.isEmpty {
                // With nothing queued there is nothing to count or to pause. The tab is one line then:
                // what will show up here, and the limits, which can be set before a transfer exists.
                HStack(spacing:12) {
                    Image(systemName:"arrow.down.to.line").font(.title3).foregroundStyle(.secondary).frame(width:26)
                    VStack(alignment:.leading,spacing:2) {
                        Text("No transfers").font(.headline)
                        Text("Downloads, copies and moves between machines show up here with their speed and time left.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:12)
                    Button { options = true } label: { Label("Limits",systemImage:"slider.horizontal.3") }
                        .buttonStyle(BenchButton(quiet:true)).popover(isPresented:$options) { QueueOptions(downloads:downloads) }
                    Button("Download…") { downloads.present() }.buttonStyle(BenchButton())
                }.padding(15).frame(maxWidth:.infinity,alignment:.leading).benchSurface()
                if !downloads.saveError.isEmpty { Text(downloads.saveError).foregroundStyle(.orange) }
                Spacer(minLength:0)
            } else {
            summary
            controls
            if !pending.isEmpty {
                HStack(spacing:14) {
                    Text("Queue · \(pending.count)").fontWeight(.semibold)
                    Spacer()
                    Label("Drag to the top to prioritize",systemImage:"arrow.up.arrow.down")
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,6)
            }
            if !downloads.saveError.isEmpty { Text(downloads.saveError).foregroundStyle(.orange) }
            if jobs.isEmpty {
                // Other machines have transfers and this one has none.
                Text("No transfers on " + (downloads.machine.isEmpty ? "this Mac" : downloads.machine) + ". Show all machines to see the rest.")
                    .foregroundStyle(.secondary).padding(15).frame(maxWidth:.infinity,alignment:.leading).benchSurface()
                Spacer(minLength:0)
            } else {
                List {
                    ForEach(pending) { job in row(job) }
                        .onMove { offsets,index in
                            withAnimation(motion) { downloads.reorder(pending.map(\.id),from:offsets,to:index) }
                        }
                    ForEach(rest) { job in row(job) }
                }.listStyle(.plain).scrollContentBackground(.hidden)
                .animation(motion,value:expanded)

            }
            }
        }
    }
    private func icon(_ symbol:String,_ hint:String,accent:Color? = nil,action:@escaping ()->Void) -> some View {
        Button(action:action) { Image(systemName:symbol) }
            .buttonStyle(BenchButton(icon:true,accent:accent)).help(hint).accessibilityLabel(hint)
    }
    private func row(_ job:Transfer) -> some View {
        let hot = downloads.priorityID == job.id
        let open = expanded == job.id
        let toggle = { withAnimation(motion) { downloads.expandedTask = open ? nil : job.id } }
        return VStack(alignment:.leading,spacing:10) {
            HStack(spacing:12) {
                Canvas { context,_ in
                    for x in [2,8] {
                        for y in [2,8,14] {
                            context.fill(Path(ellipseIn:CGRect(x:x,y:y,width:3,height:3)),with:.foreground)
                        }
                    }
                }.frame(width:14,height:19).foregroundStyle(.secondary).contentShape(Rectangle())
                    .opacity(job.reorderable ? 1 : 0).help("Drag to reorder")
                TransferMeter(job:job,rate:downloads.rate(for:job.id),accent:hot ? priorityColor : nil)
                    .contentShape(Rectangle()).onTapGesture(perform:toggle)
                if job.reorderable {
                    icon("arrow.up",hot ? "Clear priority" : job.managed ? "Give priority" : "Prioritize start only",accent:hot ? priorityColor : nil) {
                        withAnimation(motion) { downloads.prioritize(hot ? nil : job.id) }
                    }
                    if job.state == "Paused" {
                        icon("play.fill","Resume") { downloads.resume(job.id) }
                    } else {
                        icon("pause.fill","Pause") { downloads.pause(job.id) }.disabled(!job.canPause)
                    }
                } else if job.state == "Review move" {
                    Button("Review…") { downloads.present(job) }
                }
                Button(action:toggle) { DisclosureArrow(open:open) }
                    .buttonStyle(BenchButton(icon:true)).help(open ? "Hide details" : "Show details")
                    .accessibilityLabel(open ? "Hide details" : "Show details")
            }
            if !job.message.isEmpty { Text(job.message).font(.callout).foregroundStyle(.secondary).padding(.leading,26) }
            if open {
                details(job).padding(.leading,26).transition(reduced ? .identity : .reveal)
            }
        }.padding(.horizontal,14).padding(.vertical,14)
        .onHover { inside in
            if inside { hovered = job.id }
            else if hovered == job.id { hovered = nil }
        }
        .background(hot ? priorityColor.opacity(0.09) : Color.primary.opacity(open ? 0.052 : hovered == job.id ? 0.03 : 0),
                    in:RoundedRectangle(cornerRadius:14,style:.continuous))
        .benchSurface()
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top:2,leading:0,bottom:2,trailing:0))
        .listRowBackground(Color.clear)
    }
    private func details(_ job:Transfer) -> some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(alignment:.firstTextBaseline,spacing:8) {
                Image(systemName:"arrow.turn.down.right").accessibilityLabel("Destination")
                Group {
                    if let origin = job.origin, let disk = job.disk {
                        Text((job.move ? "Move to " : "Copy to ") + origin.destination(disk))
                    } else { Text(job.disk?.cache ?? "Server storage") }
                }.textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
            .padding(.top,8)
            if let file = job.file { Text(file).textSelection(.enabled) }
            HStack {
                if job.active {
                    if job.managed {
                        let share = downloads.allocations[job.id] ?? 0
                        if share > 0 { Text(diskSize(Int64(share)) + "/s allocated").monospacedDigit() }
                        else if job.state == "Downloading" { Text("Auto bandwidth") }
                        Spacer()
                        TaskLimit(downloads:downloads,job:job).buttonStyle(BenchButton(quiet:true))
                    } else { Text("Ollama controls bandwidth"); Spacer() }
                    if job.state == "Waiting for connection" {
                        Button("Retry now") { downloads.reconnect(job.id) }
                    }
                    Button { downloads.cancel(job.id) } label: { Label("Cancel transfer",systemImage:"xmark") }.buttonStyle(BenchButton(quiet:true))
                        .disabled(!job.reorderable || (job.move && job.state == "Downloading" && !job.canPause))
                } else if job.state == "Review move" {
                    Button("Dismiss") { downloads.dismiss(job.id) }
                } else if job.state != "Finished" {
                    Button("Retry…") { downloads.present(job) }
                }
            }
        }.font(.callout).foregroundStyle(.secondary)
    }
}
