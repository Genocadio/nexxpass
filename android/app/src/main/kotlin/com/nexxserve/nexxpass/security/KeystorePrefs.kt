package com.nexxserve.nexxpass.security

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import org.json.JSONArray
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/**
 * Encrypted key–value storage on a plain [SharedPreferences] file, replacing
 * the deprecated `androidx.security:security-crypto` EncryptedSharedPreferences.
 *
 * Each value is sealed with AES-256-GCM ([SealedValues]) under one
 * non-exportable key in AndroidKeyStore. Key names stay readable: they are
 * fixed slot names, not data. App data is excluded from backup and device
 * transfer (res/xml/backup_rules.xml, data_extraction_rules.xml), so a file
 * never outlives its Keystore key on another device; a value that still fails
 * to open is treated as absent and dropped.
 *
 * On first use the matching legacy EncryptedSharedPreferences file is copied
 * across and deleted ([LegacyEncryptedPrefs]).
 *
 * Single calls are safe from any thread (SharedPreferences is, and every seal
 * makes its own Cipher); a read-modify-write needs the caller's lock, which
 * the helpers that own an instance hold.
 */
class KeystorePrefs private constructor(
    private val file: String,
    private val prefs: SharedPreferences,
    private val sealer: SealedValues,
) {

    fun getString(name: String): String? {
        val sealed = prefs.getString(STR + name, null) ?: return null
        val plain = sealer.open(file, name, sealed)
        if (plain == null) {
            Log.w(TAG, "$file: dropping a value that no longer opens")
            prefs.edit().remove(STR + name).commit()
            return null
        }
        return String(plain, Charsets.UTF_8)
    }

    fun getStringSet(name: String): Set<String>? {
        val sealed = prefs.getString(SET + name, null) ?: return null
        val plain = sealer.open(file, SET + name, sealed)
        if (plain == null) {
            Log.w(TAG, "$file: dropping a set that no longer opens")
            prefs.edit().remove(SET + name).commit()
            return null
        }
        val array = JSONArray(String(plain, Charsets.UTF_8))
        return (0 until array.length()).mapTo(LinkedHashSet()) { array.getString(it) }
    }

    fun putString(name: String, value: String): Boolean =
        prefs.edit()
            .putString(STR + name, sealer.seal(file, name, value.toByteArray(Charsets.UTF_8)))
            .commit()

    fun putStringSet(name: String, values: Set<String>): Boolean {
        val json = JSONArray(values.toList()).toString()
        return prefs.edit()
            .putString(SET + name, sealer.seal(file, SET + name, json.toByteArray(Charsets.UTF_8)))
            .commit()
    }

    fun remove(name: String): Boolean =
        prefs.edit().remove(STR + name).remove(SET + name).commit()

    fun clear(): Boolean = prefs.edit().clear().commit()

    companion object {
        private const val TAG = "KeystorePrefs"
        private const val KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "nexxpass_prefs_aes_v1"
        private const val STR = "s."
        private const val SET = "l."

        /**
         * Opens [file] (a new file name, distinct from the legacy one) and
         * migrates [legacyFile] into it once. Throws when the Keystore key
         * can't be made; callers degrade as they did before.
         */
        fun open(context: Context, file: String, legacyFile: String?): KeystorePrefs {
            val appCtx = context.applicationContext
            val sealer = SealedValues(::keystoreKey)
            keystoreKey() // fail here, not on first read
            val store = KeystorePrefs(file, appCtx.getSharedPreferences(file, Context.MODE_PRIVATE), sealer)
            if (legacyFile != null) LegacyEncryptedPrefs.migrate(appCtx, legacyFile, store)
            return store
        }

        @Volatile
        private var cachedKey: SecretKey? = null

        @Synchronized
        private fun keystoreKey(): SecretKey {
            cachedKey?.let { return it }
            val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
            val existing = (ks.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
            val key = existing ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).run {
                init(
                    KeyGenParameterSpec.Builder(
                        KEY_ALIAS,
                        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                    )
                        .setKeySize(256)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setRandomizedEncryptionRequired(true)
                        .build()
                )
                generateKey()
            }
            cachedKey = key
            return key
        }
    }
}
