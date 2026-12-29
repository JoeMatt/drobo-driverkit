import Foundation

/// Which Drobo volumes may be written, remembered between connections.
///
/// The driver starts every connection with writing off for every unit and keeps nothing itself.
/// The app keeps the person's choices here and sends them again when the Drobo comes back
/// (`DashboardModel.restoreWriteAccess`). Only a choice a person made is ever stored: a switch
/// they applied on the Volumes tab, a volume they formatted, or the "every volume" setting from
/// the welcome sheet and Settings. Nothing is writable for someone who never chose.

/// One Drobo volume as a saved choice knows it.
struct WriteAccessUnit: Codable, Equatable {
    let unit: Int
    let bytes: UInt64
    /// The Drobo's own ID for the volume (volume list, page 0x07); nil when it was not read.
    var uniqueID: Int?

    /// Whether a saved choice (`self`) is for the volume the Drobo presents now (`current`).
    /// A unit number is reused when a volume is deleted and another made, so a choice follows
    /// the size as well, and the Drobo's ID. A choice saved with an ID applies only to a volume
    /// whose ID has been read and is the same: a missing ID is not a match, or a new volume at
    /// the same unit and size would inherit the old one's choice. A choice saved without an ID
    /// (a Drobo whose volume list was never read) goes by unit and size alone.
    func applies(to current: WriteAccessUnit) -> Bool {
        guard unit == current.unit, bytes == current.bytes else { return false }
        guard let saved = uniqueID else { return true }
        return saved == current.uniqueID
    }

    /// True when this saved choice could be for `current` but its ID has not been read yet.
    func awaitsID(of current: WriteAccessUnit) -> Bool {
        unit == current.unit && bytes == current.bytes && uniqueID != nil && current.uniqueID == nil
    }
}

/// The saved choices, per Drobo serial number.
struct WriteAccessChoices: Codable, Equatable {
    struct Choice: Codable, Equatable {
        var volume: WriteAccessUnit
        var writable: Bool
    }

    private(set) var drobos: [String: [Choice]] = [:]

    private static func key(_ serial: String) -> String {
        serial.trimmingCharacters(in: .whitespaces)
    }

    /// What was chosen for this volume, or nil when nobody has chosen.
    func choice(serial: String, for volume: WriteAccessUnit) -> Bool? {
        drobos[Self.key(serial)]?.first { $0.volume.applies(to: volume) }?.writable
    }

    /// True when a saved choice for this unit and size cannot be matched yet because the
    /// Drobo's ID for the volume has not been read. Whatever was chosen, it is not known whether
    /// it is for this volume.
    func isUnresolved(serial: String, _ volume: WriteAccessUnit) -> Bool {
        drobos[Self.key(serial)]?.contains { $0.volume.awaitsID(of: volume) } ?? false
    }

    /// True while any saved choice, read-only or writable, is unresolved. The restore waits on
    /// this instead of deciding without the ID.
    func awaitsVolumeIDs(serial: String, units: [WriteAccessUnit]) -> Bool {
        units.contains { isUnresolved(serial: serial, $0) }
    }

    /// The units that should accept writes: a saved choice wins, and a volume without one
    /// follows `automatic` (the "every volume" setting). A volume whose saved choice is
    /// unresolved is not one without a choice: it stays read-only, since the choice may be a
    /// read-only one that `automatic` must not override.
    func wanted(serial: String, units: [WriteAccessUnit], automatic: Bool) -> Set<Int> {
        guard !Self.key(serial).isEmpty else { return [] }
        return Set(units.filter { unit in
            if let chosen = choice(serial: serial, for: unit) { return chosen }
            return automatic && !isUnresolved(serial: serial, unit)
        }.map(\.unit))
    }

    /// Stores a choice for each of `units`, replacing whatever was saved for those unit numbers.
    /// Other units keep theirs.
    mutating func record(serial: String, units: [WriteAccessUnit], writable: Set<Int>) {
        let serial = Self.key(serial)
        guard !serial.isEmpty, !units.isEmpty else { return }
        let replaced = Set(units.map(\.unit))
        var choices = (drobos[serial] ?? []).filter { !replaced.contains($0.volume.unit) }
        choices += units.map { Choice(volume: $0, writable: writable.contains($0.unit)) }
        drobos[serial] = choices.sorted { $0.volume.unit < $1.volume.unit }
    }
}

enum WriteAccess {
    /// "Allow writes on every volume": applies to volumes with no saved choice of their own.
    static let automaticKey = "writeAccessAutomatic"
    static let choicesKey = "writeAccessChoices"
    /// Set once the caution below has been shown and accepted, so it is shown once.
    static let cautionSeenKey = "writeAccessCautionSeen"

    /// The one caution about writing. Keep it to what is known: see docs/03-coverage.md.
    static let caution = "Writing has been tested on a Drobo 8D, and the maintainer uses it on their own volumes without problems. It is still an independent driver with no guarantee: keep a backup of anything you cannot lose."

    static var automatic: Bool { UserDefaults.standard.bool(forKey: automaticKey) }
    static var cautionSeen: Bool { UserDefaults.standard.bool(forKey: cautionSeenKey) }
    static func markCautionSeen() { UserDefaults.standard.set(true, forKey: cautionSeenKey) }

    static func load(_ defaults: UserDefaults = .standard) -> WriteAccessChoices {
        guard let data = defaults.data(forKey: choicesKey),
              let choices = try? JSONDecoder().decode(WriteAccessChoices.self, from: data) else {
            return WriteAccessChoices()
        }
        return choices
    }

    static func save(_ choices: WriteAccessChoices, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(choices) else { return }
        defaults.set(data, forKey: choicesKey)
    }
}
