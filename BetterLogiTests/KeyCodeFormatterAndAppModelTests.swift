import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import BetterLogi

@Suite("KeyCodeFormatter")
@MainActor
struct KeyCodeFormatterTests {
    @Test("Special key codes map to expected symbols and labels")
    func specialKeysFormatting() {
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_Return)) == "↩")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_Tab)) == "⇥")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_Space)) == "Space")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_Delete)) == "⌫")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_ForwardDelete)) == "⌦")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_Escape)) == "⎋")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_LeftArrow)) == "←")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_RightArrow)) == "→")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_UpArrow)) == "↑")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_DownArrow)) == "↓")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_F5)) == "F5")
        #expect(KeyCodeFormatter.keyLabel(for: UInt16(kVK_ANSI_Keypad0)) == "Num 0")
    }

    @Test("Modifier formatting uses canonical order and nsFlags/cgFlags roundtrip")
    func modifiersAndFlagConversions() {
        let allModifiers: ModifierFlags = [.command, .shift, .option, .control]
        #expect(allModifiers.displaySymbols == "⌃⌥⇧⌘")
        #expect(KeyCodeFormatter.format(keyCode: UInt16(kVK_Return), modifiers: allModifiers) == "⌃⌥⇧⌘↩")

        let nsFlags: NSEvent.ModifierFlags = [.control, .option, .shift, .command, .numericPad]
        let fromNS = ModifierFlags(nsFlags: nsFlags)
        #expect(fromNS == allModifiers)

        let cgFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand, .maskSecondaryFn]
        let fromCG = ModifierFlags(cgFlags: cgFlags)
        #expect(fromCG == allModifiers)
        #expect(fromCG.cgEventFlags == [.maskControl, .maskAlternate, .maskShift, .maskCommand])

        let combo = KeyCombo(keyCode: UInt16(kVK_Escape), modifiers: [.command, .option], displayLabel: "stale")
        #expect(KeyCodeFormatter.format(combo: combo) == "⌥⌘⎋")
        #expect(ButtonAction.keyCombo(combo, mode: .tap).liveShortSummary == "⌥⌘⎋")
        #expect(ButtonAction.keyCombo(combo, mode: .hold).liveSummary.contains("⌥⌘⎋"))
    }
}

