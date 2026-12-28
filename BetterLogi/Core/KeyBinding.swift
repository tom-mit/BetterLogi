import CoreGraphics
import Foundation

/// Supported physical side buttons of any standard HID mouse.
/// macOS delivers these via `CGEventType.otherMouseDown` / `.otherMouseUp`.
nonisolated enum SideButton: Int64, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    /// Rear side button (HID Button 4).
    case back = 3
    /// Front side button (HID Button 5).
    case forward = 4

    var id: Int64 { rawValue }

    var displayName: String {
        switch self {
        case .back: String(localized: "Zurück")
        case .forward: String(localized: "Vorwärts")
        }
    }

    var shortBadge: String {
        switch self {
        case .back: "Button 4"
        case .forward: "Button 5"
        }
    }

    var systemImage: String {
        switch self {
        case .back: "chevron.backward.circle.fill"
        case .forward: "chevron.forward.circle.fill"
        }
    }
}

/// How a mapped keyboard shortcut is emitted.
nonisolated enum TriggerMode: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    /// Single down+up pulse on mouse press (default for shortcuts such as ⌘Ö / ⌘Ä).
    case tap
    /// 1:1 forwarding of down → keyDown and up → keyUp (e.g., sustained actions like push-to-talk).
    case hold

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tap: String(localized: "Tippen")
        case .hold: String(localized: "Gedrückt halten")
        }
    }

    var detailDescription: String {
        switch self {
        case .tap: String(localized: "Sendet beim Drücken einmalig Key Down + Up.")
        case .hold: String(localized: "Hält die Taste exakt so lange gedrückt wie die Maustaste.")
        }
    }
}

/// Serializable modifier bitmask for keyboard shortcuts.
nonisolated struct ModifierFlags: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt

    init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    static let control = ModifierFlags(rawValue: 1 << 0)
    static let option = ModifierFlags(rawValue: 1 << 1)
    static let shift = ModifierFlags(rawValue: 1 << 2)
    static let command = ModifierFlags(rawValue: 1 << 3)
    static let validMask: UInt = 0xF

    /// Extracts relevant shortcut modifiers from CoreGraphics `CGEventFlags`.
    init(cgFlags: CGEventFlags) {
        var result: ModifierFlags = []
        if cgFlags.contains(.maskControl) { result.insert(.control) }
        if cgFlags.contains(.maskAlternate) { result.insert(.option) }
        if cgFlags.contains(.maskShift) { result.insert(.shift) }
        if cgFlags.contains(.maskCommand) { result.insert(.command) }
        self = result
    }

    /// Converts to CoreGraphics `CGEventFlags`.
    var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    /// Canonical macOS display order: ⌃⌥⇧⌘.
    var displaySymbols: String {
        var result = ""
        if contains(.control) { result.append("⌃") }
        if contains(.option) { result.append("⌥") }
        if contains(.shift) { result.append("⇧") }
        if contains(.command) { result.append("⌘") }
        return result
    }
}

/// A recorded keyboard key with optional modifiers.
///
/// Equality and hashing intentionally consider only `(keyCode, modifiers)` so the
/// cosmetic `displayLabel` snapshot stored for readability never pollutes identity.
nonisolated struct KeyCombo: Codable, Hashable, Sendable {
    var keyCode: UInt16
    var modifiers: ModifierFlags
    var displayLabel: String

    static func == (lhs: KeyCombo, rhs: KeyCombo) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.modifiers == rhs.modifiers
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(modifiers)
    }
}

/// Concrete action for a mouse side button.
nonisolated enum ButtonAction: Codable, Hashable, Sendable {
    /// Pass the original mouse event through untouched.
    case passthrough
    /// Swallow the mouse event and emit no key.
    case disabled
    /// Swallow the mouse event and emit a keyboard shortcut.
    case keyCombo(KeyCombo, mode: TriggerMode)
}

/// Rule inside a per-application profile.
nonisolated enum AppRuleAction: Codable, Hashable, Sendable {
    /// Inherit the global setting.
    case inheritGlobal
    /// Override the global setting for this application.
    case override(ButtonAction)

    func resolve(global: ButtonAction) -> ButtonAction {
        switch self {
        case .inheritGlobal: global
        case let .override(action): action
        }
    }
}

