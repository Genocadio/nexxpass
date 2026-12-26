package com.nexxserve.nexxpass.security

import android.content.Context
import android.util.Log

/**
 * Thread-safe helper retained for migration from legacy Keystore-backed keys.
 *
 * New sync credentials are stored in the vault encrypted under its DEK by Rust.
 * Existing secure-preferences values are read only for migration and then deleted.
 * Values are sealed by [KeystorePrefs] under a key that never leaves AndroidKeyStore.
 */
object SecureStorageHelper {

    private const val TAG = "SecureStorageHelper"
    private const val PREFS_FILE = "nexxpass_secure_keys_ks"
    private const val LEGACY_PREFS_FILE = "nexxpass_secure_keys_keystore"

    @Volatile
    private var prefs: KeystorePrefs? = null

    private fun getPrefs(context: Context): KeystorePrefs? {
        prefs?.let { return it }
        synchronized(this) {
            prefs?.let { return it }
            return try {
                KeystorePrefs.open(context, PREFS_FILE, LEGACY_PREFS_FILE).also { prefs = it }
            } catch (e: Exception) {
                Log.e(TAG, "Secure Keystore prefs unavailable: ${e.javaClass.simpleName}", e)
                null
            }
        }
    }

    @Synchronized
    fun putString(context: Context, key: String, value: String): Boolean {
        val p = getPrefs(context) ?: return false
        return try {
            p.putString(key, value)
        } catch (e: Exception) {
            Log.e(TAG, "putString failed for key: $key", e)
            false
        }
    }

    @Synchronized
    fun getString(context: Context, key: String): String? {
        val p = getPrefs(context) ?: return null
        return try {
            p.getString(key)
        } catch (e: Exception) {
            Log.e(TAG, "getString failed for key: $key", e)
            null
        }
    }

    @Synchronized
    fun remove(context: Context, key: String): Boolean {
        val p = getPrefs(context) ?: return false
        return try {
            p.remove(key)
        } catch (e: Exception) {
            Log.e(TAG, "remove failed for key: $key", e)
            false
        }
    }

    @Synchronized
    fun clear(context: Context): Boolean {
        val p = getPrefs(context) ?: return false
        return try {
            p.clear()
        } catch (e: Exception) {
            Log.e(TAG, "clear failed", e)
            false
        }
    }
}
