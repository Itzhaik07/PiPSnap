import Cocoa

/// A place a PiP window can snap to: one of the nine default slots or one the user saved.
///
/// It is stored as a share of the free space around the window (0 = left/top edge,
/// 0.5 = centered, 1 = right/bottom edge), so it works at any window size and on any screen.
struct Spot: Codable, Equatable {
    var id: String
    var name: String
    var x: CGFloat
    var y: CGFloat
    /// 1–9 for saved positions reachable with ⌃⌥ and that number; nil otherwise.
    var number: Int?

    var isCustom: Bool { !id.hasPrefix("slot-") }
}

extension Slot {
    var spot: Spot {
        Spot(id: "slot-\(rawValue)", name: title, x: CGFloat(column) / 2, y: CGFloat(row) / 2, number: nil)
    }
}

/// Which default slots are on, and the user's saved positions. Kept in the app's preferences.
enum SpotStore {
    static var defaults = UserDefaults.standard
    /// Called after every change.
    static var onChange: () -> Void = {}

    static var disabledSlots: Set<Slot> {
        get { Set((defaults.array(forKey: "disabledSlots") as? [Int] ?? []).compactMap(Slot.init)) }
        set {
            defaults.set(newValue.map(\.rawValue).sorted(), forKey: "disabledSlots")
            onChange()
        }
    }

    static var custom: [Spot] {
        get {
            guard let data = defaults.data(forKey: "customSpots") else { return [] }
            return (try? JSONDecoder().decode([Spot].self, from: data)) ?? []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "customSpots")
            onChange()
        }
    }

    /// Everything a window can currently snap to.
    static var active: [Spot] {
        let off = disabledSlots
        return Slot.allCases.filter { !off.contains($0) }.map(\.spot) + custom
    }

    /// Saves where a window is now. Saving the same place twice returns the existing position.
    static func save(frame: CGRect) -> Spot? {
        guard let screen = PiP.screen(containing: frame) else { return nil }
        let place = PiP.share(of: frame, on: screen)
        var spot = Spot(id: UUID().uuidString, name: "", x: place.x, y: place.y, number: nil)
        let origin = PiP.target(for: spot, size: frame.size, on: screen)
        if let same = custom.first(where: {
            let other = PiP.target(for: $0, size: frame.size, on: screen)
            return hypot(other.x - origin.x, other.y - origin.y) < 8
        }) { return same }

        let names = Set(custom.map(\.name)), numbers = Set(custom.compactMap(\.number))
        spot.number = (1...9).first { !numbers.contains($0) }
        let preferred = spot.number.map { "Position \($0)" }
        spot.name = preferred.flatMap { names.contains($0) ? nil : $0 }
            ?? (1...).lazy.map { "Position \($0)" }.first { !names.contains($0) }!
        custom.append(spot)
        return spot
    }

    static func rename(_ id: String, to name: String) {
        custom = custom.map { spot in
            var spot = spot
            if spot.id == id { spot.name = name }
            return spot
        }
    }

    static func delete(_ id: String) { custom.removeAll { $0.id == id } }
}
