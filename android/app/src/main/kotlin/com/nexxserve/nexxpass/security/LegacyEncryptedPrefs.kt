package com.nexxserve.nexxpass.security

import android.content.Context
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import java.io.File

/**
 * One-time move of data written by the deprecated EncryptedSharedPreferences
 * into [KeystorePrefs]. This file is the only remaining user of
 * `androidx.security:security-crypto`; delete it and the dependency once
 * every install has run a release containing it.
 *
 * Copy first, delete after: the legacy file goes only once every value is
 * committed to the new one, so a crash mid-way repeats the copy next time
 * rather than losing data. Values the new file already holds are kept.
 */
internal object LegacyEncryptedPrefs {

    private const val TAG = "LegacyEncryptedPrefs"

    fun migrate(context: Context, legacyFile: String, into: KeystorePrefs) {
        if (!exists(context, legacyFile)) return
        val legacy = try {
            val masterKey = MasterKey.Builder(context)
                .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                .build()
            EncryptedSharedPreferences.create(
                context,
                legacyFile,
                masterKey,
                EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
            )
        } catch (e: Exception) {
            // The old keyset can't be opened (Keystore reset, corrupt file):
            // nothing in it is readable any more, so it is just removed.
            Log.w(TAG, "$legacyFile unreadable, removing: ${e.javaClass.simpleName}")
            delete(context, legacyFile)
            return
        }

        var copied = 0
        val all = try {
            legacy.all
        } catch (e: Exception) {
            Log.w(TAG, "$legacyFile read failed: ${e.javaClass.simpleName}")
            return // keep the file; try again next launch
        }
        for ((name, value) in all) {
            val ok = when (value) {
                is String -> into.getString(name) != null || into.putString(name, value)
                is Set<*> -> into.getStringSet(name) != null ||
                    into.putStringSet(name, value.filterIsInstance<String>().toSet())
                else -> true // the old files only ever held strings and string sets
            }
            if (!ok) {
                Log.w(TAG, "$legacyFile: copy failed, keeping the old file")
                return
            }
            copied++
        }
        delete(context, legacyFile)
        Log.i(TAG, "$legacyFile: moved $copied value(s) to Keystore prefs")
    }

    private fun prefsFile(context: Context, name: String) =
        File(context.applicationInfo.dataDir, "shared_prefs/$name.xml")

    private fun exists(context: Context, name: String) = prefsFile(context, name).exists()

    private fun delete(context: Context, name: String) {
        context.deleteSharedPreferences(name)
    }
}
