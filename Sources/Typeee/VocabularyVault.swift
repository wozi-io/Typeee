import AppKit
import CryptoKit
import TypeeeCore

@MainActor
struct VocabularyVault {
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
        let account = "vocabulary-key-v1"
        let stored = try credentials.read(account)
        if stored.isEmpty && create {
            let generated = SymmetricKey(size: .bits256)
            try credentials.save(generated.withUnsafeBytes { Data($0).base64EncodedString() }, for: account)
            return generated
        }
        guard let data = Data(base64Encoded: stored), data.count == 32 else { throw CredentialError.unavailable }
        return SymmetricKey(data: data)
    }

    private func url(_ identity: String) throws -> URL {
        var directory = self.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest)
    }

    func load(_ identity: String) throws -> Vocabulary {
        let file = try url(identity)
        if !FileManager.default.fileExists(atPath: file.path) { return Vocabulary() }
        let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let bytes = try AES.GCM.open(sealed, using: key(create: false), authenticating: Data(identity.utf8))
        return try JSONDecoder().decode(Vocabulary.self, from: bytes)
    }

    func save(_ words: Vocabulary, for identity: String) throws {
        let sealed = try AES.GCM.seal(JSONEncoder().encode(words), using: key(create: true), authenticating: Data(identity.utf8))
        guard let bytes = sealed.combined else { throw CredentialError.unavailable }
        try bytes.write(to: url(identity), options: .atomic)
    }
}

