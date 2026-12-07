package com.taplogin.core

import java.net.URI

/**
 * The only thing written to an NFC tag: `https://<host>/t/<computerID>`.
 * It holds no secret; see `Shared/TapLoginCore/TagPayload.swift`.
 */
data class TagPayload(val host: String, val computerID: String) {
    val url: String get() = "https://$host/t/$computerID"

    /** NDEF message size for a URI record using the "https://" abbreviation. */
    val ndefMessageSize: Int get() = 5 + url.removePrefix("https://").toByteArray(Charsets.UTF_8).size

    companion object {
        /** Parses a link read from a tag or opened as an app link. [allowedHosts] are the domains you own. */
        fun parse(link: String, allowedHosts: Set<String>): TagPayload? {
            val uri = try {
                URI(link.trim())
            } catch (e: Exception) {
                return null
            }
            if (uri.scheme?.lowercase() != "https") return null
            val host = uri.host?.lowercase() ?: return null
            if (host !in allowedHosts.map { it.lowercase() }) return null
            val parts = (uri.path ?: return null).split("/").filter { it.isNotEmpty() }
            if (parts.size != 2 || parts[0] != "t") return null
            if (!TapLoginId.isValid(parts[1])) return null
            return TagPayload(host, parts[1])
        }
    }
}
