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

    /// Restores the pre-switch files after an interrupted exchange. An unexpected edit is never
    /// overwritten: a client may have refreshed the credentials while Waxwane was not running.
    func recover() throws {
        guard FileManager.default.fileExists(atPath: journal.path) else { return }
        let record = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journal))
        let currentActive = try Data(contentsOf: active)
        let currentSaved = try Data(contentsOf: saved)
        let currentMetadata = try Data(contentsOf: metadata)
        guard [record.active, record.saved].contains(currentActive),
              [record.active, record.saved].contains(currentSaved),
              [record.metadata, record.updatedMetadata].contains(currentMetadata) else {
            throw ExchangeError.credentialsChanged
        }
        try write(record.active, to: active)
        try write(record.saved, to: saved)
        try write(record.metadata, to: metadata)
        try FileManager.default.removeItem(at: journal)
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
