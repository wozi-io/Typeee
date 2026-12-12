import Foundation
import Testing
@testable import TypeeeCore

/// Has the shape of a real short-term key, with AWS's documentation access key and no valid signature.
private func sampleKey(region: String = "ap-southeast-1", signed: Date = .now, lifetime: Int = 3_569) -> String {
    let stamp = signed.formatted(Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted))
    let url = "bedrock.amazonaws.com/?Action=CallWithBearerToken&X-Amz-Algorithm=AWS4-HMAC-SHA256"
        + "&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F\(stamp.prefix(8))%2F\(region)%2Fbedrock%2Faws4_request"
        + "&X-Amz-Date=\(stamp)&X-Amz-Expires=\(lifetime)&X-Amz-Security-Token=a%2Bb%2Fc%3D"
        + "&X-Amz-SignedHeaders=host&X-Amz-Signature=00&Version=1"
    return "bedrock-api-key-" + Data(url.utf8).base64EncodedString()
}

struct BedrockKeyTests {
    private func withFile(_ text: String, _ check: (URL) throws -> Void) throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Typeee-key-\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: file) }
        try text.write(to: file, atomically: true, encoding: .utf8)
        try check(file)
    }

    @Test func readsRegionAndExpiry() throws {
        let signed = try Date("2026-12-12T13:17:30Z", strategy: .iso8601)
        let key = try #require(BedrockKey(sampleKey(signed: signed)))
        #expect(key.region == "ap-southeast-1")
        #expect(key.expires == signed + 3_569)
    }

    @Test(arguments: ["", "ABSKlongterm", "bedrock-api-key-", "bedrock-api-key-!!", "bedrock-api-key-aGVsbG8="])
    func otherKeysHaveNoExpiry(_ key: String) { #expect(BedrockKey(key) == nil) }

    @Test(arguments: ["", "\"", "'"])
    func findsTheNewestKeyForTheRegion(_ quote: String) throws {
        let old = sampleKey(signed: .now - 7_200), current = sampleKey(), other = sampleKey(region: "us-east-1", lifetime: 9_000)
        let yaml = """
        providers:
          - id: openai
            api_keys: { openai: sk-other-provider }
          - id: bedrock-us
            api_keys:
              bedrock: \(quote)\(other)\(quote)
          # bedrock: \(old)
          - id: bedrock
            api_keys:
              bedrock: \(quote)\(current)\(quote)
            models: []
        """
        try withFile(yaml) { file in
            let found = try BedrockKey.read(file.path, region: " ap-southeast-1 ")
            #expect(found == current)
            let foundOther = try BedrockKey.read(file.path, region: "us-east-1")
            #expect(foundOther == other)
            #expect(throws: ProviderError.keyNotInFile("eu-west-1")) {
                try BedrockKey.read(file.path, region: "eu-west-1")
            }
        }
    }

    @Test func rejectsFilesItCannotRead() throws {
        let folder = FileManager.default.temporaryDirectory.path
        for path in [folder, folder + "/missing-\(UUID().uuidString)"] {
            #expect(throws: ProviderError.keyFileUnreadable) { try BedrockKey.read(path, region: "us-east-1") }
        }
        try withFile(String(repeating: "x", count: 1_000_001)) { file in
            #expect(throws: ProviderError.keyFileUnreadable) { try BedrockKey.read(file.path, region: "us-east-1") }
        }
    }

    @Test func expiredKeyIsNeverSent() async throws {
        var settings = ProviderSettings()
        settings.kind = .bedrock
        settings.region = "ap-southeast-1"
        settings.model = "openai.example"
        try settings.validate(key: sampleKey())
        let expired = sampleKey(signed: .now - 7_200)
        #expect(throws: ProviderError.keyExpired) { try settings.validate(key: expired) }
        let client = ProviderClient(send: { _ in
            Issue.record("An expired key must not reach the network")
            return (Data(), 403)
        })
        await #expect(throws: ProviderError.keyExpired) {
            try await client.correct("helo", settings: settings, key: expired)
        }
    }

    @Test func settingsSavedBeforeKeyFilesStillLoad() throws {
        let saved = Data(#"{"kind":"bedrock","baseURL":"","region":"eu-west-1","model":"m","extraJSON":"","instructions":""}"#.utf8)
        var settings = try JSONDecoder().decode(ProviderSettings.self, from: saved)
        #expect(settings.region == "eu-west-1" && settings.keyFile == nil)
        let identity = settings.identity
        settings.keyFile = "/tmp/keys.yaml"
        // The personal dictionary belongs to the endpoint, wherever its key comes from.
        #expect(settings.identity == identity)
    }
}
