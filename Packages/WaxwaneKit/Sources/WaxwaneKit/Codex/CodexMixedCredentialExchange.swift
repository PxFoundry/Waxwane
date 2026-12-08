import Foundation

/// Handles file, direct Keychain, and mixed homes. Keychain snapshots stay in Keychain for recovery.
struct CodexMixedCredentialExchange {
    private struct Slot: Codable, Equatable {
        let file: Data?
        let keychain: Data?
        var value: Data? { keychain ?? file }
    }
    private struct Record: Codable {
        let active: Slot
        let saved: Slot
        let metadata: Data
        let updatedMetadata: Data
    }
    private struct Marker: Codable {
        let keychainJournal: String
        let phase: String?
    }

    let files: CodexCredentialExchange
    let keychain: any CodexKeychain

    private var activeKey: String { CodexKeychainAddress.account(for: files.active.deletingLastPathComponent()) }
    private var savedKey: String { CodexKeychainAddress.account(for: files.saved.deletingLastPathComponent()) }

    func exchange(updatedMetadata: Data, expectedActiveEmail: String, expectedSavedEmail: String,
                  deferCommit: Bool = false) throws {
        guard !FileManager.default.fileExists(atPath: files.journal.path) else {
            throw CodexCredentialExchange.ExchangeError.recoveryRequired
        }
        let active = try readSlot(files.active, key: activeKey)
        let saved = try readSlot(files.saved, key: savedKey)
        // Divergent copies have ambiguous precedence, and may have different refresh-token generations.
        try checkUnambiguous(active)
        try checkUnambiguous(saved)
        if (active.keychain != nil && active.file == nil && saved.file != nil)
            || (saved.keychain != nil && saved.file == nil && active.file != nil) {
            throw MixedError.storageDowngrade
        }
        guard let activeValue = active.value, let savedValue = saved.value else {
            throw CodexCredentialExchange.ExchangeError.unsupportedCredentials
        }
        guard try files.refreshToken(activeValue) != files.refreshToken(savedValue) else {
            throw CodexCredentialExchange.ExchangeError.sameCredentials
        }
        guard try files.email(activeValue)?.lowercased() == expectedActiveEmail.lowercased(),
              try files.email(savedValue)?.lowercased() == expectedSavedEmail.lowercased() else {
            throw CodexCredentialExchange.ExchangeError.identityMismatch
        }
        if active.keychain == nil && saved.keychain == nil {
            try files.exchange(updatedMetadata: updatedMetadata, expectedActiveEmail: expectedActiveEmail,
                               expectedSavedEmail: expectedSavedEmail, deferCommit: deferCommit)
            return
        }
        try requireRegular(files.metadata)
        let record = Record(active: active, saved: saved, metadata: try Data(contentsOf: files.metadata),
                            updatedMetadata: updatedMetadata)
        let journalID = UUID().uuidString
        let service = CodexKeychainAddress.journalService
        // The marker is created before the Keychain item, so even an interrupted preparation is discoverable.
        try files.write(JSONEncoder().encode(Marker(keychainJournal: journalID, phase: "preparing")), to: files.journal)
        do {
            try keychain.add(service: service, account: journalID, data: JSONEncoder().encode(record))
            try files.write(JSONEncoder().encode(Marker(keychainJournal: journalID, phase: "ready")), to: files.journal)
        } catch {
            try? recover()
            throw error
        }
        guard try readSlot(files.active, key: activeKey) == active,
              try readSlot(files.saved, key: savedKey) == saved,
              try Data(contentsOf: files.metadata) == record.metadata else {
            try finish()
            throw CodexCredentialExchange.ExchangeError.credentialsChanged
        }
        do {
            try writeSlot(saved, replacement: activeValue, file: files.saved, key: savedKey)
            try writeSlot(active, replacement: savedValue, file: files.active, key: activeKey)
            try files.write(updatedMetadata, to: files.metadata)
            if !deferCommit { try finish() }
        } catch {
            try? recover()
            throw error
        }
    }

