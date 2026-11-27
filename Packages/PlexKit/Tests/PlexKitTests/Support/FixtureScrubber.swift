import Foundation

/// Removes secrets and personal details from recorded Plex JSON before it is saved as a fixture.
///
/// - Tokens become "REDACTED-TOKEN".
/// - Identifiers, names and emails become stable placeholders ("REDACTED-clientIdentifier-1"), so
///   relationships between fields survive (the same machine id maps to the same placeholder).
/// - IP addresses, including the dashed form in plex.direct hostnames, become documentation-range
///   addresses (192.0.2.x, 2001:db8::x). plex.direct certificate hashes are replaced too.
/// - `location` objects (geolocation from plex.tv) are replaced with "REDACTED".
///
/// Always review a fixture before committing it.
final class FixtureScrubber {
    static let tokenKeys: Set<String> = ["authToken", "accessToken", "token", "authenticationToken", "secret"]
    static let identityKeys: Set<String> = [
        "clientIdentifier", "machineIdentifier", "uuid", "email", "username", "title", "friendlyName",
        "name", "thumb", "publicAddress", "homeId", "id", "paymentNotificationId",
        // Library data: file paths reveal folder layout; UUIDs identify the install.
        "file", "path", "librarySectionUUID",
    ]
    /// Replaced wholesale: `location` is geolocation; `services` lists third-party endpoints with
    /// per-account tokens and secrets, which the app never uses.
    static let droppedKeys: Set<String> = ["location", "services"]
    /// Hostnames found here (e.g. a custom domain for remote access) are replaced everywhere.
    static let hostKeys: Set<String> = ["address", "host"]

    private var placeholders: [String: String] = [:]
    private var hostnames: [String: String] = [:]
    private var counters: [String: Int] = [:]

    init() {}

    func scrub(_ data: Data) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        // Two passes: learn every identifier first, so one embedded in a URL is replaced even if
        // the URL is visited before the field that names it (dictionary order is random).
        collectIdentifiers(object)
        let scrubbed = scrub(object, key: nil)
        return try JSONSerialization.data(withJSONObject: scrubbed, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    }

    private func collectIdentifiers(_ value: Any) {
        if let dictionary = value as? [String: Any] {
            for childKey in dictionary.keys.sorted() {
                guard let child = dictionary[childKey] else { continue }
                if Self.hostKeys.contains(childKey), let host = child as? String, Self.isHostname(host) {
                    if hostnames[host] == nil { hostnames[host] = "host-\(hostnames.count + 1).example.com" }
                } else if Self.shouldRedact(childKey, child) {
                    _ = placeholder(for: child, key: childKey)
                } else {
                    collectIdentifiers(child)
                }
            }
        } else if let array = value as? [Any] {
            array.forEach(collectIdentifiers)
        }
    }

    private func scrub(_ value: Any, key: String?) -> Any {
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (childKey, child) in dictionary {
                if Self.droppedKeys.contains(childKey) {
                    result[childKey] = "REDACTED"
                } else if Self.tokenKeys.contains(childKey), !(child is NSNull) {
                    result[childKey] = "REDACTED-TOKEN"
                } else if Self.shouldRedact(childKey, child) {
                    result[childKey] = placeholder(for: child, key: childKey)
                } else {
                    result[childKey] = scrub(child, key: childKey)
                }
            }
            return result
        }
        if let array = value as? [Any] {
            return array.map { scrub($0, key: key) }
        }
        if let string = value as? String {
            return scrubText(string)
        }
        return value
    }

    private func placeholder(for value: Any, key: String) -> Any {
        let original = "\(value)"
        if let existing = placeholders[original] { return value is NSNumber ? (Int(existing) ?? 0) : existing }
        let count = counters[key, default: 0] + 1
        counters[key] = count
        if value is NSNumber {
            placeholders[original] = "\(count)"
            return count
        }
        let replacement = "REDACTED-\(key)-\(count)"
        placeholders[original] = replacement
        return replacement
    }

    /// Identity fields with a scalar value. Catalogue IDs such as "imdb://tt1877830" (the `id` of
    /// a `Guid` entry) are public and needed for cross-server matching, so they are kept.
    static func shouldRedact(_ key: String, _ value: Any) -> Bool {
        guard identityKeys.contains(key), !(value is NSNull), !(value is [Any]), !(value is [String: Any]) else { return false }
        if let string = value as? String, string.contains("://") { return false }
        return true
    }

    static func isHostname(_ value: String) -> Bool {
        value.contains(".") && value.rangeOfCharacter(from: .letters) != nil && !value.hasSuffix(".plex.direct")
    }

    func scrubText(_ text: String) -> String {
        var result = text
        // Longest first, so "a.b.example" is replaced before a shorter host it contains.
        for (original, replacement) in hostnames.sorted(by: { $0.key.count > $1.key.count }) {
            result = result.replacingOccurrences(of: original, with: replacement)
        }
        // Identifiers seen elsewhere in the document (e.g. a machine id inside a URL).
        for (original, replacement) in placeholders where original.count >= 8 {
            result = result.replacingOccurrences(of: original, with: replacement)
        }
        result = replace(#"[0-9a-f]{32}\.plex\.direct"#, in: result) { _ in "redacted.plex.direct" }
        result = replace(#"\b\d{1,3}-\d{1,3}-\d{1,3}-\d{1,3}\b"#, in: result) { self.fakeIPv4(for: $0, dashed: true) }
        result = replace(#"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b"#, in: result) { self.fakeIPv4(for: $0, dashed: false) }
        result = replace(#"\b(?:[0-9a-fA-F]{1,4}:){2,7}[0-9a-fA-F]{1,4}\b"#, in: result) { self.fakeIPv6(for: $0) }
        return result
    }

    private func fakeIPv4(for original: String, dashed: Bool) -> String {
        let canonical = original.replacingOccurrences(of: "-", with: ".")
        let fake = mapped(canonical, kind: "ipv4") { "192.0.2.\($0)" }
        return dashed ? fake.replacingOccurrences(of: ".", with: "-") : fake
    }

    private func fakeIPv6(for original: String) -> String {
        mapped(original.lowercased(), kind: "ipv6") { "2001:db8::\($0)" }
    }

    private func mapped(_ original: String, kind: String, make: (Int) -> String) -> String {
        let key = "\(kind):\(original)"
        if let existing = placeholders[key] { return existing }
        let count = counters[kind, default: 0] + 1
        counters[kind] = count
        let fake = make(count)
        placeholders[key] = fake
        return fake
    }

    private func replace(_ pattern: String, in text: String, with transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: transform(String(result[range])))
        }
        return result
    }
}
