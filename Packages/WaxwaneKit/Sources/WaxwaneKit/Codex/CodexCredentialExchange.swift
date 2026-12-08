import Foundation

/// Exchanges two file-backed Codex sign-ins. Callers must stop all readers and writers first.
/// The journal contains credentials and must be kept in a private directory.
struct CodexCredentialExchange {
    private struct Journal: Codable {
        let active: Data
        let saved: Data
        let metadata: Data
        let updatedMetadata: Data
    }

    let active: URL
    let saved: URL
    let journal: URL
    let metadata: URL

    /// Restores the pre-switch files after an interrupted exchange.
    ///
    /// A client may have refreshed either sign-in since the journal was written (Waxwane's own
    /// verification starts Codex in both homes), so a slot may hold a newer copy of one of the two
    /// accounts than the journal does; that newer copy is what's restored. Credentials for any other
    /// account are never overwritten.
    func recover() throws {
        guard FileManager.default.fileExists(atPath: journal.path) else { return }
        let record = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journal))
        let currentActive = try Data(contentsOf: active)
        let currentSaved = try Data(contentsOf: saved)
        let currentMetadata = try Data(contentsOf: metadata)
        let originals = [record.active, record.saved]
        guard recognizes(currentActive, among: originals), recognizes(currentSaved, among: originals),
              [record.metadata, record.updatedMetadata].contains(currentMetadata) else {
            throw ExchangeError.credentialsChanged
        }
        let current = [currentActive, currentSaved]
        let restoredActive = restorable(original: record.active, current: current)
        let restoredSaved = restorable(original: record.saved, current: current)
        // Journal the newest copies before overwriting either slot. Otherwise a refreshed sign-in that
        // only one slot holds would be lost if recovery stopped after the first write, and the next
        // recovery would fall back to the journalled copy, whose refresh token may have been rotated.
        if restoredActive != record.active || restoredSaved != record.saved {
            let updated = Journal(active: restoredActive, saved: restoredSaved, metadata: record.metadata,
                                  updatedMetadata: record.updatedMetadata)
            try write(JSONEncoder().encode(updated), to: journal)
        }
        try write(restoredActive, to: active)
        try write(restoredSaved, to: saved)
        try write(record.metadata, to: metadata)
        try FileManager.default.removeItem(at: journal)
    }

    /// Picks which journalled labels file (from before or after the switch) matches the accounts the
    /// two homes hold now, given their emails (nil when unreadable). Nil keeps the current file.
    typealias MetadataChooser = (_ candidates: [Data], _ activeEmail: String?, _ savedEmail: String?) -> Data?

    /// Deletes the journal without restoring any credentials, keeping them as they are now. The labels
    /// file is set to whichever journalled version `chooseMetadata` says matches those credentials.
    func discard(choosingMetadata chooseMetadata: MetadataChooser) throws {
        guard FileManager.default.fileExists(atPath: journal.path) else { return }
        if let data = try? Data(contentsOf: journal),
           let record = try? JSONDecoder().decode(Journal.self, from: data) {
            let activeEmail = (try? Data(contentsOf: active)).flatMap { try? email($0) }
            let savedEmail = (try? Data(contentsOf: saved)).flatMap { try? email($0) }
            try writeMetadata(chooseMetadata([record.metadata, record.updatedMetadata], activeEmail, savedEmail))
        }
        try FileManager.default.removeItem(at: journal)
    }

    /// Writes `chosen` as the labels file unless it's nil or already current.
    func writeMetadata(_ chosen: Data?) throws {
        guard let chosen, (try? Data(contentsOf: metadata)) != chosen else { return }
        try write(chosen, to: metadata)
    }

    /// Whether `current` is one of `originals`, or a refreshed copy of one of their accounts.
    func recognizes(_ current: Data, among originals: [Data]) -> Bool {
        if originals.contains(current) { return true }
        guard let email = sameAccountKey(current) else { return false }
        return originals.contains { sameAccountKey($0) == email }
    }

    /// The credentials to restore for the account `original` signed in: a current copy of that account,
    /// preferring one that changed since the journal was written (a refresh rotates the refresh token,
    /// so the journalled copy may no longer work), else `original` itself.
    func restorable(original: Data, current: [Data]) -> Data {
        guard let email = sameAccountKey(original) else { return original }
        let same = current.filter { sameAccountKey($0) == email }
        return same.first { $0 != original } ?? same.first ?? original
    }

    private func sameAccountKey(_ data: Data) -> String? {
        (try? email(data))?.lowercased()
    }

    func exchange(updatedMetadata: Data, expectedActiveEmail: String? = nil, expectedSavedEmail: String? = nil,
                  deferCommit: Bool = false) throws {
        guard !FileManager.default.fileExists(atPath: journal.path) else { throw ExchangeError.recoveryRequired }
        guard FileManager.default.fileExists(atPath: active.path),
              FileManager.default.fileExists(atPath: saved.path) else { throw ExchangeError.unsupportedCredentials }
        for url in [active, saved, metadata] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ExchangeError.unsupportedCredentials }
        }
        let before = Journal(active: try Data(contentsOf: active), saved: try Data(contentsOf: saved),
                             metadata: try Data(contentsOf: metadata), updatedMetadata: updatedMetadata)
        guard before.active != before.saved else { throw ExchangeError.sameCredentials }
        // Refuse unsupported, corrupt, or API-key auth files instead of replacing them blindly.
        guard try refreshToken(before.active) != refreshToken(before.saved) else { throw ExchangeError.sameCredentials }
        if let expectedActiveEmail, try email(before.active)?.lowercased() != expectedActiveEmail.lowercased() {
            throw ExchangeError.identityMismatch
        }
        if let expectedSavedEmail, try email(before.saved)?.lowercased() != expectedSavedEmail.lowercased() {
            throw ExchangeError.identityMismatch
        }
        try write(try JSONEncoder().encode(before), to: journal)
        guard try Data(contentsOf: active) == before.active,
              try Data(contentsOf: saved) == before.saved,
              try Data(contentsOf: metadata) == before.metadata else {
            try finish()
            throw ExchangeError.credentialsChanged
        }
        do {
            try write(before.active, to: saved)
            try write(before.saved, to: active)
            try write(updatedMetadata, to: metadata)
            if !deferCommit { try finish() }
        } catch {
            // Leave the journal for recovery, including if rollback itself fails.
            try? recover()
            throw error
        }
    }

    func finish() throws { try FileManager.default.removeItem(at: journal) }

    func refreshToken(_ data: Data) throws -> String {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let refresh = tokens["refresh_token"] as? String, !refresh.isEmpty else {
            throw ExchangeError.unsupportedCredentials
        }
        return refresh
    }

    func email(_ data: Data) throws -> String? {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any], let token = tokens["id_token"] as? String else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let decoded = Data(base64Encoded: payload),
              let claims = try JSONSerialization.jsonObject(with: decoded) as? [String: Any] else { return nil }
        return (claims["email"] as? String) ?? ((claims["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String)
    }

    func write(_ data: Data, to url: URL) throws {
        // Create the temporary file with restrictive permissions from the beginning, then rename.
        let temporary = url.deletingLastPathComponent().appending(path: ".waxwane-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        if rename(temporary.path, url.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    enum ExchangeError: LocalizedError {
        case recoveryRequired, credentialsChanged, sameCredentials, unsupportedCredentials, identityMismatch

        var errorDescription: String? {
            switch self {
            case .recoveryRequired: "Recover the interrupted Codex switch in Settings first."
            case .credentialsChanged: "Codex credentials changed during the switch or recovery; the operation stopped."
            case .sameCredentials: "The selected Codex account is already active."
            case .unsupportedCredentials: "This switch requires supported file or Keychain ChatGPT credentials in both Codex homes."
            case .identityMismatch: "The saved credential files don't match the signed-in accounts. Refresh or sign in again."
            }
        }
    }
}
