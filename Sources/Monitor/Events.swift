import SwiftUI
import UserNotifications
import WidgetCore

final class Events: ObservableObject {
    static let shared = Events()
    struct Entry: Identifiable {
        let id = UUID()
        let time = Date()
        let machine: String
        let text: String
        let warning: Bool
    }
    @Published private(set) var entries = [Entry]()
    @Published var unread = false
    private var states = [String:Bool]()
    private var sent = [String:Date]()
    private var counts = [String:Int]()

    func add(_ host:String, _ text:String, warning:Bool = false, notify:Bool = true) {
        let name = host.isEmpty ? "This Mac" : host
        entries.insert(Entry(machine:name,text:text,warning:warning),at:0)
        entries = Array(entries.prefix(100))
        if warning { unread = true }
        let key = name + "/" + text
        guard notify, UserDefaults.standard.bool(forKey:"notifications"),
              !CommandLine.arguments.contains("--check"),
              Date().timeIntervalSince(sent[key] ?? .distantPast) >= 120 else { return }
        sent[key] = Date()
        let content = UNMutableNotificationContent()
        content.title = "Simmer · " + name
        content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil))
    }
    func state(_ host:String, _ key:String, _ bad:Bool, _ problem:String, _ recovery:String, after:Int = 1) {
        let id = host + "/" + key
        counts[id] = bad ? (counts[id] ?? 0)+1 : 0
        if bad && (counts[id] ?? 0) < after { return }
        let previous = states.updateValue(bad,forKey:id)
        if previous != bad && (bad || previous != nil) { add(host,bad ? problem : recovery,warning:bad) }
    }
    func connection(_ host:String, _ ok:Bool) {
        state(host,"ssh",!ok,"SSH check failed · live data unavailable","SSH connection restored")
    }
    func resource(_ host:String, _ reading:RemoteSnapshot) {
        connection(host,true)
        let ram = Double(reading.ramUsed)/Double(max(1,reading.ram))
        state(host,"ram",ram > 0.95,"RAM above 95% for three checks","RAM usage recovered",after:3)
        state(host,"gpu",reading.gpus.contains { ($0.temperature ?? 0) >= 85 },
              "GPU at or above 85 °C for three checks","GPU temperature recovered",after:3)
        state(host,"home",reading.diskFree < 5_000_000_000,"Home drive below 5 GB free","Home drive space recovered")
    }
    func storage(_ host:String, _ disks:[ModelDisk]) {
        for disk in disks {
            state(host,"space"+disk.root,disk.free < 5_000_000_000,disk.name + " below 5 GB free",disk.name + " free space recovered")
        }
    }
}

