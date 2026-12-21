//
//  Remote.swift
//
//  Managing the Drobo attached to another Mac, and letting a paired Mac manage this one's.
//
//  The Mac with the Drobo keeps its ordinary DashboardModel, which reads the driver and sends
//  the commands. The other Mac shows a second DashboardModel, a mirror: its state arrives over
//  the network and each of its actions is sent back as a RemoteDroboAction. The Mac with the
//  Drobo runs the action through the same model methods the local window calls, so every check
//  (serial number, volume blockers, driver version, writes off by default) is made there, on
//  that Mac's own reading of the Drobo, and nothing a mirror sends can skip one.
//
//  Discovery, pairing and the encrypted channel are the DriveLink package.
//

import Combine
import DriveLink
import SwiftUI

// MARK: - What is sent

/// One dashboard action, as sent to the Mac with the Drobo.
enum RemoteDroboAction: Codable {
    case ejectAll
    case setMounted(Bool, unit: Int)
    case blink
    case restart
    case shutDown
    case rename(String)
    case setOptions(dualRedundancy: Bool, spinDownMinutes: Int)
    case setDim(Int)
    case readDim
    case readLog
    case applyWritable(units: [Int])
    case writeTest
    case format(unit: Int, name: String, fileSystem: String)
    case finderIcon(Bool, unit: Int)
    case volume(DroboVolumeAction, serial: String)
    case speedStart(unit: Int, megabytes: Int)
    case speedStop

    /// The request is "action/<name>", which is what the other Mac's audit log records.
    var name: String {
        switch self {
        case .ejectAll: "ejectAll"
        case .setMounted(let mounted, _): mounted ? "mount" : "unmount"
        case .blink: "blink"
        case .restart: "restart"
        case .shutDown: "shutDown"
        case .rename: "rename"
        case .setOptions: "setOptions"
        case .setDim: "setDim"
        case .readDim: "readDim"
        case .readLog: "readLog"
        case .applyWritable: "applyWritable"
        case .writeTest: "writeTest"
        case .format: "format"
        case .finderIcon: "finderIcon"
        case .volume(let action, _):
            if action.isReset { "volume-reset" } else if case .delete = action { "volume-delete" } else { "volume-create" }
        case .speedStart: "speedStart"
        case .speedStop: "speedStop"
        }
    }
}

/// The speed test sheet's progress.
struct RemoteSpeedTest: Codable {
    var running = false
    var phase = DroboMonitor.SpeedTestPhase.writing
    var fraction = 0.0
    var liveSpeed = 0.0
    var writeSpeed: Double?
    var result: DroboMonitor.SpeedTestResult?
    var failure: String?
}

struct RemoteSpeedUpdate: Codable {
    var test: RemoteSpeedTest?
}

/// What a poll produced, sent after every poll.
struct RemoteDroboState: Codable {
    var snapshot = DroboSnapshot()
    var volumes: [DroboVolume] = []
    var luns: [DroboLUN] = []
    var readRate = 0.0
    var writeRate = 0.0
    var rebuildETA = ""
    var message = ""
    var busy = false
    var droboLogStatus = ""
    /// Changes when the histories should be fetched again.
    var historyStamp = ""
    var speedTest: RemoteSpeedTest?
}

/// The Events, bay history and Performance data, fetched when it changes.
struct RemoteDroboHistory: Codable {
    var events: [DroboEvent] = []
    var bays = BayHistoryFile()
    var recent: [PerformanceSample] = []
    var minutes: [PerformanceSample] = []
    var droboLog: Data?
}

// MARK: - The model's two roles

extension DashboardModel {
    // The Mac with the Drobo.

    func remoteState() -> RemoteDroboState {
        RemoteDroboState(snapshot: snapshot, volumes: volumes, luns: luns, readRate: readRate, writeRate: writeRate,
                         rebuildETA: rebuildETA, message: message, busy: busy, droboLogStatus: droboLogStatus,
                         historyStamp: "\(historyStamp)/\(events.events.count)/\(events.events.first?.id.uuidString ?? "")",
                         speedTest: remoteSpeedTest())
    }

    func remoteSpeedTest() -> RemoteSpeedTest? {
        speedTest.map {
            RemoteSpeedTest(running: $0.running, phase: $0.phase, fraction: $0.fraction, liveSpeed: $0.liveSpeed,
                            writeSpeed: $0.writeSpeed, result: $0.result, failure: $0.failure)
        }
    }

    func remoteHistory() -> RemoteDroboHistory {
        RemoteDroboHistory(events: events.events, bays: bays.file, recent: performance.recent,
                           minutes: performance.minutes, droboLog: droboLogData)
    }

