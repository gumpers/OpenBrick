import Foundation

/// User-visible diagnostic text only. Never dump arbitrary userInfo or authentication data.
public enum ProtectionDiagnostics {
    public static func sanitized(_ text: String, secrets: [String] = []) -> String {
        var value = text
        for secret in secrets where !secret.isEmpty { value = value.replacingOccurrences(of: secret, with: "[redacted]") }
        for pattern in [#"(?i)(?:Bearer|PrivateToken)\s+[^\s,;]+"#, #"(?i)(?:token|authorization|password)\s*[:=]\s*[^\s,;]+"#] {
            value = value.replacingOccurrences(of: pattern, with: "[redacted credential]", options: .regularExpression)
        }
        if let regex = try? NSRegularExpression(pattern: #"https?://[^\s<>\"']+"#) {
            for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
                guard let range = Range(match.range, in: value), var url = URLComponents(string: String(value[range])) else { continue }
                url.user = nil; url.password = nil; url.query = nil; url.fragment = nil
                value.replaceSubrange(range, with: url.string ?? "[redacted URL]")
            }
        }
        return String(value.prefix(3000))
    }

    public static func error(_ error: Error, secrets: [String] = []) -> String {
        var seen = Set<ObjectIdentifier>()
        func describe(_ error: NSError, depth: Int) -> String {
            guard depth < 5, seen.insert(ObjectIdentifier(error)).inserted else { return "[underlying error chain truncated]" }
            var parts = ["\(error.domain) (code \(error.code)): \(error.localizedDescription)"]
            if let reason = error.localizedFailureReason { parts.append("Reason: \(reason)") }
            if let recovery = error.localizedRecoverySuggestion { parts.append("Recovery: \(recovery)") }
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                parts.append("Underlying: " + describe(underlying, depth: depth + 1))
            }
            if let multiple = error.userInfo["NSMultipleUnderlyingErrors"] as? [NSError] {
                parts += multiple.prefix(4).map { "Underlying: " + describe($0, depth: depth + 1) }
            }
            return parts.joined(separator: "\n")
        }
        return sanitized(describe(error as NSError, depth: 0), secrets: secrets)
    }
}
