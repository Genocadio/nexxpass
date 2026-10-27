package com.nexxserve.nexxpass.security

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * Thread-safe helper for hardware Keystore-backed encrypted SharedPreferences.
 *
 * Used to store sensitive cryptographic seeds (sync identity key, sync device key,
 * and sync vault key K_v) under AES-256-GCM encryption at rest.
 * The master key lives in Android Keystore / StrongBox and never leaves hardware.
 */
object SecureStorageHelper {

    private const val TAG = "SecureStorageHelper"
    private const val PREFS_FILE = "nexxpass_secure_keys_keystore"

    @Volatile
    private var prefs: SharedPreferences? = null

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
                Log.e(TAG, "Secure Keystore prefs unavailable: ${e.javaClass.simpleName}", e)
                null
            }
        }
    }

    @Synchronized
    fun putString(context: Context, key: String, value: String): Boolean {
        val p = getPrefs(context) ?: return false
        return try {
            p.edit().putString(key, value).commit()
        } catch (e: Exception) {
            Log.e(TAG, "putString failed for key: $key", e)
            false
        }
    }

    @Synchronized
    fun getString(context: Context, key: String): String? {
        val p = getPrefs(context) ?: return null
        return try {
            p.getString(key, null)
        } catch (e: Exception) {
            Log.e(TAG, "getString failed for key: $key", e)
            null
        }
    }

    @Synchronized
    fun remove(context: Context, key: String): Boolean {
        val p = getPrefs(context) ?: return false
        return try {
            p.edit().remove(key).commit()
        } catch (e: Exception) {
            Log.e(TAG, "remove failed for key: $key", e)
            false
        }
    }

    @Synchronized
    fun clear(context: Context): Boolean {
        val p = getPrefs(context) ?: return false
        return try {
            p.edit().clear().commit()
        } catch (e: Exception) {
            Log.e(TAG, "clear failed", e)
            false
        }
    }
}
