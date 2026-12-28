import Foundation
import Security
import SwiftUI
import WidgetCore

private enum WandbKey {
    static var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"Bench.Wandb.Cloud",
         kSecAttrAccount as String:"api.wandb.ai"]
    }
    static func read() throws -> String {
        var q = query
        q[kSecReturnData as String] = true
        var result:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess,
              let data = result as? Data,let key = String(data:data,encoding:.utf8) else {
            throw ResourceError("Enter your W&B API key or allow Keychain access.")
        }
        return key
    }
    static func set(_ key:String?) throws {
        let q = query as CFDictionary
        if let key {
            let attrs = [kSecValueData as String:Data(key.utf8)]
            var status = SecItemUpdate(q,attrs as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(attrs) { _,new in new } as CFDictionary,nil)
            }
            if status != errSecSuccess { throw ResourceError("Could not store the W&B key in Keychain.") }
        } else {
            let status = SecItemDelete(q)
            if status != errSecSuccess && status != errSecItemNotFound { throw ResourceError("Cannot remove the Keychain item.") }
        }
    }
}

@MainActor final class WandbSync:ObservableObject {
    static let shared = WandbSync()
    @Published var busy = false
    @Published var waiting = false
    var loginTask:Task<Void,Never>?
    @Published var message = ""
    @Published var projects = UserDefaults.standard.stringArray(forKey:"wandbProjects") ?? []
    @Published var automatic = UserDefaults.standard.bool(forKey:"wandbAuto") {
        didSet { UserDefaults.standard.set(automatic,forKey:"wandbAuto") }
    }
    @Published var account = UserDefaults.standard.string(forKey:"wandbAccount") ?? ""
    @Published var catalog = [String:[String]]()
    @Published var selection = Set(UserDefaults.standard.stringArray(forKey:"wandbProjects") ?? [])
    @Published var progress:Double?
    @Published var loadingCatalog = false
    @Published var unavailable = [String]()
    @Published var stopRequested = false
    var connected:Bool { !account.isEmpty || !projects.isEmpty }
    var preview:Bool { CommandLine.arguments.contains("--check") }
    private func checkStopped() throws {
        if stopRequested { throw CancellationError() }
    }

    typealias Login = TrainingLog.RemoteLogin
    @Published var source = UserDefaults.standard.data(forKey:"wandbRemoteLogin").flatMap { try? JSONDecoder().decode(Login.self,from:$0) }
    @Published var remoteAccounts = [String:String]()
    @Published var remoteIssues = [String:String]()
    @Published var checkingHost = false
    private var probe:Task<Void,Never>?
    var sourceLabel:String { source.map { $0.host + " · " + $0.system } ?? "This Mac" }

    func stopProbe() {
        probe?.cancel()
        probe = nil
        checkingHost = false
    }

    // Hosts the user has asked to check. Opening W&B Cloud checks them again without asking.
    private var checkedHosts:[String] { UserDefaults.standard.stringArray(forKey:"wandbRemoteHosts") ?? [] }

    func checkRemote(_ host:String,automatic:Bool = false) {
        guard !host.isEmpty,!preview,!checkingHost,!connected else { return }
        if !automatic && !checkedHosts.contains(host) { UserDefaults.standard.set(checkedHosts+[host],forKey:"wandbRemoteHosts") }
        checkingHost = true
        remoteAccounts = [:]
        remoteIssues = [:]
        probe = Task {
            for system in ["WSL","Windows"] {
                let candidate = Login(host:host,system:system)
                do {
                    let viewer = try await Task.detached(priority:.utility) {
                        try TrainingLog.catalog(key:"",via:candidate)
                    }.value
                    guard !Task.isCancelled else { return }
                    if let name = viewer.account { remoteAccounts[system] = name }
                } catch {
                    guard !Task.isCancelled else { return }
                    remoteIssues[system] = error.localizedDescription
                }
            }
            checkingHost = false
            if automatic,!connected,!busy,!waiting,remoteAccounts.count == 1,let match = remoteAccounts.first {
                load(remote:Login(host:host,system:match.key,account:match.value))
            }
        }
    }