    func recover() throws {
        guard FileManager.default.fileExists(atPath: files.journal.path) else { return }
        let data = try Data(contentsOf: files.journal)
        guard let marker = try? JSONDecoder().decode(Marker.self, from: data) else {
            try files.recover()
            return
        }
        guard UUID(uuidString: marker.keychainJournal) != nil else {
            throw CodexCredentialExchange.ExchangeError.recoveryRequired
        }
        if marker.phase == "preparing" || marker.phase == "cleanup" {
            try keychain.delete(service: CodexKeychainAddress.journalService, account: marker.keychainJournal)
            try FileManager.default.removeItem(at: files.journal)
            return
        }
        guard marker.phase == nil || marker.phase == "ready" else {
            throw CodexCredentialExchange.ExchangeError.recoveryRequired
        }
        guard UUID(uuidString: marker.keychainJournal) != nil,
              let backup = try keychain.read(service: CodexKeychainAddress.journalService, account: marker.keychainJournal) else {
            throw CodexCredentialExchange.ExchangeError.recoveryRequired
        }
        let record = try JSONDecoder().decode(Record.self, from: backup)
        guard let activeValue = record.active.value, let savedValue = record.saved.value else {
            throw CodexCredentialExchange.ExchangeError.recoveryRequired
        }
        let currentActive = try readSlot(files.active, key: activeKey)
        let currentSaved = try readSlot(files.saved, key: savedKey)
        let currentMetadata = try Data(contentsOf: files.metadata)
        let originals = [activeValue, savedValue]
        guard compatible(currentActive, original: record.active, originals: originals),
              compatible(currentSaved, original: record.saved, originals: originals),
              [record.metadata, record.updatedMetadata].contains(currentMetadata) else {
            throw CodexCredentialExchange.ExchangeError.credentialsChanged
        }
        // A slot may hold a refreshed copy of either account; restore the newest copy of each.
        let current = [currentActive.keychain, currentActive.file, currentSaved.keychain, currentSaved.file]
            .compactMap { $0 }
        let restoredActive = files.restorable(original: activeValue, current: current)
        let restoredSaved = files.restorable(original: savedValue, current: current)
        // Save the newest copies to the recovery record before overwriting either slot, so a refreshed
        // sign-in only one slot holds survives recovery stopping partway (see CodexCredentialExchange).
        if restoredActive != activeValue || restoredSaved != savedValue {
            let updated = Record(active: Self.slot(record.active, holding: restoredActive),
                                 saved: Self.slot(record.saved, holding: restoredSaved),
                                 metadata: record.metadata, updatedMetadata: record.updatedMetadata)
            try keychain.update(service: CodexKeychainAddress.journalService, account: marker.keychainJournal,
                                data: JSONEncoder().encode(updated))
        }
        try restore(record.active, value: restoredActive, file: files.active, key: activeKey)
        try restore(record.saved, value: restoredSaved, file: files.saved, key: savedKey)
        try files.write(record.metadata, to: files.metadata)
        try cleanup(marker)
    }

    /// Deletes the journal and Waxwane's Keychain recovery record without restoring anything, keeping
    /// the credentials as they are now. For when recovery can't tell what to restore.
    func discard(choosingMetadata chooseMetadata: CodexCredentialExchange.MetadataChooser) throws {
        guard FileManager.default.fileExists(atPath: files.journal.path) else { return }
        let data = try Data(contentsOf: files.journal)
        guard let marker = try? JSONDecoder().decode(Marker.self, from: data) else {
            try files.discard(choosingMetadata: chooseMetadata)
            return
        }
        if UUID(uuidString: marker.keychainJournal) != nil {
            // Best effort: a record that can't be read only means the labels stay as they are.
            if let backup = try? keychain.read(service: CodexKeychainAddress.journalService, account: marker.keychainJournal),
               let record = try? JSONDecoder().decode(Record.self, from: backup) {
                let activeEmail = (try? readSlot(files.active, key: activeKey))?.value.flatMap { try? files.email($0) }
                let savedEmail = (try? readSlot(files.saved, key: savedKey))?.value.flatMap { try? files.email($0) }
                try files.writeMetadata(chooseMetadata([record.metadata, record.updatedMetadata], activeEmail, savedEmail))
            }
            try keychain.delete(service: CodexKeychainAddress.journalService, account: marker.keychainJournal)
        }
        try FileManager.default.removeItem(at: files.journal)
    }