@Suite("AppModel")
@MainActor
struct AppModelTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeModel(
        store: ConfigStore,
        permissionGranted: Bool = true,
        frontmostApp: ActiveAppIdentity? = nil
    ) -> AppModel {
        AppModel(
            configStore: store,
            startTapOnInit: false,
            observeSystemEvents: false,
            permissionCheck: { permissionGranted },
            conflictCheck: { nil },
            loginItemRead: { false },
            frontmostAppProvider: { frontmostApp }
        )
    }

    @Test("Case-insensitive upsertProfile deduplicates process and bundle profiles")
    func caseInsensitiveUpsertDeduplication() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiAppModelDedup")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ConfigStore(fileURL: tempRoot.appendingPathComponent("config.json"))
        let model = makeModel(store: store)

        model.addCustomProcessProfile(name: "Xcode")
        #expect(model.config.appProfiles.count == 1)
        let firstID = try #require(model.config.appProfiles.first?.id)

        model.addCustomProcessProfile(name: "  xcode  ")
        #expect(model.config.appProfiles.count == 1)
        #expect(model.sidebarSelection == .appProfile(firstID))

        let safariLower = ActiveAppIdentity(
            bundleIdentifier: "com.apple.safari",
            executableName: "Safari",
            localizedName: "Safari",
            bundlePath: nil
        )
        let safariUpper = ActiveAppIdentity(
            bundleIdentifier: "COM.APPLE.SAFARI",
            executableName: "Safari",
            localizedName: "Safari",
            bundlePath: nil
        )

        model.addAppProfile(from: safariLower)
        #expect(model.config.appProfiles.count == 2)
        let safariID = model.config.appProfiles[1].id

        model.addAppProfile(from: safariUpper)
        #expect(model.config.appProfiles.count == 2)
        #expect(model.sidebarSelection == .appProfile(safariID))
    }

    @Test("executableName takes precedence over localizedName and bundleID takes highest precedence")
    func executableNamePrecedenceAndGlobalFallback() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiAppModelPrec")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let keyR = KeyCombo(keyCode: 15, modifiers: [], displayLabel: "R")
        let keyT = KeyCombo(keyCode: 17, modifiers: [], displayLabel: "T")
        let cmdOem = KeyCombo(keyCode: 41, modifiers: .command, displayLabel: "⌘Ö")

        let localizedProfile = AppProfile(
            displayName: "Localized Match",
            matcher: .processName("Friendly Name"),
            isEnabled: true,
            back: .override(.keyCombo(keyR, mode: .tap)),
            forward: .inheritGlobal
        )
        let execProfile = AppProfile(
            displayName: "Executable Match",
            matcher: .processName("xcode_helper"),
            isEnabled: true,
            back: .override(.keyCombo(keyT, mode: .hold)),
            forward: .inheritGlobal
        )
        let disabledBundle = AppProfile(
            displayName: "Disabled Notes",
            matcher: .bundleIdentifier("com.apple.Notes"),
            isEnabled: false,
            back: .override(.disabled),
            forward: .override(.disabled)
        )

        let config = AppConfig(
            isEnabled: true,
            global: GlobalBindings(back: .keyCombo(cmdOem, mode: .tap), forward: .passthrough),
            appProfiles: [localizedProfile, execProfile, disabledBundle]
        )

        let store = ConfigStore(fileURL: tempRoot.appendingPathComponent("config.json"))
        try store.save(config)

        let runningApp = ActiveAppIdentity(
            bundleIdentifier: nil,
            executableName: "XCODE_HELPER",
            localizedName: "Friendly Name",
            bundlePath: nil
        )
        let model = makeModel(store: store, frontmostApp: runningApp)

        #expect(model.activeMatchedProfile?.id == execProfile.id)
        #expect(model.effectiveAction(for: .back) == .keyCombo(keyT, mode: .hold))
        #expect(model.effectiveAction(for: .forward) == .passthrough)

        // Disabled profiles or unmatched apps fall back cleanly to .global.
        model.activeApp = ActiveAppIdentity(
            bundleIdentifier: "com.apple.Notes",
            executableName: "Notes",
            localizedName: "Notes",
            bundlePath: nil
        )
        #expect(model.activeMatchedProfile == nil)
        #expect(model.effectiveAction(for: .back) == .keyCombo(cmdOem, mode: .tap))

        model.activeApp = nil
        #expect(model.activeMatchedProfile == nil)
        #expect(model.effectiveAction(for: .back) == .keyCombo(cmdOem, mode: .tap))
    }

    @Test("Save-first rolls back in-memory config when disk persistence fails")
    func saveFirstRollbackOnFailure() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiRollback")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("config.json", isDirectory: false)
        let store = ConfigStore(fileURL: configURL)
        let initial = AppConfig(
            isEnabled: true,
            global: GlobalBindings(back: .passthrough, forward: .passthrough)
        )
        try store.save(initial)

        let model = makeModel(store: store)
        #expect(model.config == initial)

        // Replace config.json with a directory so rename() fails with EISDIR.
        try FileManager.default.removeItem(at: configURL)
        try FileManager.default.createDirectory(at: configURL, withIntermediateDirectories: true)

        model.updateGlobalBinding(.disabled, for: .back)
        #expect(model.config == initial)
        #expect(model.lastSaveError != nil)

        // Once the directory is removed, saving succeeds and clears lastSaveError.
        try FileManager.default.removeItem(at: configURL)
        model.updateGlobalBinding(.disabled, for: .back)
        #expect(model.config.global.back == .disabled)
        #expect(model.lastSaveError == nil)
    }

    @Test("Read-only guard blocks edits on corrupted and unsupportedSchema configs; reset works only for corrupted")
    func readOnlyGuardAndResetCorrupted() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiReadOnly")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Corrupted config
        let corruptURL = tempRoot.appendingPathComponent("corrupt/config.json", isDirectory: false)
        try FileManager.default.createDirectory(at: corruptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ bad json".utf8).write(to: corruptURL)

        let corruptStore = ConfigStore(fileURL: corruptURL)
        let corruptModel = makeModel(store: corruptStore)

        #expect(corruptModel.isConfigReadOnly == true)
        guard case let .corruptedUnconfirmed(_, backupURL) = corruptModel.configProtection else {
            Issue.record("Expected .corruptedUnconfirmed")
            return
        }
        #expect(backupURL != nil)

        // Mutations are blocked in read-only mode.
        corruptModel.updateGlobalBinding(.disabled, for: .back)
        corruptModel.setEnabled(false)
        corruptModel.addCustomProcessProfile(name: "Ignored")
        #expect(corruptModel.config == AppConfig())

        // Explicit reset writes defaults and clears read-only protection.
        corruptModel.resetCorruptedConfigToDefaults()
        #expect(corruptModel.configProtection == .writable)
        #expect(corruptModel.isConfigReadOnly == false)
        #expect(corruptStore.loadResult() == .loaded(AppConfig()))

        corruptModel.updateGlobalBinding(.disabled, for: .back)
        #expect(corruptModel.config.global.back == .disabled)

        // 2. Newer schema version
        let schemaURL = tempRoot.appendingPathComponent("schema/config.json", isDirectory: false)
        try FileManager.default.createDirectory(at: schemaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let futurePayload = Data(#"{"schemaVersion": 99}"#.utf8)
        try futurePayload.write(to: schemaURL)

        let schemaStore = ConfigStore(fileURL: schemaURL)
        let schemaModel = makeModel(store: schemaStore)
        #expect(schemaModel.configProtection == .unsupportedSchema(found: 99, supported: AppConfig.currentSchemaVersion))
        #expect(schemaModel.isConfigReadOnly == true)

        schemaModel.updateGlobalBinding(.disabled, for: .back)
        schemaModel.resetCorruptedConfigToDefaults()
        #expect(schemaModel.isConfigReadOnly == true)
        #expect(try Data(contentsOf: schemaURL) == futurePayload)
    }

    @Test("True pause/resume updates config, persists state, and resets tap status")
    func truePauseResumeAndRestart() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiPauseResume")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ConfigStore(fileURL: tempRoot.appendingPathComponent("config.json"))
        let model = makeModel(store: store, permissionGranted: true)

        model.tapStatus = .running
        model.setEnabled(false)
        #expect(model.config.isEnabled == false)
        #expect(model.tapStatus == .stopped)
        #expect(model.isEffectivelyRunning == false)
        guard case let .loaded(savedDisabled) = store.loadResult() else {
            Issue.record("Expected loaded disabled config")
            return
        }
        #expect(savedDisabled.isEnabled == false)

        model.setEnabled(true)
        #expect(model.config.isEnabled == true)
        guard case let .loaded(savedEnabled) = store.loadResult() else {
            Issue.record("Expected loaded enabled config")
            return
        }
        #expect(savedEnabled.isEnabled == true)

        // restartTap clears protection/failure status cleanly.
        model.tapStatus = .rearmBudgetExceeded
        model.restartTap()
        #expect(model.tapStatus == .stopped)

        model.tapStatus = .failed("Test error")
        model.restartTap()
        #expect(model.tapStatus == .stopped)

        let deniedModel = makeModel(store: store, permissionGranted: false)
        #expect(deniedModel.tapStatus == .permissionDenied)
        #expect(deniedModel.isEffectivelyRunning == false)
    }

    @Test("M6: applyTapStatus(.permissionDenied) invalidates cached accessibilityGranted")
    func permissionDeniedStatusInvalidatesCache() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiRevoke")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ConfigStore(fileURL: tempRoot.appendingPathComponent("config.json"))
        let model = makeModel(store: store, permissionGranted: true)
        model.tapStatus = .running
        #expect(model.accessibilityGranted == true)

        model.applyTapStatus(.permissionDenied, generation: 1)
        #expect(model.accessibilityGranted == false)
        #expect(model.tapStatus == .permissionDenied)
        #expect(model.isEffectivelyRunning == false)
    }

    @Test("reloadConfigFromDisk exits unsupportedSchema read-only mode once file is fixed")
    func reloadConfigFromDiskRecoversFromUnsupportedSchema() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiReload")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("config.json", isDirectory: false)
        try Data(#"{"schemaVersion": 99}"#.utf8).write(to: configURL)

        let store = ConfigStore(fileURL: configURL)
        let model = makeModel(store: store)
        #expect(model.isConfigReadOnly == true)

        let valid = AppConfig(isEnabled: false)
        try store.save(valid)
        model.reloadConfigFromDisk()

        #expect(model.isConfigReadOnly == false)
        #expect(model.config == valid)
    }

    @Test("L8: ConflictDetector rejects loose substring matches and returns deterministic priority order")
    func conflictDetectorExactMatching() {
        let apps = [
            RunningAppSnapshot(
                bundleIdentifier: "com.example.mylghubhelper",
                executableName: "MyLGHubHelper",
                localizedName: "MyLGHubHelper"
            ),
            RunningAppSnapshot(
                bundleIdentifier: "com.example.notes",
                executableName: "Notes",
                localizedName: "Logitech Options Helper"
            ),
            RunningAppSnapshot(
                bundleIdentifier: "com.logi.optionsplus.agent",
                executableName: "logioptionsplus_agent",
                localizedName: "Logi Options+"
            ),
            RunningAppSnapshot(
                bundleIdentifier: "com.logitech.ghub",
                executableName: "lghub",
                localizedName: "Logitech G HUB"
            ),
        ]

        #expect(ConflictDetector.detectConflicts(in: apps) == ["Logitech G HUB", "Logi Options+"])
        #expect(ConflictDetector.detectConflicts(in: Array(apps.prefix(2))).isEmpty)
    }
}
