package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import org.json.JSONArray
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection

/**
 * Digital Asset Links: does `https://<domain>/.well-known/assetlinks.json`
 * grant this app (its package *and* signing certificate) the site's logins?
 *
 * Used by [OriginTrust] for a non-browser app that names a web domain, the
 * honest case being an app that shows its own login page in a WebView.
 *
 * Never blocks a fill request: answers come from a small cache, and a miss
 * schedules one background fetch and answers "not verified" for now (the
 * person still has the search row). The next request on that screen sees the
 * result. Grants are kept 7 days, refusals 1 day.
 *
 * The domain comes from the requesting app, so the fetch must not become a
 * way to make NexxPass call arbitrary hosts: HTTPS only, DNS names only (no IP
 * literals, no `localhost`/`.local`/`.internal`), every resolved address
 * public, no redirects, short timeouts, 128 KB at most.
 */
internal object AssetLinks {
    private const val TAG = "AssetLinks"
    private const val PREFS = "nxp_asset_links"
    private const val GRANT_TTL_MS = 7L * 24 * 3600_000
    private const val REFUSAL_TTL_MS = 24L * 3600_000
    private const val CONNECT_TIMEOUT_MS = 3_000
    private const val READ_TIMEOUT_MS = 3_000
    private const val MAX_BYTES = 128 * 1024
    private const val MAX_ENTRIES = 256

