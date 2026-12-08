import Foundation

extension InputValidation {
    static let maxURLLength = 2000

    /// Validate a client-supplied URL.
    ///
    /// - Returns: the parsed URL, or `nil` if `value` is the empty string (callers that accept
    ///   "empty string clears the URL" treat nil as clear; others treat it as "no URL").
    /// - Throws: `ValidationError.invalidURL` / `.tooLong` / `.containsControlCharacters` unless the
    ///   value is an absolute `http`/`https` URL with a host, at most 2000 characters, with no
    ///   control characters, no whitespace and no embedded credentials (`user:pass@host`).
    ///
    /// With `allowMessageLinks`, a Mail deep link of the exact form `message://%3C…%3E` (as returned
    /// by `mail_read_message`) is also accepted, so a reminder can link back to an email.
    static func validateURL(_ value: String, parameter: String, allowMessageLinks: Bool = false) throws -> URL? {
        if value.isEmpty { return nil }
        guard value.count <= maxURLLength else {
            throw ValidationError.tooLong(parameter: parameter, maxLength: maxURLLength)
        }
        for scalar in value.unicodeScalars {
            if isControl(scalar) {
                throw ValidationError.containsControlCharacters(parameter: parameter)
            }
            if scalar.properties.isWhitespace {
                throw ValidationError.invalidURL(parameter: parameter, reason: "it contains whitespace")
            }
        }
        // `encodingInvalidCharacters: false` makes parsing strict instead of silently percent-encoding.
        guard let url = URL(string: value, encodingInvalidCharacters: false),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ValidationError.invalidURL(parameter: parameter, reason: "it could not be parsed")
        }
        let scheme = components.scheme?.lowercased()
        if allowMessageLinks, scheme == "message" {
            let lower = value.lowercased()
            guard lower.hasPrefix("message://%3c"), lower.hasSuffix("%3e"), value.count > "message://%3C%3E".count else {
                throw ValidationError.invalidURL(parameter: parameter, reason: "a message link must look like message://%3C…%3E")
            }
            return url
        }
        guard scheme == "http" || scheme == "https" else {
            throw ValidationError.invalidURL(
                parameter: parameter,
                reason: allowMessageLinks
                    ? "only http, https and message:// email links are allowed"
                    : "only http and https URLs are allowed"
            )
        }
        guard let host = components.host, !host.isEmpty else {
            throw ValidationError.invalidURL(parameter: parameter, reason: "it has no host")
        }
        guard components.user == nil, components.password == nil else {
            throw ValidationError.invalidURL(parameter: parameter, reason: "embedded credentials are not allowed")
        }
        return url
    }
}