    func load(_ secret:String = "",bringForward:Bool = false,remote:Login? = nil) {
        guard !busy,!preview else { return }
        let via = remote ?? source
        guard via == nil || secret.isEmpty else { return }
        busy = true
        stopProbe()
        stopWaiting()
        loadingCatalog = true
        stopRequested = false
        progress = nil
        message = "Verifying W&B account…"
        Task {
            defer { busy = false; loadingCatalog = false; progress = nil }
            do {
                let key = try await Task.detached { try via != nil ? "" : secret.isEmpty ? WandbKey.read() : secret }.value
                let viewer = try await Task.detached { try TrainingLog.catalog(key:key,via:via) }.value
                try checkStopped()
                guard let name = viewer.account,let teams = viewer.names,!teams.isEmpty else {
                    throw ResourceError("No W&B account found.")
                }
                if !secret.isEmpty { try await Task.detached { try WandbKey.set(key) }.value }
                if !account.isEmpty && name != account {
                    projects = []
                    selection = []
                    automatic = false
                    UserDefaults.standard.removeObject(forKey:"wandbProjects")
                }
                source = via
                if let via { UserDefaults.standard.set(try JSONEncoder().encode(via),forKey:"wandbRemoteLogin") }
                if bringForward {
                    NSApp.activate(ignoringOtherApps:true)
                    NSApp.windows.first { $0.attachedSheet != nil }?.makeKeyAndOrderFront(nil)
                }
                UserDefaults.standard.removeObject(forKey:"wandbSignedOut")
                account = name
                UserDefaults.standard.set(name,forKey:"wandbAccount")
                unavailable = []
                var updated = [String:[String]]()
                for (index,team) in teams.enumerated() {
                    message = "Reading \(team) · \(index+1) of \(teams.count)"
                    progress = Double(index)/Double(teams.count)
                    var paths = Set<String>(), seen = Set<String>()
                    var cursor:String?
                    do {
                        repeat {
                            try checkStopped()
                            let current = cursor
                            let page = try await Task.detached(priority:.utility) {
                                try TrainingLog.catalog(key:key,entity:team,cursor:current,via:via)
                            }.value
                            for project in page.names ?? [] { paths.insert(team+"/"+project) }
                            cursor = page.cursor
                            if let cursor,!seen.insert(cursor).inserted { throw ResourceError("Repeated project cursor.") }
                        } while cursor != nil
                        updated[team] = paths.sorted()
                    } catch is CancellationError { throw CancellationError() }
                    catch { unavailable.append(team) }
                }
                try checkStopped()
                catalog = updated
                let count = updated.values.reduce(0) { $0 + $1.count }
                message = "\(count) projects · \(updated.count) workspaces"
            } catch is CancellationError { message = "Project refresh stopped." }
            catch { message = error.localizedDescription }
        }
    }

