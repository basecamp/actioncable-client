package com.basecamp.actioncable

import java.net.URI
import java.net.URISyntaxException

/**
 * Parses with `java.net.URI`, the parser the built-in transport dials with, so
 * the host the credential check sees is the host the socket opens to. A URL
 * whose authority isn't a server's (no host comes out of it) is no endpoint.
 */
internal actual fun parseEndpoint(rawUrl: String): Endpoint? {
    val uri =
        try {
            URI(rawUrl)
        } catch (unparseable: URISyntaxException) {
            return null
        }
    val scheme = uri.scheme ?: return null
    val host = uri.host ?: return null

    return Endpoint(scheme, host, uri.port.takeIf { it >= 0 }, uri.rawPath.orEmpty())
}
