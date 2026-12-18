import AppKit
import SwiftUI

/// The AppKit side of `CloseBehavior` (CloseBehavior.swift, shared with Provenance, iCube and iFly).
///
/// The first time the last window closes, an alert asks whether to keep the app running in the menu bar
/// or quit, with a checkbox to hide the Dock icon while no window is open. The answer is remembered;
/// Settings and the app menu's "When the Last Window Closes" change it or ask again.
/// Kept in the menu bar with the Dock icon hidden, the app uses the accessory activation policy:
/// no Dock icon and no ⌘-Tab entry until a window opens again.
/// With the menu bar item turned off, closing the last window quits, since nothing could reopen it.
///
/// The same file is in Drive Manager, USBSmart and Drobo DriverKit; keep the copies in step.
@MainActor
final class MenuBarMode {
    let store: CloseBehaviorStore
    private let appName: String
    private let menuBarKey: String?
    private let terminate: @MainActor () -> Void
    private var observers: [NSObjectProtocol] = []
    private var asking = false
    /// Set by a "Close to Menu Bar" button: the close it makes keeps the app running.
    private var stayOnNextClose = false

    /// - Parameters:
    ///   - keyPrefix: Prefix for the settings keys, such as `"drivemanager.mac"`.
    ///   - menuBarKey: The `UserDefaults` key of the app's "show in the menu bar" switch, or nil when
    ///     the menu bar item is always shown.
    nonisolated init(appName: String, keyPrefix: String, menuBarKey: String?,
                     terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        self.store = CloseBehaviorStore(keyPrefix: keyPrefix)
        self.appName = appName
        self.menuBarKey = menuBarKey
        self.terminate = terminate
    }

    var settings: CloseBehaviorSettings { store.load() }

    private var menuBarItemShown: Bool {
        guard let menuBarKey else { return true }
        return UserDefaults.standard.object(forKey: menuBarKey) as? Bool ?? true
    }

    /// A real window, open or in the Dock. Panels and the menu bar item's own window don't count.
    private var hasWindow: Bool {
        NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain && !($0 is NSPanel) }
    }

    func start() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.willCloseNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // willClose fires while the window still counts as visible, so look again afterwards.
                Task { @MainActor in self?.updateDockIcon() }
            })
        }
        // A settings change (Hide Dock Icon, Keep Running, the menu bar switch) applies at once,
        // even with no window open.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateDockIcon() }
        })
        // Another window taking over means the button's close wasn't the last one.
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stayOnNextClose = false }
        })
        // Launched with no window (at login, for example): start in the menu bar.
        Task { @MainActor in self.updateDockIcon() }
    }

    /// Call from `applicationShouldTerminateAfterLastWindowClosed`; returns whether to quit.
    func lastWindowClosed() -> Bool {
        if stayOnNextClose {
            stayOnNextClose = false
            updateDockIcon()
            return false
        }
        switch CloseBehavior.afterLastWindowClosed(settings: settings, hasMenuBarItem: menuBarItemShown, isBusy: false) {
        case .quit:
            return true
        case .stayInMenuBar:
            updateDockIcon()
            return false
        case .ask:
            Task { @MainActor in self.ask() }
            return false
        }
    }

    /// For a "Close to Menu Bar" button, called just before it closes the window: that close keeps the
    /// app running even when the close setting says quit, and answers the first-close question.
    func closeToMenuBar() {
        chooseMenuBarIfUnset()
        stayOnNextClose = true
    }

    /// Answers the first-close question with "keep in the menu bar" if it hasn't been answered yet.
    func chooseMenuBarIfUnset() {
        let current = settings
        guard !current.hasAnsweredPrompt else { return }
        store.save(CloseBehavior.settings(current, answering: .keepInMenuBar(hideDockIcon: current.hideDockIcon)))
    }

    private func ask() {
        let current = settings
        guard !asking, !current.hasAnsweredPrompt, !hasWindow else { return }
        asking = true
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Keep \(appName) running in the menu bar?"
        alert.informativeText = "\(appName) can keep running from its menu bar item after its window closes. You can change this later in Settings."
        alert.addButton(withTitle: "Keep in Menu Bar")
        alert.addButton(withTitle: "Quit \(appName)")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Hide the Dock icon while no window is open"
        alert.suppressionButton?.state = current.hideDockIcon ? .on : .off
        let keep = alert.runModal() == .alertFirstButtonReturn
        let hideDockIcon = alert.suppressionButton?.state == .on
        asking = false
        store.save(CloseBehavior.settings(current, answering: keep ? .keepInMenuBar(hideDockIcon: hideDockIcon) : .quit))
        if keep { updateDockIcon() } else { terminate() }
    }

    func updateDockIcon() {
        let current = settings
        // Not before the question is answered: until then the app keeps its Dock icon as before.
        let hide = menuBarItemShown && current.hasAnsweredPrompt && !asking
            && CloseBehavior.dockIconPolicy(hasWindow: hasWindow, settings: current) == .hidden
        let wanted: NSApplication.ActivationPolicy = hide ? .accessory : .regular
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        // Back from accessory, the app has to be activated for its menu to show.
        if wanted == .regular { NSApp.activate(ignoringOtherApps: true) }
    }
}

/// The close-behavior switches, for Settings (`inMenu: false`) and the app menu's
/// "When the Last Window Closes" submenu (`inMenu: true`). Changing one counts as answering the question.
struct CloseBehaviorControls: View {
    let inMenu: Bool
    @AppStorage private var keepRunning: Bool
    @AppStorage private var hideDockIcon: Bool
    @AppStorage private var answered: Bool

    init(store: CloseBehaviorStore, inMenu: Bool = false) {
        let initial = CloseBehaviorSettings.initial
        self.inMenu = inMenu
        _keepRunning = AppStorage(wrappedValue: initial.keepRunningInMenuBar, store.keepRunningKey)
        _hideDockIcon = AppStorage(wrappedValue: initial.hideDockIcon, store.hideDockIconKey)
        _answered = AppStorage(wrappedValue: initial.hasAnsweredPrompt, store.answeredPromptKey)
    }

    var body: some View {
        Toggle("Keep Running in Menu Bar", isOn: answering($keepRunning))
        Toggle("Hide Dock Icon When Closed", isOn: answering($hideDockIcon))
            .disabled(!keepRunning)
        Button("Ask Again Next Time") { answered = false }
            .disabled(!answered)
        if !inMenu {
            Text(answered
                 ? "Closing the last window keeps the app in the menu bar or quits, as set above. With the Dock icon hidden, there's no Dock or ⌘-Tab entry until a window opens again."
                 : "The next time the last window closes, the app asks what to do.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func answering(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0; answered = true })
    }
}
