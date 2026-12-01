import Foundation

/// Antigravity CLI's public "installed application" OAuth client constants.
/// Pulse never vendors these literals (secret scanners flag them and Google may
/// rotate them across CLI releases); instead they are extracted at runtime from
/// the user's installed `agy` binary.
struct GeminiOAuthClient: Sendable, Equatable {
    var clientID: String
    var clientSecret: String
}

enum GeminiOAuthClientLocator {
    /// Scans the installed `agy` binary and returns every candidate
    /// `(clientID, clientSecret)` pair. Go pools string literals without null
    /// terminators, so `clientID` and `clientSecret` are matched with exact
    /// length bounds and paired as candidates; `GeminiAuth` tries them in order
    /// and caches the winning pair in memory.
    static func discoverAll(fileManager: FileManager = .default) -> [GeminiOAuthClient] {
        for binary in candidateBinaries(fileManager: fileManager) {
            guard let data = try? Data(contentsOf: binary, options: .mappedIfSafe) else { continue }
            let clients = extractAll(fromSource: String(decoding: data, as: UTF8.self))
            if !clients.isEmpty { return clients }
        }
        return []
    }

    static func candidateBinaries(fileManager: FileManager = .default) -> [URL] {
        let home = fileManager.homeDirectoryForCurrentUser
        let paths = [
            home.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        var seen: Set<String> = []
        var urls: [URL] = []
        for path in paths {
            guard fileManager.fileExists(atPath: path) else { continue }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if seen.insert(resolved.path).inserted {
                urls.append(resolved)
            }
        }
        return urls
    }

    /// Pure extraction (tested). Exact length bounds prevent adjacent Go
    /// `.rodata` string literals from bleeding into the matched secret.
    static func extractAll(fromSource source: String) -> [GeminiOAuthClient] {
        let ids = uniqueMatches(#"[0-9]{10,13}-[a-z0-9]{20,40}\.apps\.googleusercontent\.com"#, in: source)
        let secrets = uniqueMatches(#"GOCSPX-[A-Za-z0-9_-]{28}"#, in: source)
        guard !ids.isEmpty, !secrets.isEmpty else { return [] }

        var pairs: [GeminiOAuthClient] = []
        // Positional pairs first: Go embeds clientID and clientSecret in matching order.
        for i in 0..<min(ids.count, secrets.count) {
            pairs.append(GeminiOAuthClient(clientID: ids[i], clientSecret: secrets[i]))
        }
        for (i, id) in ids.enumerated() {
            for (j, secret) in secrets.enumerated() where i != j {
                pairs.append(GeminiOAuthClient(clientID: id, clientSecret: secret))
                if pairs.count >= 16 { return pairs }
            }
        }
        return pairs
    }

    private static func uniqueMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        var seen: Set<String> = []
        var result: [String] = []
        for match in regex.matches(in: text, range: range) {
            let value = nsText.substring(with: match.range)
            if seen.insert(value).inserted {
                result.append(value)
                if result.count >= 6 { break }
            }
        }
        return result
    }
}
