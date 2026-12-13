import AppKit
import CryptoKit
import TypeeeCore

/// One encrypted dictionary, whichever provider is active.
@MainActor
struct VocabularyVault {
    static let name = "shared"
    private static let keyAccount = "vocabulary-key-v1"
    let credentials: any CredentialStore
    let directory: URL

    init(credentials: any CredentialStore, directory: URL? = nil) {
        self.credentials = credentials
        self.directory = directory ?? URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "io.wozi.typeee-mac.local")
            .appending(path: "Words", directoryHint: .isDirectory)
    }

    static func ordinary(_ word: String) -> Bool {
        var count = 0
        return NSSpellChecker.shared.checkSpelling(
            of: word.lowercased(), startingAt: 0, language: "en_US", wrap: false,
            inSpellDocumentWithTag: 0, wordCount: &count
        ).location == NSNotFound
    }

    private func key(create: Bool) throws -> SymmetricKey {
        let stored = try credentials.read(Self.keyAccount)
        if stored.isEmpty && create {
            let generated = SymmetricKey(size: .bits256)
            try credentials.save(generated.withUnsafeBytes { Data($0).base64EncodedString() }, for: Self.keyAccount)
            return generated
        }
        guard let data = Data(base64Encoded: stored), data.count == 32 else { throw CredentialError.unavailable }
        return SymmetricKey(data: data)
    }

    private func url(_ name: String) throws -> URL {
        var directory = self.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
        let digest = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest)
    }

    private func read(_ name: String) throws -> Vocabulary? {
        let file = try url(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let bytes = try AES.GCM.open(sealed, using: key(create: false), authenticating: Data(name.utf8))
        return try JSONDecoder().decode(Vocabulary.self, from: bytes)
    }

    func load() throws -> Vocabulary { try read(Self.name) ?? Vocabulary() }

    func save(_ words: Vocabulary, as name: String = Self.name) throws {
        let sealed = try AES.GCM.seal(JSONEncoder().encode(words), using: key(create: true), authenticating: Data(name.utf8))
        guard let bytes = sealed.combined else { throw CredentialError.unavailable }
        try bytes.write(to: url(name), options: .atomic)
    }

    /// Earlier versions kept one list per provider. Add each of them to the dictionary once.
    /// The old files stay, so nothing is lost if this version is replaced by an earlier one.
    func mergeOldLists(of identities: Set<String>) throws {
        let files = FileManager.default
        let waiting = try identities.filter { !$0.isEmpty }.map { ($0, try url($0)) }.filter { _, file in
            files.fileExists(atPath: file.path) && !files.fileExists(atPath: file.appendingPathExtension("merged").path)
        }
        // Without its key no old list can be opened, and a new dictionary must still work.
        guard !waiting.isEmpty, try !credentials.read(Self.keyAccount).isEmpty else { return }
        var words = try load()
        var merged: [URL] = []
        for (identity, file) in waiting {
            do {
                guard let old = try read(identity) else { continue }
                words.add(old)
                merged.append(file.appendingPathExtension("merged"))
            } catch let error as CredentialError {
                throw error
            } catch { continue } // A damaged list stays as it is and doesn’t block the others.
        }
        guard !merged.isEmpty else { return }
        try save(words)
        guard try load() == words else { throw CredentialError.unavailable }
        for mark in merged { try Data().write(to: mark) }
    }

    /// Clearing the dictionary also removes the old copies of its words.
    func clear() throws {
        try save(Vocabulary())
        for mark in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where mark.pathExtension == "merged" {
            let old = mark.deletingPathExtension()
            if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
            try FileManager.default.removeItem(at: mark)
        }
    }
}
