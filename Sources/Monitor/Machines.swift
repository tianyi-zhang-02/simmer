import SwiftUI
import WidgetCore

// What each machine burns: the color of its own load, chosen with the same steadiness as the pet's
// fire, so a reading that hovers at a threshold does not make a machine change color back and forth.
@MainActor final class MachineFires: ObservableObject {
    static let shared = MachineFires()
    @Published private(set) var fuels = [String: FlameFuel]()
    private var choosers = [String: FlameChooser]()

    // `host` is the SSH alias, or nothing for this Mac.
    func read(_ host: String, _ load: Workload, now: Date = Date()) {
        var chooser = choosers[host] ?? FlameChooser()
        let next = chooser.update(load, at: now)
        choosers[host] = chooser
        if fuels[host] != next { fuels[host] = next }
    }
    func fuel(_ host: String) -> FlameFuel { fuels[host] ?? .amber }
    // The fire a run is under: its machine's, or a plain one when it only reports itself.
    func fuel(_ run: Experiment) -> FlameFuel { run.remoteHost.map(fuel) ?? (run.pid != nil ? fuel("") : .amber) }
    func forget(_ host: String) { choosers[host] = nil; fuels[host] = nil }
}

extension FlameFuel {
    // The color a reading is drawn in while its machine burns this. White is a pale blue here, and
    // as lettering it is the blue, since a white flame cannot be read on a white sheet.
    func mark(_ scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch self {
        case .red: return BenchPalette.raw(dark ? "F0704A" : "D9562B")
        case .amber: return BenchPalette.raw(dark ? "F5A524" : "E98A00")
        case .blue: return BenchPalette.raw(dark ? "6AA0FF" : "2F6BFF")
        case .white: return BenchPalette.raw(dark ? "DCE8FF" : "86A8FF")
        case .green: return BenchPalette.raw(dark ? "4CC38A" : "1F9A58")
        case .violet: return BenchPalette.raw(dark ? "A98BF5" : "7A45D6")
        }
    }
    func lettering(_ scheme: ColorScheme) -> Color { self == .white ? FlameFuel.blue.mark(scheme) : mark(scheme) }
}

