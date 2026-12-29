import Carbon.HIToolbox
import DriveLink
import SwiftUI
import SystemExtensions
import os.log

/// Host app: activates the driver extension and is the Drobo's dashboard.
/// The app must be run from /Applications for activation to succeed with SIP enabled.
///
/// With the menu bar item on, the app keeps running after its window is closed, so it works as
/// a background agent: it keeps polling the Drobo, shows its state in the menu bar and posts
/// notifications when that state changes.
@main
struct DroboHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// This Mac's own Drobo. Always running, whichever Mac the window is showing.
    @StateObject private var local: DashboardModel
    @StateObject private var remote: RemoteCoordinator
    /// What the window and menu bar show: this Mac's Drobo, or a paired Mac's.
    private var dashboard: DashboardModel { remote.current }
    @StateObject private var updates = UpdateChecker()
    @StateObject private var commandLine = CommandLineTool()
    @AppStorage("showMenuBarItem") private var showMenuBarItem = true
    @AppStorage("updateChannel") private var updateChannel = UpdateChannel.release.rawValue

    init() {
        let local = DashboardModel()
        _local = StateObject(wrappedValue: local)
        _remote = StateObject(wrappedValue: RemoteCoordinator(local: local))
    }

    var body: some Scene {
        Window("Drobo", id: "main") {
            // Demo mode can show the menu bar panel in the window for review:
            // `-demo healthy -demoMenuPanel YES` (add `-demoOption YES` for the Option view).
            Group {
                if Demo.scenario != nil, UserDefaults.standard.bool(forKey: "demoMenuPanel") {
                    MenuBarPanel()
                } else {
                    ContentView()
                }
            }
                .environmentObject(dashboard)
                .environmentObject(remote)
                .environmentObject(updates)
                .environmentObject(commandLine)
                .onAppear { updates.check(UpdateChannel(rawValue: updateChannel) ?? .off) }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 940, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Drobo DriverKit") { About.show() }
            }
            CommandGroup(after: .appInfo) {
                Button(commandLine.actionTitle) { commandLine.performAction() }
                    .disabled(!commandLine.canAct)
                Button("Check for Updates…") {
                    updates.check(UpdateChannel(rawValue: updateChannel) ?? .off, interactive: true)
                }
                .disabled(updateChannel == UpdateChannel.off.rawValue)
                Button("Save Diagnostics…") { Diagnostics.save() }
            }
            CommandGroup(after: .appSettings) {
                Menu("When the Last Window Closes") {
                    CloseBehaviorControls(store: AppDelegate.menuBarMode.store, inMenu: true)
                }
                .disabled(!showMenuBarItem)
            }
        }

        MenuBarExtra(isInserted: $showMenuBarItem) {
            MenuBarPanel()
                .environmentObject(dashboard)
                .environmentObject(remote)
                .environmentObject(updates)
                .environmentObject(commandLine)
        } label: {
            MenuBarLabel(model: dashboard)
        }
        .menuBarExtraStyle(.window)

        Settings {
            TabView {
                PreferencesView().tabItem { Label("General", systemImage: "gearshape") }
                RemoteSettingsView(appName: "Drobo DriverKit", hosting: remote.hosting, machines: remote.machines)
                    .frame(width: 500, height: 480)
                    .tabItem { Label("Other Macs", systemImage: "network") }
            }
                .environmentObject(dashboard)
                .environmentObject(remote)
                .environmentObject(updates)
                .environmentObject(commandLine)
        }
    }
}

/// Decides what Quit means. The first time, it asks whether to keep the Drobo in the menu bar
/// (the app keeps monitoring in the background) or to quit completely, and remembers the answer;
/// Settings can change it. "Quit Completely" in the menu bar drop-down always quits.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let behaviorKey = "quitBehavior"      // "" = ask, "menubar", "quit"
    static var quitCompletely = false
    /// Set while Cmd-Q closes the windows to keep the app in the menu bar, so the close
    /// setting (which may say quit) doesn't override the quit setting.
    static var closingForQuitToMenuBar = false
    /// Closing the last window has its own question, asked the first time: stay in the menu bar
    /// (optionally without a Dock icon or Cmd-Tab entry) or quit. See MenuBarMode.swift.
    static let menuBarMode = MenuBarMode(appName: "Drobo", keyPrefix: "drobo.mac", menuBarKey: "showMenuBarItem") {
        AppDelegate.quitCompletely = true
        NSApp.terminate(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before this, closing the window always kept the app in the menu bar. Someone who already
        // answered the Quit question keeps that, with the Dock icon, and isn't asked on close.
        let store = Self.menuBarMode.store
        let defaults = UserDefaults.standard
        if defaults.object(forKey: store.answeredPromptKey) == nil,
           !(defaults.string(forKey: Self.behaviorKey) ?? "").isEmpty {
            store.save(CloseBehaviorSettings(keepRunningInMenuBar: true, hideDockIcon: false, hasAnsweredPrompt: true))
        }
        Self.menuBarMode.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        if Self.closingForQuitToMenuBar { return false }
        let quit = Self.menuBarMode.lastWindowClosed()
        // The menu bar item is off, or the person chose to quit: skip the question below.
        if quit { Self.quitCompletely = true }
        return quit
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.quitCompletely { return .terminateNow }
        // Log out, restart and shut down must never be held up by a question.
        if NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil { return .terminateNow }

        let defaults = UserDefaults.standard
        var behavior = defaults.string(forKey: Self.behaviorKey) ?? ""
        if behavior.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Keep Drobo in the menu bar?"
            alert.informativeText = "The app can stay in the menu bar to keep watching the Drobo and notify you when its status changes. You can change this later in Settings."
            alert.addButton(withTitle: "Keep in Menu Bar")
            alert.addButton(withTitle: "Quit Completely")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: behavior = "menubar"
            case .alertSecondButtonReturn: behavior = "quit"
            default: return .terminateCancel
            }
            defaults.set(behavior, forKey: Self.behaviorKey)
        }
        guard behavior == "menubar" else { return .terminateNow }
        defaults.set(true, forKey: "showMenuBarItem")
        // That answer covers closing the window too, so the windows closing below don't ask again.
        Self.menuBarMode.chooseMenuBarIfUnset()
        Self.closingForQuitToMenuBar = true
        for window in sender.windows where window.isVisible && window.styleMask.contains(.titled) {
            window.close()
        }
        // AppKit may check the last-window-closed rule after this run loop turn, so clear the flag then.
        DispatchQueue.main.async { Self.closingForQuitToMenuBar = false }
        return .terminateCancel
    }
}

/// Author and project links, used by the About panel and the dashboard footer.
enum About {
    static let author = "Joseph Mattiello"
    static let profileURL = URL(string: "https://github.com/JoeMatt")!
    static let projectURL = URL(string: "https://github.com/JoeMatt/drobo-driverkit")!

