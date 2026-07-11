import Foundation
import Testing
@testable import AdrafinilShared

@Suite("CodexSleepPrevention")
struct CodexSleepPreventionTests {
    @Test(arguments: [
        ("[features]\nprevent_idle_sleep = true\n", CodexSleepPrevention.Status.enabled),
        ("[features]\nprevent_idle_sleep = false\n", CodexSleepPrevention.Status.disabled),
        ("prevent_idle_sleep = true\n[features]\nother = true\n", CodexSleepPrevention.Status.disabled),
        ("[other]\nprevent_idle_sleep = true\n", CodexSleepPrevention.Status.disabled),
        ("[features]\nprevent_idle_sleep = \"yes\"\n", CodexSleepPrevention.Status.unknown),
    ])
    func `parses only the features setting`(toml: String, expected: CodexSleepPrevention.Status) {
        #expect(CodexSleepPrevention.status(configTOML: toml) == expected)
    }

    @Test
    func `missing config is unknown`() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(CodexSleepPrevention.status(homeRoot: home.path) == .unknown)
    }
}