    /// Runs an action a paired Mac asked for, through the methods this Mac's own window calls.
    /// Throws only for what cannot be started at all; everything else reports through `message`.
    func perform(_ action: RemoteDroboAction) throws {
        guard mirrorOf == nil, Demo.scenario == nil else { throw LinkError.remote("Not available on that Mac.") }
        defer { onRefresh?() }
        func lun(_ unit: Int) throws -> DroboLUN {
            guard let lun = luns.first(where: { $0.id == unit }) else {
                throw LinkError.remote("The Drobo has no unit \(unit) right now.")
            }
            return lun
        }
        switch action {
        case .ejectAll: ejectAll()
        case .setMounted(let mounted, let unit): setMounted(mounted, lun: try lun(unit))
        case .blink: blink()
        case .restart: restart()
        case .shutDown: shutDown()
        case .rename(let name): rename(to: name)
        case .setOptions(let dual, let minutes): setOptions(dualRedundancy: dual, spinDownMinutes: minutes)
        case .setDim(let level): setDimLevel(level)
        case .readDim: readDimLevel()
        case .readLog: readDroboLog()
        case .applyWritable(let units):
            let known = Set(luns.map(\.id))
            pendingWritable = Set(units).intersection(known)
            applyWritable()
        case .writeTest: writeTest()
        case .format(let unit, let name, let fileSystem):
            guard let fileSystem = DroboMonitor.FileSystem(rawValue: fileSystem) else {
                throw LinkError.remote("That Mac does not know the file system that was asked for.")
            }
            format(try lun(unit), name: name, fileSystem: fileSystem)
        case .finderIcon(let on, let unit): setFinderIcon(on, lun: try lun(unit))
        case .volume(let action, let serial): confirmVolume(action, typedSerial: serial)
        case .speedStart(let unit, let megabytes):
            guard speedTest?.running != true else { throw LinkError.remote("A speed test is already running there.") }
            let lun = try lun(unit)
            guard lun.writable else { throw LinkError.remote("Allow writes on the volume first.") }
            openSpeedTest(lun)
            guard speedTest != nil else { throw LinkError.remote("That volume is not mounted.") }
            startSpeedTest(megabytes: max(64, min(megabytes, 16384)))
        case .speedStop: closeSpeedTest()
        }
    }

    // The Mac showing it.

    func apply(_ state: RemoteDroboState) {
        guard mirrorOf != nil else { return }
        let wasWritable = Set(luns.filter(\.writable).map(\.id))
        snapshot = state.snapshot
        volumes = state.volumes
        luns = state.luns
        readRate = state.readRate
        writeRate = state.writeRate
        rebuildETA = state.rebuildETA
        busy = state.busy
        droboLogStatus = state.droboLogStatus
        // Only when the other Mac says something new, so a message set here stays readable.
        if state.message != mirrorHostMessage {
            mirrorHostMessage = state.message
            message = state.message
        }
        // Follow the other Mac's switches unless some have been changed here and not applied.
        if pendingWritable == wasWritable { pendingWritable = Set(luns.filter(\.writable).map(\.id)) }
        if state.snapshot.driverPresent {
            performance.record(date: Date(), readRate: readRate, writeRate: writeRate, blocksLeft: state.snapshot.relayoutCount)
        }
        apply(speed: state.speedTest)
    }

    func apply(speed theirs: RemoteSpeedTest?) {
        guard mirrorOf != nil, var mine = speedTest else { return }
        guard let theirs else {
            // Their sheet closed. Before it has been seen open, the start has not arrived yet.
            if mirrorSpeedSeen, mine.running {
                mine.running = false
                speedTest = mine
            }
            return
        }
        guard mine.running || mirrorSpeedSeen else { return }
        mirrorSpeedSeen = true
        mine.running = theirs.running
        mine.phase = theirs.phase
        mine.fraction = theirs.fraction
        mine.liveSpeed = theirs.liveSpeed
        mine.writeSpeed = theirs.writeSpeed
        mine.result = theirs.result
        mine.failure = theirs.failure
        speedTest = mine
    }

    func apply(history: RemoteDroboHistory) {
        guard mirrorOf != nil else { return }
        events.mirror(history.events)
        bays.seed(history.bays)
        performance.mirror(recent: history.recent, minutes: history.minutes)
        droboLog = history.droboLog.map { DroboLog.newestFirst(DroboLog.parse($0)) } ?? []
    }