/// Matching criterion for identifying the frontmost application.
nonisolated enum AppMatcher: Codable, Hashable, Sendable {
    /// Primary matcher for standard macOS `.app` bundles (e.g., `com.apple.Safari`).
    case bundleIdentifier(String)
    /// Fallback matcher for apps or launchers without a unique bundle ID.
    case processName(String)

    var displayValue: String {
        switch self {
        case let .bundleIdentifier(id): id
        case let .processName(name): name
        }
    }

    var kindLabel: String {
        switch self {
        case .bundleIdentifier: String(localized: "Bundle-ID")
        case .processName: String(localized: "Prozessname")
        }
    }

    func isEquivalent(to other: AppMatcher) -> Bool {
        switch (self, other) {
        case let (.bundleIdentifier(lhs), .bundleIdentifier(rhs)):
            return lhs.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        case let (.processName(lhs), .processName(rhs)):
            return lhs.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        default:
            return false
        }
    }

    func matches(_ app: ActiveAppIdentity) -> Bool {
        switch self {
        case let .bundleIdentifier(target):
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return false }
            return bundleID.caseInsensitiveCompare(target) == .orderedSame
        case let .processName(target):
            let needle = target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { return false }
            if let executable = app.executableName,
               executable.caseInsensitiveCompare(needle) == .orderedSame
            {
                return true
            }
            return app.localizedName.caseInsensitiveCompare(needle) == .orderedSame
        }
    }
}

/// Per-application button mapping profile.
nonisolated struct AppProfile: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var displayName: String
    var matcher: AppMatcher
    var isEnabled: Bool
    var appPath: String?
    var back: AppRuleAction
    var forward: AppRuleAction

    init(
        id: UUID = UUID(),
        displayName: String,
        matcher: AppMatcher,
        isEnabled: Bool = true,
        appPath: String? = nil,
        back: AppRuleAction = .inheritGlobal,
        forward: AppRuleAction = .inheritGlobal
    ) {
        self.id = id
        self.displayName = displayName
        self.matcher = matcher
        self.isEnabled = isEnabled
        self.appPath = appPath
        self.back = back
        self.forward = forward
    }

    func rule(for button: SideButton) -> AppRuleAction {
        switch button {
        case .back: back
        case .forward: forward
        }
    }

    mutating func setRule(_ action: AppRuleAction, for button: SideButton) {
        switch button {
        case .back: back = action
        case .forward: forward = action
        }
    }
}

/// Global fallback bindings used when no app-specific profile matches.
nonisolated struct GlobalBindings: Codable, Hashable, Sendable {
    var back: ButtonAction
    var forward: ButtonAction

    init(back: ButtonAction = .passthrough, forward: ButtonAction = .passthrough) {
        self.back = back
        self.forward = forward
    }

    func action(for button: SideButton) -> ButtonAction {
        switch button {
        case .back: back
        case .forward: forward
        }
    }

    mutating func setAction(_ action: ButtonAction, for button: SideButton) {
        switch button {
        case .back: back = action
        case .forward: forward = action
        }
    }
}

