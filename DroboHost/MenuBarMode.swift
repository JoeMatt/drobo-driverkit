import AppKit

/// What closing the last window does when the app has a menu bar item.
///
/// The first time the last window closes, the app asks whether to keep running in the menu bar
/// or quit, and remembers the answer (Settings can change it, or set it back to asking).
/// - Kept in the menu bar: the app drops its Dock icon and its Cmd-Tab entry (accessory
///   activation policy) until a window opens again.
/// - Quit, or the menu bar item turned off: closing the last window quits the app.
///
/// The same file is in Drive Manager, USBSmart and Drobo DriverKit; keep the copies in step.
@MainActor
final class MenuBarMode {
    /// Values stored under `choiceKey`. An empty or missing value means "ask".
    static let keepInMenuBar = "menubar"
    static let quit = "quit"

    private let appName: String
    private let choiceKey: String
    /// The menu bar item's on/off setting, or nil when the item is always shown.
    private let menuBarKey: String?
    private let terminate: () -> Void
    private var observers: [NSObjectProtocol] = []
    private var asking = false

    nonisolated init(appName: String, choiceKey: String, menuBarKey: String?,
                     terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        self.appName = appName
        self.choiceKey = choiceKey
        self.menuBarKey = menuBarKey
        self.terminate = terminate
    }

    private var choice: String { UserDefaults.standard.string(forKey: choiceKey) ?? "" }

    private var menuBarItemShown: Bool {
        guard let menuBarKey else { return true }
        return UserDefaults.standard.object(forKey: menuBarKey) as? Bool ?? true
    }

    /// A window the person works in, open or minimised. Panels (the menu bar drop-down, alerts,
    /// the About box) and windows that cannot become main do not count.
    private var hasWindow: Bool {
        NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain && !($0 is NSPanel) }
    }

    /// Call from `applicationDidFinishLaunching`. Puts the Dock icon back whenever a window
    /// appears, including one opened from the menu bar while the app had no Dock icon.
    func start() {
        let center = NotificationCenter.default
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.willCloseNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // After the event, so a window that is closing no longer counts as open.
                Task { @MainActor in self?.updateDockIcon() }
            })
        }
        // A launch with no window open (at login, say) starts in the menu bar alone.
        Task { @MainActor in self.updateDockIcon() }
    }

    /// Call from `applicationShouldTerminateAfterLastWindowClosed` and return its answer.
    func lastWindowClosed() -> Bool {
        if !menuBarItemShown { return true }
        switch choice {
        case Self.quit:
            return true
        case Self.keepInMenuBar:
            updateDockIcon()
            return false
        default:
            // Ask after the window has finished closing, not from inside AppKit's close.
            Task { @MainActor in self.ask() }
            return false
        }
    }

    /// Records "keep in the menu bar" unless a choice was already made. For a
    /// "Close to Menu Bar" button, which answers the question itself.
    func chooseMenuBarIfUnset() {
        if choice.isEmpty { UserDefaults.standard.set(Self.keepInMenuBar, forKey: choiceKey) }
    }

    private func ask() {
        guard !asking, choice.isEmpty, !hasWindow else { return }
        asking = true
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Keep \(appName) in the menu bar?"
        alert.informativeText = "\(appName) can keep running in the menu bar without a Dock icon, so it goes on watching your drives. Or it can quit when you close its window. You can change this later in Settings."
        alert.addButton(withTitle: "Keep in Menu Bar")
        alert.addButton(withTitle: "Quit Completely")
        let keep = alert.runModal() == .alertFirstButtonReturn
        asking = false
        UserDefaults.standard.set(keep ? Self.keepInMenuBar : Self.quit, forKey: choiceKey)
        if keep { updateDockIcon() } else { terminate() }
    }

    /// No Dock icon or Cmd-Tab entry while the app lives in the menu bar with no window open.
    func updateDockIcon() {
        let hide = menuBarItemShown && choice == Self.keepInMenuBar && !hasWindow && !asking
        let wanted: NSApplication.ActivationPolicy = hide ? .accessory : .regular
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        // Coming back from accessory, the app has to be activated for its menus to show.
        if wanted == .regular { NSApp.activate(ignoringOtherApps: true) }
    }
}
