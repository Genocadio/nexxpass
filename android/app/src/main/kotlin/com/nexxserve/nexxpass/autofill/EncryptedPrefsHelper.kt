package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * Thread-safe helper for encrypted SharedPreferences used to store
 * pending autofill credentials while the vault is locked.
 *
 * Credentials are AES-256-GCM encrypted at rest via Android Keystore-backed
 * [EncryptedSharedPreferences].  The master key is generated once per process
 * and never leaves the Keystore.
 *
 * All public methods are synchronized to prevent concurrent read-modify-write
 * races on the underlying SharedPreferences.
 */
object EncryptedPrefsHelper {

    private const val TAG = "EncryptedPrefsHelper"
    private const val PREFS_FILE = "nexxpass_pending_saves_encrypted"
    const val KEY_PENDING_SAVES = "pending_saves"

    @Volatile
    private var prefs: SharedPreferences? = null

    /**
     * Lazily create (or return the cached) encrypted preferences.
     *
     * Returns null if the Keystore master key cannot be created or used —
     * callers degrade gracefully rather than crashing the autofill service.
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
                // Keystore unavailable or corrupted.  Pending saves will not
                // persist; the user can still re-enter credentials manually.
                Log.e(TAG, "Encrypted prefs unavailable: ${e.javaClass.simpleName}")
                null
            }
        }
    }

    /**
     * Atomically read all pending saves and clear the stored set.
     *
     * Returns the list of raw JSON strings that were queued.  Each string
     * contains title, username, password, url, and package fields.
     *
     * This is safe to call from any thread — the read + clear is performed
     * inside a [synchronized] block so no credential is lost to a race.
     */
    @Synchronized
    fun drainPendingSaves(context: Context): List<String> {
        val p = getPrefs(context) ?: return emptyList()
        val raw = try {
            p.getStringSet(KEY_PENDING_SAVES, null)
        } catch (e: Exception) {
            Log.w(TAG, "drainPendingSaves read failed: ${e.javaClass.simpleName}")
            return emptyList()
        }
        if (raw.isNullOrEmpty()) return emptyList()
        // Clear synchronously with commit() (callers run on a background
        // executor) so a process crash between drain and vault write cannot
        // leave stale plaintext-equivalent captures queued on disk.
        p.edit().remove(KEY_PENDING_SAVES).commit()
        return raw.toList()
    }

    /**
     * Append a single credential (as a JSON string) to the pending saves set.
     *
     * Uses a [synchronized] block to prevent concurrent writers from
     * overwriting each other's additions.
     */
    @Synchronized
    fun addPendingSave(context: Context, json: String) {
        val p = getPrefs(context) ?: return
        try {
            val current = p.getStringSet(KEY_PENDING_SAVES, null)?.toMutableSet()
                ?: mutableSetOf()
            current.add(json)
            p.edit().putStringSet(KEY_PENDING_SAVES, current).apply()
        } catch (e: Exception) {
            Log.w(TAG, "addPendingSave failed: ${e.javaClass.simpleName}")
        }
    }

}
