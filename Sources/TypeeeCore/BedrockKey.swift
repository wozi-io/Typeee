import Foundation

/// A short-term Bedrock key is an encoded presigned URL, so its region and expiry are readable without calling AWS.
public struct BedrockKey: Sendable {
    let value: String
    let region: String
    let expires: Date

    init?(_ key: String) {
        let prefix = "bedrock-api-key-"
        guard key.hasPrefix(prefix), let data = Data(base64Encoded: String(key.dropFirst(prefix.count))),
              let query = URLComponents(string: "https://" + String(decoding: data, as: UTF8.self))?.queryItems
        else { return nil }
        func item(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let timestamp = Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted)
        // The credential reads {access key}/{date}/{region}/bedrock/aws4_request.
        guard let scope = item("X-Amz-Credential")?.split(separator: "/"), scope.count == 5,
              let signed = item("X-Amz-Date").flatMap({ try? timestamp.parse($0) }),
              let lifetime = item("X-Amz-Expires").flatMap(TimeInterval.init) else { return nil }
        value = key
        region = String(scope[2])
        expires = signed + lifetime
    }

    /// Returns the newest key for the region. Searching for the key's own prefix, instead of parsing
    /// the file, works with any text format and leaves other providers' keys alone.
    public static func read(_ path: String, region: String) throws -> String {
        let file = URL(filePath: path).resolvingSymlinksInPath()
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= 1_000_000,
              let data = try? Data(contentsOf: file) else { throw ProviderError.keyFileUnreadable }
        let region = region.trimmingCharacters(in: .whitespacesAndNewlines)
        let keys = String(decoding: data, as: UTF8.self).matches(of: /bedrock-api-key-[A-Za-z0-9+\/]+={0,2}/)
            .compactMap { BedrockKey(String($0.output)) }
        guard let newest = keys.filter({ $0.region == region }).max(by: { $0.expires < $1.expires }) else {
            throw ProviderError.keyNotInFile(region)
        }
        return newest.value
    }
}