    func openCatalog(host:String = "") {
        if pending != nil { return }
        if preview {
            if CommandLine.arguments.contains("--check-catalog") {
                account = "preview"
                catalog = ["personal":["personal/vision","personal/embeddings"],"lab":["lab/finetuning","lab/evaluation","lab/vision"]]
                selection = ["lab/finetuning","personal/vision"]
                message = "5 projects · 2 workspaces"
            }
            return
        }
        if connected && catalog.isEmpty { load() }
        else if !connected && !UserDefaults.standard.bool(forKey:"wandbSignedOut") {
            findLogin()
            if checkedHosts.contains(host) { checkRemote(host,automatic:true) }
        }
    }
    struct Pending:Codable {
        let host:String
        let count:Int
        var paths:[String]?
    }
    @Published var pending = UserDefaults.standard.data(forKey:"wandbPending").flatMap { try? JSONDecoder().decode(Pending.self,from:$0) } {
        didSet {
            if let pending { UserDefaults.standard.set(try? JSONEncoder().encode(pending),forKey:"wandbPending") }
            else { UserDefaults.standard.removeObject(forKey:"wandbPending") }
        }
    }
    func queueOffline(host:String,count:Int) {
        guard !host.isEmpty,count>0,!preview,pending == nil,!connected else { return }
        pending = Pending(host:host,count:count)
    }
    func cancelPending() {
        pending = nil
        if busy { stopRequested = true }
        else { message = "Offline download cancelled." }
    }
    private func startPending(_ request:Pending) {
        next = Date().addingTimeInterval(60)
        if let paths = request.paths, source?.host == request.host,source?.system == "WSL" {
            sync(paths,"")
            return
        }
        busy = true
        stopRequested = false
        message = "Checking \(request.host) · WSL…"
        let login = Login(host:request.host,system:"WSL",account:source?.account ?? "")
        Task {
            do {
                let viewer = try await Task.detached { try TrainingLog.catalog(key:"",via:login) }.value
                guard let name = viewer.account,let teams = viewer.names else { throw ResourceError("Missing W&B account") }
                let verified = Login(host:request.host,system:"WSL",account:name)
                var found = [String:[String]]()
                for team in teams {
                    var cursor:String?, visited = Set<String>()
                    repeat {
                        try checkStopped()
                        let start = cursor
                        let page = try await Task.detached { try TrainingLog.catalog(key:"",entity:team,cursor:start,via:verified) }.value
                        found[team,default:[]] += (page.names ?? []).map { team+"/"+$0 }
                        cursor = page.cursor
                        if let cursor,!visited.insert(cursor).inserted { throw ResourceError("Repeated W&B cursor.") }
                    } while cursor != nil
                }
                try checkStopped()
                let paths = Set(found.values.flatMap { $0 })
                guard paths.count == request.count else {
                    pending = nil
                    busy = false
                    message = "Project count changed. Review selection before syncing."
                    return
                }
                source = verified
                account = name
                UserDefaults.standard.set(try JSONEncoder().encode(verified),forKey:"wandbRemoteLogin")
                UserDefaults.standard.set(name,forKey:"wandbAccount")
                UserDefaults.standard.removeObject(forKey:"wandbSignedOut")
                catalog = found
                selection = paths
                pending = Pending(host:request.host,count:request.count,paths:paths.sorted())
                busy = false
                sync(paths.sorted(),"")
            } catch {
                busy = false
                message = pending == nil ? "Offline download cancelled." : "Waiting for \(request.host) · retry in 1 min. \(error.localizedDescription)"
            }
        }
    }
    private var next = Date.distantPast
    func tick() {
        if let pending,!preview,!busy,Date() >= next { startPending(pending); return }
        guard automatic,!projects.isEmpty,!busy,Date() >= next,!CommandLine.arguments.contains("--check") else { return }
        sync(projects,"")
    }