    static func show() {
        let credits = NSMutableAttributedString()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ]
        func add(_ text: String, link: URL? = nil) {
            var attributes = base
            if let link { attributes[.link] = link }
            credits.append(NSAttributedString(string: text, attributes: attributes))
        }
        add("A DriverKit driver and dashboard for the Drobo 8D.\nCreated by ")
        add(author, link: profileURL)
        add("\n\n")
        add("github.com/JoeMatt/drobo-driverkit", link: projectURL)
        add("\n\nNot affiliated with Drobo, Inc. MIT licensed.")
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Drobo DriverKit",
            .credits: credits,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "© 2026 \(author)",
        ])
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// App preferences (not the Drobo's own settings).
struct PreferencesView: View {
    @EnvironmentObject private var dashboard: DashboardModel
    @EnvironmentObject private var updates: UpdateChecker
    @EnvironmentObject private var commandLine: CommandLineTool
    @AppStorage("showMenuBarItem") private var showMenuBarItem = true
    @AppStorage("notificationsEnabled") private var notificationsEnabled = false
    @AppStorage("updateChannel") private var updateChannel = UpdateChannel.release.rawValue
    @AppStorage(AppDelegate.behaviorKey) private var quitBehavior = ""
    @AppStorage(Alerts.webhookKey) private var webhook = ""
    @AppStorage(VolumeIcons.automaticKey) private var automaticIcons = true
    @AppStorage(WriteAccess.automaticKey) private var automaticWrites = false
    @AppStorage(WriteAccess.cautionSeenKey) private var writeCautionSeen = false
    @EnvironmentObject private var remote: RemoteCoordinator
    @State private var confirmAutomaticWrites = false
    @State private var webhookStatus = ""
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError = ""

