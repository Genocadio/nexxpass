package com.nexxserve.nexxpass.passkey

import org.json.JSONObject

/**
 * Which passkey algorithms a site accepts. NexxPass creates ES256 (COSE -7)
 * keys only; the Rust core refuses any other request too
 * (`vault::fido2::parse_creation_options`), this lets the provider step
 * aside before the user is asked anything.
 */
internal object PasskeyAlgorithms {
    private const val COSE_ES256 = -7

    /**
     * Whether [requestJson] (WebAuthn creation options) accepts ES256. No
     * `pubKeyCredParams`, or an empty list, is the WebAuthn default (ES256
     * and RS256). Unreadable JSON answers true: the request is then refused
     * further on, where it is parsed in full.
     */
    fun acceptsEs256(requestJson: String): Boolean = try {
        val root = JSONObject(requestJson)
        val options = root.optJSONObject("publicKey") ?: root
        val params = options.optJSONArray("pubKeyCredParams")
        if (params == null || params.length() == 0) {
            true
        } else {
            (0 until params.length()).any { i ->
                val p = params.optJSONObject(i)
                p != null && p.optString("type", "public-key") == "public-key" &&
                    p.has("alg") && p.optInt("alg") == COSE_ES256
            }
        }
    } catch (e: Exception) {
        true
    }
}
