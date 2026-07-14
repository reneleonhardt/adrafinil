import Testing
@testable import AdrafinilShared

@Suite("Codex lid-extension configuration")
struct CodexLidExtensionConfigurationTests {
    @Test
    func `explicit connection changes control the extension`() {
        #expect(CodexLidExtensionConfiguration.afterConnectionChange(isConnected: true))
        #expect(!CodexLidExtensionConfiguration.afterConnectionChange(isConnected: false))
    }

    @Test
    func `launch migration enables connected Codex without undoing a temporary hook removal`() {
        #expect(CodexLidExtensionConfiguration.onLaunch(current: false, isConnected: true))
        #expect(CodexLidExtensionConfiguration.onLaunch(current: true, isConnected: false))
        #expect(!CodexLidExtensionConfiguration.onLaunch(current: false, isConnected: false))
    }
}
