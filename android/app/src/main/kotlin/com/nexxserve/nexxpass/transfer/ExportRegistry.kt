package com.nexxserve.nexxpass.transfer

import android.content.Context
import android.content.SharedPreferences
import android.util.Base64
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import java.security.SecureRandom

/**
 * Persisted nonce behind the credential-transfer *export* registration.
 *
 * The Credentials Transfer API identifies an
 * [androidx.credentials.providerevents.transfer.ExportEntry] by an opaque
 * `id` that the system hands back verbatim to our export activity as `credId`
 * when a peer provider selects our entry. That id doubles as a session
 * secret: third-party apps can launch the (necessarily exported) transfer
 * activity directly, but they cannot produce the nonce that only a real
 * selector round-trip through `registerExport` can yield — so the activity
 * refuses any request whose `credId` does not match.
 *
 * The nonce **rotates on every registration** (each app start): the caller
 * generates a candidate with [newEntryId], registers it, and persists it with
 * [persistEntryId] only once the system accepted the entry. Persisting
 * on-success keeps the stored nonce and the nonce the system holds in
 * agreement (a refused registration never clobbers a still-valid value),
 * while rotation keeps the replay window down to a single registration
 * lifetime. Generated with [SecureRandom] and kept in Keystore-backed
 * EncryptedSharedPreferences, mirroring
 * [com.nexxserve.nexxpass.autofill.EncryptedPrefsHelper].
 */
object ExportRegistry {

    private const val TAG = "CxpExportRegistry"
    private const val PREFS_FILE = "nexxpass_cxp_exports_encrypted"
    private const val KEY_ENTRY_ID = "export_entry_id"

    @Volatile
    private var prefs: SharedPreferences? = null

    @Volatile
    private var cachedEntryId: String? = null

    /**
     * Lazily create (or return the cached) encrypted preferences. Returns
     * null when the Keystore master key cannot be used — callers then skip
     * export registration entirely rather than storing the nonce in the
     * clear.
     */
    private fun getPrefs(context: Context): SharedPreferences? {
        prefs?.let { return it }
        synchronized(this) {
            prefs?.let { return it }
            return try {
                val appCtx = context.applicationContext
                val masterKey = MasterKey.Builder(appCtx)
                    .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                    .build()
                val encrypted = EncryptedSharedPreferences.create(
                    appCtx,
                    PREFS_FILE,
                    masterKey,
                    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
                )
                prefs = encrypted
                encrypted
            } catch (e: Exception) {
                Log.e(TAG, "Encrypted prefs unavailable: ${e.javaClass.simpleName}")
                null
            }
        }
    }

    /**
     * True when Keystore-backed storage can hold the nonce. Callers skip
     * export registration entirely when it cannot — the activity-side check
     * would have nothing to validate against.
     */
    fun isAvailable(context: Context): Boolean = getPrefs(context) != null

    /**
     * Generates a fresh 256-bit nonce (base64url without padding) for a new
     * registration. Not persisted — the caller stores it via
     * [persistEntryId] only after the system accepted the export entry.
     */
    fun newEntryId(): String {
        val bytes = ByteArray(32)
        SecureRandom().nextBytes(bytes)
        return Base64.encodeToString(
            bytes,
            Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
        )
    }

    /**
     * Stores the nonce the system just accepted, so the export activity can
     * verify incoming request URIs against it. Returns false when encrypted
     * storage is unavailable; the export request then keeps validating
     * against the previously persisted nonce (or rejects everything, on a
     * fresh install) — never against a value the system no longer holds.
     */
    fun persistEntryId(context: Context, id: String): Boolean {
        val p = getPrefs(context) ?: return false
        val ok = try {
            // commit() on the crypto executor: durable before the next
            // process reads it, and this is not a UI thread.
            p.edit().putString(KEY_ENTRY_ID, id).commit()
        } catch (e: Exception) {
            Log.w(TAG, "entry-id persist failed: ${e.javaClass.simpleName}")
            false
        }
        if (ok) cachedEntryId = id
        return ok
    }

    /**
     * The persisted (successfully registered) nonce, or null when none has
     * ever been persisted / encrypted storage is unavailable.
     */
    fun entryId(context: Context): String? {
        cachedEntryId?.let { return it }
        val p = getPrefs(context) ?: return null
        synchronized(this) {
            cachedEntryId?.let { return it }
            val id = try {
                p.getString(KEY_ENTRY_ID, null)
            } catch (e: Exception) {
                Log.w(TAG, "entry-id read failed: ${e.javaClass.simpleName}")
                null
            }
            cachedEntryId = id
            return id
        }
    }

    /** True when [candidate] is the nonce handed out at registration. */
    fun matches(context: Context, candidate: String?): Boolean =
        !candidate.isNullOrEmpty() && candidate == entryId(context)
}
