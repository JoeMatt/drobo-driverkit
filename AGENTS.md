# AGENTS.md

Guide for AI agents (and people) contributing to this repository. Read this first, then
`docs/01-protocol-reverse-engineering.md`, which is the source of truth for the wire protocol.

## What this is

A DriverKit driver extension plus a small host app that make the Drobo 8D Thunderbolt array
work on Apple silicon Macs without a kext. Layout:

| Path | What |
|---|---|
| `DroboDriver/` | The dext. `DroboSCSIController.*` is the SCSI controller; `DroboUserClient.*` is the app's command channel; `DroboProtocol.h` holds every wire structure and constant |
| `DroboCLI/` | The `drobo` command: status for scripts, plus `volume create`, `volume delete` and `reset` behind `--yes-really` and the serial number. Shares `DroboMonitor.swift` with the app |
| `DroboHelper/` | The privileged helper: a root launchd daemon (registered with `SMAppService`) that runs `diskutil` mount/unmount on Drobo disks for standard accounts. Its XPC interface is `DroboHost/HelperProtocol.swift`; the app's side is `DroboHost/PrivilegedHelper.swift`. It runs as root, so keep that interface narrow |
| `scripts/install.sh` | Download/update, build signed with the user's own Apple team, install. Bash 3.2 (what macOS ships) |
| `DroboHost/` | SwiftUI host app. `DroboHostApp.swift` is UI, `DroboMonitor.swift` decodes what the driver publishes and sends commands, `AppServices.swift` is updates, login item, notifications |
| `DroboHost/Remote.swift` | Managing the Drobo on another Mac. The other Mac shows a mirror `DashboardModel`; its actions come back as `RemoteDroboAction` and run through the local model's own methods, so no check is skipped. Never add a remote path that calls `DroboMonitor` directly. Transport is the maintainer's own [DriveLink](https://github.com/JoeMatt/drivelink) package, the shared remote-management dependency |
| `docs/01-…` | Protocol notes. Sections 1–10 are static analysis of the original kext; section 11 is what was observed on real hardware; section 12 lists open questions |
| `docs/02-…` | Signing and entitlement paths |
| `docs/03-coverage.md` | Feature coverage against the original driver and Dashboard, with verification status |
| `docs/05-volume-management.md` | Spec for volume create, delete and reset: what is sent, the three layers of checks, test plan |
| `project.yml` | XcodeGen spec. The `.xcodeproj` is generated and not committed |

## Build and check

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project DroboDriverKit.xcodeproj -scheme DroboHost -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

That unsigned build is the CI check and the only thing you can run without the hardware. The
only Swift tests are the saved write choices (`tests/write_access`, run by `build.yml`); adding
host-side tests for the page decoders in `DroboMonitor.swift` is a good first PR.

A diagnostics file (`drobo diagnostics`, or Save Diagnostics… in the app) holds the raw
management pages with identifiers removed: ask the maintainer for one when you need real
fixture bytes.

To look at the dashboard without a Drobo, run the built app with made-up data:
`build/Build/Products/Debug/DroboDriverKit.app/Contents/MacOS/DroboDriverKit -demo healthy`
(or `-demo rebuilding`; add `-demoTab drives` to open on a tab, `-demoOnboarding YES` for the
welcome sheet (`-demoOnboardingStep writing` for its second page), or `-demoMenuPanel YES` to show
the menu bar panel in the window, with `-demoOption YES` for its Option-key view). The UI's design primitives are
in `DroboHost/Design.swift`.

## You almost certainly do not have the hardware

Nothing here can be tested end to end without a Drobo 8D, a development-signed build and the
owner pressing Activate. So:

- **Say what you verified.** A PR that only compiles must say "compiles; not run on hardware".
  Never write that something works on the device unless a maintainer ran it and told you.
- **Update `docs/03-coverage.md`** when you add or change a feature: its status column
  distinguishes "verified on hardware", "implemented, unverified" and "not implemented".
- **Ground protocol changes in evidence**: a kext function and offset, a drobo-utils reference,
  or a hardware observation recorded in section 11. Do not guess field meanings into code.
- If you need the original kext for analysis, the maintainer has it locally in `reference/`
  (git-ignored). It is Drobo's proprietary binary: **never commit it or paste large parts of
  its disassembly.** Describing what it does, with function names and offsets, is fine.

## Safety rules (the driver talks to hardware holding someone's data)

1. Writes stay **off by default** and opt-in. Do not change that default. The driver starts
   every LUN read-only; the app turns writing on only where a person chose it (per volume, or
   "Allow writes on every Drobo volume" from the welcome sheet or Settings) and sends that
   choice again when the Drobo reconnects (`DroboHost/WriteAccess.swift`,
   `DashboardModel.restoreWriteAccess`). Nothing may become writable for someone who never
   chose, and a restore only ever adds units and waits while the Drobo has no redundancy or has not
   reported its health. A choice saved with the Drobo's volume ID applies only to a volume whose
   ID has been read and matches.
2. Every MMIO write and every new command sent to the device must be listed in the header
   comment of `DroboSCSIController.cpp`.
3. Never complete a SCSI task from a response whose slot index and transaction ID do not both
   match (see `ProcessCompletions`).
4. Destructive Drobo management commands (format, reset, LUN create/delete, firmware update)
   are **out of scope** unless an issue explicitly asks for one and the maintainer agrees.
   The maintainer asked for three: volume create, volume delete and reset (v0.31.0). They go
   through `VolumeCommand` only, and its checks (docs/05-volume-management.md) are not to be
   loosened or routed around. Firmware update, resize and per-drive commands are still out.
5. Read the device's self-describing interrupt tables and compare against the constants before
   using a doorbell, as bring-up does now. If they differ, disable the feature, do not adapt.
6. Keep failure modes safe: on a timeout, disable the feature (as health polling does) or mark
   the controller dead. Never retry writes blindly, and never answer a write or a flush with
   success unless the Drobo confirmed it. Giving up on a device that is still attached goes
   through `FailAllSlots`, which switches off its bus mastering before any task (and its data
   buffer) is handed back: the Drobo cannot take a request back, so a task it still holds must
   not be completed while it can still reach that buffer.

## DriverKit rules learned the hard way

All of these cost a driver version; details in protocol notes 11.3 and 11.6.

- `UserGetDMASpecification` must return `kDMAOutputSegmentHost64`.
- The dext must create and register a queue named `AuxiliaryQueue`, and call
  `UserReportHBAConstraints` with all required keys from `UserInitializeController`.
- Never call `UserCreateTargetForID` from the queue that serves SCSI tasks.
- All device state lives on the one serial I/O queue (`DroboIO`). Do not add locks; dispatch.
- `Stop` must not block on that queue, must cancel every queue and dispatch source, and has a
  watchdog. If you add a queue or source, add it to the cancel list in `Stop`.
- The dext's `os_log` output has not been visible in `log show`. Publish state with
  `SetProperties` (`DroboStatus`, `DroboHealth`) and read it with `ioreg`.
- Each `IOPCIDevice::MemoryRead32` is a kernel round trip; use the mapped BAR helpers
  (`Reg32`, `Port32`).
- The driver is arm64 only. Never add an arm64e slice. The app, `drobo` and the helper are
  universal (arm64 and x86_64) so an Intel Mac can manage a Drobo on a paired Mac.

## Conventions

- C++ in the dext: 4 spaces, same brace and naming style as the existing files, comments that
  explain why (especially anything protocol-related), no exceptions or RTTI.
- Swift in the app: DriveLink for remote management and Sparkle for signed release updates.
- Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` for any driver
  change; macOS will not replace an installed extension with the same version.
- One logical change per PR. Fill in the PR template, including the verification section.
- Do not add personal data to the repo: serial numbers, device UDIDs, volume names, IP
  addresses.

## Where to start

The backlog is [docs/04-backlog.md](docs/04-backlog.md) (and GitHub issues once they are
filed from it). Items marked `good first issue` need no hardware. Anything marked
`needs hardware` will be tested by the maintainer after review.
