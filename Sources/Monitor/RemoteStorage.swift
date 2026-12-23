import SwiftUI
import WidgetCore

struct DriveSummary<Actions:View>:View {
    let disk:ModelDisk
    @ViewBuilder let actions:()->Actions
    @Environment(\.benchPalette) private var palette
    var body:some View {
        let used = max(0,disk.total-disk.free)
        let ratio = min(1,Double(used)/Double(max(1,disk.total)))
        VStack(spacing:10) {
            HStack {
                Image(systemName:"internaldrive").foregroundStyle(palette.accent)
                Text(diskSize(disk.free)).font(.system(size:21,weight:.semibold)).monospacedDigit()
                Text("free of " + diskSize(disk.total)).foregroundStyle(.secondary)
                Spacer()
                Text(String(format:"%.0f%% used",ratio*100)).monospacedDigit().foregroundStyle(.secondary)
                actions().buttonStyle(BenchButton())
            }
            GeometryReader { geo in
                Capsule().fill(Color.primary.opacity(0.08)).overlay(alignment:.leading) {
                    Capsule().fill(ratio > 0.9 ? Color.sand : palette.accent).frame(width:ratio*geo.size.width)
                }
            }.frame(height:8)
        }.padding(15).benchSurface().help(disk.root)
    }
}

struct RemoteStorage: View {
    let snapshot: MachineLibrary
    @ObservedObject var downloads: Downloads
    @State private var selected = ""
    @State private var query = ""
    var body: some View {
        VStack(alignment:.leading, spacing:14) {
            if let disk = snapshot.drives.first(where: { $0.root == selected }) ?? snapshot.drives.first {
                DriveSummary(disk:disk) {
                    Button("Download here…") { downloads.present(Transfer(source:.huggingFace,name:"",host:downloads.machine,disk:disk)) }
                        .disabled(!disk.writable)
                }
                HStack {
                    BenchMenu(title:"Drive",value:disk.name,symbol:"internaldrive",width:190,items:snapshot.drives.map(\.name)) { [drives = snapshot.drives] i in
                        selected = drives[i].root
                    }
                    Text(disk.root).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    ResourceSearch(prompt:"Search indexed folders",query:$query).frame(maxWidth:340)
                }
                ScrollView {
                    LazyVStack(spacing:9) {
                        let items = snapshot.items.filter { $0.drive == disk.root && (query.isEmpty || $0.path.localizedCaseInsensitiveContains(query)) }
                        if items.isEmpty { Text("No indexed folders on this drive").foregroundStyle(.secondary).padding() }
                        ForEach(items) { item in
                            HStack {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(URL(fileURLWithPath:item.path).lastPathComponent).fontWeight(.medium).lineLimit(1)
                                    Text(item.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(item.path)
                                }
                                Spacer()
                                Text(diskSize(item.bytes)).monospacedDigit().fixedSize()
                                Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.path,forType:.string) }
                            }
                            Divider()
                        }
                    }
                }.padding(15).buttonStyle(BenchButton()).benchSurface()
                Text(snapshot.partial ? "Partial scan · some files were skipped" : "Indexed model and experiment folders only").foregroundStyle(.secondary)
            } else { Text("No drives reported").foregroundStyle(.secondary) }
        }.onAppear { selected = snapshot.items.first?.drive ?? snapshot.drives.first?.root ?? "" }
    }
}