    /// The other Mac refused an action or could not be reached with it.
    func remoteFailed(_ action: RemoteDroboAction, _ text: String) {
        message = text
        if case .speedStart = action, var state = speedTest {
            state.running = false
            state.failure = text
            speedTest = state
        }
    }

    /// Shows nothing rather than a Drobo state that may be out of date.
    func disconnected(_ text: String) {
        guard mirrorOf != nil else { return }
        sendRemote = nil
        snapshot = DroboSnapshot()
        volumes = []
        luns = []
        readRate = 0
        writeRate = 0
        rebuildETA = ""
        busy = false
        pendingWritable = []
        mirrorHostMessage = ""
        message = text
        if var state = speedTest, state.running {
            state.running = false
            state.failure = text
            speedTest = state
        }
    }
}

// MARK: - Coordinator

@MainActor
final class RemoteCoordinator: ObservableObject {
    static let app = "drobo"
    private static let selectionKey = "remoteMachineID"

    /// This Mac's own Drobo.
    let local: DashboardModel
    let hosting: RemoteHosting
    let machines: RemoteMachines
    /// The other Mac's Drobo, while one is chosen.
    @Published private(set) var mirror: DashboardModel?
    /// The chosen Mac; nil is this Mac.
    @Published private(set) var selectedID: String?
    /// The paired Macs, by name.
    @Published private(set) var choices: [RemoteMachine] = []

    /// What the window and the menu bar show.
    var current: DashboardModel { mirror ?? local }

    private var following: Task<Void, Never>?
    private var link: LinkConnection?
    private var watchers: Set<AnyCancellable> = []

