import Foundation

/// Compares track languages written different ways: "en", "eng", "en-US", and the ISO 639-2
/// bibliographic codes media files often use ("fre", "ger"), which Foundation doesn't know.
public enum Language {
    /// ISO 639-2/B → 639-2/T for the languages whose codes differ.
    private static let bibliographic: [String: String] = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld",
        "fre": "fra", "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri",
        "may": "msa", "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]

    /// The two-letter code where there is one ("fr" for "fre", "fra", "fr-CA"), else the code lowercased.
    public static func normalized(_ code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespaces).lowercased(), !code.isEmpty else { return nil }
        let base = String(code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? Substring(code))
        let terminology = bibliographic[base] ?? base
        return Locale.Language(identifier: terminology).languageCode?.identifier(.alpha2) ?? terminology
    }

    public static func same(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = normalized(lhs), let rhs = normalized(rhs) else { return false }
        return lhs == rhs
    }
}
