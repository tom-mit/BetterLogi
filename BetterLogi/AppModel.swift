import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

enum SidebarSelection: Hashable {
    case global
    case appProfile(UUID)
}

nonisolated enum ConfigProtectionState: Equatable, Sendable {
    case writable
    case corruptedUnconfirmed(message: String, backupURL: URL?)
    case unsupportedSchema(found: Int, supported: Int)
}

@Observable
@MainActor
final class AppModel {
    private static let maxRecentApps = 10

    var config: AppConfig
    var configProtection: ConfigProtectionState = .writable
    var activeApp: ActiveAppIdentity?
    var recentApps: [ActiveAppIdentity] = []
    var accessibilityGranted: Bool
    var tapStatus: TapHealthStatus = .stopped
    var conflictingSoftware: String?
    var livePressedButtons: Set<SideButton> = []
    var launchAtLogin: Bool
    var loginItemError: String?
    var lastSaveError: String?

    /// Current selection in the sidebar (`.global` or a specific app profile).
    var sidebarSelection: SidebarSelection? = .global
    /// Optionally highlighted side button in the detail view.
    var highlightedButton: SideButton?
    /// Unique identifier of the currently recording `ShortcutRecorderView` so only one records at a time.
    var activeRecorderID: UUID?
    /// Incremented on every macOS keyboard layout change to trigger live UI label updates.
    var layoutRevision: UInt = 0

    var isConfigReadOnly: Bool {
        configProtection != .writable
    }

    private let configStore: ConfigStore
    private let startTapOnInit: Bool
    private let observeSystemEvents: Bool
    private let permissionCheck: @MainActor () -> Bool
    private let conflictCheck: @MainActor () -> String?
    private let loginItemRead: @MainActor () -> Bool
    private let frontmostAppProvider: @MainActor () -> ActiveAppIdentity?

    private var tapEngine: MouseTapEngine?
    private var lastTapStatusGeneration: UInt64 = 0
    private var workspaceObservers: [NSObjectProtocol] = []
    private var notificationObservers: [NSObjectProtocol] = []
    private var healthTimer: Timer?
    private var healthTimerInterval: TimeInterval?
    private var liveClearTasks: [SideButton: Task<Void, Never>] = [:]
    private let ownBundleID = Bundle.main.bundleIdentifier

    init(
        configStore: ConfigStore = ConfigStore(),
        startTapOnInit: Bool = true,
        observeSystemEvents: Bool = true,
        permissionCheck: @escaping @MainActor () -> Bool = { PermissionManager.isAccessibilityGranted() },
        conflictCheck: @escaping @MainActor () -> String? = { ConflictDetector.detectRunningConflict() },
        loginItemRead: @escaping @MainActor () -> Bool = { LoginItemManager.isEnabled },
        frontmostAppProvider: @escaping @MainActor () -> ActiveAppIdentity? = {
            NSWorkspace.shared.frontmostApplication.map(ActiveAppIdentity.init(runningApplication:))
        }
    ) {
        self.configStore = configStore
        self.startTapOnInit = startTapOnInit
        self.observeSystemEvents = observeSystemEvents
        self.permissionCheck = permissionCheck
        self.conflictCheck = conflictCheck
        self.loginItemRead = loginItemRead
        self.frontmostAppProvider = frontmostAppProvider

        switch configStore.loadResult() {
        case let .loaded(loadedConfig):
            self.config = loadedConfig
            self.configProtection = .writable
        case .missing:
            self.config = AppConfig()
            self.configProtection = .writable
        case let .corrupted(message, backupURL):
            self.config = AppConfig()
            self.configProtection = .corruptedUnconfirmed(message: message, backupURL: backupURL)
        case let .unsupportedSchema(found, supported):
            self.config = AppConfig()
            self.configProtection = .unsupportedSchema(found: found, supported: supported)
        }

        self.accessibilityGranted = permissionCheck()
        self.conflictingSoftware = conflictCheck()
        self.launchAtLogin = loginItemRead()

        if let frontmost = frontmostAppProvider() {
            self.activeApp = frontmost
            recordRecentAppIfExternal(frontmost)
        }

        if startTapOnInit {
            setupEngine()
        }
        if observeSystemEvents {
            setupObservers()
        }
        refreshSystemStateAndEnsureEngine()
    }

