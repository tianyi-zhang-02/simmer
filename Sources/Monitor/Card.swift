import SwiftUI
import WidgetCore

struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .underWindowBackground
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}


// AppKit owns dragging for the entire panel. Resolve clicks against the
// actual SwiftUI button bounds after scaling, without hard-coded hit boxes.
struct WidgetTarget: NSViewRepresentable {
    final class Region:NSView {
        var action:(()->Void)?
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
    }
    let action:()->Void
    func makeNSView(context:Context) -> Region { Region() }
    func updateNSView(_ view:Region,context:Context) { view.action = action }
    static func activate(in view:NSView,at point:NSPoint) -> Bool {
        if let region = view as? Region, region.bounds.contains(region.convert(point,from:nil)) {
            region.action?()
            return true
        }
        return view.subviews.contains { activate(in:$0,at:point) }
    }
}

struct Card: View {
    @ObservedObject var remote:Connections
    let config:Config
    let sample:Snapshot
    let invalid:Bool
    var issue:Issue?
    var runs:[(name:String,text:String,tone:RunTone)] = []
    // Set when the card was opened from the pet: shrinks it back.
    var collapse:(() -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Namespace private var picker
    private var dark:Bool { scheme == .dark }
    private var reduced:Bool { systemReduced || checkReducedMotion }
    private var palette:BenchPalette { BenchPalette(config.palette,dark:dark) }
    private var away:Bool { remote.widgetRemote }
    private var snapshot:RemoteSnapshot? { away && remote.live ? remote.displayed : nil }
    private var gpu:RemoteSnapshot.GPU? { snapshot?.gpus.first }
    private var color:Color { away ? palette.remote : palette.local }

    private func tab(_ label:String,_ symbol:String,_ selected:Bool, action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing:6) {
                if !remote.hasWSL { Image(systemName:symbol).font(.system(size:12,weight:.medium)) }
                Text(label).font(.system(size:12,weight:.semibold)).truncationMode(.middle)
            }.foregroundStyle(selected ? Color.primary : Color.secondary)
                .padding(.horizontal,5).frame(maxWidth:.infinity).frame(height:28)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius:8,style:.continuous)
                            .fill(Color.white.opacity(dark ? 0.14 : 0.94))
                            .shadow(color:.black.opacity(0.07),radius:2,y:1)
                            .matchedGeometryEffect(id:"machine",in:picker)
                    }
                }
                .background(WidgetTarget(action:action)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body:some View {
        let shape = RoundedRectangle(cornerRadius:25,style:.continuous)
        VStack(spacing:0) {
            HStack(spacing:7) {
                Image(nsImage:Brand.face).resizable().interpolation(.high).frame(width:25,height:25)
                Text(away && remote.hasWSL ? remote.selected : config.title).font(.system(size:16,weight:.semibold)).minimumScaleFactor(0.7)
                Spacer(minLength:0)
                Circle().fill(status.1).frame(width:6,height:6)
                Text(status.0).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary).fixedSize()
                if let collapse {
                    Button(action:collapse) {
                        Image(systemName:"arrow.down.right.and.arrow.up.left").font(.system(size:10,weight:.semibold))
                            .foregroundStyle(.secondary).frame(width:22,height:22)
                            .background(Color.primary.opacity(0.07),in:Circle())
                            .background(WidgetTarget(action:collapse)).contentShape(Circle())
                    }.buttonStyle(.plain).help("Back to the pet").accessibilityLabel("Back to the pet")
                }
            }.frame(height:25)
            HStack(spacing:2) {
                tab("This Mac","laptopcomputer",!away) { remote.showWidget("") }
                if remote.hasWSL {
                    tab("Windows","desktopcomputer",away && remote.windows) {
                        remote.scope(true); remote.showWidget(remote.widgetHost)
                    }
                    tab("WSL","terminal",away && !remote.windows) {
                        remote.scope(false); remote.showWidget(remote.widgetHost)
                    }
                } else {
                    tab(remote.widgetHost.isEmpty ? "Remote…" : remote.widgetHost,"server.rack",away) {
                        if !remote.widgetHost.isEmpty { remote.showWidget(remote.widgetHost) }
                        else if let event = NSApp.currentEvent { (event.window as? Panel)?.onMenu?(event) }
                    }
                }
            }.padding(3).background(Color.primary.opacity(0.067),in:RoundedRectangle(cornerRadius:11))
                .animation(reduced ? nil : .benchNavigation,value:away ? remote.historyHost : "").padding(.top,11)
            ForEach(config.sections,id:\.self) { section in
                switch section {
                case .rings:
                    HStack(spacing:0) {
                        if away {
                            gauge("GPU",gpu?.utilization.map { Double($0)/100 },palette.accent)
                            Spacer()
                            gauge("VRAM",vram,color)
                        } else {
                            ForEach(config.rings.indices,id:\.self) { i in
                                if i > 0 { Spacer() }
                                let metric = config.rings[i]
                                let custom = config.ringColors != Config().ringColors
                                gauge(metric.label,sample.values[metric], custom ? BenchPalette.ink(config.ringColors[i],dark:dark) : (i == 0 ? palette.accent : color))
                            }
                        }
                    }.padding(.horizontal,9).padding(.top,16)
                case .summary:
                    HStack(spacing:0) {
                        if away {
                            stat("CPU",snapshot?.cpu.map { String(format:"%.0f%%",$0) } ?? "—")
                            Spacer(minLength:10)
                            stat(snapshot?.ramLabel ?? "RAM",snapshot?.ramLine ?? "—")
                        } else {
                            ForEach(config.summary,id:\.self) { metric in
                                if metric != config.summary.first { Spacer(minLength:10) }
                                stat(metric.label,sample.display(metric))
                            }
                        }
                    }.padding(.horizontal,5).frame(height:21).padding(.top,12)
                case .apps:
                    VStack(alignment:.leading,spacing:0) {
                        if section != config.sections.first { Divider().padding(.bottom,11) }
                        HStack {
                            Text(away ? "PROCESS MEMORY" : "APP MEMORY").tracking(0.65)
                            Spacer()
                            if let gpu,let used = gpu.used,let total = gpu.total {
                                Text(String(format:"VRAM %.1f / %.0f GiB",Double(used)/1024,Double(total)/1024))
                            }
                        }.font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary).frame(height:16).padding(.bottom,5)
                        rankings.frame(height:CGFloat(config.appCount*30),alignment:.top)
                    }.padding(.top,14)
                }
            }
            if !runs.isEmpty {
                // The runs closest to finishing, wherever they are running.
                Divider().padding(.top,12).padding(.bottom,5)
                ForEach(runs.indices,id:\.self) { i in
                    HStack(spacing:7) {
                        Circle().fill(runs[i].tone.color(palette)).frame(width:7,height:7).frame(width:16)
                        Text(runs[i].name).truncationMode(.middle)
                        Spacer(minLength:6)
                        Text(runs[i].text).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }.font(.system(size:12,weight:.medium)).frame(height:20).padding(.top,4)
                }
            }
        }
        .lineLimit(1).padding(.horizontal,20).padding(.vertical,16)
        .frame(width:310).fixedSize()
        .background {
            Glass()
            Color(white:dark ? 0.115 : 0.991).opacity(dark ? 0.82 : 0.87)
            LinearGradient(colors:[color.opacity(dark ? 0.12 : 0.072),palette.accent.opacity(0.022)],
                           startPoint:.topLeading,endPoint:.bottomTrailing)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(dark ? 0.16 : 0.8),lineWidth:0.8))
    }

    private var vram:Double? {
        guard let used = gpu?.used,let total = gpu?.total,total > 0 else { return nil }
        return Double(used)/Double(total)
    }
    private var status:(String,Color) {
        if invalid { return ("Config",.orange) }
        if away {
            if remote.windowsMissing { return ("Unavailable",.orange) }
            if remote.live {
                if let temp = gpu?.temperature { return ("\(temp) °C",temp >= 85 ? .orange : .green) }
                return ("Live",.green)
            }
            if remote.failures[remote.selected] != nil { return ("Offline",.orange) }
            return remote.loading.contains(remote.selected) || remote.snapshot == nil ? ("Connecting",.secondary) : ("Stale",.orange)
        }
        if let issue { return (issue.label,issue == .heat ? .red : .orange) }
        switch sample.thermal {
        case .nominal: return ("Normal",.green)
        case .fair: return ("Warm",.yellow)
        case .serious: return ("Hot",.orange)
        case .critical: return ("Critical",.red)
        @unknown default: return ("—",.gray)
        }
    }
    private func gauge(_ label:String,_ value:Double?,_ tint:Color) -> some View {
        let progress = min(1,max(0,value ?? 0))
        let display = value.map { String(format:"%.0f%%",$0*100) } ?? "—"
        return ZStack {
            Circle().strokeBorder(tint.opacity(0.135),lineWidth:6.5)
            Circle().inset(by:3.25).trim(from:0,to:progress)
                .stroke(tint,style:StrokeStyle(lineWidth:6.5,lineCap:.round))
                .rotationEffect(.degrees(-90))
            VStack(spacing:2) {
                Text(display).font(.system(size:28,weight:.semibold)).monospacedDigit()
                Text(label).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
            }
        }.frame(width:108,height:108)
    }
    private func stat(_ title:String,_ value:String) -> some View {
        HStack(spacing:7) {
            Text(title).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }.font(.system(size:13)).minimumScaleFactor(0.78)
    }
    @ViewBuilder private var rankings:some View {
        VStack(spacing:0) {
            if away {
                let jobs = (snapshot?.jobs ?? []).sorted { $0.memory > $1.memory }.prefix(config.appCount)
                if jobs.isEmpty {
                    Text(remote.windowsMissing ? "Windows unavailable · retrying" : snapshot == nil ? (remote.failures[remote.selected] == nil ? "Waiting for a reading…" : "Offline · retrying automatically") : "No visible processes")
                        .foregroundStyle(.secondary).frame(height:30)
                }
                ForEach(jobs) { job in
                    row(job.name,job.memory) {
                        Image(systemName:"terminal").foregroundStyle(color).font(.system(size:15))
                    }
                }
            } else {
                let top = sample.apps.prefix(config.appCount)
                if top.isEmpty { Text("Waiting for apps…").foregroundStyle(.secondary).frame(height:30) }
                ForEach(top) { app in
                    let name = FileManager.default.displayName(atPath:app.id)
                    row(name.hasSuffix(".app") ? String(name.dropLast(4)) : name,Int64(app.bytes)) {
                        Image(nsImage:NSWorkspace.shared.icon(forFile:app.id)).resizable()
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func row<Icon:View>(_ name:String,_ bytes:Int64,@ViewBuilder icon:()->Icon) -> some View {
        HStack(spacing:9) {
            icon().frame(width:23,height:23)
            Text(name).truncationMode(.tail)
            Spacer(minLength:0)
            Text(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.decimal)).monospacedDigit().fixedSize().foregroundStyle(.secondary)
        }.font(.system(size:13,weight:.medium)).frame(height:30)
    }
}