    var body: some View {
        Form {
            Toggle("Show Drobo in the menu bar", isOn: $showMenuBarItem)
            Text("With this off, closing the window quits the app.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("When I quit the app", selection: $quitBehavior) {
                Text("Ask me").tag("")
                Text("Keep it in the menu bar").tag("menubar")
                Text("Quit completely").tag("quit")
            }
            if showMenuBarItem {
                MenuIconPicker()
                CloseBehaviorControls(store: AppDelegate.menuBarMode.store)
            }
            Toggle("Allow writes on every Drobo volume", isOn: Binding(
                get: { automaticWrites },
                set: { on in
                    // The caution is shown once, the first time writing is turned on anywhere.
                    if on, !writeCautionSeen { confirmAutomaticWrites = true } else { setAutomaticWrites(on) }
                }))
            Text("Writing is turned on each time the Drobo connects, including for new volumes. A volume you set yourself on the Volumes tab keeps that choice either way. With this off, volumes are read-only until you allow writes for them.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Give Drobo volumes a Drobo icon in Finder", isOn: $automaticIcons)
            Text("The icon shows how full the volume is. It is a small file stored on the volume, so it only appears on volumes where you have turned on Allow writes; read-only volumes keep the standard icon.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Open at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, enabled in
                    loginError = LoginItem.set(enabled) ?? ""
                    launchAtLogin = LoginItem.isEnabled
                }
            if !loginError.isEmpty { Text(loginError).font(.caption).foregroundStyle(.red) }
            Toggle("Notify me when the Drobo's status changes", isOn: $notificationsEnabled)
                .onChange(of: notificationsEnabled) { _, enabled in
                    if enabled { Notifier.requestPermission() }
                }
            Text("Alerts cover status warnings, drive changes, I/O errors, and the Drobo disconnecting, restarting or coming back.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Also send alerts to", text: $webhook, prompt: Text("https://… (optional webhook)"))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            HStack {
                Button("Send Test Alert") {
                    webhookStatus = "Sending…"
                    Alerts.send(title: "Drobo test alert", body: "Alerts from Drobo DriverKit will arrive here.", level: "info") {
                        webhookStatus = $0 ?? "Sent."
                    }
                }
                .disabled(webhook.trimmingCharacters(in: .whitespaces).isEmpty)
                Text(webhookStatus).font(.caption).foregroundStyle(.secondary)
            }
            Text("Each alert is sent as a small JSON message to that address, so it reaches you when nobody is at this Mac. Leave it empty to keep alerts on this Mac only.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Check for updates", selection: $updateChannel) {
                ForEach(UpdateChannel.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .onChange(of: updateChannel) { _, channel in updates.check(UpdateChannel(rawValue: channel) ?? .off) }
            HStack {
                Button("Check Now") { updates.check(UpdateChannel(rawValue: updateChannel) ?? .off, interactive: true) }
                    .disabled(updateChannel == UpdateChannel.off.rawValue)
                if let url = updates.updateURL {
                    Button("View Update") { NSWorkspace.shared.open(url) }
                }
            }
            Text(updates.status.isEmpty ? "Version \(UpdateChecker.version)" : updates.status)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LabeledContent("Command line tool") {
                Button(commandLine.actionTitle) { commandLine.performAction() }
                    .disabled(!commandLine.canAct)
            }
            Text("`drobo` shows the Drobo's status in a terminal, for scripts and status lines. " + commandLine.statusText)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .onAppear { commandLine.refresh() }
            Text("Updates are not installed automatically yet: each copy of this app is built and signed by its owner. To update, pull the new source and rebuild.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460)
        .alert("Allow writes on every Drobo volume?", isPresented: $confirmAutomaticWrites) {
            Button("Allow Writes") {
                writeCautionSeen = true
                setAutomaticWrites(true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(WriteAccess.caution + "\n\nIf volumes are mounted now, they are ejected and reappear.")
        }
    }

    /// The setting is this Mac's, so it goes to this Mac's Drobo whichever Mac the window shows.
    private func setAutomaticWrites(_ on: Bool) {
        automaticWrites = on
        remote.local.writeAccessSettingChanged()
    }
}

// MARK: - Model

/// Polls the driver's published state every two seconds and runs the dashboard's actions.
/// What the speed test sheet shows.
struct SpeedTestState: Identifiable {
    let id = UUID()
    let name: String
    let url: URL
    let writable: Bool
    var running = false
    var phase = DroboMonitor.SpeedTestPhase.writing
    var fraction = 0.0
    /// Speed so far in the phase that is running, MB/s.
    var liveSpeed = 0.0
    var writeSpeed: Double?
    var result: DroboMonitor.SpeedTestResult?
    var failure: String?
}

/// A volume change waiting for confirmation.
struct VolumeRequest: Identifiable {
    let id = UUID()
    let action: DroboVolumeAction
}

final class DashboardModel: ObservableObject {
    @Published var snapshot = DroboSnapshot()
    @Published var volumes: [DroboVolume] = []
    @Published var luns: [DroboLUN] = []
    @Published var readRate: Double = 0             // bytes per second
    @Published var writeRate: Double = 0
    @Published var rebuildETA = ""
    @Published var message = ""
    @Published var pendingWritable: Set<Int> = []
    @Published var busy = false

    /// The other Mac's name when this model shows that Mac's Drobo (see Remote.swift). Such a
    /// model reads no driver and sends nothing itself: its state arrives over the network and
    /// every action is handed to the other Mac's own model, which applies its usual checks.
    let mirrorOf: String?
    /// Hands an action to the other Mac. Nil while there is no connection.
    var sendRemote: ((RemoteDroboAction) -> Void)?
    /// Called at the end of every poll, so connected Macs can be sent the new state.
    var onRefresh: (() -> Void)?
    /// Changes when the histories change, so a mirroring Mac knows to fetch them again.
    private(set) var historyStamp = 0
    /// Mirror only: the other Mac's last message, and whether its speed test has been seen running.
    var mirrorHostMessage = ""
    var mirrorSpeedSeen = false

    /// History for the Events and Performance tabs. Demo mode and mirrors never touch the saved log.
    let events: EventLog
    let bays: BayHistory
    /// The Drobo's own log as the driver returned it, kept for a mirroring Mac to parse.
    private(set) var droboLogData: Data?
    /// The Drobo's own event log, newest first, as last read through the driver.
    @Published var droboLog: [DroboLogEntry] = []
    @Published var droboLogStatus = ""
    private var droboLogRequested = false
    private var droboLogLoadedLength = -1
    private var droboLogAutomatic = false
    private var droboLogLastCheck = Date()
    /// Re-read the Drobo's log every hour and alert on new warnings. Off until a read has worked.
    static let logAutoKey = "droboLogAutoCheck"
    /// Set once the Drobo has returned a log this app could read.
    static let logWorksKey = "droboLogReadWorks"
    /// Time of the newest log entry already seen, so only later ones alert.
    static let logSeenKey = "droboLogSeenUntil"
    static let logCheckInterval: TimeInterval = 3600
    let performance = PerformanceHistory()

    private var timer: Timer?
    private var lastRead: UInt64 = 0
    private var lastWrite: UInt64 = 0
    private var lastSample = Date()
    private var rebuildStart: (date: Date, count: UInt32)?
    private var writableSeeded = false
    /// Sending the saved write choices again after the Drobo connects (WriteAccess.swift).
    /// When the driver was first seen ready on this connection, the tries made and the earliest
    /// time for the next, and whether this connection is settled (done, held or given up).
    private var restoreReadySince: Date?
    private var restoreAttempts = 0
    private var restoreNotBefore = Date.distantPast
    private var restoreSettled = false
    /// How long after the driver is ready the first try waits (the volume list has to arrive and
    /// macOS is still mounting), and how long each further try waits. The driver refuses the
    /// change while a disk is busy, which is usual in the first seconds.
    static let restoreDelays: [TimeInterval] = [6, 20, 45]
    /// How long a restore waits for the Drobo's health status and volume IDs before it goes
    /// on without them: read-only for whatever it could not check.
    static let restoreHealthWait: TimeInterval = 90
    private var awaitingCommand: (count: UInt64, name: String)?
    /// The volume change waiting for the person to confirm it (shown as a sheet), and the one
    /// sent and waiting for the Drobo's answer.
    @Published var volumeRequest: VolumeRequest?
    private var awaitingVolume: DroboVolumeAction?
    private var extendedAttempted = false

    /// The app setting behind "Read drive details". The driver forgets it when it restarts.
    static let extendedKey = "readDriveDetails"
    /// True when the Drobo's status is known and current: the page has been read and the
    /// driver is still polling it (it stops after a timeout and leaves the last page published).
    static func healthKnown(_ snapshot: DroboSnapshot) -> Bool {
        snapshot.healthAvailable && snapshot.statusFlags != nil
    }

    /// True while the Drobo is rebuilding or has no redundancy. Reads a missing status as
    /// healthy, so anything automatic checks `healthKnown` first.
    static func isFragile(_ snapshot: DroboSnapshot) -> Bool {
        snapshot.isRebuilding || (snapshot.statusFlags ?? 0) & 0x40 != 0
    }

    /// Keeps the driver's optional pages in step with the app setting. One attempt per
    /// connection, so an older driver that refuses the command is not asked repeatedly.
    private func syncExtended(_ latest: DroboSnapshot) {
        guard latest.ready, latest.statusFlags != nil else { extendedAttempted = false; return }
        let wanted = UserDefaults.standard.bool(forKey: Self.extendedKey)
        if latest.extendedEnabled, !wanted {
            _ = DroboMonitor.send(.setExtended, argument: 0)
        } else if wanted, !latest.extendedEnabled, !latest.extendedFailed, !extendedAttempted {
            extendedAttempted = true
            if let failure = DroboMonitor.send(.setExtended, argument: 1) {
                message = "Drive details: " + failure
            }
        }
    }

    /// Called when the setting changes, so the next poll tries again.
    func extendedSettingChanged() {
        extendedAttempted = false
        refresh()
    }

    init(mirrorOf: String? = nil) {
        self.mirrorOf = mirrorOf
        let persist = Demo.scenario == nil && mirrorOf == nil
        events = EventLog(persist: persist)
        bays = BayHistory(persist: persist)
        if let mirrorOf {
            message = "Connecting to \(mirrorOf)…"
            return
        }
        DroboMonitor.elevatedDiskutil = PrivilegedHelper.diskutil
        // Set the volume helper up at launch instead of on the first mount that needs it.
        if Demo.scenario == nil {
            DispatchQueue.global(qos: .utility).async { PrivilegedHelper.registerIfNeeded() }
        }
        events.onChanges = { Alerts.deliver($0) }
        bays.onHeadline = { [weak self] headline, advice in self?.events.add(.warning, headline, advice)
            Alerts.deliver([DroboEvent(date: Date(), level: .warning, title: headline, detail: advice)])
        }
        start()
    }

    /// One line for the menu bar drop-down.
    var summaryLine: String {
        if !snapshot.driverPresent { return "Drobo: not connected" }
        if !snapshot.ready { return "Drobo: starting…" }
        let name = snapshot.name.isEmpty ? "Drobo" : snapshot.name
        let alerts = snapshot.statusLines.filter { !$0.hasPrefix("Status bit") }
        return "\(name): " + (alerts.first ?? "Healthy")
    }

    /// Menu bar icon: plain when healthy, badged when something needs attention.
    var menuBarSymbol: String {
        guard snapshot.ready, let flags = snapshot.statusFlags else { return "externaldrive" }
        if flags & 0x0132 != 0 { return "externaldrive.badge.xmark" }
        if snapshot.isRebuilding || flags & 0x00C4 != 0 { return "externaldrive.badge.exclamationmark" }
        return "externaldrive.fill"
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() { timer?.invalidate() }

    func refresh() {
        // Demo mode (see Demo.swift): made-up data, nothing read from or sent to a driver.
        if let scenario = Demo.scenario {
            let demo = Demo.data(scenario)
            snapshot = demo.snapshot
            volumes = demo.volumes
            luns = demo.luns
            readRate = demo.readRate
            writeRate = demo.writeRate
            rebuildETA = demo.rebuildETA
            if !writableSeeded {
                pendingWritable = Set(luns.filter(\.writable).map(\.id))
                writableSeeded = true
                events.seedDemo(rebuilding: scenario == "rebuilding")
                bays.seed(.demo(rebuilding: scenario == "rebuilding"))
                droboLog = DroboLog.newestFirst(DroboLog.parse(Data(DroboLog.demo.utf8)))
                droboLogStatus = "\(droboLog.count) events (demo data)"
                performance.seedDemo(rebuilding: scenario == "rebuilding")
            }
            return
        }

        // A mirror's state arrives from the other Mac (apply(_:) in Remote.swift).
        guard mirrorOf == nil else { return }
        defer { onRefresh?() }

        let now = Date()
        let latest = DroboMonitor.snapshot()
        let elapsed = now.timeIntervalSince(lastSample)
        if elapsed > 0.5 {
            readRate = latest.readBytes >= lastRead && lastRead != 0 ? Double(latest.readBytes - lastRead) / elapsed : 0
            writeRate = latest.writeBytes >= lastWrite ? Double(latest.writeBytes - lastWrite) / elapsed : 0
        }
        lastRead = latest.readBytes
        lastWrite = latest.writeBytes
        lastSample = now

        // Rebuild estimate from how fast the Drobo's "blocks left" counter falls. The counter
        // can also rise while the Drobo is still working out how much there is to do, which
        // restarts the estimate; and it needs several minutes of samples to mean anything.
        if latest.relayoutCount > 0 {
            if let start = rebuildStart, start.count >= latest.relayoutCount {
                let done = Double(start.count - latest.relayoutCount)
                let seconds = now.timeIntervalSince(start.date)
                if done >= 20, seconds > 300 {
                    rebuildETA = "about " + Self.duration(Double(latest.relayoutCount) / (done / seconds)) + " left"
                } else {
                    rebuildETA = "estimating time…"
                }
            } else {
                rebuildStart = (now, latest.relayoutCount)
                rebuildETA = "estimating time…"
            }
        } else {
            rebuildStart = nil
            rebuildETA = ""
        }

        // Report how the Drobo answered the last command we sent.
        if let awaiting = awaitingCommand, latest.commands >= awaiting.count {
            message = latest.lastCommandResult == 1
                ? "\(awaiting.name): the Drobo accepted the command."
                : "\(awaiting.name): the Drobo rejected the command (code \(latest.lastCommandResult))."
            awaitingCommand = nil
        }

        if let action = awaitingVolume {
            if let outcome = DroboMonitor.volumeOutcome(action, snapshot: latest) {
                message = "\(action.label): \(outcome.text)"
                awaitingVolume = nil
            } else if !latest.driverPresent {
                message = action.isReset ? "Reset: the Drobo has disconnected. It is erasing its drives and restarting, which takes about five minutes."
                                           : "\(action.label): the Drobo disconnected before answering."
                awaitingVolume = nil
            }
        }

        let previous = snapshot
        let previousLUNs = luns
        snapshot = latest
        volumes = DroboMonitor.volumes()
        luns = DroboMonitor.luns(latest, volumes: volumes)
        events.observe(previous: previous, latest: latest, previousLUNs: previousLUNs, latestLUNs: luns)
        bays.record(latest, now: now)
        let thermal = bays.thermalAlerts(latest).map {
            DroboEvent(date: now, level: $0.severity == 2 ? .critical : ($0.severity == 1 ? .warning : .good), title: $0.title, detail: $0.detail)
        }
        if !thermal.isEmpty {
            for event in thermal { events.add(event.level, event.title, event.detail, date: now) }
            Alerts.deliver(thermal)
        }
        checkDroboLog(latest, now: now)
        syncDroboLog(latest)
        syncExtended(latest)
        // Keep icons this app set earlier in step with how full each volume is.
        let writableVolumes = volumes.filter { volume in luns.contains { $0.id == volume.lun && $0.writable } }.map(\.id)
        if !writableVolumes.isEmpty { MainActor.assumeIsolated { VolumeIcons.refresh(writable: writableVolumes) } }
        if latest.driverPresent {
            performance.record(date: now, readRate: readRate, writeRate: writeRate, blocksLeft: latest.relayoutCount)
        }
        if !writableSeeded, latest.ready {
            pendingWritable = Set(luns.filter(\.writable).map(\.id))
            writableSeeded = true
        }
        if !latest.driverPresent { writableSeeded = false }
        restoreWriteAccess(latest, now: now)
    }

    var writableChanged: Bool { pendingWritable != Set(luns.filter(\.writable).map(\.id)) }

    /// True when this model mirrors another Mac, in which case the action has been handed to
    /// that Mac (or there is no connection to hand it to) and nothing is to be done here.
    private func forwarded(_ action: @autoclosure () -> RemoteDroboAction) -> Bool {
        guard let mirrorOf else { return false }
        if let sendRemote { sendRemote(action()) } else { message = "Not connected to \(mirrorOf)." }
        return true
    }

    func ejectAll(then next: (() -> Void)? = nil) {
        if forwarded(.ejectAll) { return }
        message = "Ejecting…"
        DroboMonitor.ejectAll { [weak self] failures in
            guard let self else { return }
            if failures.isEmpty {
                self.message = "All Drobo volumes ejected."
                next?()
            } else {
                self.message = "Could not eject " + failures.joined(separator: ", ") + ". Close anything using them and try again."
                self.busy = false
            }
            self.refresh()
        }
    }

    func setMounted(_ mounted: Bool, lun: DroboLUN) {
        if forwarded(.setMounted(mounted, unit: lun.id)) { return }
        guard let bsd = lun.bsdName else { return }
        busy = true
        message = mounted ? "Mounting…" : "Unmounting…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let failure = DroboMonitor.setMounted(mounted, bsdName: bsd)
            DispatchQueue.main.async {
                self?.message = failure ?? (mounted ? "Mounted." : "Unmounted.")
                self?.busy = false
                self?.refresh()
            }
        }
    }

    /// Sends a management command and remembers to report the Drobo's answer.
    private func command(_ command: DroboCommand, argument: UInt32 = 0, name: String = "", label: String) {
        if let failure = DroboMonitor.send(command, argument: argument, name: name) {
            message = failure
        } else {
            message = "\(label): sent…"
            awaitingCommand = (snapshot.commands + 1, label)
        }
    }

    // MARK: Volume management (docs/05-volume-management.md)

    /// First step of creating or deleting a volume or resetting the Drobo: checks that it can
    /// be done now and, if so, puts up the confirmation sheet. Nothing is sent here.
    func requestVolume(_ action: DroboVolumeAction) {
        guard Demo.scenario == nil else {
            message = "Not available in the demo."
            return
        }
        refresh()
        if let blocker = DroboMonitor.volumeBlocker(action, snapshot: snapshot, volumes: volumes) {
            message = blocker
            return
        }
        volumeRequest = VolumeRequest(action: action)
    }

    // MARK: Speed test

    /// The speed test sheet's state; nil when the sheet is closed.
    @Published var speedTest: SpeedTestState?
    private var speedTestCancel: DroboMonitor.SpeedTestCancel?

    /// Opens the speed test for the volume mounted from one unit.
    func openSpeedTest(_ lun: DroboLUN) {
        guard let volume = volumes.first(where: { $0.lun == lun.id }) else { return }
        speedTest = SpeedTestState(name: volume.name, url: volume.id, writable: lun.writable)
    }

    func startSpeedTest(megabytes: Int) {
        guard var state = speedTest, !state.running else { return }
        guard Demo.scenario == nil else {
            state.failure = "Not available in the demo."
            speedTest = state
            return
        }
        state.running = true
        state.phase = .writing
        state.fraction = 0
        state.liveSpeed = 0
        state.result = nil
        state.writeSpeed = nil
        state.failure = nil
        speedTest = state
        if mirrorOf != nil {
            mirrorSpeedSeen = false
            // The other Mac runs the test on its own volume; progress comes back with its state.
            let unit = volumes.first { $0.id == state.url }?.lun ?? -1
            _ = forwarded(.speedStart(unit: unit, megabytes: megabytes))
            return
        }
        let cancel = DroboMonitor.SpeedTestCancel()
        speedTestCancel = cancel
        let url = state.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var lastUpdate = Date.distantPast
            let outcome = DroboMonitor.speedTest(on: url, megabytes: megabytes, cancel: cancel) { phase, fraction, speed in
                // A few updates a second is plenty for a needle.
                guard Date().timeIntervalSince(lastUpdate) > 0.15 || fraction >= 1 else { return }
                lastUpdate = Date()
                DispatchQueue.main.async {
                    guard self?.speedTest?.running == true else { return }
                    self?.speedTest?.phase = phase
                    self?.speedTest?.fraction = fraction
                    self?.speedTest?.liveSpeed = speed
                    // Keep the write figure on its dial while the read runs.
                    if phase == .writing { self?.speedTest?.writeSpeed = speed }
                }
            }
            DispatchQueue.main.async {
                guard self?.speedTest != nil else { return }
                self?.speedTest?.running = false
                switch outcome {
                case .success(let result): self?.speedTest?.result = result
                case .failure(let failure): self?.speedTest?.failure = failure.cancelled ? nil : failure.text
                }
            }
        }
    }

    func stopSpeedTest() {
        if forwarded(.speedStop) { return }
        speedTestCancel?.cancel()
    }

    func closeSpeedTest() {
        // Also closes the sheet the test opened on the other Mac.
        if mirrorOf != nil, speedTest != nil, sendRemote != nil { _ = forwarded(.speedStop) }
        speedTestCancel?.cancel()
        speedTest = nil
    }

    /// The blank unit waiting for a name and a format (shown as a sheet).
    @Published var formatRequest: DroboLUN?

    /// Formats a new, blank volume: allows writing to it, then puts a file system on it.
    func format(_ lun: DroboLUN, name: String, fileSystem: DroboMonitor.FileSystem) {
        formatRequest = nil
        guard Demo.scenario == nil else {
            message = "Not available in the demo."
            return
        }
        if forwarded(.format(unit: lun.id, name: name, fileSystem: fileSystem.rawValue)) { return }
        busy = true
        message = "Preparing \(name)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = DroboMonitor.formatBlankUnit(lun.id, name: name, fileSystem: fileSystem) { step in
                DispatchQueue.main.async { self?.message = step }
            }
            DispatchQueue.main.async {
                self?.message = result.text
                self?.writableSeeded = false
                self?.busy = false
                self?.refresh()
                // Formatting allowed writes on the unit: remember that with the other choices.
                if result.ok { self?.rememberWritable(units: [lun.id], writable: [lun.id]) }
            }
        }
    }

    /// Second step, from the sheet, once the serial number has been typed.
    func confirmVolume(_ action: DroboVolumeAction, typedSerial: String) {
        volumeRequest = nil
        // The other Mac checks the serial number against its own Drobo, and the blockers again.
        if forwarded(.volume(action, serial: typedSerial)) { return }
        let latest = DroboMonitor.snapshot()
        guard DroboMonitor.serialMatches(typedSerial, snapshot: latest) else {
            message = "\(action.label): the serial number did not match. Nothing was sent."
            return
        }
        if let blocker = DroboMonitor.volumeBlocker(action, snapshot: latest, volumes: DroboMonitor.volumes()) {
            message = blocker
            return
        }
        if let failure = DroboMonitor.sendVolume(action, snapshot: latest) {
            message = "\(action.label): \(failure)"
        } else {
            message = "\(action.label): sent…"
            awaitingVolume = action
        }
    }

    /// Blink the lights so the unit can be told apart. Needs driver 0.27.0 or later: earlier
    /// drivers framed this command wrongly and it made the 8D hang (protocol notes 11.8, 11.14).
    func blink() {
        if forwarded(.blink) { return }
        guard systemOperationAllowed else { return }
        command(.blink, label: "Blink lights")
    }

    /// Blink, restart and standby are only sent to a driver that frames them correctly.
    private var systemOperationAllowed: Bool {
        if snapshot.systemOperationsSafe { return true }
        message = "The running driver is older than 0.27.1 and would send this command in a form that hung the Drobo. Press Activate on the Advanced tab to load the updated driver first."
        return false
    }

    /// Asks the Drobo for its LED dim level; the answer shows up in the next poll.
    /// Asks the Drobo for its own event log. The driver reads it in the background; `syncDroboLog`
    /// picks it up when it is in.
    func readDroboLog() {
        guard Demo.scenario == nil else { return }
        if forwarded(.readLog) { return }
        guard snapshot.commandFormat >= 4 else {
            droboLogStatus = "Reading the Drobo's log needs driver 0.29.0 or later. Press Activate on the Advanced tab first."
            return
        }
        guard snapshot.eventLogState != 4 else {
            droboLogStatus = "The driver could not set up the buffer the log needs. Nothing was sent to the Drobo."
            return
        }
        guard snapshot.healthAvailable else {
            droboLogStatus = "The Drobo is not answering status requests yet."
            return
        }
        if let error = DroboMonitor.send(.readLog) {
            droboLogStatus = error
        } else {
            droboLogRequested = true
            droboLogStatus = "Reading…"
        }
    }

    /// The hourly automatic read, when it is switched on and a read has worked before.
    private func checkDroboLog(_ latest: DroboSnapshot, now: Date) {
        let defaults = UserDefaults.standard
        guard Demo.scenario == nil, defaults.bool(forKey: Self.logAutoKey), defaults.bool(forKey: Self.logWorksKey) else { return }
        guard latest.ready, latest.healthAvailable, latest.eventLogAvailable, latest.eventLogState != 1, !droboLogRequested else { return }
        guard now.timeIntervalSince(droboLogLastCheck) >= Self.logCheckInterval else { return }
        droboLogLastCheck = now
        if DroboMonitor.send(.readLog) == nil {
            droboLogRequested = true
            droboLogAutomatic = true
        }
    }

    /// Events and one alert for log entries newer than any seen before. The first log ever read
    /// only sets the mark: its entries are history, shown in the list, not news.
    private func alertOnNewLogEntries() {
        let defaults = UserDefaults.standard
        let dated = droboLog.compactMap { entry in entry.date.map { (entry: entry, date: $0) } }
        guard let newest = dated.map(\.date).max() else { return }
        let seen = defaults.double(forKey: Self.logSeenKey)
        defaults.set(newest.timeIntervalSince1970, forKey: Self.logSeenKey)
        guard seen > 0 else { return }
        let fresh = dated.filter { $0.date.timeIntervalSince1970 > seen && ($0.entry.severity >= 2 || DroboLog.critical.contains($0.entry.code)) }
        guard !fresh.isEmpty else { return }
        var produced: [DroboEvent] = []
        for item in fresh.sorted(by: { $0.date < $1.date }).suffix(8) {
            let level: DroboEvent.Level = DroboLog.critical.contains(item.entry.code) ? .critical : .warning
            let detail = "From the Drobo's own log, \(item.date.formatted(date: .abbreviated, time: .shortened))."
            events.add(level, item.entry.text, detail)
            produced.append(DroboEvent(date: Date(), level: level, title: item.entry.text, detail: detail))
        }
        Alerts.deliver(produced)
    }

    private func syncDroboLog(_ latest: DroboSnapshot) {
        if droboLogRequested, latest.eventLogState == 3 {
            droboLogRequested = false
            if droboLogAutomatic {
                // One unanswered read pauses status updates for two minutes; do not repeat it hourly.
                droboLogAutomatic = false
                UserDefaults.standard.set(false, forKey: Self.logAutoKey)
                droboLogStatus = "The Drobo did not answer the hourly log check, so hourly checks are now off. Status polling carries on."
                events.add(.warning, "Hourly Drobo log check turned off", "The Drobo did not answer one, so no more are sent until it is switched back on.")
                return
            }
            droboLogStatus = "The Drobo did not return its log. Status polling carries on; nothing else was affected."
            return
        }
        // Also picks up a log the driver already holds when the app starts.
        guard latest.eventLogState == 2, latest.eventLogLength != droboLogLoadedLength || droboLogRequested else { return }
        droboLogRequested = false
        droboLogAutomatic = false
        droboLogLastCheck = Date()
        droboLogLoadedLength = latest.eventLogLength
        historyStamp &+= 1
        droboLogData = nil
        guard latest.eventLogLength > 0, let data = DroboLog.fetch(length: latest.eventLogLength) else {
            droboLog = []
            droboLogStatus = "The Drobo answered with an empty log."
            return
        }
        droboLogData = data
        droboLog = DroboLog.newestFirst(DroboLog.parse(data))
        droboLogStatus = droboLog.isEmpty
            ? "The Drobo answered (\(data.count) bytes) but no line was in the expected format. Save diagnostics and report it."
            : "\(droboLog.count) events, read \(Date().formatted(date: .omitted, time: .shortened))"
        if !droboLog.isEmpty {
            UserDefaults.standard.set(true, forKey: Self.logWorksKey)
            alertOnNewLogEntries()
        }
    }

    func readDimLevel() {
        if forwarded(.readDim) { return }
        guard snapshot.dimmingAvailable, snapshot.healthAvailable else { return }
        _ = DroboMonitor.send(.getDim)
    }

    /// Sets the LED dim level, 0 (brightest) to 9, then reads it back.
    func setDimLevel(_ level: Int) {
        if forwarded(.setDim(level)) { return }
        guard snapshot.dimmingAvailable else {
            message = "LED brightness needs driver 0.28.0 or later. Press Activate on the Advanced tab first."
            return
        }
        command(.setDim, argument: UInt32(max(0, min(level, 9))), label: "LED brightness")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.readDimLevel() }
    }

    /// Ejects everything, then asks the Drobo to restart.
    func restart() {
        if forwarded(.restart) { return }
        guard systemOperationAllowed else { return }
        busy = true
        ejectAll { [weak self] in
            self?.command(.restart, label: "Restart")
            self?.busy = false
        }
    }

    func rename(to name: String) {
        if forwarded(.rename(name)) { return }
        command(.rename, argument: UInt32(Date().timeIntervalSince1970), name: name, label: "Rename")
    }

    /// Changes dual disk redundancy and the spin-down delay, keeping the Drobo's other flags.
    func setOptions(dualRedundancy: Bool, spinDownMinutes: Int) {
        if forwarded(.setOptions(dualRedundancy: dualRedundancy, spinDownMinutes: spinDownMinutes)) { return }
        var flags = UInt32(truncatingIfNeeded: snapshot.optionFlags) & 0xFFFC
        if dualRedundancy { flags |= 0x1 }
        if spinDownMinutes > 0 { flags |= 0x2 }
        command(.setOptions, argument: flags | UInt32(max(0, min(spinDownMinutes, 600))) << 16, label: "Settings")
    }

    /// Puts the Drobo-style Finder icon on a volume, or takes it off. Writes to the volume, so
    /// only where writing is allowed.
    func setFinderIcon(_ on: Bool, lun: DroboLUN) {
        if forwarded(.finderIcon(on, unit: lun.id)) { return }
        guard lun.writable, let volume = volumes.first(where: { $0.lun == lun.id }) else {
            message = "Allow writes on the volume first: its Finder icon is a file stored on the volume."
            return
        }
        let failure = MainActor.assumeIsolated { on ? VolumeIcons.apply(to: volume.id) : VolumeIcons.remove(from: volume.id) }
        message = failure ?? (on ? "Finder icon set on \(volume.name). Finder can take a moment to show it."
                                 : "Finder icon removed from \(volume.name).")
    }

    /// Runs the write self-test on the first mounted volume that allows writing.
    func writeTest() {
        if forwarded(.writeTest) { return }
        guard let lun = luns.first(where: { $0.writable && $0.isMounted }),
              let volume = volumes.first(where: { $0.lun == lun.id }) else {
            message = "Allow writes on a mounted volume first."
            return
        }
        busy = true
        message = "Testing writes on \(volume.name)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = DroboMonitor.writeTest(on: volume.id)
            DispatchQueue.main.async {
                self?.message = result
                self?.busy = false
            }
        }
    }

    /// Ejects everything, then asks the Drobo to flush its caches and power down.
    func shutDown() {
        if forwarded(.shutDown) { return }
        guard systemOperationAllowed else { return }
        busy = true
        ejectAll { [weak self] in
            self?.command(.standby, label: "Shut down")
            self?.busy = false
        }
    }

    /// Ejects everything, then tells the driver which volumes may be written. The driver
    /// re-announces the disks so macOS picks up the change. The choice is remembered and sent
    /// again the next time this Drobo connects.
    func applyWritable() {
        if forwarded(.applyWritable(units: pendingWritable.sorted())) { return }
        let units = pendingWritable
        // The person has decided; a restore still waiting for this connection must not undo it.
        restoreSettled = true
        // The choice is for the volumes as they are now: saved under this Drobo and these
        // volumes, whatever is connected by the time the driver answers.
        let serial = snapshot.serial
        let chosenFor = writeAccessUnits()
        sendWritable(units) { [weak self] failure in
            guard let self else { return }
            if let failure {
                self.message = failure
            } else {
                self.rememberWritable(serial: serial, units: chosenFor, writable: units)
                self.message = units.isEmpty ? "All volumes are read-only again."
                                             : "Writing enabled and remembered. The volumes will reappear in a few seconds."
            }
        }
    }

    /// The eject and the driver command behind `applyWritable` and `restoreWriteAccess`.
    /// `done` gets nil when the driver took the change, else what went wrong.
    ///
    /// The eject takes time, so what was decided is checked again at the moment of sending:
    /// always that the same Drobo is still connected, and `stillValid` for anything else the
    /// caller relied on. A change that no longer passes is dropped, not sent late.
    private func sendWritable(_ units: Set<Int>, stillValid: ((DroboSnapshot) -> String?)? = nil,
                              done: @escaping (String?) -> Void) {
        busy = true
        message = "Ejecting…"
        let mask = units.reduce(UInt32(0)) { $0 | (1 << UInt32($1)) }
        let serial = snapshot.serial
        DroboMonitor.ejectAll { [weak self] failures in
            guard let self else { return }
            guard failures.isEmpty else {
                self.busy = false
                done("Could not eject " + failures.joined(separator: ", ") + ". Close anything using them and try again.")
                self.refresh()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let fresh = DroboMonitor.snapshot()
                var failure: String?
                if !fresh.ready || fresh.serial != serial {
                    failure = "The Drobo disconnected or changed while its volumes were being ejected. Nothing was sent."
                } else if let reason = stillValid?(fresh) {
                    failure = reason
                } else {
                    failure = DroboMonitor.send(.setWritable, argument: mask)
                }
                self.writableSeeded = false
                self.busy = false
                done(failure)
                self.refresh()
            }
        }
    }

    private func writeAccessUnits(_ ids: [Int]? = nil) -> [WriteAccessUnit] {
        luns.filter { ids?.contains($0.id) ?? true }
            .map { WriteAccessUnit(unit: $0.id, bytes: $0.bytes, uniqueID: $0.uniqueID) }
    }

    /// Saves the choice for the given units of the connected Drobo.
    private func rememberWritable(units: [Int], writable: Set<Int>) {
        rememberWritable(serial: snapshot.serial, units: writeAccessUnits(units), writable: writable)
    }

    private func rememberWritable(serial: String, units: [WriteAccessUnit], writable: Set<Int>) {
        guard Demo.scenario == nil, mirrorOf == nil else { return }
        var choices = WriteAccess.load()
        choices.record(serial: serial, units: units, writable: writable)
        WriteAccess.save(choices)
    }

    /// Remembers the volumes that allow writes right now. For someone who turned writing on
    /// before choices were saved: the welcome sheet tells them so and calls this.
    func rememberCurrentWriteAccess() {
        let writable = luns.filter(\.writable).map(\.id)
        rememberWritable(units: writable, writable: Set(writable))
    }

    /// Called when the "every volume" setting changes, so it takes effect on the connected Drobo.
    func writeAccessSettingChanged() {
        guard mirrorOf == nil else { return }
        restoreSettled = false
        restoreAttempts = 0
        restoreNotBefore = Date()
        refresh()
    }

    /// Stops this connection's restore without sending anything, leaving the switches on the
    /// saved choice so "Apply Write Access…" is offered.
    private func holdRestore(_ target: Set<Int>, message text: String, event: String) {
        restoreSettled = true
        pendingWritable = target
        writableSeeded = true
        message = text
        events.add(.info, "Write access not restored yet", event)
    }

    /// Once per connection: turns writing back on for the volumes it was chosen for. It only
    /// ever adds units, waits while the Drobo has no redundancy or its health is unknown, and gives up after a few
    /// tries, leaving the switches set so "Apply Write Access…" finishes it by hand.
    private func restoreWriteAccess(_ latest: DroboSnapshot, now: Date) {
        guard latest.ready, !latest.serial.trimmingCharacters(in: .whitespaces).isEmpty else {
            restoreReadySince = nil
            restoreAttempts = 0
            restoreSettled = false
            return
        }
        if restoreReadySince == nil {
            restoreReadySince = now
            restoreNotBefore = now.addingTimeInterval(Self.restoreDelays[0])
        }
        guard !restoreSettled, now >= restoreNotBefore, !busy, !luns.isEmpty,
              awaitingVolume == nil, volumeRequest == nil, formatRequest == nil, speedTest == nil else { return }

        let current = Set(luns.filter(\.writable).map(\.id))
        let choices = WriteAccess.load()
        let waited = restoreReadySince.map { now.timeIntervalSince($0) >= Self.restoreHealthWait } ?? true
        // A choice saved with the Drobo's volume ID is only for that volume. Until the volume
        // list has been read the ID is missing, so wait for it; if it never comes (the Drobo
        // can refuse that page), such a volume stays read-only whatever the setting for every
        // volume says, and the person can apply it.
        if !waited, choices.awaitsVolumeIDs(serial: latest.serial, units: writeAccessUnits()) { return }
        let wanted = choices.wanted(serial: latest.serial, units: writeAccessUnits(), automatic: WriteAccess.automatic)
        let target = current.union(wanted)
        guard target != current else {
            restoreSettled = true
            return
        }
        // Unknown health is not good health: the driver can be ready, with disks, before its
        // status page has been read, or after it stopped asking (the last page then stays
        // published, out of date). Wait for it, and after a while
        // leave the decision to the person rather than turn writing on without knowing.
        guard Self.healthKnown(latest) else {
            guard waited else { return }
            holdRestore(target, message: "Saved write access is waiting: the Drobo has not reported its health. Apply Write Access on the Volumes tab turns it on anyway.",
                        event: "The Drobo has not reported its health, so its volumes were left read-only. Apply Write Access on the Volumes tab turns writing on anyway.")
            return
        }
        if Self.isFragile(latest) {
            holdRestore(target, message: "Saved write access is waiting: the Drobo has no redundancy right now. Apply Write Access on the Volumes tab turns it on anyway.",
                        event: "The Drobo has no redundancy right now, so its volumes were left read-only. Apply Write Access on the Volumes tab turns writing on anyway.")
            return
        }
        restoreAttempts += 1
        let attempt = restoreAttempts
        // What this decision rests on, compared again once the volumes have been ejected.
        let decidedFor = writeAccessUnits()
        sendWritable(target, stillValid: { fresh in
            guard Self.healthKnown(fresh), !Self.isFragile(fresh) else {
                return "The Drobo's health changed or stopped being reported. Nothing was sent."
            }
            let now = DroboMonitor.luns(fresh, volumes: [])
            guard now.map({ WriteAccessUnit(unit: $0.id, bytes: $0.bytes, uniqueID: $0.uniqueID) }) == decidedFor,
                  Set(now.filter(\.writable).map(\.id)) == current else {
                return "The Drobo's volumes changed. Nothing was sent."
            }
            return nil
        }) { [weak self] failure in
            guard let self else { return }
            guard let failure else {
                self.restoreSettled = true
                self.message = "Write access restored from your saved choice. The volumes will reappear in a few seconds."
                self.events.add(.info, "Write access restored",
                                "Writing was turned back on for the volumes it was chosen for (units \(target.sorted().map(String.init).joined(separator: ", "))).")
                return
            }
            if attempt < Self.restoreDelays.count {
                self.restoreNotBefore = Date().addingTimeInterval(Self.restoreDelays[attempt])
                self.message = "Restoring saved write access: \(failure) Trying again shortly."
            } else {
                self.restoreSettled = true
                // `sendWritable` refreshes after this and would set the switches back to what
                // the driver has, hiding "Apply Write Access…": keep them on the target.
                self.pendingWritable = target
                self.writableSeeded = true
                self.message = "Saved write access was not restored: \(failure) Apply Write Access on the Volumes tab tries again; volumes that were ejected can be mounted there."
                self.events.add(.warning, "Write access was not restored", failure)
            }
        }
    }

    static func duration(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 86400 ? [.day, .hour] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: seconds) ?? ""
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    /// A transfer rate as a whole number of bytes for ByteCountFormatter. Int64(_:) traps on a
    /// Double that is not finite or does not fit, and a rate can come from another Mac.
    static func wholeBytes(_ rate: Double) -> Int64 {
        guard rate.isFinite, rate > 0 else { return 0 }
        return rate >= 0x1p62 ? Int64(1) << 62 : Int64(rate)
    }
}

// MARK: - System extension activation

final class ExtensionModel: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    /// The dext's bundle ID is always the app's bundle ID plus ".driver" (see project.yml),
    /// so changing the bundle ID prefix needs no code change.
    static let driverIdentifier = (Bundle.main.bundleIdentifier ?? "com.joemattiello.DroboDriverKit") + ".driver"

