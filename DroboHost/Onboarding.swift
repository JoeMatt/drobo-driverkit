import SwiftUI

/// The welcome sheet, shown once: turn the driver on, then choose whether volumes may be written.
///
/// It is about this Mac, so it works on the local model whichever Mac the window is showing.
/// Someone updating from a version without it sees it once too: the driver step is already
/// done for them, and the writing question is the one they were never asked.
/// To look at it without a Drobo: `-demo healthy -demoOnboarding YES`. Nothing is saved in a demo.
struct OnboardingSheet: View {
    /// Raise when a later version has something new to ask everyone.
    static let currentVersion = 1
    static let versionKey = "onboardingVersion"

    static var forcedInDemo: Bool { Demo.scenario != nil && UserDefaults.standard.bool(forKey: "demoOnboarding") }
    static var isDue: Bool {
        if Demo.scenario != nil { return forcedInDemo }
        return UserDefaults.standard.integer(forKey: versionKey) < currentVersion
    }

    @ObservedObject var driver: ExtensionModel
    @ObservedObject var local: DashboardModel
    let finish: () -> Void

    private enum Step { case driver, writing }
    @State private var step: Step = {
        Demo.scenario != nil && UserDefaults.standard.string(forKey: "demoOnboardingStep") == "writing" ? .writing : .driver
    }()
    @State private var automatic = WriteAccess.automatic

    private var writableNow: [DroboLUN] { local.luns.filter(\.writable) }
    private var inApplications: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch step {
            case .driver: driverStep
            case .writing: writingStep
            }
        }
        .padding(26)
        .frame(width: 520)
        .background(Backdrop().ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { driver.checkStatus() }
    }

    // MARK: Step 1, the driver

    private var driverStep: some View {
        let running = local.snapshot.driverPresent
        return Group {
            Eyebrow(text: ExtensionModel.driverSupported ? "Welcome · step 1 of 2" : "Welcome")
            Text("Turn on the driver").font(Theme.display(24, .medium)).foregroundStyle(Theme.primary)
            if !ExtensionModel.driverSupported {
                prose(ExtensionModel.unsupportedText)
            } else if running {
                status(local.snapshot.ready ? "The driver is running and the Drobo is connected."
                                            : "The driver is running. Waiting for the Drobo to finish starting.", good: true)
            } else {
                prose("The driver is what lets this Mac see the Drobo. macOS loads it only after you allow it:")
                VStack(alignment: .leading, spacing: 7) {
                    numbered(1, "Click Activate.")
                    numbered(2, "When macOS asks, open System Settings → General → Login Items & Extensions → Driver Extensions and switch Drobo DriverKit on.")
                    numbered(3, "Plug the Drobo in with a Thunderbolt 3 cable. It can take a few minutes to start.")
                }
                if !inApplications {
                    status("Move the app to the Applications folder first. macOS only activates a driver from an app that is there.", good: false)
                }
                HStack(spacing: 8) {
                    Button("Activate") { driver.activate() }
                        .buttonStyle(PillButtonStyle(kind: .primary, icon: "arrow.up.right"))
                        .disabled(driver.busy || Demo.scenario != nil)
                    if driver.needsApproval {
                        Button("Open Driver Extension Settings") { driver.openApprovalSettings() }
                            .buttonStyle(PillButtonStyle())
                    }
                }
                Text(driver.status).font(Theme.text(11.5)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if ExtensionModel.driverSupported, !running {
                    Text("You can also do this later on the Advanced tab.")
                        .font(Theme.text(11.5)).foregroundStyle(Theme.tertiary)
                }
                Spacer()
                if ExtensionModel.driverSupported {
                    Button("Continue") { step = .writing }
                        .buttonStyle(PillButtonStyle(kind: running ? .primary : .quiet))
                } else {
                    Button("Done") { complete(saveChoice: false) }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                }
            }
            .padding(.top, 4)
        }
    }

    // MARK: Step 2, writing

    private var writingStep: some View {
        Group {
            Eyebrow(text: "Welcome · step 2 of 2")
            Text("Should volumes allow writing?").font(Theme.display(24, .medium)).foregroundStyle(Theme.primary)
            prose("The driver mounts every Drobo volume read-only until the app tells it otherwise. Either way you can change it per volume on the Volumes tab, and the app remembers what you chose.")
            VStack(spacing: 8) {
                option(false, "Read-only until I turn it on",
                       "Volumes mount read-only. Turn on Allow writes for the ones you want to change. An APFS volume only mounts once writing is allowed for it.")
                option(true, "Allow writes on every volume",
                       "Writing is turned on each time the Drobo connects, including for new volumes. If volumes are mounted now, they are ejected and reappear.")
            }
            status(WriteAccess.caution, good: false)
            if !automatic, !writableNow.isEmpty {
                prose("Writing is on now for \(writableNow.map(\.title).joined(separator: ", ")). That is remembered for next time.")
            }
            HStack {
                Button("Back") { step = .driver }.buttonStyle(PillButtonStyle())
                Spacer()
                Button("Done") { complete(saveChoice: true) }
                    .buttonStyle(PillButtonStyle(kind: .primary))
            }
            .padding(.top, 4)
        }
    }

    private func complete(saveChoice: Bool) {
        defer { finish() }
        guard Demo.scenario == nil else { return }
        UserDefaults.standard.set(Self.currentVersion, forKey: Self.versionKey)
        guard saveChoice else { return }
        // The caution is on this page, so it has been shown to anyone who turns writing on here.
        if automatic { WriteAccess.markCautionSeen() }
        UserDefaults.standard.set(automatic, forKey: WriteAccess.automaticKey)
        local.rememberCurrentWriteAccess()
        local.writeAccessSettingChanged()
    }

    // MARK: Pieces

    private func prose(_ text: String) -> some View {
        Text(text).font(Theme.text(12.5)).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func numbered(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").font(Theme.mono(11, .medium)).foregroundStyle(Theme.tertiary).frame(width: 14, alignment: .trailing)
            Text(text).font(Theme.text(12.5)).foregroundStyle(Theme.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func status(_ text: String, good: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 12)).foregroundStyle(good ? Theme.emerald : Theme.amber)
            Text(text).font(Theme.text(12)).foregroundStyle(Theme.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline))
    }

    private func option(_ value: Bool, _ title: String, _ detail: String) -> some View {
        let selected = automatic == value
        return Button { automatic = value } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14)).foregroundStyle(selected ? Theme.emerald : Theme.tertiary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Theme.text(13.5, .medium)).foregroundStyle(Theme.primary)
                    Text(detail).font(Theme.text(11.5)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(selected ? 0.07 : 0.03)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Theme.emerald.opacity(0.5) : Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
