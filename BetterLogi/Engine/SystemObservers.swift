import AppKit
import ApplicationServices
import Foundation
import ServiceManagement

/// Checks and opens macOS Accessibility permission (`AXIsProcessTrusted`).
/// Input Monitoring is intentionally **not** requested.
@MainActor
enum PermissionManager {
    static func isAccessibilityGranted() -> Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

/// Snapshot of a running application used by `ConflictDetector` (testable without `NSWorkspace`).
nonisolated struct RunningAppSnapshot: Equatable, Sendable {
    let bundleIdentifier: String?
    let executableName: String?
    let localizedName: String?
}

/// Detects known Logitech software that could intercept side buttons concurrently.
/// Uses `NSWorkspace.shared.runningApplications` exclusively (no shell calls).
@MainActor
enum ConflictDetector {
    private nonisolated static let ghubBundlePrefixes = ["com.logitech.ghub"]
    private nonisolated static let optionsPlusBundlePrefixes = ["com.logi.optionsplus"]
    private nonisolated static let legacyLogiBundlePrefixes = [
        "com.logitech.manager",
        "com.logitech.logirightsight",
    ]

    private nonisolated static let ghubExecutableNames: Set<String> = ["lghub", "lghub_agent"]
    private nonisolated static let optionsPlusExecutableNames: Set<String> = [
        "logioptionsplus",
        "logioptionsplus_agent",
    ]
    private nonisolated static let legacyExecutableNames: Set<String> = ["logimgrdaemon"]

    private nonisolated static let ghubLocalizedNames: Set<String> = ["logitech g hub"]
    private nonisolated static let optionsPlusLocalizedNames: Set<String> = ["logi options+", "logitech options+"]
    private nonisolated static let legacyLocalizedNames: Set<String> = ["logitech options"]

    /// Deterministically returns all matching conflict display names, ordered by priority.
    nonisolated static func detectConflicts(in apps: [RunningAppSnapshot]) -> [String] {
        var found = Set<String>()

        for app in apps {
            let bundleID = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let execName = app.executableName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let localized = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

            if ghubBundlePrefixes.contains(where: { bundleID.hasPrefix($0) })
                || ghubExecutableNames.contains(execName)
                || ghubLocalizedNames.contains(localized)
            {
                found.insert("Logitech G HUB")
            } else if optionsPlusBundlePrefixes.contains(where: { bundleID.hasPrefix($0) })
                || optionsPlusExecutableNames.contains(execName)
                || optionsPlusLocalizedNames.contains(localized)
            {
                found.insert("Logi Options+")
            } else if legacyLogiBundlePrefixes.contains(where: { bundleID.hasPrefix($0) })
                || legacyExecutableNames.contains(execName)
                || legacyLocalizedNames.contains(localized)
            {
                found.insert("Logitech Options")
            }
        }

        let priorityOrder = ["Logitech G HUB", "Logi Options+", "Logitech Options"]
        return priorityOrder.filter { found.contains($0) }
    }

    static func detectRunningConflict() -> String? {
        let snapshots = NSWorkspace.shared.runningApplications.map { app in
            RunningAppSnapshot(
                bundleIdentifier: app.bundleIdentifier,
                executableName: app.executableURL?.deletingPathExtension().lastPathComponent,
                localizedName: app.localizedName
            )
        }
        let conflicts = detectConflicts(in: snapshots)
        return conflicts.isEmpty ? nil : conflicts.joined(separator: ", ")
    }
}

/// Wrapper for "Launch at Login" via the official `SMAppService.mainApp` API.
@MainActor
enum LoginItemManager {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        }
    }
}

extension ActiveAppIdentity {
    @MainActor
    init(runningApplication app: NSRunningApplication) {
        self.bundleIdentifier = app.bundleIdentifier
        self.executableName = app.executableURL?.deletingPathExtension().lastPathComponent
        self.localizedName = app.localizedName ?? self.executableName ?? String(localized: "Unbekannte App")
        self.bundlePath = app.bundleURL?.path
    }
}