    func sync(_ requested:[String],_ secret:String) {
        guard !busy else { return }
        guard !requested.isEmpty,requested.allSatisfy({ $0.range(of:#"^[^/\s]+/[^/\s]+$"#,options:.regularExpression) != nil }) else {
            message = "Use one entity/project per line."
            return
        }
        let via = source
        busy = true
        stopRequested = false
        progress = 0
        next = Date().addingTimeInterval(pending == nil ? 900 : 60)
        message = "Reading projects…"
        Task {
            defer { busy = false; progress = nil }
            do {
                let key = try await Task.detached { try via != nil ? "" : secret.isEmpty ? WandbKey.read() : secret }.value
                var rows = [String:CloudRun]()
                for (index,project) in requested.enumerated() {
                    try checkStopped()
                    let start = rows.count
                    message = "\(index+1)/\(requested.count) · \(project) · \(start) runs read"
                    var cursor:String?
                    var visited = Set<String>()
                    repeat {
                        let current = cursor
                        let batch = try await Task.detached(priority:.utility) {
                            try TrainingLog.cloud(key:key,project:project,cursor:current,via:via)
                        }.value
                        try checkStopped()
                        for row in batch.runs { rows[row.path] = row }
                        cursor = batch.cursor
                        if let cursor,!visited.insert(cursor).inserted { throw ResourceError("Repeated W&B cursor. Saved runs unchanged.") }
                        let completed = rows.count-start
                        let fraction = cursor == nil ? 1.0 : min(0.99,Double(completed)/Double(max(1,batch.total ?? 1)))
                        progress = 0.25*(Double(index)+fraction)/Double(requested.count)
                        let total = batch.total.map { "/\($0)" } ?? ""
                        message = "\(index+1)/\(requested.count) · \(project) · \(completed)\(total) runs · \(rows.count) total"
                    } while cursor != nil
                }
                try checkStopped()
                let snapshot = rows.values.sorted { $0.path < $1.path }
                var pointCount = 0
                for (i,row) in snapshot.enumerated() {
                    try checkStopped()
                    progress = 0.25 + 0.75 * Double(i)/Double(snapshot.count)
                    message = "Saving history \(i+1)/\(snapshot.count) · \(row.name)"
                    pointCount += try await Task.detached(priority:.utility) {
                        try Registry.shared.cacheHistory(row) { cursor in
                            try TrainingLog.cloud(key:key,project:row.project,cursor:cursor,run:String(row.path.split(separator:"/").last!),via:via)
                        }
                    }.value
                }
                try checkStopped()
                message = "Saving runs…"
                try await Task.detached {
                    if !secret.isEmpty { try WandbKey.set(key) }
                    try Registry.shared.replaceCloud(snapshot)
                }.value
                if projects.isEmpty { automatic = true }
                projects = requested
                next = Date().addingTimeInterval(900)
                UserDefaults.standard.set(projects,forKey:"wandbProjects")
                UserDefaults.standard.set(automatic,forKey:"wandbAuto")
                pending = nil
                message = "\(rows.count) runs · \(pointCount) points cached · " + Date().formatted(date:.omitted,time:.shortened)
            } catch is CancellationError { message = "Sync stopped. Saved runs unchanged." }
            catch { message = (pending == nil ? "" : "Retry in 1 min · ") + error.localizedDescription }
        }
    }

    func disconnect() {
        do {
            pending = nil
            stopWaiting()
            stopProbe()
            if source == nil { try WandbKey.set(nil) }
            source = nil
            remoteAccounts = [:]
            remoteIssues = [:]
            UserDefaults.standard.removeObject(forKey:"wandbRemoteLogin")
            UserDefaults.standard.set(true,forKey:"wandbSignedOut")
            account = ""
            catalog = [:]
            selection = []
            unavailable = []
            UserDefaults.standard.removeObject(forKey:"wandbAccount")
            projects = []
            automatic = false
            UserDefaults.standard.removeObject(forKey:"wandbProjects")
            UserDefaults.standard.removeObject(forKey:"wandbAuto")
            message = "Disconnected. Saved runs remain available offline."
        } catch { message = error.localizedDescription }
    }

    func history(_ row:CloudRun) async -> (TrainingLog?,String?) {
        let registry = Registry.shared
        if let log = registry.storedCloudLog(row) { return (log,nil) }
        let cached = row.summary
        guard projects.contains(row.project) else { return (cached,"W&B offline · saved summary") }
        do {
            let via = source
            let log = try await Task.detached(priority:.utility) {
                let key = try via == nil ? WandbKey.read() : ""
                _ = try registry.cacheHistory(row) { cursor in
                    try TrainingLog.cloud(key:key,project:row.project,cursor:cursor,run:String(row.path.split(separator:"/").last!),via:via)
                }
                guard let log = registry.storedCloudLog(row) else { throw ResourceError("History unavailable") }
                return log
            }.value
            return (log,nil)
        } catch { return (cached,error.localizedDescription) }
    }
}

struct WandbSheet:View {
    let host:String
    @ObservedObject var sync:WandbSync
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var search = ""
    @State private var path = ""
    @State private var advanced = false
    @State private var collapsed = Set<String>()
    private var groups:[String:[String]] {
        var groups = sync.catalog
        let known = Set(groups.values.flatMap { $0 })
        let missing = Set(sync.projects).union(sync.selection).subtracting(known)
        if !missing.isEmpty { groups["Other projects"] = missing.sorted() }
        return groups
    }
    private func toggle(_ paths:[String]) {
        if sync.selection.isSuperset(of:paths) { sync.selection.subtract(paths) }
        else { sync.selection.formUnion(paths) }
    }
    private func group(_ name:String,_ paths:[String]) -> some View {
        let count = paths.filter { sync.selection.contains($0) }.count
        let other = name == "Other projects"
        return VStack(alignment:.leading,spacing:5) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration:0.15)) {
                        if !collapsed.insert(name).inserted { collapsed.remove(name) }
                    }
                } label: {
                    Image(systemName:collapsed.contains(name) ? "chevron.right" : "chevron.down").frame(width:14)
                    Text(name).font(.headline)
                }.buttonStyle(.plain)
                Text("\(count)/\(paths.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !paths.isEmpty {
                    Button(count == paths.count ? "Clear" : "Select all") { toggle(paths) }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                }
            }.padding(.vertical,4)
            if !collapsed.contains(name) {
                ForEach(paths,id:\.self) { item in
                    Toggle(isOn:Binding(get:{ sync.selection.contains(item) },set:{ _ in toggle([item]) })) {
                        Text(other ? item : String(item.dropFirst(name.count+1))).lineLimit(1).truncationMode(.middle)
                    }.toggleStyle(.checkbox).padding(.leading,18).help(item)
                }
                if paths.isEmpty { Text("No projects").font(.caption).foregroundStyle(.secondary).padding(.leading,18) }
            }
            Divider().padding(.top,5)
        }
    }
    private var remoteChooser:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label(host,systemImage:"server.rack").font(.headline)
                Spacer()
                if sync.checkingHost { ProgressView().controlSize(.small) }
                Button("Check both") { sync.checkRemote(host) }
                    .disabled(sync.busy || sync.checkingHost || sync.preview)
            }
            ForEach(["WSL","Windows"],id:\.self) { system in
                HStack {
                    Text(system).frame(width:72,alignment:.leading)
                    if let name = sync.remoteAccounts[system] {
                        Label(name,systemImage:"checkmark.circle").lineLimit(1)
                        Spacer()
                        Button("Use login") {
                            sync.load(remote:.init(host:host,system:system,account:name))
                        }.disabled(sync.busy || sync.preview)
                    } else {
                        Text(sync.remoteIssues[system] ?? (sync.checkingHost ? "Checking…" : "Not checked"))
                            .lineLimit(1).foregroundStyle(.secondary)
                    }
                }
            }
            Text("W&B requests run on this host. The key stays there.").font(.caption).foregroundStyle(.secondary)
        }.padding(12).benchSurface()
    }
    private var picker:some View {
        let all = groups
        let visible = all.mapValues { paths in paths.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) } }
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                TextField("Search teams and projects",text:$search).textFieldStyle(.roundedBorder)
                Text("\(sync.selection.count) selected").foregroundStyle(.secondary).monospacedDigit()
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:6) {
                    ForEach(visible.keys.sorted(),id:\.self) { name in
                        if let paths = visible[name],search.isEmpty || !paths.isEmpty { group(name,paths) }
                    }
                    if visible.values.allSatisfy({ $0.isEmpty }) {
                        Text(sync.loadingCatalog ? "Reading projects…" : "No matching projects").foregroundStyle(.secondary)
                    }
                }.padding(10)
            }.frame(height:220).benchSurface()
            if !sync.unavailable.isEmpty {
                Text("Could not load " + sync.unavailable.joined(separator:", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            DisclosureGroup("Add a project by path",isExpanded:$advanced) {
                HStack {
                    TextField("entity/project",text:$path).textFieldStyle(.roundedBorder)
                    Button("Add") { sync.selection.insert(path); path = "" }
                        .disabled(path.range(of:#"^[^/\s]+/[^/\s]+$"#,options:.regularExpression) == nil)
                }
            }.font(.callout)
            if !sync.projects.isEmpty {
                Toggle("Sync every 15 minutes",isOn:$sync.automatic)
                Text("Sync replaces the cloud list with the selected projects. Disconnect keeps saved data.").foregroundStyle(.secondary).font(.caption)
            }
        }.disabled(sync.busy)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Label("W&B Cloud",systemImage:"cloud").font(.title2.bold())
                Spacer()
                if sync.connected {
                    Text(sync.account).foregroundStyle(.secondary).lineLimit(1)
                    Button { sync.load() } label: { Image(systemName:"arrow.clockwise") }
                        .disabled(sync.busy).help("Refresh teams and projects")
                }
            }
            if let request = sync.pending {
                Label("Saving "+String(request.count)+" projects for offline use",systemImage:"arrow.down.circle")
                Text(request.host+" · WSL · Resumes automatically when connected.").foregroundStyle(.secondary)
            } else if sync.connected {
                HStack {
                    Label(sync.sourceLabel,systemImage:sync.source == nil ? "laptopcomputer" : "server.rack")
                    if let remote = sync.source,let issue = sync.remoteIssues[remote.system == "WSL" ? "Windows" : "WSL"] {
                        Spacer()
                        Text((remote.system == "WSL" ? "Windows" : "WSL") + " · " + issue).lineLimit(1)
                    }
                }.font(.caption).foregroundStyle(.secondary)
                picker
            }
            else {
                if !host.isEmpty { remoteChooser }
                Text("This Mac · Use an existing wandb login or connect with a key.").fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button { sync.findLogin(browser:true) } label: {
                        Label("Open W&B in browser",systemImage:"arrow.up.right.square")
                    }.buttonStyle(BenchButton(primary:true))
                    Button("Check this Mac") { sync.findLogin() }
                }.disabled(sync.busy || sync.preview)
                VStack(spacing:9) {
                    Label("Drop W&B API key here",systemImage:"arrow.down.doc").font(.headline)
                    SecureField("Or enter a key",text:$key).textFieldStyle(.roundedBorder)
                }.padding(14).frame(maxWidth:.infinity).benchSurface()
                .dropDestination(for:String.self) { items,_ in
                    guard items.count == 1,let value = items.first else { return false }
                    return sync.acceptKey(value)
                }
                Text("Simmer verifies the key with W&B and saves it in macOS Keychain. No clipboard monitoring.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if sync.busy {
                if let progress = sync.progress { ProgressView(value:progress) }
                else { ProgressView().controlSize(.small) }
            }
            if !sync.message.isEmpty { Text(sync.message).font(.callout).fixedSize(horizontal:false,vertical:true).lineLimit(3) }
            HStack {
                if sync.pending != nil {
                    Button("Cancel download") { sync.cancelPending() }
                } else if sync.busy {
                    Button(sync.stopRequested ? "Stopping…" : "Stop") { sync.stopRequested = true }.disabled(sync.stopRequested)
                } else if sync.waiting {
                    Button("Stop checking") { sync.stopWaiting(); sync.message = "" }
                } else if sync.connected {
                    Button("Disconnect") { sync.disconnect(); key = ""; search = "" }.disabled(sync.preview)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if sync.pending != nil { EmptyView() }
                else if sync.connected {
                    Button("Sync selected") { sync.sync(sync.selection.sorted(),"") }
                        .buttonStyle(BenchButton(primary:true)).disabled(sync.selection.isEmpty || sync.busy || sync.preview)
                } else {
                    Button("Connect") { sync.load(key.trimmingCharacters(in:.whitespacesAndNewlines)); key = "" }
                        .buttonStyle(BenchButton(primary:true)).disabled(key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || sync.busy)
                }
            }
        }.buttonStyle(BenchButton()).padding(22).frame(width:520).onAppear { sync.openCatalog(host:host) }.onDisappear { sync.stopWaiting(); sync.stopProbe() }
    }
}