    private val LOGIN_RELATIONS = setOf(
        "delegate_permission/common.get_login_creds",
        "delegate_permission/common.handle_all_urls",
    )

    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NexxPassAssetLinks").apply { isDaemon = true }
    }
    private val inFlight = ConcurrentHashMap.newKeySet<String>()

    /** Cached answer, scheduling a refresh when there is none or it is stale. */
    fun isVerified(context: Context, pkg: String, certs: Set<String>, domain: String): Boolean {
        if (!isFetchableHost(domain)) return false
        val key = cacheKey(pkg, certs, domain)
        val prefs = prefs(context)
        val raw = prefs.getString(key, null)
        val granted = raw?.startsWith("1:") == true
        val expiresAt = raw?.substringAfter(':')?.toLongOrNull() ?: 0L
        if (raw == null || expiresAt <= System.currentTimeMillis()) {
            refreshAsync(context.applicationContext, key, pkg, certs, domain)
        }
        // A stale grant still counts until the refresh answers: the app's
        // certificate is re-read on every request, so staleness only means
        // the site may have withdrawn it, which the refresh will learn.
        return granted
    }

    private fun refreshAsync(
        context: Context,
        key: String,
        pkg: String,
        certs: Set<String>,
        domain: String,
    ) {
        if (!inFlight.add(key)) return
        worker.execute {
            try {
                val json = fetch(domain)
                val granted = json != null && grants(json, pkg, certs)
                val ttl = if (granted) GRANT_TTL_MS else REFUSAL_TTL_MS
                val prefs = prefs(context)
                val editor = prefs.edit()
                    .putString(key, "${if (granted) 1 else 0}:${System.currentTimeMillis() + ttl}")
                if (prefs.all.size >= MAX_ENTRIES) {
                    prefs.all.entries
                        .sortedBy { (it.value as? String)?.substringAfter(':')?.toLongOrNull() ?: 0L }
                        .take(prefs.all.size - MAX_ENTRIES + 1)
                        .forEach { editor.remove(it.key) }
                }
                editor.apply()
                Log.i(TAG, "asset links for $pkg: granted=$granted")
            } catch (e: Exception) {
                Log.w(TAG, "asset links check failed: ${e.javaClass.simpleName}")
            } finally {
                inFlight.remove(key)
            }
        }
    }

    /**
     * Pure: the statements grant [pkg] a login relation with one of [certs].
     * Anything unexpected (an `include`, a malformed entry) grants nothing.
     */
    fun grants(json: String, pkg: String, certs: Set<String>): Boolean {
        val wanted = certs.map { OriginTrust.normalize(it) }.toSet()
        if (wanted.isEmpty()) return false
        val statements = try {
            JSONArray(json)
        } catch (_: Exception) {
            return false
        }
        for (i in 0 until statements.length()) {
            val st = statements.optJSONObject(i) ?: continue
            val relations = st.optJSONArray("relation") ?: continue
            val hasRelation = (0 until relations.length()).any { relations.optString(it) in LOGIN_RELATIONS }
            if (!hasRelation) continue
            val target = st.optJSONObject("target") ?: continue
            if (target.optString("namespace") != "android_app") continue
            if (target.optString("package_name") != pkg) continue
            val fps = target.optJSONArray("sha256_cert_fingerprints") ?: continue
            if ((0 until fps.length()).any { OriginTrust.normalize(fps.optString(it)) in wanted }) return true
        }
        return false
    }

    /** Pure: a public DNS name we may ask, not an address or a local name. */
    fun isFetchableHost(host: String): Boolean {
        val h = host.trim().trimEnd('.').lowercase()
        if (h.isEmpty() || h.length > 253 || !h.contains('.')) return false
        if (!h.all { it.isLetterOrDigit() || it == '-' || it == '.' }) return false
        if (h.split('.').any { it.isEmpty() || it.length > 63 || it.startsWith('-') || it.endsWith('-') }) {
            return false
        }
        // An all-numeric last label is an IPv4 literal (or nonsense).
        if (h.substringAfterLast('.').all { it.isDigit() }) return false
        val localSuffixes = listOf(".local", ".localhost", ".internal", ".lan", ".home", ".arpa", ".test", ".invalid")
        if (h == "localhost" || localSuffixes.any { h.endsWith(it) }) return false
        return true
    }

    /** Pure: a public unicast address (not loopback, private, link-local, CGNAT, ULA…). */
    fun isPublicAddress(addr: InetAddress): Boolean {
        if (addr.isAnyLocalAddress || addr.isLoopbackAddress || addr.isLinkLocalAddress ||
            addr.isSiteLocalAddress || addr.isMulticastAddress
        ) return false
        val b = addr.address
        return when (addr) {
            is Inet4Address -> {
                val a0 = b[0].toInt() and 0xff
                val a1 = b[1].toInt() and 0xff
                !(a0 == 0 || a0 >= 224 ||
                    (a0 == 100 && a1 in 64..127) || // CGNAT
                    (a0 == 192 && a1 == 0) || // IETF / TEST-NET-1
                    (a0 == 198 && (a1 == 18 || a1 == 19)) // benchmarking
                    )
            }
            is Inet6Address -> {
                val a0 = b[0].toInt() and 0xff
                // fc00::/7 unique-local; ::ffff:0:0/96 mapped v4 handled by isSiteLocal etc. only
                // for v4, so refuse mapped addresses outright.
                val mapped = (0 until 10).all { b[it].toInt() == 0 } &&
                    (b[10].toInt() and 0xff) == 0xff && (b[11].toInt() and 0xff) == 0xff
                (a0 and 0xfe) != 0xfc && !mapped
            }
            else -> false
        }
    }

    private fun fetch(domain: String): String? {
        if (!isFetchableHost(domain)) return null
        val addresses = InetAddress.getAllByName(domain)
        if (addresses.isEmpty() || !addresses.all { isPublicAddress(it) }) return null
        val conn = URL("https://$domain/.well-known/assetlinks.json").openConnection() as? HttpsURLConnection
            ?: return null
        return try {
            conn.instanceFollowRedirects = false
            conn.connectTimeout = CONNECT_TIMEOUT_MS
            conn.readTimeout = READ_TIMEOUT_MS
            conn.useCaches = false
            conn.setRequestProperty("Accept", "application/json")
            if (conn.responseCode != HttpURLConnection.HTTP_OK) return null
            conn.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(8192)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                    if (out.size() > MAX_BYTES) return null
                }
                out.toString(Charsets.UTF_8.name())
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun cacheKey(pkg: String, certs: Set<String>, domain: String): String =
        "$pkg|$domain|" + OriginTrust.fingerprint(certs.sorted().joinToString(",").toByteArray()).take(23)

    @Volatile
    private var prefs: SharedPreferences? = null

    private fun prefs(context: Context): SharedPreferences =
        prefs ?: synchronized(this) {
            prefs ?: context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .also { prefs = it }
        }
}
