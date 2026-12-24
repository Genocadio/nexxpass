package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.IntentSender
import android.os.Build
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.util.Log
import android.view.autofill.AutofillId
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.PASSWORD_TIMEOUT_MS
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.obtainEngine
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.queryBridge
import com.nexxserve.nexxpass.autofill.AutofillPrefs.excludedPackages
import com.nexxserve.nexxpass.autofill.AutofillPrefs.saveOffersEnabled
import com.nexxserve.nexxpass.autofill.AutofillStructureParser.parseCard
import com.nexxserve.nexxpass.autofill.AutofillStructureParser.parseIdentity
import com.nexxserve.nexxpass.autofill.AutofillStructureParser.parseLogin
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.cleanDomain
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.collectCardValues
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.collectIdentityValues
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.collectValuesForIds
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.extractDomain
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.parseCardExpiry
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.ACTION_SAVE_AND_UNLOCK
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.authenticatingPendingIntentFlags
import org.json.JSONArray
import org.json.JSONObject

/**
 * Turns an autofill [SaveRequest] into a vault write: reads what the user
 * submitted across every screen of the flow, applies the skip rules, and
 * saves, asks (update or new, which folder) or queues the capture while the
 * vault is locked.
 *
 * A [ContextWrapper] over the service, so intents and activity launches
 * behave exactly as they did inside [NexxPassAutofillService].
 */
@RequiresApi(Build.VERSION_CODES.O)
internal class AutofillSaveCoordinator(service: Context) : ContextWrapper(service) {

    private companion object {
        const val TAG = "NexxPassAutofill"
    }

