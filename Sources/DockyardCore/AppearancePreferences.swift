import Foundation

public enum DockyardTheme: String, CaseIterable, Identifiable {
    case cinder = "Cinder", fern = "Fern", tidal = "Tidal", amethyst = "Amethyst", carbon = "Carbon", system = "System"

    public var id: Self { self }
    public static let key = "colourTheme"

    public static func migrate(_ defaults: UserDefaults, domain: String) {
        let previous = defaults.persistentDomain(forName: domain) ?? [:]
        if let saved = previous[key] as? String, DockyardTheme(rawValue: saved) != nil { return }
        defaults.set((previous.isEmpty ? Self.tidal : Self.system).rawValue, forKey: key)
    }
}

public enum AppearanceMode: String, CaseIterable, Identifiable {
    case dark = "Dark", light = "Light", system = "System"

    public var id: Self { self }
    public var title: String { self == .system ? "Match System" : rawValue }
}
