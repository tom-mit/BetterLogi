import Darwin
import Foundation
import Testing
@testable import BetterLogi

@Suite("ConfigStore")
nonisolated struct ConfigStoreTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Missing config file returns .missing")
    func missingFileResult() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiMissing")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("BetterLogi/config.json", isDirectory: false)
        let store = ConfigStore(fileURL: configURL)

        #expect(store.loadResult() == .missing)
    }

    @Test("Roundtrip save/load preserves global bindings, app profiles, and sets 0700/0600 permissions")
    func roundtripAndPermissions() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiTest")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configDir = tempRoot.appendingPathComponent("BetterLogi", isDirectory: true)
        let configURL = configDir.appendingPathComponent("config.json", isDirectory: false)
        let store = ConfigStore(fileURL: configURL)

        let expected = AppConfig(
            isEnabled: true,
            global: GlobalBindings(
                back: .keyCombo(KeyCombo(keyCode: 41, modifiers: .command, displayLabel: "⌘Ö"), mode: .tap),
                forward: .keyCombo(KeyCombo(keyCode: 39, modifiers: .command, displayLabel: "⌘Ä"), mode: .tap)
            ),
            appProfiles: [
                AppProfile(
                    displayName: "Xcode",
                    matcher: .processName("Xcode"),
                    isEnabled: true,
                    appPath: nil,
                    back: .override(.keyCombo(KeyCombo(keyCode: 15, modifiers: [], displayLabel: "R"), mode: .hold)),
                    forward: .override(.keyCombo(KeyCombo(keyCode: 17, modifiers: [], displayLabel: "T"), mode: .hold))
                ),
            ]
        )

        try store.save(expected)
        #expect(store.loadResult() == .loaded(expected))

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: configDir.path)
        let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirMode == 0o700)

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let fileMode = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(fileMode == 0o600)
    }

    @Test("Corrupted JSON creates 0600 backup without overwriting source and falls back cleanly")
    func corruptedFileBackupAndFallback() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiCorrupt")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("config.json", isDirectory: false)
        let rawCorrupted = Data("{ invalid json".utf8)
        try rawCorrupted.write(to: configURL)

        let store = ConfigStore(fileURL: configURL)
        let result = store.loadResult()

        guard case let .corrupted(message, backupURL) = result else {
            Issue.record("Expected .corrupted, got \(result)")
            return
        }
        #expect(!message.isEmpty)
        let resolvedBackup = try #require(backupURL)
        #expect(resolvedBackup.lastPathComponent.hasPrefix("config.corrupted-"))
        #expect(FileManager.default.fileExists(atPath: resolvedBackup.path))
        #expect(try Data(contentsOf: resolvedBackup) == rawCorrupted)
        #expect(try Data(contentsOf: configURL) == rawCorrupted)

        let backupAttrs = try FileManager.default.attributesOfItem(atPath: resolvedBackup.path)
        let backupMode = (backupAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(backupMode == 0o600)
    }

    @Test("Unsupported schemaVersion returns .unsupportedSchema without backup or overwrite")
    func unsupportedSchemaResult() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiSchema")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("config.json", isDirectory: false)
        let futurePayload = Data(#"{"schemaVersion": 99, "isEnabled": true}"#.utf8)
        try futurePayload.write(to: configURL)

        let store = ConfigStore(fileURL: configURL)
        #expect(
            store.loadResult() == .unsupportedSchema(
                found: 99,
                supported: AppConfig.currentSchemaVersion
            )
        )

        let contents = try FileManager.default.contentsOfDirectory(atPath: tempRoot.path)
        #expect(contents == ["config.json"])
        #expect(try Data(contentsOf: configURL) == futurePayload)

        let zeroSchemaPayload = Data(#"{"schemaVersion": 0}"#.utf8)
        try zeroSchemaPayload.write(to: configURL)
        #expect(
            store.loadResult() == .unsupportedSchema(
                found: 0,
                supported: AppConfig.currentSchemaVersion
            )
        )
    }

    @Test("Files exceeding 1 MB limit fail with .corrupted and create bounded 0600 backup")
    func oversizedConfigRejectedWithBackup() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiOversize")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("config.json", isDirectory: false)
        let oversizeLength = ConfigStore.maxConfigBytes + 1024
        let oversizedData = Data(repeating: UInt8(ascii: " "), count: oversizeLength)
        try oversizedData.write(to: configURL)

        let store = ConfigStore(fileURL: configURL)
        let result = store.loadResult()

        guard case let .corrupted(_, backupURL) = result else {
            Issue.record("Expected .corrupted for oversized config, got \(result)")
            return
        }
        let resolvedBackup = try #require(backupURL)
        let backupAttrs = try FileManager.default.attributesOfItem(atPath: resolvedBackup.path)
        let backupMode = (backupAttrs[.posixPermissions] as? NSNumber)?.intValue
        let backupSize = (backupAttrs[.size] as? NSNumber)?.intValue
        #expect(backupMode == 0o600)
        #expect(backupSize == oversizeLength)
    }

    @Test("Symlinked config file is refused via O_NOFOLLOW on load and safely replaced on save")
    func symlinkRefusalAndAtomicReplace() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiSymlink")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let targetURL = tempRoot.appendingPathComponent("secret-target.json", isDirectory: false)
        let sentinel = Data("{\"untouched\":true}".utf8)
        try sentinel.write(to: targetURL)

        let configURL = tempRoot.appendingPathComponent("config.json", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: configURL, withDestinationURL: targetURL)

        let store = ConfigStore(fileURL: configURL)
        let result = store.loadResult()
        guard case let .corrupted(_, backupURL) = result else {
            Issue.record("Expected .corrupted for symlink config, got \(result)")
            return
        }
        #expect(backupURL == nil)

        // Atomic save() replaces the symlink with a regular file without modifying its target.
        let newConfig = AppConfig(isEnabled: false)
        try store.save(newConfig)
        #expect(try Data(contentsOf: targetURL) == sentinel)
        #expect(store.loadResult() == .loaded(newConfig))

        var st = stat()
        #expect(lstat(configURL.path, &st) == 0)
        #expect((st.st_mode & S_IFMT) == S_IFREG)
    }

    @Test("M3: post-rename directory fsync failure does not throw or diverge RAM from disk")
    func postRenameDirectoryFsyncFailureDoesNotThrow() throws {
        let tempRoot = try makeTempDir(prefix: "BetterLogiDirSync")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configURL = tempRoot.appendingPathComponent("BetterLogi/config.json", isDirectory: false)
        let store = ConfigStore(
            fileURL: configURL,
            directorySync: { _ in EIO }
        )

        let expected = AppConfig(isEnabled: false)
        try store.save(expected)
        #expect(store.loadResult() == .loaded(expected))
    }

    @Test("M4: semantically invalid decoded configs are rejected as .corrupted with 0600 backup")
    func semanticValidationRejectsInvalidConfigs() throws {
        let invalidConfigs: [AppConfig] = [
            // Out-of-range keyCode
            AppConfig(global: GlobalBindings(
                back: .keyCombo(KeyCombo(keyCode: 999, modifiers: [], displayLabel: "Bad"), mode: .tap),
                forward: .passthrough
            )),
            // Modifier-only keyCode (left Command = 55)
            AppConfig(global: GlobalBindings(
                back: .keyCombo(KeyCombo(keyCode: 55, modifiers: [], displayLabel: "Cmd"), mode: .tap),
                forward: .passthrough
            )),
            // Unknown modifier bit
            AppConfig(global: GlobalBindings(
                back: .keyCombo(KeyCombo(keyCode: 15, modifiers: ModifierFlags(rawValue: 0x20), displayLabel: "Bad"), mode: .tap),
                forward: .passthrough
            )),
            // Empty matcher
            AppConfig(appProfiles: [
                AppProfile(displayName: "Empty", matcher: .processName("   ")),
            ]),
            // Duplicate profile IDs
            {
                let sharedID = UUID()
                return AppConfig(appProfiles: [
                    AppProfile(id: sharedID, displayName: "One", matcher: .processName("One")),
                    AppProfile(id: sharedID, displayName: "Two", matcher: .processName("Two")),
                ])
            }(),
            // Case-insensitive duplicate matchers
            AppConfig(appProfiles: [
                AppProfile(displayName: "Xcode", matcher: .processName("Xcode")),
                AppProfile(displayName: "xcode", matcher: .processName("xcode")),
            ]),
        ]

        let encoder = JSONEncoder()
        for (index, invalidConfig) in invalidConfigs.enumerated() {
            let tempRoot = try makeTempDir(prefix: "BetterLogiInvalid-\(index)")
            defer { try? FileManager.default.removeItem(at: tempRoot) }

            let configURL = tempRoot.appendingPathComponent("config.json", isDirectory: false)
            try encoder.encode(invalidConfig).write(to: configURL)

            let store = ConfigStore(fileURL: configURL)
            let result = store.loadResult()
            guard case let .corrupted(message, backupURL) = result else {
                Issue.record("Invalid config #\(index) unexpectedly loaded: \(result)")
                continue
            }
            #expect(!message.isEmpty)
            let resolvedBackup = try #require(backupURL)
            let backupAttrs = try FileManager.default.attributesOfItem(atPath: resolvedBackup.path)
            let backupMode = (backupAttrs[.posixPermissions] as? NSNumber)?.intValue
            #expect(backupMode == 0o600)
        }
    }
}
