# Volume management: create, delete, reset

Spec for driver v0.31.0. The wire protocol, with its evidence, is in
[protocol notes 11.26](01-protocol-reverse-engineering.md); status is tracked in
[03-coverage.md](03-coverage.md). This page says what was built and why it is shaped the way
it is.

Until v0.30.1 these were out of scope by decision (AGENTS.md safety rule 4). The maintainer
reversed that for these three operations in November 2026: a Drobo with failed drives and its
contents copied elsewhere can only be put back to use by resetting it, and Drobo Dashboard no
longer runs on current Macs. Firmware update, resize and anything per-drive stay out of scope.

## What each operation does

| Operation | Sent to the Drobo | Effect |
|---|---|---|
| Create a volume | system operation `0x20` (read the next unique volume ID), then `0x12` (size in bytes, flags 0, that ID) | A new, empty logical unit. Nothing existing changes. Drobo volumes are thin: the size is what the Mac sees, not space set aside |
| Delete a volume | system operation `0x13` (unique ID, unit number) | That unit and everything stored in it are gone. The space returns to the pool |
| Reset | system operation `0x02`, one zero byte | The Drobo deletes its settings, marks its disk pack to be formatted, and restarts. Every drive in it is erased, failed ones included. On the 8D it came back in about four minutes with default settings and one new, blank volume of the maximum size, and drives it had marked failed were members again |

A Drobo volume has no name of its own: the name belongs to the file system put on it. So a
new volume is a raw disk until it is formatted, and since v0.31.3 the app and the command do
that too (`Format…`, `drobo volume format`): they allow writing to the unit and run
`diskutil eraseDisk` with a GUID partition map and APFS or Mac OS Extended. They only ever
format a unit macOS finds nothing on; erasing a volume that has contents stays Disk Utility's
job.

**There is no resize.** What Drobo's software called resizing sets the size of the volume
the Drobo makes for itself and erases everything to apply it (protocol notes 11.27). It is
offered as an option of Reset: "Volume size afterwards" in the sheet, `--volume-size` on the
command. Volumes are thin, so to get more room on a Drobo that has data on it, create another
volume instead.

Not built: renaming a volume (rename the file system on it from Finder).

## Safety model

The rule from AGENTS.md stands: the driver holds the checks, because nothing the app or the
command gets wrong may reach the hardware. Three layers, each of which refuses on its own.

**1. The driver** (`DroboSCSIController::VolumeCommand`, `VolumePermitted`):

- The caller must pass a fixed confirm value and **the Drobo's serial number**, which the
  driver compares with the one it read from the device. A caller that does not know which
  Drobo it is talking to cannot erase it.
- Nothing is sent while block I/O is in flight or queued.
- Nothing is sent while another management command, a log read or a shell command is running.
- Create and delete need a volume list (page `07`) read in the last 15 seconds. Delete needs a
  listed volume with exactly that unit number and unique ID. Create needs room for another
  volume and a size that is a whole number of 512-byte blocks, no larger than the config
  page's maximum.
- The same checks run again at the moment the destructive request goes out. A request that
  no longer passes is dropped, not sent late. A volume list is used for one command only.
- Create never sends the create if the ID the Drobo hands out is one a listed volume has.
- No retry. An unanswered command is reported as "not known whether it was carried out".
- A new or changed unit is never writable until the app says so: when the person turns
  Allow writes on for it or formats it, or, on a later connection, when the app sends a saved
  choice again (`DroboHost/WriteAccess.swift`).

**2. The shared layer** (`DroboMonitor.volumeBlocker`, used by the app and the command):

- Refuses while **any** Drobo volume is mounted, for all three operations. The driver cannot
  see mounts, only I/O, and after a create or delete it announces its disks again, which
  would pull a mounted volume away.
- Refuses with an older driver (`CommandFormat` below 6), without a volume list, or for a unit
  the list does not have.

**3. The person**:

- App: a sheet that says what will happen and keeps its button off until the Drobo's serial
  number has been typed into it.