struct WandbLinkSheet:View {
    let run:Experiment
    @Environment(\.dismiss) private var dismiss
    @State private var rows = [CloudRun]()
    @State private var query = ""
    @State private var issue = ""
    private func select(_ path:String?) {
        do {
            try TrainingArchive(root:Registry.shared.root).overrideCloud(run,path:path)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Link W&B run").font(.title2.bold())
            Text(run.name).lineLimit(1)
            Text("Choose the same run in W&B. Simmer keeps the process and its local log.").font(.callout).foregroundStyle(.secondary)
            TextField("Search name or entity/project/run ID",text:$query).textFieldStyle(.roundedBorder)
            if !issue.isEmpty { Text(issue).foregroundStyle(.secondary) }
            List(rows.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query) },id:\.path) { row in
                HStack {
                    VStack(alignment:.leading) {
                        Text(row.name).lineLimit(1)
                        Text(row.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if row.path == run.cloud?.path { Image(systemName:"checkmark") }
                    Button("Link") { select(row.path) }
                }
            }.frame(height:240)
            HStack {
                Button("Use automatic match") { select(nil) }
                if run.cloud != nil { Button("Unlink") { select("") } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.buttonStyle(BenchButton()).padding(22).frame(width:505)
            .onAppear {
                do {
                    rows = try Registry.shared.cloudRuns().sorted { $0.created > $1.created }
                    if rows.isEmpty { issue = "Sync a project in W&B Cloud first." }
                } catch { issue = error.localizedDescription }
            }
    }
}
