import Foundation

/// Short, human-friendly room codes like "K7Q-M2X". No ambiguous characters (0/O, 1/I/L).
public enum RoomCode {
    static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    public static func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        let chars = (0..<6).map { _ in alphabet.randomElement(using: &rng)! }
        return String(chars[0..<3]) + "-" + String(chars[3..<6])
    }

    /// Normalizes user input ("k7q m2x", "K7QM2X") to canonical form, or nil if invalid.
    public static func normalize(_ input: String) -> String? {
        let cleaned = input.uppercased().filter { alphabet.contains($0) }
        guard cleaned.count == 6 else { return nil }
        return String(cleaned.prefix(3)) + "-" + String(cleaned.suffix(3))
    }

    /// Shareable deep link, e.g. logiccollab://join/K7Q-M2X
    public static func joinURL(for code: String) -> URL? {
        URL(string: "logiccollab://join/\(code)")
    }
}
