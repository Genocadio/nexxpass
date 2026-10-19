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
 * refuses any request whose `credId` does not match. Generated once with
 * [SecureRandom] and kept in Keystore-backed EncryptedSharedPreferences,
 * mirroring [com.nexxserve.nexxpass.autofill.EncryptedPrefsHelper].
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
     * The stable export-entry nonce: generated once (256 bits of
     * [SecureRandom], base64url without padding) and reused for every
     * re-registration, so the system entry survives app restarts while the
     * activity-side check stays a simple equality.
     *
     * Returns null when encrypted storage is unavailable — the caller should
     * then skip registering rather than hand the system an unprotected id.
     */
    fun entryId(context: Context): String? {
        cachedEntryId?.let { return it }
        val p = getPrefs(context) ?: return null
        synchronized(this) {
            cachedEntryId?.let { return it }
            val existing = try {
                p.getString(KEY_ENTRY_ID, null)
            } catch (e: Exception) {
                Log.w(TAG, "entry-id read failed: ${e.javaClass.simpleName}")
                null
            }
            val id = existing ?: run {
                val bytes = ByteArray(32)
                SecureRandom().nextBytes(bytes)
                val generated = Base64.encodeToString(
                    bytes,
                    Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
                )
                try {
                    p.edit().putString(KEY_ENTRY_ID, generated).apply()
                } catch (e: Exception) {
                    Log.w(TAG, "entry-id persist failed: ${e.javaClass.simpleName}")
                    return null
                }
                generated
            }
            cachedEntryId = id
            return id
        }
    }

    /** True when [candidate] is the nonce handed out at registration. */
    fun matches(context: Context, candidate: String?): Boolean =
        !candidate.isNullOrEmpty() && candidate == entryId(context)
}
