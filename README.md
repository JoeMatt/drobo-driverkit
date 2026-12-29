# drobo-driverkit

[![Build](https://github.com/JoeMatt/drobo-driverkit/actions/workflows/build.yml/badge.svg)](https://github.com/JoeMatt/drobo-driverkit/actions/workflows/build.yml)
[![Release notes workflow](https://github.com/JoeMatt/drobo-driverkit/actions/workflows/tag-release.yml/badge.svg)](https://github.com/JoeMatt/drobo-driverkit/actions/workflows/tag-release.yml)
[![Release notes](https://img.shields.io/github/v/release/JoeMatt/drobo-driverkit?label=release%20notes)](https://github.com/JoeMatt/drobo-driverkit/releases/latest)
[![License](https://img.shields.io/github/license/JoeMatt/drobo-driverkit)](LICENSE)
[![Discussions](https://img.shields.io/badge/GitHub-Discussions-57606a?logo=github)](https://github.com/JoeMatt/drobo-driverkit/discussions)

A macOS driver for the **Drobo 8D** Thunderbolt array on **Apple silicon** Macs.

Drobo, Inc. is gone. Their Thunderbolt driver is a kernel extension that modern Macs only load
if you lower the machine's security settings, and it will stop working entirely as Apple removes
kext support. This project replaces it with a DriverKit driver extension: no kext, no Reduced
Security, System Integrity Protection stays on.

Other open projects cover Drobo's network (NAS) models. As far as we know this is the only one
for the direct-attached Thunderbolt units.

![The dashboard's Summary tab, shown with demo data](docs/images/tab-summary.png)

## What you get

- **A driver** that makes the Drobo 8D's volumes mount on an Apple silicon Mac with SIP on.
- **A dashboard app** with tabs for Summary, Drives, Volumes, Events, Performance and Advanced.
- **A menu bar item** with a light per bay, capacity and per-volume Mount/Unmount. Hold Option
  for serials, firmware, counters, a line per drive and the latest events. With the window
  closed, the app can live in the menu bar alone, with no Dock icon or Command–Tab entry.
- **Drive history**: each bay's status over two weeks, kept across restarts. It tells a drive
  that is flagged and comes back from one that stays failed, and says so when several bays do
  it together, which points at the power supply or backplane rather than the drives.
  Drive and enclosure temperatures are kept alongside, so it can say whether a drive was
  running hot when it was flagged.
- **The Drobo's own event log**, read on request: power events, drive errors and rebuilds the
  unit recorded itself. Built from analysis and not yet confirmed on a Drobo. The app
  sums it up: how full the Drobo has been over the years, unexpected power losses, rebuilds and
  how long they took, the speed of its periodic health check, and for each bay which drive has
  been in it since when and what was logged against it.
- **Alerts** as notifications and, optionally, to a webhook. They include a temperature
  warning when the enclosure runs well above its usual reading (and per-drive and fan warnings
  on models that report those; the 8D reports neither), and an optional hourly check of the
  Drobo's own log for new warnings such as a drive overheating.
- **`drobo`**, a command for scripts, status lines and Prometheus-style monitoring. It only
  reads, except for `volume create`, `volume delete` and `reset`, which need `--yes-really`
  and the Drobo's serial number.

| Drives | Menu bar (hold Option for more) |
|---|---|
| ![Drives tab](docs/images/tab-drives.png) | ![Menu bar panel](docs/images/menubar-panel-option.png) |

Screenshots use the app's built-in demo data (`-demo healthy`).

## Status

| | |
|---|---|
| Drobo 8D over Thunderbolt 3 | Works |
| Reading your volumes | **Works** (HFS+ volumes mount read-only until you allow writes) |
| Writing | **Works on the 8D.** Off until you choose it: per volume on the Volumes tab, or for every volume from the welcome sheet or Settings. The app remembers the choice and turns writing back on when the Drobo reconnects. Formatting, writing and reading back are verified on an 8D, and the maintainer uses it on their own volumes. It comes with no guarantee: keep a backup of anything you cannot lose |
| APFS volumes on the Drobo | macOS will not mount APFS from a write-protected disk; they need "Allow writes" |
| Health, capacity, drive bays, rebuild progress | **Works**, shown in the included app |
| Per-drive rotation speed, SSD life remaining, error count, firmware and serial; enclosure temperature and uptime | **Works** on the 8D once turned on (Advanced → Read drive and system details). The 8D does not report per-drive temperature, fan or power supply data, and no Drobo exposes full S.M.A.R.T. data |
| Drobo-style Finder icon with a fullness bar | Volumes → Set Icon, on volumes that allow writes (the icon is a file on the volume) |
| Rename the Drobo, safe shutdown, per-volume mount/unmount | In the app; rename and shutdown not yet verified on hardware |
| Blink lights | **Works** (v0.27.1 and later) |
| Restart, shut down, LED brightness | In the app, using the command format Drobo's own software sends. Not yet verified on hardware |
| Dual disk redundancy and spin-down settings, cache flush on eject, sleep/wake | Implemented, not yet verified on hardware |
| Creating and deleting Drobo volumes, resetting (erasing) the Drobo | In the app (Volumes, Advanced) and as `drobo volume create`, `drobo volume delete`, `drobo reset` since 0.31.0, with `Format…` / `drobo volume format` for the new, blank volume. Verified on an 8D. Each of the three asks for the Drobo's serial number and refuses while a Drobo volume is mounted. See [docs/05-volume-management.md](docs/05-volume-management.md) |
| Changing the volume size | `Reset Drobo…` → Volume size afterwards, or `drobo reset --volume-size 16TB` (0.32.0, not yet verified on hardware). On a Drobo this erases everything: there is no resizing a volume in place |
| Firmware updates | Not supported. Erasing or reformatting an existing volume works from Disk Utility once writing is on |
| Other Thunderbolt Drobos (5D, 5D3, Mini) | **Untested, probably fine.** The driver now attaches to them; see [Other models](#other-models) |
| USB Drobos | No driver needed: macOS mounts them itself. The app and `drobo` cannot show them: that needs a second driver, which is not started |
| Intel Macs | The app and `drobo` run on Intel and can manage a Drobo on a [paired Mac](#a-drobo-on-another-mac). The driver does not: a Drobo plugged into an Intel Mac is not handled by this project. See [Intel Macs](#intel-macs) |
| Menu bar panel, background monitoring, notifications, webhook alerts, open at login | In the app (Settings) |
| Events log and performance history | In the app. Recorded by the app while it runs; it does not read the Drobo's own log |
| Update checks (release or nightly channel) | Tells you when a newer version exists; installing it still means rebuilding |
| A ready-to-run download | Check the latest release for a signed DMG |

In short: this makes a Drobo 8D **usable on a current Mac**, for reading and for writing, and
shows what state the unit is in while you use it.

## Command line

The app includes `drobo`, a status command for shell prompts, tmux or vim status
lines, scripts and dashboards. It reads what the driver publishes and sends nothing to the
Drobo, with three exceptions that need `--yes-really` and the Drobo's serial number:
`drobo volume create`, `drobo volume delete <unit>` and `drobo reset` (which erases every
drive in the unit). Without `--yes-really` each prints what it would do and stops.

Install it from the app: **Install Command Line Tool…** in the app menu, the menu bar item or
Settings. That links `/usr/local/bin/drobo` to the copy inside the app and asks for an
administrator password if the folder needs one.

```bash
drobo                       # Drobo: healthy · 7.4 TB of 34.4 TB used (22%) · 9/9 drives
drobo --short               # Drobo ok 22%
drobo all                   # device, every bay, every volume
drobo speedtest 1           # write and read speed of the volume on unit 1 (it must allow writes)
drobo drive 3               # one bay
drobo volume "Time Machine" # one volume, by name or unit number
drobo get percent           # one bare value; `drobo keys` lists them
drobo all --json            # for dashboards
drobo --watch 5             # redraw every 5 seconds
drobo log                   # the Drobo's own event log, as last read in the app
drobo log --summary         # what it adds up to: power losses, rebuilds, each bay's drive and problems
drobo log --bay 6 --problems   # one bay's warnings
drobo history               # each bay over 14 days, and what the pattern suggests
drobo diagnostics > d.json  # raw driver state for a bug report, serial and name removed
drobo metrics               # Prometheus text format, for Grafana-style monitoring
```

The exit status is 0 when healthy, 1 for a warning or a rebuild, 2 when the Drobo needs
attention and 3 when it is not connected, so `drobo >/dev/null || notify` works in scripts.
`--demo healthy` or `--demo rebuilding` prints made-up data without a Drobo.

## A Drobo on another Mac

The app can show and manage the Drobo attached to another Mac on your network, such as a
headless Mac in a closet. Drobo DriverKit must be open on both Macs. This is new and has not
yet been run between two Macs.

1. On the Mac with the Drobo, open Settings → Other Macs, turn on **Allow paired Macs to manage
   Drobo DriverKit on this Mac** and click **Pair a Mac…**. Over SSH, `drobo remote pair` does
   the pairing step.
2. On the Mac you are sitting at, open Settings → Other Macs and click **Pair…** next to the
   first Mac. It shows an 8-digit code; type it here.
3. Back on the first Mac, finish pairing, but only if the second Mac says the code matched.

A menu at the top of the window and of the menu bar panel then chooses between this Mac and the
paired one. Everything in the window works on the chosen Mac's Drobo, including mounting,
write switches, restart, and volume create, delete and reset. The Mac with the Drobo makes every
check itself (the typed serial number, mounted volumes, driver version) and logs each action it
is asked for. Activating the driver, the login item and notifications stay with each Mac.

Remote management is off until you turn it on, and only paired Macs can connect. `drobo remote
list`, `revoke` and `allow` manage pairings and an optional address allow-list.

## Alerts and diagnostics

With notifications on (Settings), the app tells you when a status warning appears or clears, a
drive changes state, the driver reports I/O errors, or the Drobo disconnects, stops responding or
comes back. Settings also takes an optional webhook address: each alert is then posted there as a
small JSON message (`title`, `body`, `level`, `time`, plus `text` and `content` for chat
services), so it reaches you when nobody is at the Mac.

Every event is also written to the macOS log, so Console and other log tools can report on it:

```bash
log show --last 1d --predicate 'subsystem == "com.joemattiello.DroboDriverKit" AND category == "events"'
```

**Save Diagnostics…** (app menu, or the Advanced tab) writes what the driver publishes, including
the raw status pages, to a JSON file. The Drobo's serial number and name are overwritten; drive
model strings are kept; volume names are not included. Nothing is sent to the Drobo or uploaded.
Attach that file to bug reports.

## Signed downloads

Look for a signed DMG under [the latest release](https://github.com/JoeMatt/drobo-driverkit/releases/latest).
If the release has only source archives, follow the source build instructions below. Existing
source-built copies need to install the first signed DMG manually. Developer ID builds check
for signed updates through the app menu or Settings.

The [release instructions](packaging/release-instructions.txt) cover Apple distribution
profiles, notarization, and how releases are published.

## What you need

- An Apple silicon Mac (M1 or later) running macOS 14 or later, for the Mac the Drobo is plugged
  into. See [Intel Macs](#intel-macs).
- A Drobo 8D and a real **Thunderbolt 3** cable (lightning-bolt logo). A plain USB-C cable looks
  the same and will not work.
- A paid **Apple Developer Program** membership (US $99/year). A free Apple ID is not enough:
  Xcode calls a free account a "Personal Team", and Apple does not let one register the
  identifiers or use the System Extension and DriverKit capabilities this needs. If that is
  what you have, read [Without a paid developer account](#without-a-paid-developer-account)
  before you start.
- [Xcode](https://apps.apple.com/app/xcode/id497799835) (free, from the Mac App Store).
- [Homebrew](https://brew.sh) to install one small tool.

## Install with the script

Until there is a notarized download, `scripts/install.sh` does the mechanical part: it checks
your Mac, downloads (or updates) the source, builds it signed with **your** Apple Developer
team, checks the signatures and copies the app to Applications.

```bash
curl -fsSL https://raw.githubusercontent.com/JoeMatt/drobo-driverkit/master/scripts/install.sh | bash
```

It asks for your Team ID and an identifier prefix once, then shows exactly what to register on
Apple's developer site (step 3 below, the one part that cannot be scripted) and waits. It
changes no security setting and uses `sudo` only if your account cannot write to
Applications. `scripts/install.sh --check` only reports whether your Mac has what it needs;
`--help` lists the other options. It needs the paid membership; on a free Apple ID it stops
at the build and says so. The script has not yet been run end to end by the
maintainer; the manual steps below do the same thing by hand.

## Install, step by step

You do not need to know how to program. You will copy a few commands into Terminal and click
through Apple's developer website.

### 1. Get the tools

Install Xcode from the App Store and open it once so it finishes setting up. Then, in Terminal:

```bash
brew install xcodegen
```

```bash
git clone https://github.com/JoeMatt/drobo-driverkit.git
```

```bash
cd drobo-driverkit
```

### 2. Pick your own app identifier

Apple needs every app to have a unique ID, so you cannot reuse ours. Choose a prefix that is
yours, for example `com.yourname`. Also find your **Team ID**: sign in at
[developer.apple.com/account](https://developer.apple.com/account), open **Membership details**,
and copy the 10-character Team ID.

Open `project.yml` in any text editor and change two lines near the top:

| Line | Change to |
|---|---|
| `DEVELOPMENT_TEAM: S32Z3HMYVQ` | your Team ID |
| `DROBO_APP_ID: com.joemattiello.DroboDriverKit` | `com.yourname.DroboDriverKit` |

The driver, the command line tool and the privileged helper take their identifiers from that
one (`….driver`, `….cli`, `….helper`).

### 3. Register your Mac and the two identifiers with Apple

On [developer.apple.com/account](https://developer.apple.com/account), open
**Certificates, Identifiers & Profiles**.

1. **Devices** → **+** → platform macOS. Enter any name and your Mac's Provisioning UDID. To find
   it: Apple menu → About This Mac → More Info → System Report → Hardware → *Provisioning UDID*.
2. **Identifiers** → **+** → App IDs → App. Bundle ID: Explicit, `com.yourname.DroboDriverKit`.
   Tick **System Extension**. Save.
3. **Identifiers** → **+** again. Bundle ID `com.yourname.DroboDriverKit.driver`. Tick:
   - **DriverKit**
   - **DriverKit PCI (development)**
   - **DriverKit Family SCSI Controller (development)**
   - **DriverKit Allow Any UserClient Access** (lets the app's buttons talk to the driver)

   Save.

If you cannot find **DriverKit PCI (development)** in the list, your account does not have it
and you will need to ask Apple Developer Support to enable it. Without it the build will not
sign.

### 4. Build

Open Xcode → Settings → Accounts and make sure your Apple ID is signed in. Then, in Terminal,
from the `drobo-driverkit` folder:

```bash
xcodegen generate
```

```bash
xcodebuild -project DroboDriverKit.xcodeproj -scheme DroboHost -configuration Release -derivedDataPath build -allowProvisioningUpdates build
```

It should end with `** BUILD SUCCEEDED **`. If it complains about a provisioning profile or an
entitlement, re-check step 3: the capability names must match exactly.

### 5. Install

The app must live in your Applications folder or macOS will refuse to load the driver.

```bash
cp -R build/Build/Products/Release/DroboDriverKit.app /Applications/
```

1. Open **DroboDriverKit** from Applications and click **Activate**.
2. macOS says a system extension was blocked. Open **System Settings → General → Login Items &
   Extensions → Driver Extensions** and switch **DroboDriverKit** on.
3. Back in the app it should say **Done.**

The first time the app opens, a welcome sheet walks through these steps and then asks whether
volumes should allow writing: read-only until you turn it on per volume (the default), or
writing on every volume each time the Drobo connects. Either can be changed later, per volume
on the Volumes tab or for all of them in Settings.

That approval is the normal consent prompt for any driver. It does not lower your Mac's
security.

### 6. Connect the Drobo

Power the Drobo on, wait for it to finish starting (a few minutes, until the lights settle),
then plug in the Thunderbolt cable. Its volumes appear in Finder within a few seconds.

If macOS ever says *"The disk you attached was not readable by this computer"*, click
**Ignore**. **Never click Initialize**, and do not run First Aid on these disks.

## Without a paid developer account

The steps above fail on a free Apple ID. Xcode stops at step 4 with a message like *Personal
development teams do not support the System Extension capability*, and the developer site has
no Certificates, Identifiers & Profiles section to do step 3 in. Nothing in this project can
change that. You have three choices:

1. **Use the signed download when available.** Check [Signed downloads](#signed-downloads) for the DMG.
2. **Join the Apple Developer Program** (US $99/year) and follow the source build steps above.
3. **Build with local signing and turn System Integrity Protection off.** Free, but read the
   rest of this section first.

### Local signing, with System Integrity Protection off

macOS checks a driver's signature and entitlements through System Integrity Protection (SIP).
With SIP off it stops checking, so a build signed with no account at all ("ad hoc") can load.
Apple documents this for driver developers and
[says not to do it on a Mac you care about](https://developer.apple.com/forums/thread/847647):
SIP protects the whole system, not only drivers, and turning it off removes that protection
from everything you run. Do not do this on a Mac that holds work or data you cannot lose
unless you understand that trade.

**This route has not been run by the maintainer.** CI builds it and checks its signatures;
nobody has yet confirmed that it activates and mounts a Drobo. If you try it, please
[open an issue](https://github.com/JoeMatt/drobo-driverkit/issues) saying what happened.

1. Build and install. No Team ID, no identifiers, no developer site:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/JoeMatt/drobo-driverkit/master/scripts/install.sh | bash -s -- --local-signing
   ```

2. Turn SIP off. Shut the Mac down. Hold the power button until "Loading startup options"
   appears, choose **Options**, then **Utilities → Terminal**, and run:

   ```bash
   csrutil disable
   ```

   Confirm, then restart.
3. Eject the Drobo's volumes, open **DroboDriverKit**, click **Activate**, and switch it on
   under **System Settings → General → Login Items & Extensions → Driver Extensions**.

If the app will not open or Activate fails with a signature error even with SIP off, Apple's
engineers say the remaining check is AMFI, and that turning it off "disables virtually all
codesign verification". This project does not recommend going that far; get a paid account
or wait for the download instead.

Differences from a team-signed build: Mount, Unmount and Eject do not work from a standard
(non-admin) account, because the privileged helper only serves an app signed by a developer
team. There is no yearly expiry. To go back, click **Deactivate**, delete the app, and run
`csrutil enable` from Recovery the same way.

## Updating, and the yearly renewal

Apple's development signing lasts one year. When it expires the driver stops loading; repeat
steps 4 and 5 to renew. Do the same to install a newer version of this project:
`git pull`, rebuild, copy to Applications, eject the Drobo's volumes, click **Activate** again.
Running `scripts/install.sh` again does the pull, rebuild and copy for you.

## Standard (non-admin) accounts

macOS does not let a standard account mount or unmount a disk it did not mount itself. The app
includes a small privileged helper for that. The app registers it when it opens, and an
administrator has to allow DroboDriverKit once under **System Settings → General →
Login Items & Extensions → Allow in the Background** (the Driver card has a **Set Up Volume
Helper** button that opens it). After that each of those actions asks
for an administrator's name and password in a prompt carrying the app's name. The helper only
runs `diskutil` mount and unmount commands, only on the Drobo's disks, and only for this app.
Administrator accounts are never asked.

## Troubleshooting

| Symptom | What to do |
|---|---|
| The Drobo does not appear under System Information → Thunderbolt | It is the cable, the port, or the Drobo is still starting up. No driver can help until it shows there. |
| Activate says "will complete after a restart" | Restart the Mac with the Drobo plugged in. |
| The build fails with "Personal development teams … do not support the System Extension capability" | Your Apple ID is a free account. See [Without a paid developer account](#without-a-paid-developer-account). |
| Activate fails with an entitlement or signature error | The identifiers in step 3 do not match `project.yml`, or a capability is missing. |
| The Driver Extensions switch turned itself off | Turn it back on, then unplug and replug the Drobo. |
| An APFS volume on the Drobo will not mount | Expected while the volume is read-only: macOS does not mount APFS from a write-protected disk. Turn on Allow writes for it on the Volumes tab. |

To see what the driver is doing:

```bash
ioreg -r -c IOUserSCSIParallelInterfaceController -l -w0 | grep DroboStatus
```

## Removing it

Open DroboDriverKit and click **Deactivate**, then delete the app from Applications.

## Intel Macs

The driver is Apple silicon only. A Drobo plugged into an Intel Mac is **not handled by this
driver**, and the app's Activate button is turned off there. An Intel driver could be built
(DriverKit supports it), but this one assumes Apple silicon's 16K memory pages when it sets up
its buffers and there is no Intel Mac with a Drobo here to test on, so it is not shipped.
Drobo's original driver was written for Intel Macs; which macOS versions it still loads on has
not been checked here.

The app, the `drobo` command and the helper are universal, so an Intel Mac running macOS 14 or
later can show and manage the Drobo on a [paired Mac](#a-drobo-on-another-mac). The Intel
build is compiled and checked in CI (the command is run under Rosetta); it has not been run on
an Intel Mac.

## Other models

**Other Thunderbolt Drobos (5D, 5D3, Mini): not tested, probably fine.** Drobo's own driver
handled two PCI IDs with the same code: `4452:3844` (the 8D, tested here) and `4452:5570`, which
is probably the 5D-family Thunderbolt units. Since v0.24.0 this driver attaches to both. Nobody
has tried the second one yet. It starts read-only like the 8D, and it refuses to run if the
unit does not describe its interface the way the 8D does, in which case the app's Advanced tab
shows the stage it stopped at. If you have one, please open an issue with what happens and
attach a diagnostics file. Expect rough edges in the app, which labels bays the way the 8D
numbers them.

**USB Drobos** do not need this driver: macOS mounts them as ordinary USB disks. What is missing
is the dashboard. The status pages are read with commands that macOS does not let an app send
to a mounted USB disk, which is why Drobo's own software installed a second kernel driver for
them. Doing the same here means a second driver extension that takes over the USB disk; it is
in the backlog and not started.

## For developers

Contributing, including with AI coding agents: start with [AGENTS.md](AGENTS.md). Feature
coverage against the original Drobo software is tracked in [docs/03-coverage.md](docs/03-coverage.md).

- [Protocol notes](docs/01-protocol-reverse-engineering.md): BAR layout, the `DroboPort`
  shared-memory structure, the self-describing doorbell tables, request and response formats,
  measurements from real hardware, and the SCSIControllerDriverKit pitfalls hit along the way.
- [Feasibility and entitlements](docs/02-feasibility-and-entitlements.md): the signing paths
  and what each needs from Apple.

Layout:

- `DroboHost/`: SwiftUI app whose only job is to activate the driver extension.
- `DroboHelper/`: the privileged helper, a root launchd daemon the app registers so standard
  accounts can mount and unmount.
- `scripts/install.sh`: download or update, build signed with your own team, install.
- `DroboDriver/`: the dext, an `IOUserSCSIParallelInterfaceController` on `IOPCIDevice`.
  `DroboProtocol.h` holds the wire structures.
- `project.yml`: [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec; the `.xcodeproj` is
  generated from it.
- `.github/workflows/build.yml`: compile check on every push.
- `.github/workflows/release.yml`: Developer ID signing and notarization pipeline, disabled
  until Apple grants distribution entitlements. The nightly starts it for each new version
  and it publishes the release.

Compile without signing:

```bash
xcodebuild -project DroboDriverKit.xcodeproj -scheme DroboHost -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

Roadmap: verifying on hardware everything marked unverified above.

The management pages the app shows are read with the protocol documented by the open-source
[drobo-utils](https://github.com/petersilva/drobo-utils) project.

## Disclaimer

This is an independent interoperability project, not affiliated with or endorsed by Drobo, Inc.
or its successors. It contains no Drobo code. It talks to hardware that holds your data: keep a
backup, and use it at your own risk. Licensed under the [MIT License](LICENSE).

## Storage management suite

Three Mac storage tools that work together. Each one works alone. Installed together, Drive Manager shows SMART health from USBSmart and bay, alert and history data from Drobo DriverKit.

With remote access enabled, Drobo DriverKit uses [DriveLink](https://github.com/JoeMatt/drivelink) to manage a Drobo attached to a paired Mac on the local network.

| Tool | What it does | Links |
| --- | --- | --- |
| **Drive Manager** | Every drive, the port and hub it is on, its volumes, speed and free space. Verified copies between drives. | [Project page](https://joemattiello.dev/DriveManager/) · [Source](https://github.com/JoeMatt/DriveManager) |
| **USBSmart** | SMART health, temperature and wear for SATA drives in USB docks on Apple silicon and Intel Macs. | [Project page](https://joemattiello.dev/usbsmart/) · [Source](https://github.com/JoeMatt/usbsmart) |
| **Drobo DriverKit** | DriverKit driver and dashboard for the Drobo 8D Thunderbolt array on Apple silicon. | [Project page](https://joemattiello.dev/drobo-driverkit/) · [Source](https://github.com/JoeMatt/drobo-driverkit) |