    /// The driver is built for Apple silicon only. On an Intel Mac the app still shows and
    /// manages the Drobo on a paired Mac (see Remote.swift).
    #if arch(arm64)
    static let driverSupported = true
    #else
    static let driverSupported = false
    #endif
    static let unsupportedText = "The driver runs on Apple silicon only, so a Drobo plugged into this Intel Mac is not handled by it. This Mac can still manage a Drobo on a paired Mac: Settings → Other Macs."

    @Published var status = ExtensionModel.driverSupported ? "Use Activate after installing or updating the app." : ExtensionModel.unsupportedText
    @Published var busy = false

    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "DroboDriverKit", category: "host")

    @Published private(set) var driverState = "Status has not been checked."
    @Published private(set) var needsApproval = false
    @Published private(set) var helperState = ""
    @Published private(set) var helperNeedsSetUp = false
    private var statusRequest: OSSystemExtensionRequest?

    func setUpHelper() {
        refreshHelper(failure: PrivilegedHelper.setUp())
    }

    private func refreshHelper(failure: String? = nil) {
        helperState = PrivilegedHelper.registrationStatus + (failure.map { " (\($0))" } ?? "")
        helperNeedsSetUp = PrivilegedHelper.needsSetUp
    }

    func checkStatus() {
        refreshHelper()
        guard statusRequest == nil else { return }
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: Self.driverIdentifier, queue: .main)
        statusRequest = request
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func openApprovalSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard request === statusRequest else { return }
        statusRequest = nil
        needsApproval = properties.contains { $0.isAwaitingUserApproval }
        let entries = properties.map { item in
            let state: String
            if item.isUninstalling { state = "Removing" }
            else if item.isAwaitingUserApproval { state = "Waiting for approval" }
            else if item.isEnabled { state = "Enabled" }
            else { state = "Disabled" }
            return "\(item.bundleShortVersion) (\(item.bundleVersion)): \(state)"
        }
        driverState = entries.isEmpty ? "Driver is not registered." : entries.joined(separator: "\n")
    }

    func activate() {
        guard Self.driverSupported else { status = Self.unsupportedText; return }
        submit(.activationRequest(forExtensionWithIdentifier: Self.driverIdentifier, queue: .main),
               label: "Activation")
    }

    func deactivate() {
        submit(.deactivationRequest(forExtensionWithIdentifier: Self.driverIdentifier, queue: .main),
               label: "Deactivation")
    }

    private func submit(_ request: OSSystemExtensionRequest, label: String) {
        busy = true
        status = "\(label) requested…"
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    // MARK: OSSystemExtensionRequestDelegate

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        log.info("Replacing \(existing.bundleVersion, privacy: .public) with \(ext.bundleVersion, privacy: .public)")
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        needsApproval = true
        status = "Waiting for approval in System Settings → General → Login Items & Extensions → Driver Extensions."
    }

    func request(_ request: OSSystemExtensionRequest,
                 didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard request !== statusRequest else { return }
        checkStatus()
        busy = false
        switch result {
        case .completed:
            status = "Done."
        case .willCompleteAfterReboot:
            status = "Will complete after a restart."
        @unknown default:
            status = "Finished with result \(result.rawValue)."
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === statusRequest {
            statusRequest = nil
            driverState = "Could not read driver status. \(error.localizedDescription)"
            return
        }
        busy = false
        let nsError = error as NSError
        status = "Failed: \(nsError.localizedDescription) (\(nsError.domain) \(nsError.code))"
        log.error("System extension request failed: \(nsError, privacy: .public)")
    }
}
