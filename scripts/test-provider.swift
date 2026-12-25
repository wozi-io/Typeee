import Foundation
import Synchronization

@main
private enum ProviderSmoke {
    static func main() async {
        guard CommandLine.arguments.count == 2, let port = UInt16(CommandLine.arguments[1]), port != 0 else {
            exit(2)
        }
        var settings = ProviderSettings()
        settings.kind = .openAI
        settings.baseURL = "http://127.0.0.1:\(port)/v1/chat/completions/"
        settings.model = "synthetic-proofreader"
        let client = ProviderClient()
        do {
            let plain = try await client.correct("  teh otter 🦦\n", settings: settings, key: "")
            guard plain == "  the otter 🦦\n" else { throw ProviderError.unusableReply }

            var words = Vocabulary()
            let starred = words.prepare("ask Zorila* about teh otter.", isEnglish: { _ in false })
            let fixed = try await client.correct(starred.text, settings: settings, key: "", knownWords: starred.hints)
            guard fixed == "Ask Zorila about the otter.",
                  words.learn(starred, terms: [], result: fixed, isEnglish: { _ in false }) == ["Zorila"] else {
                throw ProviderError.unusableReply
            }

            let auto = words.prepare("ask Zorila and Agrima", isEnglish: { _ in false })
            let result = try await client.proofread(auto.text, settings: settings, key: "", knownWords: auto.hints)
            guard result.text == "Ask Zorila and Agrima", result.terms == ["Zorila", "Agrima"],
                  words.learn(auto, terms: result.terms, result: result.text, isEnglish: { _ in false },
                              automaticLearning: true) == ["Agrima"] else { throw ProviderError.unusableReply }

            // With automatic learning off, send the matching spelling but no names request.
            let manual = words.prepare("ask zorila", isEnglish: { _ in false })
            let hinted = try await client.correct(manual.text, settings: settings, key: "", knownWords: manual.hints)
            guard hinted == "Ask Zorila" else { throw ProviderError.unusableReply }

            let disabled = words.prepare("ask zorila and Melira*", isEnglish: { _ in false }, dictionaryEnabled: false)
            let unhinted = try await client.correct(disabled.text, settings: settings, key: "", knownWords: disabled.hints)
            guard unhinted == "Ask zorila and Melira",
                  words.learn(disabled, terms: [], result: unhinted, isEnglish: { _ in false }).isEmpty else {
                throw ProviderError.unusableReply
            }
            do {
                _ = try await client.correct("redirect check", settings: settings, key: "")
                throw ProviderError.unusableReply
            } catch ProviderError.redirect {}

            let snapshots = Mutex<[String]>([])
            let streamed = try await client.proofread("teh otter 🦦", settings: settings, key: "", knownWords: []) { text in
                snapshots.withLock { $0.append(text) }
            }
            guard streamed.text == "The otter 🦦", streamed.terms == [],
                  snapshots.withLock({ $0 }) == ["The ", "The otter 🦦\n"] else { throw ProviderError.unusableReply }
            let buffered = try await client.correct("plain json", settings: settings, key: "") { _ in
                snapshots.withLock { $0.removeAll() }
            }
            guard buffered == "Plain JSON", snapshots.withLock({ $0.count }) == 2 else { throw ProviderError.unusableReply }
            do {
                _ = try await client.correct("stream redirect", settings: settings, key: "") { _ in }
                throw ProviderError.unusableReply
            } catch ProviderError.redirect {}
        } catch {
            print("FAIL  \(error.localizedDescription)")
            exit(1)
        }
    }
}
