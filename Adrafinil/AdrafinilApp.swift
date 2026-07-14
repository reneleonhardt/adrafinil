import AdrafinilShared
import SwiftUI

@main
struct AdrafinilApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var status: AppStatusModel
    @State private var settingsStore: AppSettingsStore

    init() {
        let hooks = LiveAgentHooksProvider()
        let store = AppSettingsStore.shared
        store.settings = CodexLidExtensionSettingsSync.settingsForLaunch(
            isConnected: hooks.installState(for: .codex) == .installed,
        )
        _settingsStore = State(initialValue: store)
        #if DEBUG
            // Back the menu-bar model with mock data so the debug control panel can drive scenarios
            // live. `DebugControl` keeps a reference so it can force an immediate refresh on switch.
            // No launch maintenance in DEBUG: it would migrate real ~/.codex hooks and hit the network
            // while exercising mock scenarios.
            let model = AppStatusModel(provider: MockStatusProvider(), enableLaunchMaintenance: false)
            DebugControl.shared.statusModel = model
            _status = State(initialValue: model)
        #else
            _status = State(initialValue: AppStatusModel())
        #endif
    }

    var body: some Scene {
        @Bindable var settingsStore = settingsStore
        // The insertion binding persists on every set: removing the icon by ⌘-dragging it out
        // flips the binding directly (never passing through SettingsView's onChange, which only
        // exists while that window is open), and an unsaved removal would silently revert on
        // relaunch.
        MenuBarExtra(isInserted: Binding(
            get: { settingsStore.settings.showInMenuBar },
            set: { newValue in
                settingsStore.settings.showInMenuBar = newValue
                try? settingsStore.settings.save()
            },
        )) {
            MenuPopover(status: status)
        } label: {
            MenuBarIcon(status: status)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(appSettings: $settingsStore.settings)
                .frame(width: 520, height: 560)
        }
        // The first-run setup window (InstallerView) is presented from AppDelegate via AppKit,
        // since a menu-bar (LSUIElement) app does not auto-present SwiftUI windows at launch.
    }
}
