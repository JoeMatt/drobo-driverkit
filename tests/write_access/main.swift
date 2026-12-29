import Foundation

// Checks for the saved write choices (DroboHost/WriteAccess.swift). Built and run by build.yml:
//   swiftc DroboHost/WriteAccess.swift tests/write_access/main.swift -o write_access && ./write_access
// Runs on the build machine only; nothing is read from or sent to a Drobo.

var failures = 0
func expect(_ condition: @autoclosure () -> Bool, _ what: String, line: Int = #line) {
    if condition() {
        print("ok    \(what)")
    } else {
        failures += 1
        print("FAIL  \(what) (line \(line))")
    }
}

let serial = "TEST0000"
let tb: UInt64 = 1_000_000_000_000
let units = [
    WriteAccessUnit(unit: 0, bytes: 16 * tb, uniqueID: 1),
    WriteAccessUnit(unit: 1, bytes: 16 * tb, uniqueID: 2),
    WriteAccessUnit(unit: 2, bytes: 8 * tb, uniqueID: 3),
]

// Someone who never chose gets nothing writable.
var choices = WriteAccessChoices()
expect(choices.wanted(serial: serial, units: units, automatic: false).isEmpty, "no saved choice, automatic off: nothing is writable")
expect(choices.wanted(serial: serial, units: units, automatic: true) == [0, 1, 2], "no saved choice, automatic on: every volume")
expect(choices.wanted(serial: "", units: units, automatic: true).isEmpty, "no serial number: nothing is writable")
expect(choices.wanted(serial: "   ", units: units, automatic: true).isEmpty, "blank serial number: nothing is writable")

// A saved choice is kept, per volume.
choices.record(serial: serial, units: units, writable: [1])
expect(choices.wanted(serial: serial, units: units, automatic: false) == [1], "a saved choice comes back")
expect(choices.wanted(serial: serial, units: units, automatic: true) == [1], "a saved read-only choice wins over automatic")
expect(choices.wanted(serial: " \(serial) ", units: units, automatic: false) == [1], "spaces around the serial number do not matter")
expect(choices.wanted(serial: "OTHER", units: units, automatic: false).isEmpty, "another Drobo has no choices")

// A unit number reused by a different volume does not inherit the old choice.
let recreated = [WriteAccessUnit(unit: 1, bytes: 16 * tb, uniqueID: 9)]
expect(choices.wanted(serial: serial, units: recreated, automatic: false).isEmpty, "same unit and size, different Drobo ID: not the same volume")
let resized = [WriteAccessUnit(unit: 1, bytes: 4 * tb, uniqueID: 2)]
expect(choices.wanted(serial: serial, units: resized, automatic: false).isEmpty, "same unit, different size: not the same volume")
let unread = [WriteAccessUnit(unit: 1, bytes: 16 * tb, uniqueID: nil)]
expect(choices.wanted(serial: serial, units: unread, automatic: false).isEmpty, "saved with an ID, ID not read now: not a match")
expect(choices.awaitsVolumeIDs(serial: serial, units: unread), "saved with an ID, ID not read now: the restore waits")
expect(!choices.awaitsVolumeIDs(serial: serial, units: units), "IDs read: nothing to wait for")
let readOnlyUnread = [WriteAccessUnit(unit: 0, bytes: 16 * tb, uniqueID: nil)]
expect(choices.awaitsVolumeIDs(serial: serial, units: readOnlyUnread), "a saved read-only choice with an ID is waited for too")
expect(choices.wanted(serial: serial, units: readOnlyUnread, automatic: true).isEmpty, "saved read-only, ID not read now: automatic does not override it")
expect(choices.wanted(serial: serial, units: unread, automatic: true).isEmpty, "saved writable, ID not read now: automatic does not stand in for it")
expect(choices.wanted(serial: serial, units: [WriteAccessUnit(unit: 5, bytes: 2 * tb, uniqueID: nil)], automatic: true) == [5], "a unit with no saved choice at all still follows automatic")
expect(!choices.awaitsVolumeIDs(serial: serial, units: [WriteAccessUnit(unit: 1, bytes: 4 * tb, uniqueID: nil)]), "a different size is not waited for")
var older = WriteAccessChoices()
older.record(serial: serial, units: unread, writable: [1])
expect(older.wanted(serial: serial, units: unread, automatic: false) == [1], "saved without an ID: unit and size are enough")
expect(older.wanted(serial: serial, units: [units[1]], automatic: false) == [1], "saved without an ID, ID read now: still the same volume")
expect(!older.awaitsVolumeIDs(serial: serial, units: unread), "saved without an ID: nothing to wait for")

// Recording one unit leaves the others alone.
choices.record(serial: serial, units: [units[2]], writable: [2])
expect(choices.wanted(serial: serial, units: units, automatic: false) == [1, 2], "recording one unit keeps the rest")
choices.record(serial: serial, units: [units[1]], writable: [])
expect(choices.wanted(serial: serial, units: units, automatic: false) == [2], "a choice can be turned off again")
expect(choices.drobos[serial]?.count == 3, "one saved choice per unit")
choices.record(serial: "", units: units, writable: [0])
expect(choices.drobos.count == 1, "nothing is saved without a serial number")

// It survives being stored.
let suite = "drobo.write-access-tests.\(ProcessInfo.processInfo.processIdentifier)"
let defaults = UserDefaults(suiteName: suite)!
expect(WriteAccess.load(defaults) == WriteAccessChoices(), "nothing stored: empty choices")
WriteAccess.save(choices, to: defaults)
expect(WriteAccess.load(defaults) == choices, "choices survive a save and a load")
defaults.set(Data("not json".utf8), forKey: WriteAccess.choicesKey)
expect(WriteAccess.load(defaults) == WriteAccessChoices(), "unreadable stored data: empty choices, nothing writable")
defaults.removePersistentDomain(forName: suite)

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all passed")
