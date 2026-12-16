package com.basecamp.actioncable

/**
 * The request headers that carry who the caller is. The client refuses to send
 * any of them over a cleartext connection to a host that isn't loopback or a
 * development host.
 */
private val CREDENTIAL_HEADERS = listOf("cookie", "authorization")

/**
 * The parts of a cable URL the client looks at: its scheme, its host as the URL
 * writes it (an IPv6 literal keeps its brackets), its port if it names one, and
 * its path as written. Userinfo, the query and the fragment aren't kept.
 */
internal class Endpoint(val scheme: String, val host: String, val port: Int?, val rawPath: String)

/**
 * Parses a cable URL the way the platform's own transport will, or answers null
 * when it doesn't parse or names no host.
 */
internal expect fun parseEndpoint(rawUrl: String): Endpoint?

/**
 * Whether a dial would put a credential header on the wire in cleartext: a
 * ws:// or http:// URL whose host is neither loopback nor one of
 * [developmentHosts]. A URL that doesn't parse is refused too when it would
 * carry a credential, since nothing shows it is safe and a custom transport may
 * read it more loosely than the platform's parser. wss://, https://, and a
 * request carrying no credential pass.
 */
internal fun refusesCleartextCredentials(rawUrl: String, headers: Headers, developmentHosts: Set<String>): Boolean =
    carriesCredentials(headers) && !permitsCredentials(rawUrl, developmentHosts)

/**
 * Whether a credential may travel to [rawUrl]: it is wss:// or https://, or
 * names a host [permitsCleartextHost] allows.
 */
private fun permitsCredentials(rawUrl: String, developmentHosts: Set<String>): Boolean {
    val endpoint = parseEndpoint(rawUrl) ?: return false

    return when (asciiLowercase(endpoint.scheme)) {
        "wss", "https" -> true
        "ws", "http" -> permitsCleartextHost(endpoint.host.removeSurrounding("[", "]"), developmentHosts)
        else -> false
    }
}

/**
 * Whether the headers set a credential header to anything but empty. Every
 * value is looked at, not just the first under each name: a header set built by
 * hand can carry `cookie` beside an empty `Cookie`, and both go on the wire.
 */
private fun carriesCredentials(headers: Headers): Boolean {
    var carries = false
    headers.forEach { name, value ->
        if (value.isNotEmpty() && asciiLowercase(name) in CREDENTIAL_HEADERS) {
            carries = true
        }
    }

    return carries
}

/**
 * Whether [host], a URL's host with its brackets stripped, may be reached over
 * a cleartext scheme: it is loopback, or a development host the caller listed.
 * [developmentHosts] holds ASCII-lowercased entries.
 */
internal fun permitsCleartextHost(host: String, developmentHosts: Set<String>): Boolean {
    val lowered = asciiLowercase(host)

    return isLoopbackHost(lowered) || (lowered.isNotEmpty() && lowered in developmentHosts)
}

/**
 * Whether an ASCII-lowercased host is localhost, a name under .localhost (RFC
 * 6761), or a loopback literal. The comparison is exact: a trailing dot, a
 * suffix, or a lookalike is some other host. A name holds no colon and no
 * percent sign: with one, the host is an IPv6 literal whose zone ends in
 * .localhost, or an escape another parser may decode.
 */
private fun isLoopbackHost(host: String): Boolean = host == "localhost" || host == "127.0.0.1" || host == "::1" ||
    (host.endsWith(".localhost") && ':' !in host && '%' !in host)

/**
 * Lowercases [value] in ASCII alone. Kotlin's `lowercase` and
 * `equals(ignoreCase = true)` fold U+212A KELVIN SIGN to k, which would let a
 * lookalike host match a listed one.
 */
internal fun asciiLowercase(value: String): String = buildString(value.length) {
    value.forEach { append(if (it in 'A'..'Z') it + ('a' - 'A') else it) }
}

/**
 * How a URL appears in an error or a log line: its scheme, host, and path.
 * Userinfo, the query, and the fragment are dropped, since an Action Cable URL
 * often carries a token in its query. A URL that doesn't parse is named by that
 * fact alone.
 */
internal fun redactedUrl(rawUrl: String): String {
    val endpoint = parseEndpoint(rawUrl) ?: return "(unparseable URL)"
    val port = endpoint.port?.let { ":$it" }.orEmpty()

    return "${asciiLowercase(endpoint.scheme)}://${endpoint.host}$port${endpoint.rawPath}"
}