    init(local: DashboardModel) {
        self.local = local
        machines = RemoteMachines(app: Self.app)
        hosting = RemoteHosting(app: Self.app) { [weak local] method, body, _ in
            switch method {
            case "state":
                return try LinkBody.encode(await MainActor.run { local?.remoteState() ?? RemoteDroboState() })
            case "history":
                return try LinkBody.encode(await MainActor.run { local?.remoteHistory() ?? RemoteDroboHistory() })
            default:
                guard method.hasPrefix("action/") else {
                    throw LinkError.remote("Drobo DriverKit on the other Mac does not know this request. Update it.")
                }
                let action = try LinkBody.decode(RemoteDroboAction.self, from: body)
                // The audit log records the method, so it must say what the body asks for.
                guard method == "action/" + action.name else { throw LinkError.remote("The request did not match its name.") }
                try await MainActor.run {
                    guard let local else { throw LinkError.remote("Not available on that Mac.") }
                    try local.perform(action)
                }
                return try LinkBody.encode(LinkEmpty())
            }
        }
        // State is read every two seconds and changes nothing; every action is logged.
        hosting.server.audited = { $0.hasPrefix("action/") }
        guard Demo.scenario == nil else { return }

        local.onRefresh = { [weak self] in
            guard let self else { return }
            self.hosting.server.broadcast("state", self.local.remoteState())
        }
        // The speed test's needle moves faster than the poll.
        local.$speedTest
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.hosting.server.broadcast("speed", RemoteSpeedUpdate(test: self.local.remoteSpeedTest()))
                }
            }
            .store(in: &watchers)
        machines.$machines
            .sink { [weak self] list in
                Task { @MainActor in self?.sync(list) }
            }
            .store(in: &watchers)
        hosting.startIfEnabled()
        machines.start()
        if let saved = UserDefaults.standard.string(forKey: Self.selectionKey) { select(saved, name: "the other Mac") }
    }

    var currentName: String {
        guard let selectedID else { return "This Mac" }
        return choices.first { $0.id == selectedID }?.name ?? mirror?.mirrorOf ?? "Other Mac"
    }

    /// Shows this Mac's Drobo (nil) or a paired Mac's.
    func select(_ id: String?) {
        select(id, name: choices.first { $0.id == id }?.name ?? "the other Mac")
    }

    private func select(_ id: String?, name: String) {
        guard id != selectedID else { return }
        following?.cancel()
        following = nil
        link?.close()
        link = nil
        mirror?.sendRemote = nil
        selectedID = id
        UserDefaults.standard.set(id, forKey: Self.selectionKey)
        guard let id else {
            mirror = nil
            return
        }
        let model = DashboardModel(mirrorOf: name)
        mirror = model
        following = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.session(id, model)
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func sync(_ list: [RemoteMachine]) {
        choices = list.filter(\.paired).sorted { $0.name.lowercased() < $1.name.lowercased() }
        // A Mac that is no longer paired cannot stay chosen.
        if let selectedID, !list.isEmpty, !choices.contains(where: { $0.id == selectedID }) { select(nil) }
    }

    /// One connection to the chosen Mac, from connecting to the connection closing.
    private func session(_ id: String, _ model: DashboardModel) async {
        guard let machine = machines.machines.first(where: { $0.id == id }) else {
            model.disconnected("Looking for \(model.mirrorOf ?? "the other Mac") on the network…")
            return
        }
        guard machine.state == .available else {
            model.disconnected(Self.text(machine.state, name: machine.name))
            return
        }
        do {
            let link = try await machines.connection(to: id)
            guard !Task.isCancelled, mirror === model else {
                link.close()
                return
            }
            self.link = link
            model.sendRemote = { [weak self, weak model] action in
                self?.send(action, over: link, to: model)
            }
            var stamp = ""
            var fetched = Date.distantPast
            func show(_ state: RemoteDroboState) async {
                model.apply(state)
                // The bay history changes without the stamp moving, so it is also fetched now and then.
                guard state.historyStamp != stamp || Date().timeIntervalSince(fetched) > 300 else { return }
                stamp = state.historyStamp
                fetched = Date()
                if let history = try? await link.request("history", LinkEmpty(), as: RemoteDroboHistory.self) {
                    model.apply(history: history)
                }
            }
            await show(try await link.request("state", LinkEmpty(), as: RemoteDroboState.self))
            for await event in link.events {
                switch event.name {
                case "state":
                    if let state = try? event.decode(RemoteDroboState.self) { await show(state) }
                case "speed":
                    if let update = try? event.decode(RemoteSpeedUpdate.self) { model.apply(speed: update.test) }
                default:
                    break
                }
            }
            model.disconnected("The connection to \(machine.name) closed. Trying again…")
        } catch {
            model.disconnected((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        if mirror === model { link = nil }
    }

    private func send(_ action: RemoteDroboAction, over link: LinkConnection, to model: DashboardModel?) {
        Task { [weak model] in
            do {
                _ = try await link.request("action/" + action.name, action, as: LinkEmpty.self)
            } catch {
                model?.remoteFailed(action, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    static func text(_ state: RemoteMachine.State, name: String) -> String {
        switch state {
        case .available: "Connecting to \(name)…"
        case .needsPairing: "\(name) is not paired with this Mac. Pair it in Settings, under Other Macs."
        case .appNotRunning: "Drobo DriverKit is not open on \(name), or remote management is off there."
        case .offline: "\(name) is not on the network."
        case .versionMismatch: "\(name) runs a different version. Update Drobo DriverKit on both Macs."
        }
    }
}

// MARK: - Views

/// Chooses whose Drobo is shown. Hidden until a Mac has been paired.
struct MachinePicker: View {
    @EnvironmentObject private var remote: RemoteCoordinator

    var body: some View {
        if !remote.choices.isEmpty || remote.selectedID != nil {
            Menu {
                Button { remote.select(nil) } label: { row("This Mac", chosen: remote.selectedID == nil) }
                ForEach(remote.choices) { machine in
                    Button { remote.select(machine.id) } label: { row(machine.name, chosen: remote.selectedID == machine.id) }
                }
                Divider()
                SettingsLink { Text("Other Macs…") }
            } label: {
                Label(remote.currentName, systemImage: remote.selectedID == nil ? "desktopcomputer" : "network")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose which Mac's Drobo to show")
        }
    }

    @ViewBuilder private func row(_ name: String, chosen: Bool) -> some View {
        if chosen { Label(name, systemImage: "checkmark") } else { Text(name) }
    }
}

/// The menu bar icon, following whichever Drobo is shown.
enum MenuIconStyle: String, CaseIterable {
    case filled = "Filled"
    case outline = "Outline"
    case color = "Color"

    static let initial = MenuIconStyle.filled

    var image: Image {
        Image("MenuDrobo" + rawValue)
    }
}

struct MenuIconPicker: View {
    @AppStorage("menuIconStyle") private var style = MenuIconStyle.initial

    var body: some View {
        Picker("Menu bar icon style", selection: $style) {
            ForEach(MenuIconStyle.allCases, id: \.self) { choice in
                Text(choice.rawValue).tag(choice)
            }
        }
    }
}

struct MenuBarLabel: View {
    @AppStorage("menuIconStyle") private var style = MenuIconStyle.initial
    @ObservedObject var model: DashboardModel

    var body: some View {
        let symbol = model.menuBarSymbol
        if symbol.contains(".badge.") {
            Image(systemName: symbol)
        } else {
            style.image.accessibilityLabel("Drobo")
        }
    }
}
