import Foundation

public enum ReleaseVersion {
    public static func stable(_ marketing: String, build: String) -> Bool {
        marketing.range(of: #"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"#, options: .regularExpression) != nil
            && validBuild(build)
    }

    public static func canUpgrade(candidate: String, build: String, installedBuild: String) -> Bool {
        guard stable(candidate, build: build), validBuild(installedBuild),
              let old = Int64(installedBuild), let next = Int64(build) else { return false }
        return next > old
    }

    private static func validBuild(_ value: String) -> Bool {
        value.range(of: #"^[1-9][0-9]{0,14}$"#, options: .regularExpression) != nil
    }
}

public enum UpdateChannel: String, CaseIterable, Identifiable {
    case stable = "Stable", prerelease = "Pre-release"

    public var id: Self { self }
    public var sparkleChannels: Set<String> { self == .prerelease ? ["beta"] : [] }

    public func includes(_ channel: String?) -> Bool {
        channel.map { sparkleChannels.contains($0) } ?? true
    }

    public static func stored(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: "updateChannel").flatMap(Self.init(rawValue:)) ?? .stable
    }

    public func save(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: "updateChannel")
    }
}
