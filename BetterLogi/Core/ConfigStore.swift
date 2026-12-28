import Darwin
import Foundation
import os

/// Result of loading the local configuration file.
nonisolated enum ConfigLoadResult: Equatable, Sendable {
    case loaded(AppConfig)
    case missing
    case corrupted(message: String, backupURL: URL?)
    case unsupportedSchema(found: Int, supported: Int)
}

/// Atomic local JSON persistence with strict POSIX permissions (`0o700` / `0o600`).
nonisolated struct ConfigStore: Sendable {
    private static let logger = Logger(subsystem: "local.BetterLogi", category: "ConfigStore")

    static let maxConfigBytes = 1_048_576
    static let maxBackupCopyBytes = 16_777_216

    private struct SchemaHeader: Decodable {
        let schemaVersion: Int
    }

    let fileURL: URL
    /// Optional injectable directory-fsync closure for unit testing post-rename durability warnings.
    /// Returns `nil` on success, or a POSIX `errno` on failure.
    private let directorySync: @Sendable (URL) -> Int32?

    init(
        fileURL: URL = Self.defaultFileURL,
        directorySync: @escaping @Sendable (URL) -> Int32? = ConfigStore.defaultDirectorySync
    ) {
        self.fileURL = fileURL
        self.directorySync = directorySync
    }

    static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("BetterLogi", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    /// Loads the configuration with strict symlink, size, schema, and semantic checks.
    func loadResult() -> ConfigLoadResult {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let code = errno
            if code == ENOENT {
                return .missing
            }
            return .corrupted(message: String(cString: strerror(code)), backupURL: nil)
        }

        var st = stat()
        if fstat(fd, &st) != 0 {
            let code = errno
            _ = close(fd)
            return .corrupted(message: String(cString: strerror(code)), backupURL: nil)
        }

        guard (st.st_mode & S_IFMT) == S_IFREG else {
            _ = close(fd)
            return .corrupted(
                message: String(localized: "Konfigurationsdatei ist keine reguläre Datei."),
                backupURL: nil
            )
        }

        if st.st_size > Int64(Self.maxConfigBytes) {
            _ = close(fd)
            let backupURL = createCorruptedBackupByStreaming(from: fileURL)
            return .corrupted(
                message: String(localized: "Konfigurationsdatei überschreitet das 1-MB-Limit."),
                backupURL: backupURL
            )
        }

        var data = Data()
        data.reserveCapacity(min(Int(max(0, st.st_size)), Self.maxConfigBytes))
        var buffer = [UInt8](repeating: 0, count: 8192)
        var readFailed: Int32?

        while data.count <= Self.maxConfigBytes {
            let maxToRead = min(buffer.count, (Self.maxConfigBytes + 1) - data.count)
            let bytesRead = read(fd, &buffer, maxToRead)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                readFailed = errno
                break
            }
            if bytesRead == 0 {
                break
            }
            data.append(contentsOf: buffer[0..<bytesRead])
        }
        _ = close(fd)

        if let readFailed {
            let backupURL = createCorruptedBackupByStreaming(from: fileURL)
            return .corrupted(message: String(cString: strerror(readFailed)), backupURL: backupURL)
        }

        if data.count > Self.maxConfigBytes {
            let backupURL = createCorruptedBackupByStreaming(from: fileURL)
            return .corrupted(
                message: String(localized: "Konfigurationsdatei überschreitet das 1-MB-Limit."),
                backupURL: backupURL
            )
        }

        let decoder = JSONDecoder()
        if let header = try? decoder.decode(SchemaHeader.self, from: data),
           !(1...AppConfig.currentSchemaVersion).contains(header.schemaVersion)
        {
            return .unsupportedSchema(
                found: header.schemaVersion,
                supported: AppConfig.currentSchemaVersion
            )
        }

        do {
            let config = try decoder.decode(AppConfig.self, from: data)
            guard (1...AppConfig.currentSchemaVersion).contains(config.schemaVersion) else {
                return .unsupportedSchema(
                    found: config.schemaVersion,
                    supported: AppConfig.currentSchemaVersion
                )
            }
            if let validationError = config.validate() {
                let backupURL = createCorruptedBackupByStreaming(from: fileURL)
                return .corrupted(message: validationError, backupURL: backupURL)
            }
            return .loaded(config)
        } catch {
            let backupURL = createCorruptedBackupByStreaming(from: fileURL)
            return .corrupted(message: error.localizedDescription, backupURL: backupURL)
        }
    }

    /// Saves atomically via a temporary file in the same directory.
    /// Permissions are set to `0o600` before `rename`, ensuring the file is never world-readable.
    /// `rename` is the commit point: a subsequent directory-`fsync` failure logs a durability
    /// warning without throwing, so callers never roll back an already committed save.
    func save(_ config: AppConfig) throws {
        let fm = FileManager.default
        let directoryURL = fileURL.deletingLastPathComponent()

        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        guard chmod(directoryURL.path, 0o700) == 0 else {
            throw Self.posixError(
                code: errno,
                message: String(localized: "Verzeichnisrechte (0700) konnten nicht gesetzt werden.")
            )
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)

        let tempURL = directoryURL.appendingPathComponent(
            ".config-\(UUID().uuidString).tmp",
            isDirectory: false
        )

        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw Self.posixError(
                code: errno,
                message: String(localized: "Temporäre Konfigurationsdatei konnte nicht angelegt werden.")
            )
        }

        var fdOpen = true
        var writeSucceeded = false
        defer {
            if fdOpen {
                _ = close(fd)
            }
            if !writeSucceeded {
                _ = unlink(tempURL.path)
            }
        }

        guard fchmod(fd, S_IRUSR | S_IWUSR) == 0 else {
            throw Self.posixError(
                code: errno,
                message: String(localized: "Dateirechte (0600) konnten nicht gesetzt werden.")
            )
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let remaining = rawBuffer.count - totalWritten
                let written = write(fd, baseAddress.advanced(by: totalWritten), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Self.posixError(
                        code: errno,
                        message: String(localized: "Schreiben der Konfigurationsdatei fehlgeschlagen.")
                    )
                }
                totalWritten += written
            }
        }

        guard fsync(fd) == 0 else {
            throw Self.posixError(
                code: errno,
                message: String(localized: "Synchronisieren der Konfigurationsdatei fehlgeschlagen.")
            )
        }

        fdOpen = false
        guard close(fd) == 0 else {
            throw Self.posixError(
                code: errno,
                message: String(localized: "Schließen der Konfigurationsdatei fehlgeschlagen.")
            )
        }

        guard rename(tempURL.path, fileURL.path) == 0 else {
            throw Self.posixError(
                code: errno,
                message: String(localized: "Atomares Ersetzen der Konfigurationsdatei fehlgeschlagen.")
            )
        }
        writeSucceeded = true

        // Best-effort directory fsync after commit point: log durability warning instead of
        // throwing and causing RAM/disk divergence.
        if let syncErrno = directorySync(directoryURL) {
            Self.logger.warning("Post-rename directory fsync failed (errno: \(syncErrno, privacy: .public)); config change is committed on disk")
        }
    }

    static func defaultDirectorySync(url: URL) -> Int32? {
        let dirFD = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            return errno
        }
        defer { _ = close(dirFD) }
        guard fsync(dirFD) == 0 else {
            return errno
        }
        return nil
    }

    private func createCorruptedBackupByStreaming(from sourceURL: URL) -> URL? {
        let sourceFD = open(sourceURL.path, O_RDONLY | O_NOFOLLOW)
        guard sourceFD >= 0 else { return nil }
        defer { _ = close(sourceFD) }

        var st = stat()
        guard fstat(sourceFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        let directoryURL = sourceURL.deletingLastPathComponent()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        let timestamp = formatter.string(from: Date())

        var candidateURL = directoryURL.appendingPathComponent(
            "config.corrupted-\(timestamp).json",
            isDirectory: false
        )
        var destFD = open(candidateURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        if destFD < 0 && errno == EEXIST {
            candidateURL = directoryURL.appendingPathComponent(
                "config.corrupted-\(timestamp)-\(UUID().uuidString).json",
                isDirectory: false
            )
            destFD = open(candidateURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        }
        guard destFD >= 0 else { return nil }

        var destFDOpen = true
        var backupSucceeded = false
        defer {
            if destFDOpen {
                _ = close(destFD)
            }
            if !backupSucceeded {
                _ = unlink(candidateURL.path)
            }
        }

        guard fchmod(destFD, S_IRUSR | S_IWUSR) == 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: 8192)
        var totalCopied = 0

        while totalCopied < Self.maxBackupCopyBytes {
            let maxToRead = min(buffer.count, Self.maxBackupCopyBytes - totalCopied)
            let bytesRead = read(sourceFD, &buffer, maxToRead)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if bytesRead == 0 {
                break
            }

            var writtenTotal = 0
            while writtenTotal < bytesRead {
                let written = buffer.withUnsafeBytes { rawBuffer -> Int in
                    guard let base = rawBuffer.baseAddress else { return -1 }
                    return write(destFD, base.advanced(by: writtenTotal), bytesRead - writtenTotal)
                }
                if written < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                writtenTotal += written
            }
            totalCopied += bytesRead
        }

        guard fsync(destFD) == 0 else {
            return nil
        }

        destFDOpen = false
        guard close(destFD) == 0 else {
            return nil
        }

        if let syncErrno = directorySync(directoryURL) {
            Self.logger.warning("Corrupted backup directory fsync failed (errno: \(syncErrno, privacy: .public))")
        }

        backupSucceeded = true
        return candidateURL
    }

    private static func posixError(code: Int32, message: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