// Every machine, this Mac first and then each connected one, in one of two ways. A few machines are
// cards: words in a strict order and two rows of lit segments, as a console shows what is
// available. Many machines are rows on one sheet, with their bars in one column so that they
// compare at a glance. Either way a reading is drawn in the color of its machine's load, and none
// of the machines has to be the selected one to be current. A machine opens its page.
struct MachineList: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var remote: Connections
    @ObservedObject private var forecasts = RunForecasts.shared
    @ObservedObject private var fires = MachineFires.shared
    @Environment(\.colorScheme) private var scheme
    // "cards", "rows", or nothing for whichever suits the number of machines.
    @AppStorage("machinesLayout") private var chosen = ""

    private struct Card: Identifiable {
        let id: String          // the SSH alias, or nothing for this Mac
        let name: String
        var kind = ""           // what the machine is: its GPU, or its size
        var help = ""
        var gpu: Double?        // how hard the GPU is working, 0...100
        var held: Double?       // how much of the memory a run could use is taken, 0...100
        var heldName = "VRAM"
        var room = ""           // what is left of it, in words
        var state = "Idle"      // what is going on it
        var attention = false   // the state is something to look at
        var going = false       // a run of ours is on it
    }

    // A card's name without the maker's, which every card of the kind shares.
    private func short(_ name: String) -> String {
        name.replacingOccurrences(of: "NVIDIA ", with: "").replacingOccurrences(of: "GeForce ", with: "")
    }
    // The runs that are going on a machine, and when the next of them is expected to end.
    private func going(_ host: String, now: Date) -> String? {
        let live = remote.runs.filter { run in
            run.state == "running" && !remote.endedRuns.contains(run.historyKey)
                && (host.isEmpty ? run.remoteHost == nil && run.pid != nil : run.remoteHost == host)
        }
        guard let first = live.first else { return nil }
        var said = live.count == 1 ? first.name : "\(live.count) runs"
        if let next = live.compactMap({ forecasts.estimates[$0.historyKey]?.finish }).min() {
            said += " · " + (next > now ? (live.count == 1 ? "" : "next ") + Forecast.span(next.timeIntervalSince(now)) + (live.count == 1 ? " left" : "")
                             : "past estimate")
        }
        return said
    }

    private var cards: [Card] {
        let now = Date()
        let machine = ProcessInfo.processInfo
        // A capture meant to be shared describes a stand-in machine.
        let installed = Connections.demo ? Demo.memory : machine.physicalMemory, cores = Connections.demo ? Demo.cores : machine.processorCount
        var mac = Card(id: "", name: "This Mac")
        mac.gpu = model.sample.values[.gpu].map { $0 * 100 }
        // This Mac's GPU has no memory of its own. What a run can use is the memory of the Mac.
        mac.heldName = "Memory"
        mac.kind = "\(cores) cores · " + ByteCountFormatter.string(fromByteCount: Int64(installed), countStyle: .memory)
        if let used = model.sample.values[.memory] {
            mac.held = used * 100
            mac.room = String(format: "%.1f GB free", Double(installed) * (1 - used) / 1_073_741_824)
        }
        if let issue = model.issues.first?.label { mac.state = issue; mac.attention = true }
        else if let runs = going("", now: now) { mac.state = runs; mac.going = true }
        var list = [mac]
        for host in remote.machines.prefix(Connections.most) {
            var card = Card(id: host, name: host)
            let runs = going(host, now: now)
            guard remote.fresh(host, now: now), let reading = remote.reading(host) else {
                let failure = remote.failures[host]
                // With the window open a machine without a current reading is being read.
                card.state = failure != nil ? "No answer" : "Reading…"
                card.attention = failure != nil
                card.help = failure ?? ""
                card.kind = runs.map { "Last known: " + $0 } ?? "Not read"
                list.append(card)
                continue
            }
            let names = reading.gpus.map { short($0.name) }
            card.kind = names.isEmpty ? "No GPU" : names.count == 1 ? names[0]
                : Set(names).count == 1 ? "\(names.count) × \(names[0])" : "\(names.count) GPUs"
            card.gpu = reading.gpus.compactMap(\.utilization).max().map(Double.init)
            // With several GPUs, the one with the most room is the one that matters for the next run.
            let rooms = reading.gpus.compactMap { gpu -> (free: Int, total: Int)? in
                guard let total = gpu.total, let used = gpu.used, total > 0 else { return nil }
                return (max(0, total - used), total)
            }
            if let most = rooms.max(by: { $0.free < $1.free }) {
                card.held = (1 - Double(most.free) / Double(most.total)) * 100
                card.room = Capacity.size(most.free) + " free"
            }
            if let runs { card.state = runs; card.going = true }
            // A busy GPU with no run of ours on it is somebody's work all the same. The machine says
            // that nothing here is followed, so "no runs" is not read as "idle".
            else if (card.gpu ?? 0) >= 50 { card.state = "Busy · nothing tracked"; card.attention = true }
            list.append(card)
        }
        return list
    }

    private func open(_ host: String) {
        if host.isEmpty { model.page = 4; return }
        if remote.selected != host { remote.select(host) }
        model.page = 5
    }
    private func disconnect(_ host: String) {
        model.downloads.disconnect(host)
        if model.downloads.machine == host { model.downloads.machine = "" }
        remote.forget(host)
    }
    private func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0) } ?? "—" }
    private func tip(_ card: Card) -> String {
        card.state == "Busy · nothing tracked" ? "The GPU is working, and Simmer follows no run on this machine. Open it to track a process."
            : card.help.isEmpty ? "Open " + card.name : card.help
    }

    // What is going on a machine. Something to look at carries a sign, not only a color: color is
    // spent on the load.
    private func state(_ card: Card) -> some View {
        HStack(spacing: 6) {
            if card.attention {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.orange)
            } else {
                Circle().fill(card.going ? fires.fuel(card.id).mark(scheme) : Color.primary.opacity(0.2)).frame(width: 6, height: 6)
            }
            Text(card.state).font(.callout.weight(card.going || card.attention ? .medium : .regular))
                .foregroundStyle(card.going || card.attention ? Color.primary : Color.secondary).lineLimit(1).truncationMode(.middle)
        }
    }
    // A quantity as ten segments, lit for what is taken, as a console shows what is available.
    private func segments(_ value: Double?, _ color: Color) -> some View {
        let lit = Int(((value ?? 0) / 10).rounded())
        return HStack(spacing: 2.5) {
            ForEach(0..<10, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(index < lit ? color : color.opacity(0.17)).frame(width: 9, height: 5)
            }
        }.animation(checkReducedMotion ? nil : .easeOut(duration: 0.25), value: lit)
            .accessibilityHidden(true)
    }

    private func face(_ card: Card) -> some View {
        let fuel = fires.fuel(card.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text(percent(card.gpu)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(card.gpu == nil ? Color.secondary : fuel.lettering(scheme))
            }
            Text(card.kind).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).padding(.top, 1)
            HStack {
                Text("GPU").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                segments(card.gpu, fuel.mark(scheme))
            }.padding(.top, 12)
            HStack {
                Text(card.heldName + (card.room.isEmpty ? "" : " · " + card.room)).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                segments(card.held, fuel.mark(scheme))
            }.padding(.top, 7)
            SheetRule(margin: 13).padding(.top, 12)
            state(card).padding(.top, 10)
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    // A bar for one quantity, which settles on its value.
    private func bar(_ value: Double?, _ color: Color, _ height: CGFloat) -> some View {
        GeometryReader { geo in
            Capsule().fill(color.opacity(0.16)).overlay(alignment: .leading) {
                Settled(value: min(1, max(0, (value ?? 0) / 100))) { share in Capsule().fill(color).frame(width: max(height, geo.size.width * share)) }
            }
        }.frame(height: height)
    }
    private func row(_ card: Card) -> some View {
        let fuel = fires.fuel(card.id)
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 1) {
                Text(card.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(card.kind).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }.frame(width: 128, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 9) {
                    Text("GPU").font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(width: 50, alignment: .leading)
                    bar(card.gpu, fuel.mark(scheme), 7)
                    Text(percent(card.gpu)).font(.callout.weight(.semibold)).monospacedDigit().frame(width: 84, alignment: .trailing)
                }
                HStack(spacing: 9) {
                    Text(card.heldName).font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(width: 50, alignment: .leading)
                    bar(card.held, Color.secondary.opacity(0.75), 4)
                    Text(card.room.isEmpty ? "—" : card.room).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 84, alignment: .trailing)
                }
            }
            state(card).frame(width: 214, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }.padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
    }

    // A host that turned up in the SSH configuration is offered. It is read only once it is
    // connected: that is the owner's to say, not the app's.
    private func offer(_ host: String, wide: Bool) -> some View {
        let words = Text("New in ~/.ssh/config. Simmer only reads it, over SSH.").font(.callout).foregroundStyle(.secondary)
        let buttons = HStack(spacing: 8) {
            Button("Connect") { remote.select(host) }.buttonStyle(BenchButton(primary: true))
            Button("Not now") { remote.dismiss(host) }.buttonStyle(BenchButton(quiet: true))
        }
        let name = HStack(spacing: 7) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Text(host).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
        }
        return Group {
            if wide {
                HStack(spacing: 14) { name; words.lineLimit(1); Spacer(minLength: 8); buttons }.padding(.horizontal, 14).padding(.vertical, 9)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    name
                    words.fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                    Spacer(minLength: 12)
                    buttons
                }.padding(13).frame(maxWidth: .infinity, minHeight: 138, alignment: .leading)
            }
        }.overlay {
            RoundedRectangle(cornerRadius: BenchRadius, style: .continuous)
                .stroke(Color.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1.1, dash: [5, 4]))
        }.transition(.scale(scale: 0.97).combined(with: .opacity))
    }

    private func layout(_ name: String, _ symbol: String, on: Bool) -> some View {
        Button { chosen = name } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(on ? Color.primary : Color.secondary)
                .frame(width: 26, height: 22).background(Color.primary.opacity(on ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(name == "cards" ? "Show machines as cards" : "Show machines as rows")
            .accessibilityLabel(name == "cards" ? "Cards" : "Rows").accessibilityAddTraits(on ? .isSelected : [])
    }

    var body: some View {
        let cards = cards
        // A few machines are cards. More than fit in one row of them are rows, unless the owner says otherwise.
        let rows = CommandLine.arguments.contains("--check-rows") || (chosen.isEmpty ? cards.count + remote.found.count > 4 : chosen == "rows")
        VStack(alignment: .leading, spacing: 9) {
            // The section is named on the page itself, and the way to one more machine is beside the name.
            HStack(spacing: 8) {
                Text("MACHINES").font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                Text("\(cards.count)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.tertiary)
                Spacer()
                HStack(spacing: 2) {
                    layout("cards", "square.grid.2x2", on: !rows)
                    layout("rows", "list.bullet", on: rows)
                }
                Button { remote.choosing = true } label: { Label("Connect a machine", systemImage: "plus") }
                    .buttonStyle(BenchButton(quiet: true)).help("Connect a machine over SSH")
            }.padding(.horizontal, 4)
            if rows {
                VStack(spacing: 0) {
                    ForEach(cards) { card in
                        Button { open(card.id) } label: { row(card) }.buttonStyle(RowButton(reach: 0)).help(tip(card))
                            .contextMenu { if !card.id.isEmpty { Button("Disconnect " + card.id) { disconnect(card.id) } } }
                        if card.id != cards.last?.id || !remote.found.isEmpty { Divider().padding(.leading, 14) }
                    }
                    ForEach(remote.found, id: \.self) { host in offer(host, wide: true).padding(6) }
                }.benchSurface()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 232), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(cards) { card in
                        Button { open(card.id) } label: { face(card) }.buttonStyle(CardButton()).help(tip(card))
                            .contextMenu { if !card.id.isEmpty { Button("Disconnect " + card.id) { disconnect(card.id) } } }
                            .transition(.scale(scale: 0.97).combined(with: .opacity))
                    }
                    ForEach(remote.found, id: \.self) { host in offer(host, wide: false) }
                }
            }
        }.animation(checkReducedMotion ? nil : .benchSettle, value: cards.map(\.id) + remote.found + [rows ? "rows" : "cards"])
    }
}

// A card that can be pressed. Under the pointer its edge firms up and it stays white: a card that
// turns gray reads as one that is switched off.
private struct CardButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: Configuration
        @State private var over = false
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduced
        var body: some View {
            configuration.label
                .benchSurface()
                .overlay {
                    RoundedRectangle(cornerRadius: BenchRadius, style: .continuous)
                        .stroke(Color.primary.opacity(over ? (scheme == .dark ? 0.34 : 0.22) : 0), lineWidth: 1.2)
                }
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .onHover { over = $0 }
                .animation(reduced || checkReducedMotion ? nil : .easeOut(duration: 0.14), value: over)
                .animation(reduced || checkReducedMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}