/// Complete locally stored BetterLogi configuration.
nonisolated struct AppConfig: Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1
    static let maxProfiles = 500
    /// Modifier-only virtual key codes on macOS (R-Cmd, L-Cmd, L-Shift, L-Option,
    /// L-Control, R-Shift, R-Option, R-Control, Function/Globe). CapsLock (57) is allowed.
    private static let modifierOnlyKeyCodes: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62, 63]

    var schemaVersion: Int
    var isEnabled: Bool
    var global: GlobalBindings
    var appProfiles: [AppProfile]

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        isEnabled: Bool = true,
        global: GlobalBindings = GlobalBindings(),
        appProfiles: [AppProfile] = []
    ) {
        self.schemaVersion = schemaVersion
        self.isEnabled = isEnabled
        self.global = global
        self.appProfiles = appProfiles
    }

    /// Semantically validates a decoded configuration beyond its JSON shape.
    /// Returns a human-readable error message when invalid, or `nil` when valid.
    func validate() -> String? {
        if appProfiles.count > Self.maxProfiles {
            return String(localized: "Zu viele App-Profile (maximal \(Self.maxProfiles)).")
        }

        if let error = Self.validateAction(global.back) {
            return error
        }
        if let error = Self.validateAction(global.forward) {
            return error
        }

        var seenIDs = Set<UUID>()
        var seenMatchers: [AppMatcher] = []

        for profile in appProfiles {
            if profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(localized: "Ein App-Profil hat einen leeren Anzeigenamen.")
            }
            if profile.matcher.displayValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(localized: "Ein App-Profil hat ein leeres Zuordnungskriterium.")
            }
            if !seenIDs.insert(profile.id).inserted {
                return String(localized: "Doppelte Profil-ID gefunden.")
            }
            if seenMatchers.contains(where: { $0.isEquivalent(to: profile.matcher) }) {
                return String(localized: "Doppeltes App-Profil gefunden.")
            }
            seenMatchers.append(profile.matcher)

            if case let .override(action) = profile.back, let error = Self.validateAction(action) {
                return error
            }
            if case let .override(action) = profile.forward, let error = Self.validateAction(action) {
                return error
            }
        }

        return nil
    }

    private static func validateAction(_ action: ButtonAction) -> String? {
        guard case let .keyCombo(combo, _) = action else {
            return nil
        }
        if combo.keyCode > 127 {
            return String(localized: "Ungültiger Tastencode: \(combo.keyCode).")
        }
        if modifierOnlyKeyCodes.contains(combo.keyCode) {
            return String(localized: "Reine Sondertaste als Haupttaste ist ungültig (\(combo.keyCode)).")
        }
        if (combo.modifiers.rawValue & ~ModifierFlags.validMask) != 0 {
            return String(localized: "Ungültige Modifier-Bits in der Konfiguration.")
        }
        return nil
    }

    /// Resolves the active enabled app profile for a frontmost application.
    /// Precedence: bundle identifier > `executableName` > `localizedName`.
    func resolveProfile(for app: ActiveAppIdentity?) -> AppProfile? {
        guard let app else { return nil }

        if let exactBundleMatch = appProfiles.first(where: { profile in
            guard profile.isEnabled, case .bundleIdentifier = profile.matcher else { return false }
            return profile.matcher.matches(app)
        }) {
            return exactBundleMatch
        }

        if let executableName = app.executableName, !executableName.isEmpty,
           let executableMatch = appProfiles.first(where: { profile in
               guard profile.isEnabled, case let .processName(target) = profile.matcher else { return false }
               let needle = target.trimmingCharacters(in: .whitespacesAndNewlines)
               guard !needle.isEmpty else { return false }
               return executableName.caseInsensitiveCompare(needle) == .orderedSame
           })
        {
            return executableMatch
        }

        return appProfiles.first(where: { profile in
            guard profile.isEnabled, case let .processName(target) = profile.matcher else { return false }
            let needle = target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { return false }
            return app.localizedName.caseInsensitiveCompare(needle) == .orderedSame
        })
    }

    /// Resolves the effective action for a side button in the context of the active app.
    func effectiveAction(for button: SideButton, activeApp: ActiveAppIdentity?) -> ButtonAction {
        let globalAction = global.action(for: button)
        guard let profile = resolveProfile(for: activeApp) else {
            return globalAction
        }
        return profile.rule(for: button).resolve(global: globalAction)
    }
}

/// Identity of a currently active or recently seen frontmost application.
nonisolated struct ActiveAppIdentity: Hashable, Sendable, Identifiable {
    var bundleIdentifier: String?
    var executableName: String?
    var localizedName: String
    var bundlePath: String?

    var id: String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return "bundle:\(bundleIdentifier.lowercased())"
        }
        if let executableName, !executableName.isEmpty {
            return "exec:\(executableName.lowercased())"
        }
        return "name:\(localizedName.lowercased())"
    }
}
