import Foundation

/// The request headers that carry who the caller is. The client refuses to send
/// any of them over a cleartext connection to a host that isn't loopback or a
/// development host.
let credentialHeaders = ["cookie", "authorization"]

/// Refuses a dial that would put a credential header on the wire in cleartext:
/// a `ws://` or `http://` URL whose host is neither loopback nor one
/// ``ActionCableClient/Configuration/developmentHosts`` lists. A URL that
/// doesn't parse is refused too when it would carry a credential, since nothing
/// shows it is safe and a custom transport may read it more loosely than
/// `URLComponents`. `wss://`, `https://`, and a request carrying no credential
/// pass.
func checkCleartextCredentials(url: String, headers: [String: String], developmentHosts: Set<String>) throws {
    if carriesCredentials(headers) && !permitsCredentials(url, developmentHosts) {
        throw ActionCableError.cleartextCredentials
    }
}

/// Whether a credential may travel to the URL: it is `wss://` or `https://`, or
/// names a host ``permitsCleartextHost(_:_:)`` allows.
func permitsCredentials(_ rawURL: String, _ developmentHosts: Set<String>) -> Bool {
    guard let endpoint = URLComponents(string: rawURL), let scheme = endpoint.scheme else {
        return false
    }

    switch asciiLowercased(scheme) {
    case "wss", "https":
        return true
    case "ws", "http":
        // Foundation maps a host through IDNA before handing it back, so
        // U+212A KELVIN SIGN comes out as k, and decodes percent-escapes. A
        // host is judged as written, which leaves no room for either. Nor for
        // what parsers disagree on: `ws://evil.com\@localhost` is localhost to
        // Foundation and evil.com to a WHATWG parser a custom transport may
        // use, which also strips tabs and newlines. So the URL is printable
        // ASCII without a backslash, or it is no loopback or development URL.
        return rawURL.utf8.allSatisfy { (0x21...0x7E).contains($0) && $0 != UInt8(ascii: "\\") }
            && permitsCleartextHost(endpoint.percentEncodedHost ?? "", developmentHosts)
    default:
        return false
    }
}

/// Whether the headers set a credential header to anything but empty. Names are
/// compared without regard to ASCII case, since a dictionary built by hand can
/// hold `Cookie` and `cookie` both.
func carriesCredentials(_ headers: [String: String]) -> Bool {
    headers.contains { name, value in
        credentialHeaders.contains(asciiLowercased(name)) && !value.isEmpty
    }
}

/// Whether a URL's host, as `URLComponents` writes it, may be reached over a
/// cleartext scheme: it is loopback, or a development host the caller listed.
/// An IPv6 literal loses its brackets first. A host still carrying a
/// percent-escape is some other host.
func permitsCleartextHost(_ host: String, _ developmentHosts: Set<String>) -> Bool {
    var host = asciiLowercased(host)
    if host.hasPrefix("[") && host.hasSuffix("]") {
        host = String(host.dropFirst().dropLast())
    }

    return !host.contains("%") && (isLoopbackHost(host) || (!host.isEmpty && developmentHosts.contains(host)))
}

/// Whether an ASCII-lowercased host is localhost, a name under .localhost
/// (RFC 6761), or a loopback literal. The comparison is exact: a trailing dot, a
/// suffix, or a lookalike is some other host.
func isLoopbackHost(_ host: String) -> Bool {
    host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".localhost")
}

/// Lowercases in ASCII alone. `lowercased()` folds more than ASCII, which would
/// let a lookalike host match a listed one.
func asciiLowercased(_ text: String) -> String {
    String(decoding: text.utf8.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF8.self)
}

/// How a URL appears in an error or a log line: its scheme, host, and path.
/// Userinfo, the query, and the fragment are dropped, since an Action Cable URL
/// often carries a token in its query. A URL that doesn't parse is named by that
/// fact alone.
func redactURL(_ rawURL: String) -> String {
    guard let endpoint = URLComponents(string: rawURL), let scheme = endpoint.scheme,
        let host = endpoint.percentEncodedHost, !host.isEmpty
    else {
        return "(unparseable URL)"
    }

    if let port = endpoint.port {
        return "\(scheme)://\(host):\(port)\(endpoint.percentEncodedPath)"
    } else {
        return "\(scheme)://\(host)\(endpoint.percentEncodedPath)"
    }
}

/// A `URLSession` error with the URL it carries cut down to
/// ``redactURL(_:)``'s. Foundation puts the whole failing URL, userinfo, query
/// and fragment included, in an error's `userInfo`, and its description prints
/// it. The code and the message stay, so a caller matching `URLError.Code`
/// still can.
func redactingURL(_ error: any Error) -> any Error {
    let failure = error as NSError
    guard failure.domain == NSURLErrorDomain else {
        return error
    }

    var userInfo: [String: Any] = [NSLocalizedDescriptionKey: failure.localizedDescription]
    if let failing = failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
        let redacted = URLComponents(string: redactURL(failing.absoluteString))?.url
    {
        userInfo[NSURLErrorFailingURLErrorKey] = redacted
    }

    return URLError(URLError.Code(rawValue: failure.code), userInfo: userInfo)
}