    // MARK: - Derived UI Properties

    var selectedProfile: AppProfile? {
        guard case let .appProfile(id) = sidebarSelection else { return nil }
        return config.appProfiles.first(where: { $0.id == id })
    }

    var activeMatchedProfile: AppProfile? {
        config.resolveProfile(for: activeApp)
    }

    var activeProfileDisplayName: String {
        activeMatchedProfile?.displayName ?? String(localized: "Global (Standard)")
    }

    func effectiveAction(for button: SideButton) -> ButtonAction {
        config.effectiveAction(for: button, activeApp: activeApp)
    }

    var statusSummaryText: String {
        if !accessibilityGranted {
            return String(localized: "Bedienungshilfen erforderlich")
        }
        if !config.isEnabled {
            return String(localized: "Pausiert")
        }
        return tapStatus.displayText
    }

    var isEffectivelyRunning: Bool {
        accessibilityGranted && config.isEnabled && tapStatus == .running
    }

    // MARK: - Engine & System Observers

    private func setupEngine() {
        tapEngine = MouseTapEngine(
            initialConfig: config,
            initialActiveApp: activeApp,
            onLiveButtonEvent: { [weak self] button, isDown in
                Task { @MainActor [weak self] in
                    self?.handleLiveButtonEvent(button: button, isDown: isDown)
                }
            },
            onStatusChange: { [weak self] status, generation in
                Task { @MainActor [weak self] in
                    self?.applyTapStatus(status, generation: generation)
                }
            }
        )
    }

    /// Applies a generation-tagged status update from `MouseTapEngine`.
    /// Also immediately invalidates the cached `accessibilityGranted` flag on `.permissionDenied`.
    func applyTapStatus(_ status: TapHealthStatus, generation: UInt64) {
        guard generation >= lastTapStatusGeneration else { return }
        lastTapStatusGeneration = generation

        if status == .permissionDenied {
            accessibilityGranted = false
            tapStatus = .permissionDenied
            clearLivePressedButtons()
            updateHealthTimer()
            return
        }

        if status == .stopped && !accessibilityGranted {
            tapStatus = .permissionDenied
        } else {
            tapStatus = status
        }
    }

