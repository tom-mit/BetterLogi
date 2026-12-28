import AppKit
import Foundation
import SwiftUI

@main
struct BetterLogiApp: App {
    static let settingsWindowID = "settings"

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    }

    @State private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    init() {
        if Self.isRunningUnitTests {
            let isolatedURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("BetterLogi-TestHost-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("config.json", isDirectory: false)
            _model = State(initialValue: AppModel(
                configStore: ConfigStore(fileURL: isolatedURL),
                startTapOnInit: false,
                observeSystemEvents: false,
                permissionCheck: { true },
                conflictCheck: { nil },
                loginItemRead: { false },
                frontmostAppProvider: { nil }
            ))
        } else {
            _model = State(initialValue: AppModel())
        }
    }

    var body: some Scene {
        MenuBarExtra(
            "BetterLogi",
            systemImage: model.isEffectivelyRunning ? "computermouse.fill" : "computermouse"
        ) {
            MenuBarView(model: model)
                .task {
                    guard !Self.isRunningUnitTests else { return }
                    // Open Settings automatically on first launch when Accessibility is missing.
                    if !model.accessibilityGranted {
                        SettingsWindowCoordinator.openSettingsWindow(using: openWindow)
                    }
                }
        }
        .menuBarExtraStyle(.window)

        Window("BetterLogi Einstellungen", id: Self.settingsWindowID) {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
    }
}

/// Coordinates temporary `.regular` activation policy and reliable key-window focus
/// for the Settings window of an `LSUIElement` menu bar app on macOS 15+.
@MainActor
enum SettingsWindowCoordinator {
    private static weak var settingsWindow: NSWindow?
    private static var closeObserver: NSObjectProtocol?
    private static var activationTask: Task<Void, Never>?

    static func openSettingsWindow(using openWindow: OpenWindowAction) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate()
        openWindow(id: BetterLogiApp.settingsWindowID)
        scheduleBringSettingsWindowToFront()
    }

    static func registerSettingsWindow(_ window: NSWindow) {
        if settingsWindow !== window {
            if let closeObserver {
                NotificationCenter.default.removeObserver(closeObserver)
            }
            settingsWindow = window
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    activationTask?.cancel()
                    activationTask = nil
                    DispatchQueue.main.async {
                        if settingsWindow?.isVisible != true, NSApp.activationPolicy() != .accessory {
                            NSApp.setActivationPolicy(.accessory)
                        }
                    }
                }
            }
        }
        scheduleBringSettingsWindowToFront(targetWindow: window)
    }

    static func scheduleBringSettingsWindowToFront(targetWindow: NSWindow? = nil) {
        activationTask?.cancel()
        activationTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }

            let window = targetWindow ?? settingsWindow ?? findSettingsWindow()
            focusSettingsWindow(window)

            // Cold-start / MenuBarExtra popover-dismissal safeguard: retry once if the app or window
            // still hasn't acquired active/key status after the popover finishes closing.
            if !NSApp.isActive || window?.isKeyWindow != true {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }

                let retryWindow = targetWindow ?? settingsWindow ?? findSettingsWindow()
                if retryWindow?.isVisible == true && (!NSApp.isActive || retryWindow?.isKeyWindow != true) {
                    focusSettingsWindow(retryWindow)
                }
            }
        }
    }

    private static func focusSettingsWindow(_ window: NSWindow?) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate()
        if let window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
    }

    private static func findSettingsWindow() -> NSWindow? {
        let localizedTitle = String(localized: "BetterLogi Einstellungen")
        return NSApp.windows.first { window in
            window.canBecomeKey && (
                window.identifier?.rawValue.contains(BetterLogiApp.settingsWindowID) == true
                || window.title == localizedTitle
            )
        }
    }
}