    func finish() throws {
        let data = try Data(contentsOf: files.journal)
        guard let marker = try? JSONDecoder().decode(Marker.self, from: data) else {
            try files.finish()
            return
        }
        guard marker.phase == nil || marker.phase == "ready" || marker.phase == "cleanup",
              UUID(uuidString: marker.keychainJournal) != nil else {
            throw CodexCredentialExchange.ExchangeError.recoveryRequired
        }
        try cleanup(marker)
    }

    private func cleanup(_ marker: Marker) throws {
        try files.write(JSONEncoder().encode(Marker(keychainJournal: marker.keychainJournal, phase: "cleanup")), to: files.journal)
        try keychain.delete(service: CodexKeychainAddress.journalService, account: marker.keychainJournal)
        try FileManager.default.removeItem(at: files.journal)
    }

    private func readSlot(_ file: URL, key: String) throws -> Slot {
        let contents: Data?
        if FileManager.default.fileExists(atPath: file.path) {
            try requireRegular(file)
            contents = try Data(contentsOf: file)
        } else { contents = nil }
        return Slot(file: contents, keychain: try keychain.read(service: CodexKeychainAddress.service, account: key))
    }

    private func requireRegular(_ file: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CodexCredentialExchange.ExchangeError.unsupportedCredentials
        }
    }

    private func checkUnambiguous(_ slot: Slot) throws {
        if let file = slot.file, let keychain = slot.keychain, file != keychain {
            let first = try? JSONSerialization.jsonObject(with: file) as? NSDictionary
            let second = try? JSONSerialization.jsonObject(with: keychain) as? NSDictionary
            guard let first, let second, first == second else { throw MixedError.conflictingCopies }
        }
    }

    private func writeSlot(_ slot: Slot, replacement: Data, file: URL, key: String) throws {
        if slot.file != nil { try files.write(replacement, to: file) }
        if slot.keychain != nil { try keychain.update(service: CodexKeychainAddress.service, account: key, data: replacement) }
    }

    /// `slot` with each store it used holding `value`.
    private static func slot(_ slot: Slot, holding value: Data) -> Slot {
        Slot(file: slot.file == nil ? nil : value, keychain: slot.keychain == nil ? nil : value)
    }

    /// Writes `value` to the stores `slot` used before the switch.
    private func restore(_ slot: Slot, value: Data, file: URL, key: String) throws {
        if slot.file != nil { try files.write(value, to: file) }
        if slot.keychain != nil { try keychain.update(service: CodexKeychainAddress.service, account: key, data: value) }
    }

    /// The slot uses the same stores as before the switch, and each holds one of the two journalled
    /// credentials or a refreshed copy of one of their accounts.
    private func compatible(_ current: Slot, original: Slot, originals: [Data]) -> Bool {
        func matches(_ current: Data?, _ original: Data?) -> Bool {
            guard original != nil else { return current == nil }
            guard let current else { return false }
            return files.recognizes(current, among: originals)
        }
        return matches(current.file, original.file) && matches(current.keychain, original.keychain)
    }

    enum MixedError: LocalizedError {
        case conflictingCopies, storageDowngrade
        var errorDescription: String? {
            switch self {
            case .conflictingCopies: "Codex has different credentials in its file and Keychain. Resolve the conflicting copies before switching."
            case .storageDowngrade: "This switch would move Keychain credentials into a file. Use matching credential storage for both accounts."
            }
        }
    }
}