    private func setupObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    return
                }
                MainActor.assumeIsolated {
                    let identity = ActiveAppIdentity(runningApplication: app)
                    self?.handleActivatedApp(identity)
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.conflictingSoftware = self.conflictCheck()
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.conflictingSoftware = self.conflictCheck()
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.clearLivePressedButtons()
                    self.tapEngine?.stop(waitForExit: true)
                    if self.accessibilityGranted && self.config.isEnabled {
                        self.tapStatus = .stopped
                    }
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshSystemStateAndEnsureEngine()
                }
            }
        )

        let defaultCenter = NotificationCenter.default

        notificationObservers.append(
            defaultCenter.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.shutdown()
                }
            }
        )

        notificationObservers.append(
            defaultCenter.addObserver(
                forName: NSTextInputContext.keyboardSelectionDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.layoutRevision &+= 1
                }
            }
        )
    }

    func shutdown() {
        healthTimer?.invalidate()
        healthTimer = nil
        healthTimerInterval = nil

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        let defaultCenter = NotificationCenter.default
        for observer in notificationObservers {
            defaultCenter.removeObserver(observer)
        }
        notificationObservers.removeAll()

        clearLivePressedButtons()
        tapEngine?.stop(waitForExit: true)
    }

    func refreshSystemStateAndEnsureEngine() {
        let isGranted = permissionCheck()
        accessibilityGranted = isGranted
        conflictingSoftware = conflictCheck()
        launchAtLogin = loginItemRead()

        if !isGranted {
            clearLivePressedButtons()
            tapEngine?.stop(waitForExit: tapStatus == .running)
            tapStatus = .permissionDenied
        } else if !config.isEnabled {
            clearLivePressedButtons()
            if tapStatus == .running {
                tapEngine?.stop(waitForExit: true)
                tapStatus = .stopped
            }
        } else {
            switch tapStatus {
            case .stopped, .permissionDenied:
                tapEngine?.start()
            case .running, .rearmBudgetExceeded, .failed:
                break
            }
        }

        updateHealthTimer()
    }

    private func pollPermissionOnly() {
        let isGranted = permissionCheck()
        if isGranted != accessibilityGranted || !isGranted {
            refreshSystemStateAndEnsureEngine()
        }
    }

    private func updateHealthTimer() {
        guard observeSystemEvents else { return }
        // Poll every 2 s while permission is missing, and a lightweight AX-only check
        // every 3 s while granted to catch live TCC revocations (macOS sends no notification).
        let desiredInterval: TimeInterval = accessibilityGranted ? 3.0 : 2.0
        guard healthTimer == nil || healthTimerInterval != desiredInterval else {
            return
        }
        healthTimer?.invalidate()
        healthTimerInterval = desiredInterval
        healthTimer = Timer.scheduledTimer(withTimeInterval: desiredInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPermissionOnly()
            }
        }
    }

    func requestAccessibilityPermission() {
        PermissionManager.requestAccessibilityPrompt()
        PermissionManager.openAccessibilitySettings()
    }

    func openAccessibilitySettings() {
        PermissionManager.openAccessibilitySettings()
    }

    func restartTap() {
        tapEngine?.stop(waitForExit: true)
        tapStatus = .stopped
        refreshSystemStateAndEnsureEngine()
    }

    private func handleActivatedApp(_ app: ActiveAppIdentity) {
        activeApp = app
        tapEngine?.updateActiveApp(app)
        recordRecentAppIfExternal(app)
    }

    private func recordRecentAppIfExternal(_ app: ActiveAppIdentity) {
        if let ownBundleID, let bundleID = app.bundleIdentifier,
           bundleID.caseInsensitiveCompare(ownBundleID) == .orderedSame
        {
            return
        }
        recentApps.removeAll { $0.id == app.id }
        recentApps.insert(app, at: 0)
        if recentApps.count > Self.maxRecentApps {
            recentApps.removeLast(recentApps.count - Self.maxRecentApps)
        }
    }

    private func clearLivePressedButtons() {
        for task in liveClearTasks.values {
            task.cancel()
        }
        liveClearTasks.removeAll()
        livePressedButtons.removeAll()
    }

    private func handleLiveButtonEvent(button: SideButton, isDown: Bool) {
        liveClearTasks[button]?.cancel()
        liveClearTasks[button] = nil

        if isDown {
            livePressedButtons.insert(button)
        } else {
            // Brief 160 ms afterglow so fast clicks remain visible in the live tester.
            liveClearTasks[button] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                self?.livePressedButtons.remove(button)
            }
        }
    }

    // MARK: - Configuration Actions

    func setEnabled(_ enabled: Bool) {
        guard mutateAndCommitConfig({ $0.isEnabled = enabled }) else { return }
        if enabled {
            refreshSystemStateAndEnsureEngine()
        } else {
            clearLivePressedButtons()
            tapEngine?.stop(waitForExit: true)
            if accessibilityGranted {
                tapStatus = .stopped
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            try LoginItemManager.setEnabled(enabled)
            launchAtLogin = loginItemRead()
        } catch {
            loginItemError = error.localizedDescription
            launchAtLogin = loginItemRead()
        }
    }

    func updateGlobalBinding(_ action: ButtonAction, for button: SideButton) {
        mutateAndCommitConfig { $0.global.setAction(action, for: button) }
    }

    func updateAppRule(_ action: AppRuleAction, for button: SideButton, profileID: UUID) {
        mutateAndCommitConfig { candidate in
            guard let index = candidate.appProfiles.firstIndex(where: { $0.id == profileID }) else { return }
            candidate.appProfiles[index].setRule(action, for: button)
        }
    }

    func setAppProfileEnabled(_ enabled: Bool, profileID: UUID) {
        mutateAndCommitConfig { candidate in
            guard let index = candidate.appProfiles.firstIndex(where: { $0.id == profileID }) else { return }
            candidate.appProfiles[index].isEnabled = enabled
        }
    }

    func removeAppProfile(id: UUID) {
        guard mutateAndCommitConfig({ $0.appProfiles.removeAll { $0.id == id } }) else { return }
        if sidebarSelection == .appProfile(id) {
            sidebarSelection = .global
        }
    }

    func resetCorruptedConfigToDefaults() {
        guard case .corruptedUnconfirmed = configProtection else { return }
        let defaultConfig = AppConfig()
        do {
            try configStore.save(defaultConfig)
            lastSaveError = nil
            config = defaultConfig
            configProtection = .writable
            sidebarSelection = .global
            tapEngine?.updateConfig(defaultConfig)
            refreshSystemStateAndEnsureEngine()
        } catch {
            lastSaveError = error.localizedDescription
        }
    }

    /// Re-reads `config.json` from disk, e.g., after the user downgrades or edits a file
    /// that triggered `.unsupportedSchema` read-only protection.
    func reloadConfigFromDisk() {
        switch configStore.loadResult() {
        case let .loaded(loadedConfig):
            config = loadedConfig
            configProtection = .writable
            lastSaveError = nil
            if case let .appProfile(id) = sidebarSelection,
               !loadedConfig.appProfiles.contains(where: { $0.id == id })
            {
                sidebarSelection = .global
            }
            tapEngine?.updateConfig(loadedConfig)
            refreshSystemStateAndEnsureEngine()
        case .missing:
            config = AppConfig()
            configProtection = .writable
            lastSaveError = nil
            sidebarSelection = .global
            tapEngine?.updateConfig(config)
            refreshSystemStateAndEnsureEngine()
        case let .corrupted(message, backupURL):
            config = AppConfig()
            configProtection = .corruptedUnconfirmed(message: message, backupURL: backupURL)
            tapEngine?.updateConfig(config)
        case let .unsupportedSchema(found, supported):
            config = AppConfig()
            configProtection = .unsupportedSchema(found: found, supported: supported)
            tapEngine?.updateConfig(config)
        }
    }

    func pickAndAddAppProfile() {
        guard !isConfigReadOnly else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "App für eigenes Profil auswählen")
        panel.prompt = String(localized: "Hinzufügen")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url {
            addAppProfile(from: url)
        }
    }

    func addAppProfile(from url: URL) {
        let bundle = Bundle(url: url)
        let bundleID = bundle?.bundleIdentifier
        let executableName = bundle?.executableURL?.deletingPathExtension().lastPathComponent
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let matcher: AppMatcher = {
            if let bundleID, !bundleID.isEmpty {
                return .bundleIdentifier(bundleID)
            }
            if let executableName, !executableName.isEmpty {
                return .processName(executableName)
            }
            return .processName(url.deletingPathExtension().lastPathComponent)
        }()

        upsertProfile(displayName: displayName, matcher: matcher, appPath: url.path)
    }

    func addAppProfile(from app: ActiveAppIdentity) {
        let matcher: AppMatcher
        if let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
            matcher = .bundleIdentifier(bundleID)
        } else if let exec = app.executableName, !exec.isEmpty {
            matcher = .processName(exec)
        } else {
            matcher = .processName(app.localizedName)
        }

        upsertProfile(displayName: app.localizedName, matcher: matcher, appPath: app.bundlePath)
    }

    func addCustomProcessProfile(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        upsertProfile(displayName: trimmed, matcher: .processName(trimmed), appPath: nil)
    }

    private func upsertProfile(displayName: String, matcher: AppMatcher, appPath: String?) {
        if let existing = config.appProfiles.first(where: { $0.matcher.isEquivalent(to: matcher) }) {
            sidebarSelection = .appProfile(existing.id)
            return
        }
        guard !isConfigReadOnly else { return }
        let profile = AppProfile(
            displayName: displayName,
            matcher: matcher,
            isEnabled: true,
            appPath: appPath,
            back: .inheritGlobal,
            forward: .inheritGlobal
        )
        guard mutateAndCommitConfig({ $0.appProfiles.append(profile) }) else { return }
        sidebarSelection = .appProfile(profile.id)
    }

    @discardableResult
    private func mutateAndCommitConfig(_ mutate: (inout AppConfig) -> Void) -> Bool {
        guard !isConfigReadOnly else { return false }
        var candidate = config
        mutate(&candidate)
        if candidate == config {
            return true
        }
        do {
            try configStore.save(candidate)
            lastSaveError = nil
            config = candidate
            tapEngine?.updateConfig(candidate)
            return true
        } catch {
            lastSaveError = error.localizedDescription
            return false
        }
    }
}
