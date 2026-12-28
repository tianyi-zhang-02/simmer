import AppKit
import SwiftUI
import UserNotifications
import WidgetCore

extension Delegate: UNUserNotificationCenterDelegate, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { model.active = false }
    func windowDidMiniaturize(_ notification: Notification) { model.active = false }
    func windowDidDeminiaturize(_ notification: Notification) { model.active = true }

    func prepareManagement() {
        model.toggle = { [weak self] in self?.toggleNotifications() }
        model.edit = { [weak self] in self?.edit() }
        model.saveAppearance = { [weak self] original,edited in
            guard let self else { throw ResourceError("Simmer is closing.") }
            let current = try Data(contentsOf:self.file)
            let latest = try Config.parse(current)
            guard original.theme == latest.theme, original.palette == latest.palette,
                  original.remoteHistoryDays == latest.remoteHistoryDays, original.overview == latest.overview,
                  original.runLine == latest.runLine, original.widgetRuns == latest.widgetRuns,
                  original.menuBarRun == latest.menuBarRun, original.widgetStyle == latest.widgetStyle else {
                throw ResourceError("Settings changed in widget.json. Reopen Settings to load the latest values.")
            }
            var data = try Config.updatingAppearance(current,theme:edited.theme,palette:edited.palette,remoteHistoryDays:edited.remoteHistoryDays)
            // Display keys are written only when they change, so an untouched file keeps following the defaults.
            if edited.overview != latest.overview || edited.runLine != latest.runLine
                || edited.widgetRuns != latest.widgetRuns || edited.menuBarRun != latest.menuBarRun
                || edited.widgetStyle != latest.widgetStyle {
                data = try Config.updatingDisplay(data,overview:edited.overview,runLine:edited.runLine,
                                                  widgetRuns:edited.widgetRuns,menuBarRun:edited.menuBarRun,widgetStyle:edited.widgetStyle)
            }
            try data.write(to:self.file,options:.atomic)
            self.reload()
            self.show(self.model.sample)
        }
        UNUserNotificationCenter.current().delegate = self
        pressureSource.setEventHandler { [weak self] in
            guard let self else { return }
            self.pressure = !self.pressureSource.data.contains(.normal)
            self.next = .distantPast
        }
        pressureSource.resume()
    }

    @objc func openDashboard() {
        if dashboard == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 730),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
            panel.delegate = self
            panel.title = "Simmer"
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: Dashboard(model:model,remote:remote))
            panel.center()
            dashboard = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        if let dashboard {
            dashboard.appearance = config.theme == .system ? nil : NSAppearance(named: config.theme == .dark ? .darkAqua : .aqua)
            model.active = true
            if !dashboard.isVisible { model.presentation += 1 }
            presentDashboard(dashboard)
        }
        next = .distantPast
        if !CommandLine.arguments.contains("--check") { tick() }
    }

    func updateManagement(_ sample: Snapshot) {
        let now = Date()
        let alerts = insights.update(sample, pressure: pressure, config: config,
                                     time: now.timeIntervalSince1970, enabled: model.notifications)
        model.issues = insights.issues
        model.sample = sample
        if !CommandLine.arguments.contains("--check") { remote.localRuns(sample,save:config.historyHours > 0) }
        for issue in alerts {
            let content = UNMutableNotificationContent()
            content.title = "Simmer · " + issue.label
            content.body = issue.advice
            let request = UNNotificationRequest(identifier: issue.rawValue, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { [weak self] error in
                if let error { DispatchQueue.main.async { self?.model.notice = error.localizedDescription } }
            }
        }

        let hours = config.historyHours
        if loadedHours != hours {
            loadedHours = hours
            model.hours = hours
            do {
                stored = try history.load(hours: hours)
                model.historyError = false
            } catch {
                stored = []
                model.historyError = true
            }
        }
        let point = Point(sample, date: now)
        if hours > 0 && now.timeIntervalSince(stored.last?.date ?? .distantPast) >= 60 && sample.values[.cpu] != nil {
            stored.removeAll { now.timeIntervalSince($0.date) > Double(3600 * hours) }
            stored.append(point)
            let rows = Array(stored.suffix(61))
            queue.async { [history] in
                do { try history.save(rows, hours: hours) }
                catch { DispatchQueue.main.async { self.model.historyError = true } }
            }
        }
        model.points = stored.last?.date == now ? stored : stored + [point]
    }

    private func toggleNotifications() {
        if model.notifications {
            model.notifications = false
            RunForecasts.shared.disableAlerts()
            model.notice = ""
            UserDefaults.standard.set(false, forKey: "notifications")
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            DispatchQueue.main.async {
                self.model.notifications = granted
                UserDefaults.standard.set(granted, forKey: "notifications")
                self.model.notice = error?.localizedDescription ?? (granted ? "" :
                    "Allow Simmer in System Settings → Notifications, then enable alerts here.")
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            if let key = response.notification.request.content.userInfo["experiment"] as? String {
                self.remote.loadRuns()
                self.model.resourceTab = 0
                self.model.page = 3
                self.model.historyRun = self.remote.runs.first { $0.historyKey == key }
            } else { self.model.page = 0 }
            self.openDashboard()
            completion()
        }
    }
}
