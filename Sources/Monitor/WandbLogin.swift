import AppKit
import Foundation

enum WandbLogin {
    static let url = URL(string:"https://wandb.ai/authorize")!

    static func read() -> String? {
        guard let script = Bundle.main.url(forResource:"wandb_local",withExtension:"py") else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        process.arguments = ["-IB",script.path,"--bench-pipe"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+4,execute:timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,!data.isEmpty else { return nil }
        return String(data:data,encoding:.utf8)
    }

    static func version() -> [Date?] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let custom = ProcessInfo.processInfo.environment["NETRC"]
        let files = custom.map { [URL(fileURLWithPath:($0 as NSString).expandingTildeInPath)] } ??
            [home.appendingPathComponent(".netrc"),home.appendingPathComponent("_netrc")]
        return files.map { try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate }
    }
}

@MainActor extension WandbSync {
    func stopWaiting() {
        loginTask?.cancel()
        loginTask = nil
        waiting = false
    }

    func findLogin(browser:Bool = false) {
        guard !preview,!busy,!connected else { return }
        stopWaiting()
        var previous = WandbLogin.version()
        if browser && !NSWorkspace.shared.open(WandbLogin.url) {
            message = "Could not open the W&B sign-in page."
            return
        }
        waiting = true
        message = browser ? "Watching for a local W&B CLI login for five minutes. Web sign-in alone does not connect Simmer." : "Checking this Mac for a W&B login…"
        loginTask = Task {
            for attempt in 0..<(browser ? 150 : 1) {
                if attempt > 0 {
                    do { try await Task.sleep(nanoseconds:2_000_000_000) } catch { return }
                }
                guard !Task.isCancelled,!busy,!connected else { return }
                let current = WandbLogin.version()
                if attempt > 0 && previous == current { continue }
                let secret = await Task.detached(priority:.utility) { WandbLogin.read() }.value
                guard !Task.isCancelled,!busy,!connected else { return }
                if let secret {
                    waiting = false
                    load(secret,bringForward:browser)
                    return
                }
                previous = current
            }
            waiting = false
            message = browser ? "No new local login detected. Retry or use a key below." : "No W&B Cloud login found on this Mac."
        }
    }

    func acceptKey(_ raw:String) -> Bool {
        let value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !preview,!busy,!connected,value.range(of:#"^[A-Za-z0-9_-]{40,4096}$"#,options:.regularExpression) != nil else {
            message = "Use a W&B Cloud API key."
            return false
        }
        stopWaiting()
        load(value,bringForward:true)
        return true
    }
}
