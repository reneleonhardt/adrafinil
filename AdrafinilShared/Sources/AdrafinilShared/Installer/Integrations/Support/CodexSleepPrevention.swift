import Foundation

/// Best-effort UI guidance for Codex's shared Desktop/CLI idle-sleep setting.
/// Runtime safety never depends on this parser; the daemon observes real power assertions.
public enum CodexSleepPrevention {
    public enum Status: Sendable, Equatable {
        case enabled
        case disabled
        case unknown
    }

    public static func status(homeRoot: String) -> Status {
        let url = URL(fileURLWithPath: homeRoot)
            .appendingPathComponent(".codex/config.toml")
        guard let toml = try? String(contentsOf: url, encoding: .utf8) else { return .unknown }
        return status(configTOML: toml)
    }

    public static func status(configTOML: String) -> Status {
        var inFeatures = false
        for rawLine in configTOML.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.split(separator: "#", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if line.hasPrefix("[") {
                inFeatures = line == "[features]"
                continue
            }
            guard inFeatures else { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 2, parts[0] == "prevent_idle_sleep" else { continue }
            if parts[1] == "true" {
                return .enabled
            }
            if parts[1] == "false" {
                return .disabled
            }
            return .unknown
        }
        return .disabled
    }
}
