/// Derives the guarded Codex lid extension from the user's Adrafinil connection choice.
/// Codex's live power assertion remains the runtime capability gate; this only controls whether
/// Adrafinil observes it.
public enum CodexLidExtensionConfiguration {
    /// An explicit Agents-tab/setup action is authoritative in both directions.
    public static func afterConnectionChange(isConnected: Bool) -> Bool {
        isConnected
    }

    /// Existing connected users predate automatic configuration. Enable them on launch, but do not
    /// treat a temporarily absent hook (for example during fallback testing) as an explicit opt-out.
    public static func onLaunch(current: Bool, isConnected: Bool) -> Bool {
        current || isConnected
    }
}
