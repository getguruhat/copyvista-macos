import Foundation

/// A named look for window captures, so every screenshot in a set of docs matches. Any field left
/// out is left alone, and anything an AI tool passes explicitly to `capture_window` wins over the preset.
struct StylePreset: Codable, Equatable {
    var background: String?
    var padding: Int?
    var shadow: Bool?
    var scale: Int?
    /// Kinds of sensitive text to black out ("email", "secrets", "cards", "phone"). `[]` means none.
    var redact: [String]?

    var summary: String {
        var parts: [String] = []
        if let background { parts.append("background \(background)") }
        if let padding { parts.append("padding \(padding)") }
        if let shadow { parts.append(shadow ? "shadow" : "no shadow") }
        if let scale { parts.append("\(scale)x") }
        if let redact, !redact.isEmpty { parts.append("redact " + redact.joined(separator: "+")) }
        return parts.isEmpty ? "(no settings)" : parts.joined(separator: ", ")
    }
}

/// Built-in presets plus the ones the user (or an AI tool on their behalf) saved in
/// `~/Library/Application Support/CopyVista/presets.json`. A saved preset with a built-in's name replaces it.
enum PresetStore {
    static let builtIn: [String: StylePreset] = [
        "docs-light": StylePreset(background: "#f4f1ea", padding: 64, shadow: true),
        "docs-dark": StylePreset(background: "#1a1b26", padding: 64, shadow: true),
    ]

    static var url: URL { ScreenshotIndex.folder.appendingPathComponent("presets.json") }

    static func custom() -> [String: StylePreset] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: StylePreset].self, from: data)) ?? [:]
    }

    static func all() -> [String: StylePreset] { builtIn.merging(custom()) { _, saved in saved } }

    static func key(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_")
        let cleaned = name.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
        return String(cleaned.filter { allowed.contains($0) }.prefix(32))
    }

    static func find(_ name: String) -> (name: String, preset: StylePreset)? {
        let k = key(name)
        guard !k.isEmpty, let preset = all()[k] else { return nil }
        return (k, preset)
    }

    static var names: [String] { all().keys.sorted() }

    static func save(name: String, preset: StylePreset) throws -> String {
        let k = key(name)
        guard !k.isEmpty else { throw PresetError.badName }
        var saved = custom()
        saved[k] = preset
        try FileManager.default.createDirectory(at: ScreenshotIndex.folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(saved).write(to: url, options: .atomic)
        return k
    }

    /// Removes a saved preset. A built-in comes back if it had been replaced. Returns false if nothing was saved under that name.
    static func delete(name: String) throws -> Bool {
        let k = key(name)
        var saved = custom()
        guard saved.removeValue(forKey: k) != nil else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(saved).write(to: url, options: .atomic)
        return true
    }

    /// Fills the keys the request left out from the named preset. Returns the preset that was applied.
    @discardableResult
    static func apply(_ name: String?, to request: inout [String: Any]) -> (name: String, preset: StylePreset)? {
        guard let name, let found = find(name) else { return nil }
        let p = found.preset
        if request["background"] == nil, let v = p.background { request["background"] = v }
        if request["padding"] == nil, let v = p.padding { request["padding"] = v }
        if request["shadow"] == nil, let v = p.shadow { request["shadow"] = v }
        if request["scale"] == nil, let v = p.scale { request["scale"] = v }
        if request["redact"] == nil, let v = p.redact { request["redact"] = v }
        return found
    }

    enum PresetError: LocalizedError {
        case badName
        var errorDescription: String? { "A preset name needs letters, digits, - or _ (up to 32 characters)." }
    }
}
