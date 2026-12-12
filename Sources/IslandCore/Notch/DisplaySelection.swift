import CoreGraphics

/// One connected display, as the island needs to know it.
public struct IslandDisplay: Equatable {
    /// The system's number for the display (`CGDirectDisplayID`), which stays the same while it is connected.
    public var id: UInt32
    public var hasNotch: Bool
    /// The Mac's own screen (not an external display).
    public var isBuiltIn: Bool

    public init(id: UInt32, hasNotch: Bool, isBuiltIn: Bool = false) {
        self.id = id
        self.hasNotch = hasNotch
        self.isBuiltIn = isBuiltIn
    }
}

/// Which displays have an island. By default every connected display has its own, at its top center; with the setting off only
/// the home display does: the Mac's own screen if it is connected (it always keeps its island), else one with a notch, else the first.
public enum DisplaySelection {
    public static func home(of displays: [IslandDisplay]) -> IslandDisplay? {
        displays.first { $0.isBuiltIn } ?? displays.first { $0.hasNotch } ?? displays.first
    }

    /// The numbers of the displays that get an island, home first, then the others in the system's order.
    public static func shown(on displays: [IslandDisplay], everyDisplay: Bool) -> [UInt32] {
        guard let home = home(of: displays) else { return [] }
        guard everyDisplay else { return [home.id] }
        return [home.id] + displays.map(\.id).filter { $0 != home.id }
    }
}