    fun handleSave(request: SaveRequest, callback: SaveReply) {
        // No SaveInfo goes out while offers are off; a request from before the
        // switch was turned off is dropped all the same.
        if (!saveOffersEnabled(this)) {
            callback.onSuccess()
            return
        }
        val contexts = request.fillContexts
        if (contexts.isEmpty()) {
            callback.onSuccess()
            return
        }

        // No SaveInfo is ever attached to a skipped screen, so no save should
        // arrive from one; treat it defensively all the same.
        contexts.firstOrNull()?.structure?.let { first ->
            if (AutofillSkipList.shouldSkipSave(
                    first.activityComponent?.packageName ?: "",
                    first.activityComponent?.className,
                    userExcludedPackages = excludedPackages(this)
                )
            ) {
                callback.onSuccess()
                return
            }
        }

        var packageName = ""
        var domain = ""
        var username = ""
        var password = ""
        val usernameIds = mutableSetOf<AutofillId>()
        val passwordIds = mutableSetOf<AutofillId>()
        // Card fields, collected the same way across every context so a
        // two-page checkout (details, then payment) is captured whole.
        var cardTargets: Map<AutofillId, CardTarget> = emptyMap()
        val cardValues = mutableMapOf<String, String>()
        // Identity fields, same reasoning: a two-step "contact, then address"
        // signup is one record.
        var identityTargets: Map<AutofillId, IdentityTarget> = emptyMap()
        val identityValues = mutableMapOf<String, String>()

        // Scan all contexts (step-1 identifier + step-2 password, or step-1
        // address + step-2 payment).
        for (fillContext in contexts) {
            val structure = fillContext.structure
            if (packageName.isEmpty()) {
                packageName = structure.activityComponent?.packageName ?: ""
            }
            if (domain.isEmpty()) {
                domain = extractDomain(structure)
            }
            parseCard(structure)?.let { parsed ->
                // Merge: later contexts may add the fields an earlier one did
                // not have, and the first context to name a field keeps it.
                cardTargets = cardTargets + parsed.targets
            }
            parseLogin(structure)?.let { parsed ->
                usernameIds.addAll(parsed.usernameIds)
                passwordIds.addAll(parsed.passwordIds)
            }
            parseIdentity(structure)?.let { parsed ->
                identityTargets = identityTargets + parsed.targets
            }
        }

        // A capture keeps only a domain the caller could vouch for, so a
        // spoofed one can never seed a record that later fills the real site.
        domain = OriginTrust.trustedDomain(this, packageName, domain)

        // A card save takes precedence over an identity save, which takes
        // precedence over a login save: a checkout page has all three, and the
        // SaveInfo that was attached names the one the user was filling.
        // It is only a card save when a card NUMBER was found: a lone
        // cardholder-name field on an account page is not a payment form.
        val isCardSave = cardTargets.values.any {
            it.role == CardFieldClassifier.CardRole.NUMBER
        }
        val isIdentitySave = !isCardSave && identityTargets.isNotEmpty()

        // Skip rules depend on the kind of form being saved: identity saves in
        // messaging/notes apps must be dropped, logins there still save.
        val saveKind = when {
            isCardSave -> "card"
            isIdentitySave -> "identity"
            else -> "login"
        }
        if (AutofillSkipList.shouldSkipSave(
                packageName,
                contexts.firstOrNull()?.structure?.activityComponent?.className,
                saveKind,
                excludedPackages(this)
            )
        ) {
            Log.i(TAG, "onSaveRequest: skipping $saveKind save in $packageName")
            callback.onSuccess()
            return
        }
        if (isCardSave) {
            for (fillContext in contexts) {
                for (i in 0 until fillContext.structure.windowNodeCount) {
                    collectCardValues(
                        fillContext.structure.getWindowNodeAt(i).rootViewNode,
                        cardTargets,
                        cardValues
                    )
                }
            }
        }
        if (isIdentitySave) {
            for (fillContext in contexts) {
                for (i in 0 until fillContext.structure.windowNodeCount) {
                    collectIdentityValues(
                        fillContext.structure.getWindowNodeAt(i).rootViewNode,
                        identityTargets,
                        identityValues
                    )
                }
            }
        }

        if (isCardSave.not() && isIdentitySave.not() && passwordIds.isEmpty()) {
            callback.onSuccess()
            return
        }

        val passwordValues = LinkedHashMap<AutofillId, String>()
        for (fillContext in contexts) {
            val structure = fillContext.structure
            for (i in 0 until structure.windowNodeCount) {
                collectValuesForIds(
                    structure.getWindowNodeAt(i).rootViewNode,
                    usernameIds,
                    passwordIds,
                    onUsername = { u -> if (username.isEmpty() && u.isNotBlank()) username = u },
                    onPassword = {},
                    onPasswordWithId = { id, p ->
                        if (p.isNotBlank()) passwordValues.putIfAbsent(id, p)
                    }
                )
            }
        }
        // Pick the submitted password by role, not by last-seen order:
        // - one password field: its value;
        // - several (change-password): the last filled one (the new/confirm box);
        // - only the FIRST box filled on a multi-box form means the user typed
        //   the old password and left the new one empty: do not save that as
        //   the new password.
        if (passwordValues.isNotEmpty()) {
            val firstPasswordId = passwordIds.firstOrNull()
            if (passwordIds.size > 1 &&
                passwordValues.size == 1 &&
                passwordValues.keys.first() == firstPasswordId
            ) {
                Log.i(TAG, "onSaveRequest: only the current password was filled, discarding")
                callback.onSuccess()
                return
            }
            password = passwordValues.values.last()
        }

        if (packageName.isEmpty() || packageName == applicationContext.packageName) {
            callback.onSuccess()
            return
        }

        // The number is the one card field without which there is nothing to
        // store; a save request that carries no number is dropped rather than
        // persisted as a nameless card.
        if (isCardSave && cardValues["number"].isNullOrEmpty()) {
            Log.i(TAG, "onSaveRequest: card save with no number, discarding")
            callback.onSuccess()
            return
        }

        // An identity record with nothing in it is worse than no record: it
        // would sit in the vault offering to fill blanks.
        if (isIdentitySave && identityValues.isEmpty()) {
            Log.i(TAG, "onSaveRequest: identity save with no values, discarding")
            callback.onSuccess()
            return
        }

        if (!isCardSave && !isIdentitySave && password.isEmpty()) {
            callback.onSuccess()
            return
        }

        val title = if (domain.isNotEmpty()) domain else packageName
        val url = if (domain.isNotEmpty()) "https://$domain" else ""

        // Web captures carry no package at all: identity for a credential
        // with a domain is the domain itself, so it fills in any browser or
        // WebView later. Only a native capture (no domain) stamps
        // "Captured from <package>" — app credentials match their app.
        val captureTarget = AutofillMatchTarget.packageFor(
            domain,
            packageName,
            AutofillMatchTarget.isBrowserPackage(this, packageName)
        )

        if (Log.isLoggable(TAG, Log.DEBUG)) {
            Log.d(
                TAG,
                "onSaveRequest: pkg=$packageName, domain=$domain, card=$isCardSave, " +
                    "identity=$isIdentitySave, hasPw=${password.isNotEmpty()}"
            )
        }

        // A combined expiry field is authoritative; separate month and year
        // inputs have already been split into the two parts.
        if (isCardSave) {
            val combined = cardValues.remove("expiry")
            if (combined != null) {
                val (month, year) = parseCardExpiry(combined)
                if (month != null) cardValues["expiryMonth"] = month.toString()
                if (year != null) cardValues["expiryYear"] = year.toString()
            }
        }

        // `AppIdentity.ARG_SOURCE_PACKAGE` travels alongside these purely so
        // the save confirmation can name the app the capture came from: it is
        // the raw calling package, where `captureTarget` above is
        // `AutofillMatchTarget`'s answer and is deliberately empty for a web
        // capture. The bridge reads its arguments by name and ignores it.
        val captureArgs: Map<String, Any?> = if (isCardSave) {
            mapOf(
                "title" to title,
                "url" to url,
                "package" to captureTarget,
                AppIdentity.ARG_SOURCE_PACKAGE to packageName,
                "card" to true,
                "cardNumber" to cardValues["number"].orEmpty(),
                "cardholderName" to cardValues["cardholderName"].orEmpty(),
                "expMonth" to cardValues["expiryMonth"].orEmpty(),
                "expYear" to cardValues["expiryYear"].orEmpty(),
                "cardCode" to cardValues["code"].orEmpty(),
                "cardBrand" to cardValues["brand"].orEmpty(),
            )
        } else if (isIdentitySave) {
            mapOf(
                "title" to title,
                "url" to url,
                "package" to captureTarget,
                AppIdentity.ARG_SOURCE_PACKAGE to packageName,
                "identity" to true,
                "identityFullName" to identityValues["full_name"].orEmpty(),
                "identityEmail" to identityValues["email"].orEmpty(),
                "identityGivenName" to identityValues["given_name"].orEmpty(),
                "identityMiddleName" to identityValues["middle_name"].orEmpty(),
                "identityFamilyName" to identityValues["family_name"].orEmpty(),
                "identityStreetAddress" to identityValues["street_address"].orEmpty(),
                "identityExtendedAddress" to identityValues["extended_address"].orEmpty(),
                "identityFullAddress" to identityValues["full_address"].orEmpty(),
                "identityLocality" to identityValues["locality"].orEmpty(),
                "identityRegion" to identityValues["region"].orEmpty(),
                "identityCountry" to identityValues["country"].orEmpty(),
                "identityPostalCode" to identityValues["postal_code"].orEmpty(),
                "identityPhone" to identityValues["phone"].orEmpty(),
                "identityCompany" to identityValues["company"].orEmpty(),
                "identitySsn" to identityValues["ssn"].orEmpty(),
                "identityPassportNumber" to identityValues["passport_number"].orEmpty(),
                "identityLicenseNumber" to identityValues["license_number"].orEmpty(),
            )
        } else {
            mapOf(
                "title" to title,
                "username" to username,
                "password" to password,
                "url" to url,
                "domain" to domain,
                "package" to captureTarget,
                // Ties the new login to this app's certificate.
                "appPin" to AutofillMatchTarget.pinFacet(this, captureTarget),
                AppIdentity.ARG_SOURCE_PACKAGE to packageName,
            )
        }

        // Already on the save worker: the bridge call runs here, so a service
        // being torn down cannot reject it and drop the capture.
        run {
            try {
                val engine = obtainEngine(this)
                val unlocked = if (engine != null) {
                    queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
                } else false

                if (unlocked && engine != null) {
                    val args = captureArgs
                    val map = queryBridge(
                        engine,
                        "saveCredential",
                        args,
                        PASSWORD_TIMEOUT_MS
                    ) as? Map<*, *>
                    when {
                        // Same username on the same site already exists in the
                        // vault: nothing is written until the user picks
                        // Update / Save as new / Discard.
                        map?.get("needsConfirmation") == true -> {
                            val confirmation = SaveConfirmActivity.confirmationFor(
                                args,
                                map["existing"] as? Map<*, *>
                            )
                            // The username just submitted on this site names
                            // the account in use no matter which way the user
                            // answers — remember it so the next fill ranks it
                            // first. The submitted values themselves are never
                            // logged or stored here; only domain + uuid.
                            val existingUuid =
                                (map["existing"] as? Map<*, *>)?.get("uuid") as? String
                            existingUuid
                                ?.takeIf {
                                    !isCardSave && !isIdentitySave &&
                                        it.isNotEmpty() && domain.isNotEmpty()
                                }
                                ?.let {
                                    AutofillRecencyStore.noteUsed(this, cleanDomain(domain), it)
                                }
                            if (!launchSaveConfirm(confirmation, callback)) {
                                savePendingCredential(captureArgs)
                                callback.onSuccess()
                            }
                        }
                        // Several folders, none starred: the bridge could not
                        // pick one, so the user chooses before anything is
                        // written.
                        map?.get("needsFolder") == true -> {
                            val folders = JSONArray()
                            @Suppress("UNCHECKED_CAST")
                            (map["folders"] as? List<Map<String, Any?>>)?.forEach { f ->
                                folders.put(
                                    JSONObject().apply {
                                        put("uuid", f["uuid"] ?: "")
                                        put("name", f["name"] ?: "")
                                    }
                                )
                            }
                            val capture = JSONObject().apply {
                                for ((key, value) in captureArgs) {
                                    if (value is String && value.isNotEmpty()) put(key, value)
                                    else if (value is Boolean && value) put(key, value)
                                    else if (value is Number) put(key, value)
                                }
                            }
                            if (!launchSaveFolder(folders, capture, callback)) {
                                savePendingCredential(captureArgs)
                                callback.onSuccess()
                            }
                        }
                        // The bridge could not persist it (vault locked again,
                        // engine not answering, …): queue the capture instead
                        // of silently dropping the user's credential.
                        map?.get("success") != true -> {
                            savePendingCredential(captureArgs)
                            callback.onSuccess()
                        }
                        else -> {
                            // Saved straight through: the bridge returns the
                            // stored record's uuid, and this login just named
                            // it the account in use on this domain.
                            (map?.get("uuid") as? String)
                                ?.takeIf {
                                    !isCardSave && !isIdentitySave &&
                                        it.isNotEmpty() && domain.isNotEmpty()
                                }
                                ?.let {
                                    AutofillRecencyStore.noteUsed(this, cleanDomain(domain), it)
                                }
                            callback.onSuccess()
                        }
                    }
                } else {
                    savePendingCredential(captureArgs)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        val sender = createSaveUnlockIntentSender()
                        if (sender != null) {
                            callback.onSuccess(sender)
                        } else {
                            // If we fail to create sender on P+, we can't reliably prompt without breaking flow
                            callback.onFailure("Failed to create save IntentSender")
                        }
                        return@run
                    }
                    launchSaveUnlockPrompt()
                    callback.onSuccess()
                }
            } catch (_: Exception) {
                callback.onSuccess()
            }
        }
    }

    private fun launchSaveUnlockPrompt() {
        try {
            val intent = Intent(this, AutofillAuthActivity::class.java).apply {
                action = ACTION_SAVE_AND_UNLOCK
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, AutofillLaunchGuard.issue())
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
            }
            startActivity(intent)
        } catch (_: Exception) {}
    }

    private fun createSaveUnlockIntentSender(): android.content.IntentSender? {
        return try {
            val token = AutofillLaunchGuard.issue()
            val intent = Intent(this, AutofillAuthActivity::class.java).apply {
                action = ACTION_SAVE_AND_UNLOCK
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
            }
            PendingIntent.getActivity(
                this,
                token.hashCode(),
                intent,
                pendingIntentFlags()
            ).intentSender
        } catch (_: Exception) {
            null
        }
    }

    private fun pendingIntentFlags(): Int = authenticatingPendingIntentFlags()

    /**
     * Shows [SaveConfirmActivity] for one captured credential and answers
     * [callback].
     *
     * Returns false only when the launch itself failed — the callback is then
     * **not** answered here, so the caller can fall back to the pending queue.
     */
    private fun launchSaveConfirm(confirmation: JSONObject, callback: SaveReply): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val sender = createSaveConfirmIntentSender(confirmation)
            if (sender != null) {
                callback.onSuccess(sender)
                return true
            }
        }
        return try {
            // No window of our own: the confirmation has to open over the app
            // the user is currently in.
            val intent = SaveConfirmActivity
                .newIntent(this, JSONArray().put(confirmation))
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
                )
            startActivity(intent)
            callback.onSuccess()
            true
        } catch (e: Exception) {
            Log.e(TAG, "launchSaveConfirm failed: ${e.javaClass.simpleName}")
            false
        }
    }

    private fun createSaveConfirmIntentSender(
        confirmation: JSONObject
    ): android.content.IntentSender? {
        return try {
            val token = AutofillLaunchGuard.issue()
            val intent = SaveConfirmActivity.newIntent(
                this,
                JSONArray().put(confirmation),
                token
            )
            PendingIntent.getActivity(
                this,
                token.hashCode(),
                intent,
                pendingIntentFlags()
            ).intentSender
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Shows [SaveFolderActivity] for one captured credential with no default
     * folder and answers [callback].
     *
     * Returns false only when the launch itself failed — the callback is then
     * **not** answered here, so the caller can fall back to the pending queue.
     */
    private fun launchSaveFolder(
        folders: JSONArray,
        capture: JSONObject,
        callback: SaveReply
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val sender = createSaveFolderIntentSender(folders, capture)
            if (sender != null) {
                callback.onSuccess(sender)
                return true
            }
        }
        return try {
            // No window of our own: the picker has to open over the app
            // the user is currently in.
            val intent = SaveFolderActivity
                .newIntent(this, folders, capture)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
                )
            startActivity(intent)
            callback.onSuccess()
            true
        } catch (e: Exception) {
            Log.e(TAG, "launchSaveFolder failed: ${e.javaClass.simpleName}")
            false
        }
    }

    private fun createSaveFolderIntentSender(
        folders: JSONArray,
        capture: JSONObject
    ): android.content.IntentSender? {
        return try {
            val token = AutofillLaunchGuard.issue()
            val intent = SaveFolderActivity.newIntent(
                this,
                folders,
                capture,
                token
            )
            PendingIntent.getActivity(
                this,
                token.hashCode(),
                intent,
                pendingIntentFlags()
            ).intentSender
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Queue a capture that could not be written yet, so the user's entry
     * survives a locked vault or a bridge that is not answering.
     *
     * Takes the same map the bridge was called with, so a queued card keeps its
     * number, expiry and code and replays through the identical code path
     * rather than a login-shaped approximation of it.
     */
    private fun savePendingCredential(args: Map<String, Any?>) {
        val json = JSONObject().apply {
            for ((key, value) in args) {
                if (value is String && value.isNotEmpty()) put(key, value)
                else if (value is Boolean && value) put(key, value)
                else if (value is Number) put(key, value)
            }
            put("timestamp", System.currentTimeMillis())
        }
        // Use encrypted storage so plaintext passwords are not persisted to disk.
        EncryptedPrefsHelper.addPendingSave(this, json.toString())
    }
}