- Command: without `--yes-really` it prints what it would do and sends nothing (exit 2). With
  it, the serial number must be given with `--serial` or typed at the prompt.

What these layers do not cover: a volume in use by a process that has the raw disk open but
no I/O in flight at that instant, and anything another Mac is doing over a second cable.

## App

- **Volumes tab**: `New Volume…` in the button row; `Delete…` on each volume's row. Both are
  off while any Drobo volume is mounted.
- **Advanced tab → Tools**: `Reset Drobo…`.
- All three open the same confirmation sheet (`VolumeConfirmSheet`). For a new volume it has a
  size field (`16TB`, `500GB`, `max`; binary units, as the Drobo counts) that defaults to the
  largest size the Drobo allows.
- The outcome appears in the message line, from the driver's `VolumeState`.

## Command

```
drobo volumes                                   # now with the Drobo's ID for each volume
drobo volume create [--size 16TB|500GB|max] [--serial <serial>] [--yes-really]
drobo volume format <unit> --name <name> [--fs apfs|hfs] [--yes-really]
drobo volume delete <unit> [--serial <serial>] [--yes-really]
drobo reset [--volume-size 16TB] [--serial <serial>] [--yes-really]
```

Exit status: 0 done, 1 refused or failed, 2 nothing sent because `--yes-really` was missing.
`--watch` is ignored for these. A volume that is literally named `create` or `delete` can no
longer be looked up by name with `drobo volume <name>`; use its unit number.

## After each operation

The 8D applies a volume change to the units it presents only when it restarts; until then
its status has bit `0x4000` set, which the app and the command show as "Volumes changed:
restart the Drobo to finish" (observed for delete; protocol notes 11.26).

- **Create**: restart the Drobo (Advanced → Restart…, or its power switch). The new unit
  appears after that as "New volume, not formatted yet". Press Format…, give it a name and
  pick APFS or Mac OS Extended. The driver also looks at the LUN table for a
  minute in case a unit shows up without a restart.
- **Delete**: the Drobo answers within seconds and the space is free. The driver stops
  presenting the unit at once, and the app and the command no longer list it; the Drobo
  itself drops it at its next restart.
- **Reset**: the Drobo restarts and formats its drives, which took about four minutes on the
  8D. The driver sees it leave and come back as for any restart. It comes back with one blank
  volume already made, so the next step is Format…, not New Volume.

## Test plan

Without hardware (runs in CI):

1. `tests/volume_request_bytes.cpp`: the four requests byte for byte against the protocol
   notes, and the volume list decoder (count, fields, truncated and empty pages).
2. The unsigned build.

On a Drobo whose contents are expendable, in this order, recording each result in protocol
notes 11.26. Stop at the first step that does not behave as described.

1. Install v0.31.0 and activate it. `drobo volumes` shows an ID for each unit; `drobo
   diagnostics` has `Volumes` under `DroboHealth` and a 28-byte `Config`. Everything that
   worked before still does. (Reads only.)
2. Refusals, nothing sent: each command without `--yes-really`; with a wrong serial; with a
   volume mounted.
3. `drobo volume delete <unit>` on one unit. Expect response 1 within seconds, the unit gone
   from `drobo volumes`, the restart-needed alert, event 500 in the Drobo's log. **Done on
   the 8D with v0.31.1** (response 1 in 4 s; the unit's removal from the list is v0.31.2).
4. `drobo reset`. Expect response 1 or the Drobo disconnecting, a restart, and afterwards an
   empty or freshly formatted pack. **Done on the 8D with v0.31.1.**
5. `drobo volume create`. Expect response 1 and a new unit, at once or after a restart.
   **Done on the 8D with v0.31.2 from the app**; the unit appeared after a restart.
7. `drobo reset --volume-size 16TB` (v0.32.0). Expect what a reset does, and one 16 TiB volume
   afterwards. **Not run yet.**
6. `drobo volume format <unit> --name …`, copy a file, eject, remount, compare. **Done on the
   8D with v0.31.3**: 256 MB, matching checksums.
