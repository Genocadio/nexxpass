package com.nexxserve.nexxpass.autofill

import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

/**
 * In-memory relay for captured credentials pending user confirmation or folder selection.
 *
 * Keeps plaintext credentials in process memory instead of serialising them
 * into exported Intent extras or PendingIntents, preventing exposure in
 * dumpsys, bugreports, or shell tooling.
 */
object SaveConfirmationStore {

    private val confirmationsByToken = ConcurrentHashMap<String, JSONArray>()
    private val folderPayloadsByToken = ConcurrentHashMap<String, Pair<JSONArray, JSONObject>>()

    fun putConfirmations(token: String, confirmations: JSONArray) {
        confirmationsByToken[token] = confirmations
    }

    /**
     * Non-destructive read: preserves the payload across activity recreation
     * (e.g. rotation, configuration changes).
     */
    fun getConfirmations(token: String?): JSONArray? {
        if (token == null) return null
        return confirmationsByToken[token]
    }

    /**
     * Explicit cleanup: call when the confirmation flow completes or cancels.
     */
    fun removeConfirmations(token: String?): JSONArray? {
        if (token == null) return null
        return confirmationsByToken.remove(token)
    }

    /** Legacy / convenience consume-once accessor. */
    fun takeConfirmations(token: String?): JSONArray? = removeConfirmations(token)

    fun putFolderPayload(token: String, folders: JSONArray, capture: JSONObject) {
        folderPayloadsByToken[token] = Pair(folders, capture)
    }

    /**
     * Non-destructive read: preserves the payload across activity recreation.
     */
    fun getFolderPayload(token: String?): Pair<JSONArray, JSONObject>? {
        if (token == null) return null
        return folderPayloadsByToken[token]
    }

    /**
     * Explicit cleanup: call when the folder selection flow completes or cancels.
     */
    fun removeFolderPayload(token: String?): Pair<JSONArray, JSONObject>? {
        if (token == null) return null
        return folderPayloadsByToken.remove(token)
    }

    /** Legacy / convenience consume-once accessor. */
    fun takeFolderPayload(token: String?): Pair<JSONArray, JSONObject>? = removeFolderPayload(token)
}
